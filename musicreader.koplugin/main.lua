--[[--
musicreader.koplugin

Plays looping background music while reading and switches tracks when the
current KOReader ToC entry changes. Per-book mappings live in the device
Music folder: /storage/emulated/0/Music/<Book Name>.music.txt.
--]]--

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")
local UIManager = require("ui/uimanager")

-- Load plugin-local modules by absolute path. This avoids collisions with
-- similarly named Lua modules elsewhere in KOReader's package.path.
local PLUGIN_DIR = (debug.getinfo(1, "S").source or ""):match("^@(.*/)") or "./"
local mapping = dofile(PLUGIN_DIR .. "mapping.lua")
local musicbackend = dofile(PLUGIN_DIR .. "musicbackend.lua")

local ChapterMusic = WidgetContainer:extend{
    name = "musicreader",
    is_doc_only = true,
}

function ChapterMusic:init()
    self.chapter_map = nil
    self.mapping_path = nil
    self.current_chapter_idx = nil
    self.current_chapter_title = nil
    self.current_track = nil
    self.enabled = true
    self._startup_scheduled = false
    self._resume_music_after_lifecycle = false
    self._lifecycle_paused = false

    self.ui.menu:registerToMainMenu(self)
    self:loadMappingForCurrentBook()
end

function ChapterMusic:addToMainMenu(menu_items)
    menu_items.chapter_music = {
        text = _("Chapter Music"),
        sub_item_table = {
            {
                text = _("Enable chapter music"),
                checked_func = function() return self.enabled end,
                callback = function()
                    self.enabled = not self.enabled
                    if self.enabled then
                        self:loadMappingForCurrentBook()
                        self:refreshChapterMusic(true)
                    else
                        musicbackend.stop()
                        self.current_track = nil
                        self._resume_music_after_lifecycle = false
                    end
                end,
            },
            {
                text = _("Reload music mapping for this book"),
                callback = function()
                    self:loadMappingForCurrentBook()
                    self:refreshChapterMusic(true)
                end,
            },
            {
                text = _("Stop music"),
                callback = function()
                    musicbackend.stop()
                    self.current_track = nil
                    self._resume_music_after_lifecycle = false
                    -- Keep the current chapter marker. This makes Stop useful:
                    -- turning another page in the same chapter will not restart
                    -- the track. Entering a different chapter will start again.
                end,
            },
        },
    }
end

function ChapterMusic:_debugEvent(message)
    -- Keep lightweight diagnostics in KOReader's log without showing popups.
    logger.dbg("musicreader:", tostring(message or ""))
end

function ChapterMusic:getBookPath()
    local doc = self.ui and self.ui.document
    if not doc then return nil end
    return doc.file_path or doc.file
end

function ChapterMusic:loadMappingForCurrentBook()
    local book_path = self:getBookPath()
    if not book_path then
        self:_debugEvent("No open document/book path")
        self.chapter_map = nil
        self.mapping_path = nil
        return false
    end

    self.mapping_path = mapping.mappingPathForBook(book_path)
    self:_debugEvent("Book path: " .. tostring(book_path))
    self:_debugEvent("Looking for mapping: " .. tostring(self.mapping_path))
    self.chapter_map = mapping.load(self.mapping_path)
    self.current_chapter_idx = nil
    self.current_chapter_title = nil

    if self.chapter_map then
        logger.info("musicreader: using mapping", self.mapping_path)
        self:_debugEvent("Mapping loaded: " .. tostring(self.chapter_map.count or "?") .. " entries")
        return true
    end

    -- If a mapping that used to exist was removed or became invalid while
    -- this book is open, Reload must not leave the old chapter track playing.
    if self.current_track or musicbackend.current_path then
        musicbackend.stop()
    end
    self.current_track = nil
    self:_debugEvent("Mapping not found or contained no valid entries")
    return false
end

-- Return a position value suitable for ReaderToc:getTocIndexByPage().
-- For reflowable/rolling documents, an xpointer is substantially more accurate
-- than a synthetic page number and stays stable across font/margin changes.
function ChapterMusic:getCurrentTocPosition()
    local doc = self.ui and self.ui.document
    if not doc then return nil end

    if doc.getXPointer then
        local ok, xp = pcall(function() return doc:getXPointer() end)
        if ok and xp and xp ~= "" then return xp end
    end

    if self.ui and self.ui.getCurrentPage then
        local ok, page = pcall(function() return self.ui:getCurrentPage() end)
        if ok then return page end
    end
    return nil
end

function ChapterMusic:getCurrentChapter()
    local toc = self.ui and self.ui.toc
    if not toc or not toc.getTocIndexByPage then return nil, nil end

    local pos = self:getCurrentTocPosition()
    if pos == nil then return nil, nil end

    local ok, idx = pcall(function()
        return toc:getTocIndexByPage(pos)
    end)
    if not ok or not idx then return nil, nil end

    local title = nil
    pcall(function()
        if toc.toc and toc.toc[idx] then
            title = toc.toc[idx].title
            if title and toc.cleanUpTocTitle then
                title = toc:cleanUpTocTitle(title)
            end
        end
    end)
    if (not title or title == "") and toc.getTocTitleByPage then
        pcall(function() title = toc:getTocTitleByPage(pos) end)
    end

    return idx, title
end

function ChapterMusic:updateMusicForChapter(idx, title, force)
    if not self.enabled or not self.chapter_map then return end

    local track = mapping.trackForChapter(self.chapter_map, idx, title)
    self:_debugEvent("ToC " .. tostring(idx) .. " [" .. tostring(title or "") .. "] -> " .. tostring(track or "<no track>"))

    if not force and track == self.current_track then
        return
    end

    if track == self.current_track and track then
        -- Forced refresh after reloading the mapping should not restart an
        -- unchanged track unnecessarily.
        return
    end

    if self.current_track or musicbackend.current_path then
        musicbackend.stop()
    end
    self.current_track = nil

    if track then
        logger.info("musicreader: ToC", idx, title or "", "->", track)
        if musicbackend.play(track) then
            self.current_track = track
            self:_debugEvent("PLAY OK: " .. tostring(track))
        else
            local bs = musicbackend.getStatus and musicbackend.getStatus() or {}
            self:_debugEvent("PLAY FAILED: " .. tostring(bs.last_error or track))
        end
    else
        logger.info("musicreader: ToC", idx, title or "", "has no mapped track")
    end
end

function ChapterMusic:refreshChapterMusic(force)
    if self._lifecycle_paused then return end
    if not self.enabled or not self.chapter_map then return end
    local idx, title = self:getCurrentChapter()
    if not idx then
        self:_debugEvent("Could not resolve current ToC entry")
        return
    end

    if not force
        and idx == self.current_chapter_idx
        and title == self.current_chapter_title then
        return
    end

    self.current_chapter_idx = idx
    self.current_chapter_title = title
    self:updateMusicForChapter(idx, title, force)
end

-- ReaderReady occurs after KOReader has restored the saved reading position.
-- Delay very slightly so a book opened directly into a saved chapter starts
-- that chapter's music, rather than briefly using the cover/front-matter ToC.
function ChapterMusic:onReaderReady()
    if self._startup_scheduled then return end
    self._startup_scheduled = true
    UIManager:scheduleIn(0.25, function()
        self._startup_scheduled = false
        if not (self.ui and self.ui.document) then return end
        self:loadMappingForCurrentBook()
        self:refreshChapterMusic(true)
    end)
end

-- PageUpdate covers ordinary page turns / paged documents.
function ChapterMusic:onPageUpdate()
    self:refreshChapterMusic(false)
end

-- PosUpdate covers rolling/reflowable EPUB movement where the visible reading
-- position may change without the page-number event we care about.
function ChapterMusic:onPosUpdate()
    self:refreshChapterMusic(false)
end

-- Android lifecycle handling -------------------------------------------------
--
-- On Android, pressing Home or otherwise backgrounding KOReader emits
-- RequestSuspend, and the normal suspend path then broadcasts Suspend.
-- Power-button sleep reaches the same lifecycle path.  The MediaPlayer lives
-- outside KOReader's visible window, so it must be stopped explicitly here or
-- it will continue playing while KOReader is in the background / device sleep.
--
-- We remember whether *this plugin* had a track actively playing so that a
-- Resume can restore it.  A user who chose "Stop music" manually should not
-- have that choice undone merely by leaving and returning to KOReader.
function ChapterMusic:_pauseMusicForLifecycle(reason)
    self._lifecycle_paused = true
    local was_playing = musicbackend.current_path ~= nil
    if was_playing then
        self._resume_music_after_lifecycle = true
        self:_debugEvent("Lifecycle pause (" .. tostring(reason or "?") .. "): stopping "
            .. tostring(musicbackend.current_path))
        musicbackend.stop()
        self.current_track = nil
    elseif self._resume_music_after_lifecycle == nil then
        self._resume_music_after_lifecycle = false
    end
end

-- APP_CMD_PAUSE on Android broadcasts RequestSuspend as soon as KOReader loses
-- the foreground (for example, Home).  Handle it directly so audio stops even
-- before the later Suspend broadcast arrives.
function ChapterMusic:onRequestSuspend()
    self:_pauseMusicForLifecycle("RequestSuspend")
end

-- Also handle the canonical Suspend event (power-button sleep, screensaver,
-- explicit KOReader sleep, and as a safety net for non-Android devices).
function ChapterMusic:onSuspend()
    self:_pauseMusicForLifecycle("Suspend")
end

function ChapterMusic:onResume()
    self._lifecycle_paused = false
    local should_resume = self._resume_music_after_lifecycle
    self._resume_music_after_lifecycle = false
    if not self.enabled then return end

    -- If a track was playing, restore it.  Also recover the rare case where
    -- KOReader was backgrounded during the initial ReaderReady delay, before
    -- the first chapter had been resolved.  A manual Stop keeps the chapter
    -- marker, so it will not be undone by this fallback.
    if not should_resume and self.current_chapter_idx ~= nil then return end

    -- Let KOReader finish restoring its window/reading position before asking
    -- ReaderToc for the current chapter and restarting the track.
    UIManager:scheduleIn(0.20, function()
        if self._lifecycle_paused then return end
        if not (self.ui and self.ui.document) then return end
        self:_debugEvent("Lifecycle resume: restoring chapter music")
        self:refreshChapterMusic(true)
    end)
end

function ChapterMusic:onCloseDocument()
    musicbackend.stop()
    self.current_track = nil
    self.current_chapter_idx = nil
    self.current_chapter_title = nil
    self._resume_music_after_lifecycle = false
    self._lifecycle_paused = false
end

-- Safety net for application/plugin teardown paths that skip CloseDocument.
function ChapterMusic:onCloseWidget()
    musicbackend.shutdown()
    self.current_track = nil
end

return ChapterMusic
