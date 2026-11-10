--[[--
Book Entities: spoiler-safe info about characters, places, events and terms,
read from an external file in the "Books Dictionaries" folder. Nothing is written to the book.
Phase 5.7: deterministic bidirectional entity search and per-occurrence chapter styling,
and non-persistent entity styling for CRE/EPUB documents.
]]

local DataStorage = require("datastorage")
local EntityDialog = require("entitydialog")
local Entities = require("entities")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local JSON = require("json")
local Locator = require("locator")
local Matcher = require("matcher")
local Notification = require("ui/widget/notification")
local ReaderHighlight = require("apps/reader/modules/readerhighlight")
local Settings = require("settings")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")

local BookEntities = WidgetContainer:extend{
    name = "bookentities",
    is_doc_only = true,
}

local CATEGORY_LABELS = {
    character = { _("Characters"), _("Character color") },
    location  = { _("Locations"),  _("Location color") },
    event     = { _("Events"),     _("Event color") },
    element   = { _("Elements"),   _("Element color") },
}

local function decode(str) return JSON.decode(str, JSON.decode.simple) end

local fs = {
    list = function(dir)
        if lfs.attributes(dir, "mode") ~= "directory" then return nil end
        local t = {}
        for name in lfs.dir(dir) do
            if name ~= "." and name ~= ".." then table.insert(t, name) end
        end
        return t
    end,
    peek = function(path) return Locator.peekFile(path) end,
}

function BookEntities:dbg(...)
    if self.settings and self.settings:get("debug") then
        logger.info("[BookEntities]", ...)
    end
end


local BOOK_ENTITIES_ACTION = "bookentities"

-- KOReader keeps the Long-press on text actions in an exposed table.  It is
-- the same table used by ReaderHighlight:addToMainMenu(), so appending here
-- makes Book Entities appear as a real radio option next to Translate,
-- Dictionary, Wikipedia, etc., without editing KOReader core files.
local function ensureBookEntitiesLongPressAction()
    local actions = ReaderHighlight.long_press_action
    if type(actions) ~= "table" then return false end
    for _, action in ipairs(actions) do
        if action[2] == BOOK_ENTITIES_ACTION then return true end
    end
    table.insert(actions, { _("Book Entities"), BOOK_ENTITIES_ACTION })
    return true
end

function BookEntities:init()
    self.settings = Settings.new(G_reader_settings, DataStorage:getDataDir() .. "/Books Dictionaries")
    self.db, self.file_path, self.load_error = nil, nil, nil
    -- Safe Phase 5 cache: only pre-built regex plans are cached.
    -- We deliberately do NOT cache or resolve off-screen XPointer boxes.
    self.entity_search_plan_cache = {}
    self.long_press_action_registered = ensureBookEntitiesLongPressAction()
    self.ui.menu:registerToMainMenu(self)
end

-- CRE-based documents only for now (EPUB etc.); PDF support can plug in later.
function BookEntities:isSupportedDocument()
    return self.ui.rolling ~= nil
end

function BookEntities:onReaderReady()
    self:loadEntities()
    self:registerHighlightOverlay()
end

function BookEntities:loadEntities(notify)
    self:_loadEntities(notify)
    self:updateHook()
    self:invalidateEntityHighlightCache(true)
end

function BookEntities:_loadEntities(notify)
    self.db, self.file_path, self.load_error, self.matcher = nil, nil, nil, nil
    self.entity_search_plan_cache = {}
    if not self.settings:get("enabled") or not self:isSupportedDocument() then return end

    local props = self.ui.doc_props or {}
    local title = props.title or props.display_title
    self.last_book_path = self.ui.document.file
    self.last_book_title = title

    local path, match_kind, matched_filename =
        Locator.find(self.settings:getDir(), self.ui.document.file, title, fs)

    self.locator_match_kind = match_kind
    self.locator_matched_filename = matched_filename

    if not path then
        self:dbg("No entities file found in", self.settings:getDir(),
            "book=", tostring(self.ui.document.file),
            "title=", tostring(title))
        return
    end
    local db, warnings = Entities.loadFile(path, decode)
    if not db then
        self.load_error = warnings -- second return value is the error message
        logger.warn("[BookEntities] Failed to load", path, self.load_error)
        UIManager:show(Notification:new{
            text = _("Book Entities: entities file could not be read. Normal reading is not affected."),
        })
        return
    end
    self.db, self.file_path = db, path
    self.matcher = Matcher.build(db)
    local max_logged = self.settings:get("debug") and #warnings or 10
    for i = 1, math.min(#warnings, max_logged) do logger.warn("[BookEntities]", warnings[i]) end
    if #warnings > max_logged then
        logger.warn("[BookEntities]", #warnings - max_logged, "more warnings hidden (enable Debug logging to see all)")
    end
    self:dbg("Loaded", db.counts.total, "entities from", path)
    if notify then
        UIManager:show(Notification:new{ text = _("Entities file reloaded") })
    end
end

---------------------------------------------------------------------------
-- Long-press integration (Phase 2.5, current KOReader)
--
-- Book Entities is registered as a first-class option under:
-- Settings -> Taps and gestures -> Long-press on text.
--
-- When selected, an exact entity selection opens Entity Info. Any selection
-- that is not an exact entity falls back to KOReader's normal Translate flow.
-- This keeps foreign-language reading usable while making the routing explicit.
---------------------------------------------------------------------------

-- Resolve the reader's current logical chapter from KOReader's current TOC title.
-- The .entities.json chapter map remains authoritative: we match the cleaned TOC
-- title to a chapter label and use that chapter's logical `order`. We NEVER use
-- the raw TOC index, so covers, parts, dedications and other TOC entries do not
-- shift spoiler filtering.
local function normalizeChapterLabel(s)
    if type(s) ~= "string" then return nil end
    s = s:gsub("\194\160", " ") -- UTF-8 NBSP when seen as bytes by Lua 5.1
    s = s:gsub("–", "-"):gsub("—", "-"):gsub("−", "-"):gsub("‐", "-"):gsub("‑", "-")
    s = s:gsub("’", "'"):gsub("‘", "'")
    s = s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    s = s:lower()

    -- Some EPUBs put the literal word "Chapter" in every TOC label while
    -- the .entities.json chapter map stores only "I - Title". Treat these
    -- as equivalent; the logical chapter map remains authoritative.
    s = s:gsub("^chapter%s+", "")
    return s
end

-- Last-resort title-only key. This deliberately removes only a LEADING chapter
-- number (Roman or Arabic) plus punctuation. It is used only when the full
-- normalized label did not match, and only when the remaining title is unique.
--
-- This also survives producer typos in a TOC chapter numeral, such as an EPUB
-- saying "Chapter XXVII - The Book of the New Sun" for logical chapter XXXVII.
local function chapterTitleOnlyKey(s)
    s = normalizeChapterLabel(s)
    if not s then return nil end

    -- Roman numeral.
    s = s:gsub("^[ivxlcdm]+%s*[%-%–—:%.%)]*%s*", "")
    -- Arabic numeral.
    s = s:gsub("^%d+%s*[%-%–—:%.%)]*%s*", "")

    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    return s
end

-- Match a KOReader TOC title to one of the logical chapters declared by the
-- .entities.json file. The entities chapter map remains authoritative.
function BookEntities:chapterForTocTitle(title)
    if not (self.db and type(title) == "string" and title ~= "") then return nil end

    -- Pass 1: exact label.
    for _, ch in ipairs(self.db.chapters or {}) do
        if ch.label == title then return ch end
    end

    -- Pass 2: conservative normalisation, including optional "Chapter " prefix.
    local wanted = normalizeChapterLabel(title)
    local found
    for _, ch in ipairs(self.db.chapters or {}) do
        if normalizeChapterLabel(ch.label) == wanted then
            if found then return nil end -- duplicate normalized labels: do not guess
            found = ch
        end
    end
    if found then return found end

    -- Pass 3: unique title text, ignoring the leading chapter number.
    -- This is intentionally fail-closed on duplicate chapter titles.
    local wanted_title = chapterTitleOnlyKey(title)
    if not wanted_title or wanted_title == "" then return nil end

    found = nil
    for _, ch in ipairs(self.db.chapters or {}) do
        if chapterTitleOnlyKey(ch.label) == wanted_title then
            if found then return nil end
            found = ch
        end
    end
    return found
end

-- Return the document position that is authoritative *right now*.
--
-- ReaderToc:getTocTitleOfCurrentPage() relies on ReaderToc.pageno, which is
-- updated by PageUpdate/PosUpdate events. Depending on module event ordering,
-- that cached value can briefly still describe the page we came FROM.
--
-- CRE's current XPointer is preferred because ReaderToc:getTocTitleByPage()
-- accepts XPointer strings and resolves them accurately inside the current
-- virtual page. Numeric current page is the fallback.
function BookEntities:getCurrentReaderLocator()
    local doc = self.ui and self.ui.document

    if doc and type(doc.getXPointer) == "function" then
        local ok, xp = pcall(doc.getXPointer, doc)
        if ok and type(xp) == "string" and xp ~= "" then
            return xp, "xpointer"
        end
    end

    if self.ui and type(self.ui.getCurrentPage) == "function" then
        local ok, page = pcall(self.ui.getCurrentPage, self.ui)
        if ok and page ~= nil then
            return page, "reader page"
        end
    end

    if doc and type(doc.getCurrentPage) == "function" then
        local ok, page = pcall(doc.getCurrentPage, doc)
        if ok and page ~= nil then
            return page, "document page"
        end
    end

    return nil, nil
end

function BookEntities:detectCurrentChapter()
    if not self.db then return nil end
    local toc = self.ui and self.ui.toc
    if not toc then return nil end

    local locator, locator_kind = self:getCurrentReaderLocator()
    local title

    -- Resolve the TOC title from the live document position itself, not from
    -- ReaderToc's cached current-page value.
    if locator ~= nil and type(toc.getTocTitleByPage) == "function" then
        local ok, value = pcall(toc.getTocTitleByPage, toc, locator)
        if ok and type(value) == "string" and value ~= "" then
            title = value
        end
    end

    -- Compatibility fallback only when a live locator is unavailable.
    if not title and locator == nil
            and type(toc.getTocTitleOfCurrentPage) == "function" then
        local ok, value = pcall(toc.getTocTitleOfCurrentPage, toc)
        if ok and type(value) == "string" and value ~= "" then
            title = value
            locator_kind = "cached TOC fallback"
        end
    end

    self.last_toc_title = title
    self.last_chapter_locator = locator_kind

    if title then
        local ch = self:chapterForTocTitle(title)
        if ch then
            self.last_detected_chapter = ch
            self.last_chapter_detection =
                "direct document locator / normalized TOC title"
            return ch
        end
    end

    -- Nested TOC fallback: use the same live locator and walk backwards to
    -- the nearest mapped logical chapter. The raw TOC index is only a locator.
    if type(toc.fillToc) == "function" then pcall(toc.fillToc, toc) end
    local raw_toc = toc.toc

    if type(raw_toc) == "table" and locator ~= nil
            and type(toc.getTocIndexByPage) == "function" then
        local ok, idx = pcall(toc.getTocIndexByPage, toc, locator, false)
        if ok and type(idx) == "number" then
            for i = idx, 1, -1 do
                local item = raw_toc[i]
                local item_title = item and item.title
                local ch = self:chapterForTocTitle(item_title)
                if ch then
                    self.last_detected_chapter = ch
                    self.last_chapter_detection =
                        "nearest mapped TOC entry from direct document locator"
                    self:dbg(
                        'Current TOC entry "' .. tostring(title)
                        .. '" mapped back to logical chapter "'
                        .. tostring(ch.label) .. '" via '
                        .. tostring(locator_kind)
                    )
                    return ch
                end
            end
        end
    end

    self.last_detected_chapter = nil
    self.last_chapter_detection = nil
    if title then
        self:dbg(
            'Current TOC title not found in entities chapter map: "'
            .. title .. '" via ' .. tostring(locator_kind)
        )
    else
        self:dbg("Could not read current TOC title from the document position")
    end
    return nil
end

-- Which logical chapter is the reader in?
-- Reread mode deliberately disables spoiler filtering. Normal mode now works
-- automatically by detecting the current logical chapter from the TOC.
function BookEntities:getReaderOrder()
    if self.settings:get("reread_mode") then return Entities.REREAD end
    local ch = self:detectCurrentChapter()
    if ch then
        self:dbg("Detected current chapter: " .. tostring(ch.id) .. " (order " .. tostring(ch.order) .. ")")
        return ch.order
    end
    return nil
end

function BookEntities:updateHook()
    -- The action hook must stay installed even when no entities file is loaded.
    -- If Book Entities is selected as the long-press action and no match is
    -- available, we deliberately fall back to normal Translate behavior.
    self.long_press_action_registered = ensureBookEntitiesLongPressAction()
    self:installHook()
end

function BookEntities:installHook()
    if self.holdrelease_hook_fn then return end

    local hl = self.ui.highlight
    if not (hl and type(hl.onHoldRelease) == "function") then
        logger.warn("[BookEntities] ReaderHighlight:onHoldRelease not found; Book Entities long-press action unavailable")
        return
    end

    local plugin = self
    self.holdrelease_saved_instance = rawget(hl, "onHoldRelease")
    self.holdrelease_orig = hl.onHoldRelease
    local orig = self.holdrelease_orig

    self.holdrelease_hook_fn = function(this, ...)
        local default_action = G_reader_settings:readSetting("default_highlight_action", "ask")

        -- Only take over when the user explicitly selected Book Entities in
        -- Settings -> Taps and gestures -> Long-press on text.
        -- A very-long-press still keeps KOReader's native popup behavior.
        if default_action == BOOK_ENTITIES_ACTION
            and this.selected_text
            and not this.long_hold_reached then

            local text = this.selected_text.text
            plugin.last_selected_text = type(text) == "string" and text or nil

            local hit
            if plugin.settings:get("enabled") and plugin.db and plugin.matcher
                and type(text) == "string" and text ~= "" then
                local ok, result = pcall(plugin.resolveEntity, plugin, text)
                if ok then
                    hit = result
                else
                    logger.warn("[BookEntities] entity lookup error, falling back to Translate:", result)
                end
            end

            -- We consume the hold-release event ourselves, so perform the
            -- cleanup that ReaderHighlight:onHoldRelease() normally does.
            if type(this._resetHoldTimer) == "function" then
                this:_resetHoldTimer(true)
            end
            this.is_word_selection = false
            this.highlight_dialog = nil

            if hit then
                plugin.last_route = "entity"
                plugin:showEntityFromHighlight(hit, this, text)
                return true
            end

            -- Core UX rule: when the complete selection is not an entity,
            -- Book Entities behaves exactly like Translate.  This includes
            -- multi-word selections that merely contain an entity name.
            plugin.last_route = "translate fallback"
            if type(this.translate) == "function" then
                this:translate()
                return true
            end

            -- Extremely defensive fallback for an incompatible KOReader build.
            return orig(this, ...)
        end

        return orig(this, ...)
    end

    hl.onHoldRelease = self.holdrelease_hook_fn
    self:dbg("Book Entities long-press action hook installed")
end

function BookEntities:removeHook()
    local hl = self.ui.highlight
    if hl and self.holdrelease_hook_fn and rawget(hl, "onHoldRelease") == self.holdrelease_hook_fn then
        hl.onHoldRelease = self.holdrelease_saved_instance
    end
    self.holdrelease_hook_fn = nil
    self.holdrelease_saved_instance = nil
    self:dbg("Book Entities long-press action hook removed")
end

-- Resolve a selection. Returns unique match + definition, or nil.
-- Uses automatic logical chapter detection in normal mode; fails closed only if detection is unavailable.
function BookEntities:resolveEntity(text)
    if not (self.db and self.matcher) then return nil end
    if type(text) ~= "string" or text == "" then return nil end

    self:dbg('Selected text: "' .. text .. '"')

    local order = self:getReaderOrder()
    if order == nil then
        self:dbg("Current logical chapter could not be detected, normal KOReader lookup")
        return nil
    end

    local res = Matcher.lookup(self.matcher, text, order)
    if not res then
        if Matcher.tokenCount(text) > 1 then
            self:dbg("Multiword non-entity selection, passing through to KOReader")
        else
            self:dbg("No entity match, normal KOReader lookup")
        end
        return nil
    end
    if res.ambiguous then
        self:dbg("Ambiguous match (" .. #res.entities .. " entities), normal KOReader lookup")
        return nil
    end

    local ent = res.entity
    local def = Entities.definitionAt(ent, order)
    self:dbg("Exact entity match: " .. ent.id)
    if def then
        local ch = self.db.chapter_by_order[def.order]
        self:dbg("Showing definition from chapter " .. (ch and ch.id or tostring(def.order)))
    end

    return {
        order = order,
        result = res,
        entity = ent,
        definition = def,
    }
end

-- Show Entity Info from ReaderHighlight while preserving KOReader's native
-- Translate/Dictionary actions behind explicit buttons.
function BookEntities:showEntityFromHighlight(hit, hl, text)
    local plugin = self
    local ent, res, def, order = hit.entity, hit.result, hit.definition, hit.order
    EntityDialog.show{
        name = Entities.displayNameAt(ent, order, res.matched) or res.matched,
        category = Entities.categoryAt(ent, order),
        definition = def and def.text,
        boxes = {},
        on_translate = function()
            local was_active = plugin.hook_active
            plugin.hook_active = false
            if hl and type(hl.translate) == "function" then
                hl:translate()
            end
            plugin.hook_active = was_active
        end,
        on_dictionary = function()
            local was_active = plugin.hook_active
            plugin.hook_active = false
            if hl and type(hl.lookupDict) == "function" then
                hl:lookupDict()
            elseif plugin.ui.dictionary and type(plugin.ui.dictionary.onLookupWord) == "function" then
                plugin.ui.dictionary:onLookupWord(text, false, nil, hl, hl and hl.selected_link)
            end
            plugin.hook_active = was_active
        end,
        on_close = function()
            if hl and hl.clear then hl:clear() end
        end,
    }
end

-- Dictionary interception.
function BookEntities:handleWordLookup(word, is_sane, boxes, hl, link, dict_close_callback)
    local hit = self:resolveEntity(word)
    if not hit then return false end

    local plugin = self
    local ent, res, def, order = hit.entity, hit.result, hit.definition, hit.order
    EntityDialog.show{
        name = Entities.displayNameAt(ent, order, res.matched) or res.matched,
        category = Entities.categoryAt(ent, order),
        definition = def and def.text,
        boxes = boxes or {},
        on_dictionary = function()
            if plugin.dict_orig then
                plugin.dict_orig(plugin.ui.dictionary, word, is_sane, boxes, hl, link, dict_close_callback)
            end
        end,
        on_translate = function()
            if hl and plugin.translate_orig then
                plugin.translate_orig(hl)
            elseif hl and type(hl.translate) == "function" then
                -- Fallback if another plugin changed the method after us.
                local was_active = plugin.hook_active
                plugin.hook_active = false
                hl:translate()
                plugin.hook_active = was_active
            end
        end,
        on_close = function()
            if hl and hl.clear then hl:clear() end
        end,
    }
    return true
end

-- Translation interception. This is the path visible in the user's screenshots:
-- long-pressing "Severian" opens "Translation from English" because Translate is
-- configured as KOReader's default highlight action.
function BookEntities:handleTranslateLookup(hl, index)
    if not hl or not hl.selected_text then return false end
    local word = hl.selected_text.text
    if type(word) ~= "string" or word == "" then return false end

    local hit = self:resolveEntity(word)
    if not hit then return false end

    local plugin = self
    local ent, res, def, order = hit.entity, hit.result, hit.definition, hit.order
    EntityDialog.show{
        name = Entities.displayNameAt(ent, order, res.matched) or res.matched,
        category = Entities.categoryAt(ent, order),
        definition = def and def.text,
        boxes = {}, -- safe fallback; no dependency on backend-specific box coordinates
        on_translate = function()
            if plugin.translate_orig then
                plugin.translate_orig(hl, index)
            end
        end,
        on_dictionary = function()
            if plugin.dict_orig then
                local text = word
                plugin.dict_orig(plugin.ui.dictionary, text, false, nil, hl, hl.selected_link)
            else
                local was_active = plugin.hook_active
                plugin.hook_active = false
                plugin.ui.dictionary:onLookupWord(word, false, nil, hl, hl.selected_link)
                plugin.hook_active = was_active
            end
        end,
        on_close = function()
            if hl.clear then hl:clear() end
        end,
    }
    return true
end


---------------------------------------------------------------------------
-- Non-persistent entity highlighting (Phase 4)
--
-- Highlights are painted as a ReaderView overlay. They are NOT annotations,
-- are never saved/exported, and never appear in KOReader's Highlights list.
-- We search only from the current CRE page, cache the resulting screen boxes,
-- and invalidate that cache on page/settings/book changes.
---------------------------------------------------------------------------

local REGEX_SPECIAL = {
    ["^"] = true, ["$"] = true, ["."] = true, ["*"] = true, ["+"] = true,
    ["?"] = true, ["("] = true, [")"] = true, ["["] = true, ["]"] = true,
    ["{"] = true, ["}"] = true, ["|"] = true, ["\\"] = true,
}

local function escapeRegexLiteral(s)
    local out = {}
    for i = 1, #s do
        local c = s:sub(i, i)
        if REGEX_SPECIAL[c] then out[#out + 1] = "\\" end
        out[#out + 1] = c
    end
    return table.concat(out)
end

local function entityUsesCaseInsensitive(ent)
    return ent.mode == "case_insensitive"
        or (ent.mode == "whole_word" and not ent.case_sensitive)
end

local function makeRegexChunks(forms, max_len)
    max_len = max_len or 3500
    table.sort(forms, function(a, b)
        if #a.text ~= #b.text then return #a.text > #b.text end
        return a.text < b.text
    end)

    local chunks, parts, n = {}, {}, 0
    for _, f in ipairs(forms) do
        local lit = escapeRegexLiteral(f.text)
        local extra = #lit + (#parts > 0 and 1 or 0)
        if #parts > 0 and n + extra > max_len then
            chunks[#chunks + 1] = table.concat(parts, "|")
            parts, n = {}, 0
        end
        parts[#parts + 1] = lit
        n = n + #lit + (#parts > 1 and 1 or 0)
    end
    if #parts > 0 then chunks[#chunks + 1] = table.concat(parts, "|") end
    return chunks
end

function BookEntities:invalidateEntityHighlightCache(repaint)
    self.entity_highlight_cache = nil
    if repaint and self.ui and self.ui.dialog then
        UIManager:setDirty(self.ui.dialog, "partial")
    end
end

function BookEntities:registerHighlightOverlay()
    if self.entity_overlay_registered then return end
    local view = self.ui and self.ui.view
    if not (view and type(view.registerViewModule) == "function") then
        self:dbg("ReaderView overlay API not available; entity highlighting disabled")
        return
    end
    local plugin = self
    self.entity_overlay_widget = {
        paintTo = function(_, bb, x, y)
            plugin:paintEntityHighlights(bb, x, y)
        end,
    }
    view:registerViewModule("bookentities_overlay", self.entity_overlay_widget)
    self.entity_overlay_registered = true
    self:dbg("Entity highlight overlay registered")
end

function BookEntities:getChapterTocItem(chapter)
    if not (chapter and self.ui and self.ui.toc) then return nil end
    local toc = self.ui.toc
    if type(toc.fillToc) == "function" then pcall(toc.fillToc, toc) end
    for _, item in ipairs(toc.toc or {}) do
        local mapped = self:chapterForTocTitle(item.title)
        if mapped and mapped.id == chapter.id then return item end
    end
    return nil
end

local function tocItemXPointer(item)
    if not item then return nil end
    -- On current KOReader/CRE TOCs the location is normally stored in `page`,
    -- and for reflowable documents that value is an XPointer string. Some
    -- alternate/custom TOCs may expose an explicit `xpointer` field instead.
    if type(item.xpointer) == "string" and item.xpointer ~= "" then
        return item.xpointer
    end
    if type(item.page) == "string" and item.page ~= "" then
        return item.page
    end
    return nil
end

-- A chapter-title occurrence should stay visually clean. We only suppress a
-- result when the entity text is actually part of the logical chapter label
-- AND the result lies in the heading itself. Body occurrences remain colored,
-- even on the first page of that chapter.
function BookEntities:isMatchInsideChapterHeading(result, chapter, matched_text)
    if not (chapter and result and result.start and result["end"]
            and type(matched_text) == "string") then
        return false
    end

    local label = normalizeChapterLabel(chapter.label)
    local word = normalizeChapterLabel(matched_text)
    if not (label and word and word ~= "" and label:find(word, 1, true)) then
        return false
    end

    local item = self:getChapterTocItem(chapter)
    local chapter_xp = tocItemXPointer(item)
    if not chapter_xp then return false end

    local doc = self.ui and self.ui.document
    if not (doc and type(doc.getTextFromXPointers) == "function") then return false end

    -- Do not accidentally classify a body occurrence on a later page as part
    -- of the heading.
    if type(doc.getPageFromXPointer) == "function" then
        local okc, cp = pcall(doc.getPageFromXPointer, doc, chapter_xp)
        local okr, rp = pcall(doc.getPageFromXPointer, doc, result.start)
        if okc and okr and cp and rp and cp ~= rp then return false end
    end

    -- Read from the chapter anchor up to the end of this occurrence. For a
    -- genuine title occurrence this should still be just the short heading
    -- text (e.g. "II Severian"). If prose has already begun, the range will
    -- be longer and will not fit the TOC label.
    local ok, segment = pcall(doc.getTextFromXPointers, doc, chapter_xp, result["end"])
    if not ok or type(segment) ~= "string" then return false end

    local seg = normalizeChapterLabel(segment)
    if not seg or seg == "" then return false end

    -- Allow punctuation/layout differences between the displayed heading and
    -- the TOC label ("II - Severian" vs "II Severian"), while keeping the
    -- test tight enough that the first body occurrence is not suppressed.
    local compact_label = label:gsub("[%s%p]+", "")
    local compact_seg = seg:gsub("[%s%p]+", "")
    if compact_seg ~= "" and #compact_seg <= #compact_label + 2
            and (compact_label:sub(1, #compact_seg) == compact_seg
                or compact_label:find(compact_seg, 1, true)) then
        return true
    end
    return false
end

local function highlightCategorySignature(settings)
    local out = {}
    for _, c in ipairs(Settings.CATEGORIES) do
        out[#out + 1] = c .. "=" .. (settings:getCategory(c, "highlight_category") and "1" or "0")
    end
    return table.concat(out, ";")
end

function BookEntities:getHighlightSearchPlan(order)
    if not (self.db and order) then return { exact = {}, ci = {} } end

    self.entity_search_plan_cache = self.entity_search_plan_cache or {}
    local key = tostring(order) .. "|" .. highlightCategorySignature(self.settings)
    local cached = self.entity_search_plan_cache[key]
    if cached then return cached end

    local exact, ci = {}, {}
    local seen_exact, seen_ci = {}, {}

    for _, ent in ipairs(self.db.entities or {}) do
        if Entities.isVisible(ent, order) then
            local category = Entities.categoryAt(ent, order)
            if self.settings:getCategory(category, "highlight_category") then
                local insensitive = entityUsesCaseInsensitive(ent)
                local target = insensitive and ci or exact
                local seen = insensitive and seen_ci or seen_exact
                for _, form in ipairs(Entities.formsAt(ent, order)) do
                    local text = form.text
                    if type(text) == "string" and text ~= "" then
                        local normalized = Matcher.normalize(text)
                        local form_key = insensitive and normalized:lower() or normalized
                        if form_key ~= "" and not seen[form_key] then
                            seen[form_key] = true
                            target[#target + 1] = { text = text }
                        end
                    end
                end
            end
        end
    end

    local plan = {
        exact = makeRegexChunks(exact),
        ci = makeRegexChunks(ci),
    }
    self.entity_search_plan_cache[key] = plan
    return plan
end


local INTRO_STYLE_CATEGORIES = {
    character = true,
    location = true,
    element = true,
}

-- Visual meaning:
--   first logical chapter of a character/location/element -> marker highlight
--   every later chapter -> colored underline
-- Events keep the original marker style.
--
-- All occurrences in the introduction chapter are highlighted. We intentionally
-- do NOT switch to underline after the first occurrence within that chapter.
-- Resolve the logical chapter that contains a specific text occurrence.
-- This is stronger than asking "what chapter is the screen on?", because a CRE
-- page can straddle a chapter boundary and the reader's anchor can differ
-- depending on navigation direction.
function BookEntities:chapterForXPointer(xp)
    if not (self.db and xp and self.ui and self.ui.toc) then return nil end
    local toc = self.ui.toc

    if type(toc.getTocTitleByPage) == "function" then
        local ok, title = pcall(toc.getTocTitleByPage, toc, xp)
        if ok and type(title) == "string" and title ~= "" then
            local ch = self:chapterForTocTitle(title)
            if ch then return ch end
        end
    end

    if type(toc.fillToc) == "function" then pcall(toc.fillToc, toc) end
    if type(toc.toc) == "table" and type(toc.getTocIndexByPage) == "function" then
        local ok, toc_idx = pcall(toc.getTocIndexByPage, toc, xp, false)
        if ok and type(toc_idx) == "number" then
            for i = toc_idx, 1, -1 do
                local item = toc.toc[i]
                local ch = item and self:chapterForTocTitle(item.title)
                if ch then return ch end
            end
        end
    end
    return nil
end

function BookEntities:entityDrawerForChapter(ent, category, actual_chapter_order)
    if not INTRO_STYLE_CATEGORIES[category] then
        return "lighten"
    end
    if actual_chapter_order and actual_chapter_order == ent.first_order then
        return "lighten"
    end
    return "underscore"
end

function BookEntities:collectCurrentPageEntityHighlights(order, chapter)
    local doc = self.ui and self.ui.document
    if not (doc and type(doc.findText) == "function"
            and type(doc.getScreenBoxesFromPositions) == "function") then
        return {}
    end

    local current_page = type(doc.getCurrentPage) == "function" and doc:getCurrentPage() or nil

    -- IMPORTANT:
    -- CreDocument:findText() ignores its public `page` argument and searches
    -- relative to CRE's current origin. A forward-only search therefore returns
    -- different current-page hits depending on how the reader arrived here.
    --
    -- Search ALL known entity forms in BOTH directions, then filter every hit
    -- back down to the actual current CRE page and its own logical chapter.
    local plan = self:getHighlightSearchPlan(Entities.REREAD)
    local draw_items = {}
    local seen_ranges = {}
    local reread = self.settings:get("reread_mode")

    local function resultIsOnCurrentPage(pos0, pos1)
        if current_page == nil then return true end

        if type(doc.getPageFromXPointer) == "function" then
            local ok0, p0 = pcall(doc.getPageFromXPointer, doc, pos0)
            local ok1, p1 = pcall(doc.getPageFromXPointer, doc, pos1)
            if ok0 and ok1 and p0 ~= nil and p1 ~= nil then
                return p0 == current_page and p1 == current_page
            end
        end

        if type(doc.isXPointerInCurrentPage) == "function" then
            local ok0, v0 = pcall(doc.isXPointerInCurrentPage, doc, pos0)
            local ok1, v1 = pcall(doc.isXPointerInCurrentPage, doc, pos1)
            return ok0 and ok1 and v0 and v1
        end

        return true
    end

    local function consumeResults(results)
        if type(results) ~= "table" then return end

        for _, r in ipairs(results) do
            local pos0, pos1 = r.start, r["end"]
            if pos0 and pos1 and resultIsOnCurrentPage(pos0, pos1) then
                -- Reject partial-word hits: Silk != Silken.
                local prefix = r.matched_word_prefix or ""
                local suffix = r.matched_word_suffix or ""
                if prefix == "" and suffix == "" then
                    local matched = r.matched_text
                    if type(matched) ~= "string" or matched == "" then
                        local ok_text, text = pcall(doc.getTextFromXPointers, doc, pos0, pos1)
                        if ok_text then matched = text end
                    end

                    if type(matched) == "string" and matched ~= "" then
                        local range_key = tostring(pos0) .. "\0" .. tostring(pos1)
                        if not seen_ranges[range_key] then
                            -- Chapter/order are determined by THIS occurrence,
                            -- not by the reader anchor for the screen.
                            local match_chapter = self:chapterForXPointer(pos0) or chapter
                            local match_order = reread and Entities.REREAD
                                or (match_chapter and match_chapter.order)

                            if match_order ~= nil then
                                local res = Matcher.lookup(self.matcher, matched, match_order)
                                if res and not res.ambiguous then
                                    local ent = res.entity
                                    local category = Entities.categoryAt(ent, match_order)

                                    if self.settings:getCategory(category, "highlight_category")
                                            and not self:isMatchInsideChapterHeading(
                                                r, match_chapter, matched
                                            ) then
                                        seen_ranges[range_key] = true

                                        local actual_order = match_chapter and match_chapter.order or nil
                                        local drawer = self:entityDrawerForChapter(
                                            ent, category, actual_order
                                        )

                                        local boxes = doc:getScreenBoxesFromPositions(pos0, pos1, true)
                                        if type(boxes) == "table" then
                                            local color_name =
                                                self.settings:getCategory(category, "colors")
                                            local color =
                                                self.ui.highlight:getHighlightColor(color_name)

                                            for _, box in ipairs(boxes) do
                                                if box and box.h and box.h ~= 0 then
                                                    draw_items[#draw_items + 1] = {
                                                        rect = box,
                                                        category = category,
                                                        color = color,
                                                        drawer = drawer,
                                                    }
                                                end
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    local function processPatterns(patterns, case_insensitive)
        for _, pattern in ipairs(patterns or {}) do
            -- Forward from CRE's current origin.
            local ok_f, forward = pcall(
                doc.findText, doc,
                pattern, 0, 0, case_insensitive, current_page, true, 1024, 0x0001
            )
            if ok_f then
                consumeResults(forward)
            else
                self:dbg("Forward entity regex search failed:", forward)
            end

            -- Backward from the SAME origin. The union makes the set of hits
            -- on this page independent of navigation direction.
            local ok_b, backward = pcall(
                doc.findText, doc,
                pattern, 0, 1, case_insensitive, current_page, true, 1024, 0x0001
            )
            if ok_b then
                consumeResults(backward)
            else
                self:dbg("Backward entity regex search failed:", backward)
            end
        end
    end

    processPatterns(plan.exact, false)
    processPatterns(plan.ci, true)

    return draw_items
end

function BookEntities:getCurrentEntityHighlightItems()
    if not (self.settings:get("enabled") and self.settings:get("highlighting")
            and self.db and self.matcher and self:isSupportedDocument()) then
        return {}
    end

    -- Resolve chapter once from one live document snapshot.
    local chapter = self:detectCurrentChapter()
    local order
    if self.settings:get("reread_mode") then
        order = Entities.REREAD
    elseif chapter then
        order = chapter.order
    end
    if order == nil then return {} end

    local doc = self.ui.document
    local page = type(doc.getCurrentPage) == "function" and doc:getCurrentPage() or 0
    local locator = self:getCurrentReaderLocator()

    local key = table.concat({
        "v57",
        tostring(page),
        tostring(locator or "?"),
        tostring(order),
        chapter and chapter.id or "?",
    }, "|")

    if self.entity_highlight_cache and self.entity_highlight_cache.key == key then
        return self.entity_highlight_cache.items
    end

    local items = self:collectCurrentPageEntityHighlights(order, chapter)
    self.entity_highlight_cache = { key = key, items = items }
    self:dbg(
        "Entity highlight overlay:", #items,
        "boxes; chapter=", chapter and chapter.id or "?",
        "locator=", tostring(self.last_chapter_locator)
    )
    return items
end

function BookEntities:paintEntityHighlights(bb, x, y)
    local view = self.ui and self.ui.view
    if not (view and type(view.drawHighlightRect) == "function") then return end
    for _, item in ipairs(self:getCurrentEntityHighlightItems()) do
        local drawer = item.drawer or "lighten"

        -- `lighten` = marker highlight for an entity's introduction chapter.
        -- `underscore` = colored underline for returning entities.
        -- KOReader's stock underline is intentionally fairly thin, so Book
        -- Entities paints a second underline slightly above it to make the
        -- returning-entity marker easier to notice on e-ink/color screens.
        -- This is still only a temporary view overlay; no annotation is saved.
        view:drawHighlightRect(bb, x, y, item.rect, drawer, item.color)

        if drawer == "underscore" and item.rect and item.rect.h and item.rect.h > 3 then
            local upper_rect = {
                x = item.rect.x,
                y = item.rect.y,
                w = item.rect.w,
                h = item.rect.h - 2,
            }
            view:drawHighlightRect(bb, x, y, upper_rect, "underscore", item.color)
        end
    end
end

function BookEntities:onPageUpdate()
    self:invalidateEntityHighlightCache(false)
end

function BookEntities:onPosUpdate()
    self:invalidateEntityHighlightCache(false)
end

function BookEntities:onViewRecalculate()
    self:invalidateEntityHighlightCache(false)
end

local function displayBasename(path)
    if type(path) ~= "string" then return "?" end
    return path:match("([^/\\]+)$") or path
end

function BookEntities:getStatusText()
    local hl = self.ui.highlight
    local hook_status = (hl and self.holdrelease_hook_fn and rawget(hl, "onHoldRelease") == self.holdrelease_hook_fn)
        and _("Installed") or _("Not installed")
    local action = G_reader_settings:readSetting("default_highlight_action", "ask")
    local action_status = action == BOOK_ENTITIES_ACTION and _("Selected") or action
    local registered = self.long_press_action_registered and _("Yes") or _("No")

    if self.db then
        local name = self.file_path:match("([^/\\]+)$")
        local mode = self.settings:get("reread_mode") and _("On") or _("Off")
        local out = Entities.statusLines(name, self.db)
            .. "\n" .. _("Book file:") .. " " .. displayBasename(self.last_book_path)
            .. "\n" .. _("File match:") .. " " .. tostring(self.locator_match_kind or "?")
            .. "\n" .. _("Not First Time Read:") .. " " .. mode
            .. "\n" .. _("Long-press option registered:") .. " " .. registered
            .. "\n" .. _("Long-press hook:") .. " " .. hook_status
            .. "\n" .. _("Current long-press action:") .. " " .. tostring(action_status)
            .. "\n" .. _("Entity coloring:") .. " " .. (self.settings:get("highlighting") and _("On") or _("Off"))
            .. "\n" .. _("Entity style:") .. " " .. _("Introduction chapter = highlight; later chapters = underline")
            .. "\n" .. _("Overlay registered:") .. " " .. (self.entity_overlay_registered and _("Yes") or _("No"))
        if not self.settings:get("reread_mode") then
            local ch = self:detectCurrentChapter()
            if ch then
                out = out .. "\n" .. _("Detected chapter:") .. " " .. tostring(ch.id)
                    .. " — " .. tostring(ch.label)
                if self.last_chapter_detection then
                    out = out .. "\n" .. _("Chapter detection:") .. " " .. tostring(self.last_chapter_detection)
                end
            else
                out = out .. "\n" .. _("Detected chapter:") .. " " .. _("Unknown")
                if self.last_toc_title then
                    out = out .. "\n" .. _("Current TOC title:") .. " " .. tostring(self.last_toc_title)
                end
            end
        end
        if self.last_selected_text then
            out = out .. "\n" .. _("Last selection:") .. " " .. self.last_selected_text
        end
        if self.last_route then
            out = out .. "\n" .. _("Last route:") .. " " .. self.last_route
        end
        return out
    elseif self.load_error then
        return _("Entities file could not be read:") .. "\n" .. self.load_error
    end
    if not self:isSupportedDocument() then
        return _("Not supported for this document type yet.")
    end
    return _("No entities file found for this book.") .. "\n" .. self.settings:getDir()
        .. "\n" .. _("Book file:") .. " " .. displayBasename(self.last_book_path)
        .. "\n" .. _("Metadata title:") .. " " .. tostring(self.last_book_title or "?")
        .. "\n" .. _("Long-press option registered:") .. " " .. registered
        .. "\n" .. _("Long-press hook:") .. " " .. hook_status
        .. "\n" .. _("Current long-press action:") .. " " .. tostring(action_status)
end

local FALLBACK_HIGHLIGHT_COLORS = {
    { "Red", "red" },
    { "Orange", "orange" },
    { "Yellow", "yellow" },
    { "Green", "green" },
    { "Olive", "olive" },
    { "Cyan", "cyan" },
    { "Blue", "blue" },
    { "Purple", "purple" },
    { "Gray", "gray" },
}

function BookEntities:getSafeColorChoices()
    local choices = {}

    if self.ui and self.ui.highlight
            and type(self.ui.highlight.getHighlightColorList) == "function" then
        local ok, values = pcall(self.ui.highlight.getHighlightColorList, self.ui.highlight)
        if ok and type(values) == "table" then
            for _, v in ipairs(values) do
                if type(v) == "table" and type(v[1]) == "string" and type(v[2]) == "string" then
                    choices[#choices + 1] = { v[1], v[2] }
                end
            end
        end
    end

    if #choices == 0 then
        for _, v in ipairs(FALLBACK_HIGHLIGHT_COLORS) do
            choices[#choices + 1] = { v[1], v[2] }
        end
    end
    return choices
end

function BookEntities:buildColorMenu(category)
    local items = {}
    local choices = self:getSafeColorChoices()

    for _, choice in ipairs(choices) do
        local display_name = choice[1]
        local color_key = choice[2]
        items[#items + 1] = {
            text = display_name,
            radio = true,
            checked_func = function()
                return self.settings:getCategory(category, "colors") == color_key
            end,
            callback = function()
                self.settings:setCategory(category, "colors", color_key)
                self:invalidateEntityHighlightCache(true)
            end,
        }
    end

    return items
end

function BookEntities:showFolderDialog(touchmenu_instance)
    local dialog
    local function apply(path)
        self.settings:set("dictionaries_dir", path)
        if touchmenu_instance then touchmenu_instance:updateItems() end
        UIManager:close(dialog)
        self:loadEntities(true)
    end
    dialog = InputDialog:new{
        title = _("Books Dictionaries folder"),
        input = self.settings:getDir(),
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Default"), callback = function() apply(nil) end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local path = (dialog:getInputText() or ""):gsub("/+$", "")
                apply(path ~= "" and path or nil)
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function BookEntities:addToMainMenu(menu_items)
    local S = self.settings
    local highlight_items, color_items = {}, {}
    for _idx, c in ipairs(Settings.CATEGORIES) do
        table.insert(highlight_items, {
            text = CATEGORY_LABELS[c][1],
            checked_func = function() return S:getCategory(c, "highlight_category") end,
            enabled_func = function() return S:get("highlighting") end,
            callback = function()
                S:toggleCategory(c)
                self:invalidateEntityHighlightCache(true)
                UIManager:setDirty(self.ui.dialog, "ui")
            end,
        })
        local color_category = c
        table.insert(color_items, {
            text = CATEGORY_LABELS[color_category][2],
            sub_item_table_func = function()
                return self:buildColorMenu(color_category)
            end,
        })
    end
    table.insert(highlight_items, 1, {
        text = _("Enable entity highlighting"),
        checked_func = function() return S:get("highlighting") end,
        callback = function()
            S:toggle("highlighting")
            self:invalidateEntityHighlightCache(true)
            UIManager:setDirty(self.ui.dialog, "ui")
        end,
        separator = true,
    })

    menu_items.book_entities = {
        text = _("Book Entities"),
        sorting_hint = "more_tools",
        sub_item_table = {
            {
                text = _("Enable Book Entities"),
                checked_func = function() return S:get("enabled") end,
                callback = function()
                    S:toggle("enabled")
                    self:loadEntities()
                end,
                separator = true,
            },
            { text = _("Entity highlighting"), sub_item_table = highlight_items },
            { text = _("Colors"), sub_item_table = color_items },
            {
                text = _("Spoiler protection"),
                sub_item_table = {
                    {
                        text = _("Not First Time Read (allow spoilers)"),
                        checked_func = function() return S:get("reread_mode") end,
                        callback = function()
                            local enabled = S:toggle("reread_mode")
                            self:invalidateEntityHighlightCache(true)
                            if enabled and not S:get("reread_warning_shown") then
                                S:set("reread_warning_shown", true)
                                UIManager:show(InfoMessage:new{
                                    text = _("Reread mode may reveal information from later chapters."),
                                })
                            end
                        end,
                    },
                },
            },
            {
                text = _("Books Dictionaries folder"),
                keep_menu_open = true,
                callback = function(touchmenu_instance) self:showFolderDialog(touchmenu_instance) end,
            },
            {
                text = _("Reload entities file"),
                enabled_func = function() return S:get("enabled") end,
                callback = function() self:loadEntities(true) end,
            },
            {
                text = _("Use Book Entities for long-press"),
                checked_func = function()
                    return G_reader_settings:readSetting("default_highlight_action", "ask") == BOOK_ENTITIES_ACTION
                end,
                callback = function()
                    G_reader_settings:saveSetting("default_highlight_action", BOOK_ENTITIES_ACTION)
                    if self.ui.highlight and self.ui.highlight.view and self.ui.highlight.view.highlight then
                        self.ui.highlight.view.highlight.disabled = false
                    end
                    UIManager:show(Notification:new{ text = _("Long-press on text set to Book Entities") })
                end,
                separator = true,
            },
            {
                text = _("Entity file status"),
                keep_menu_open = true,
                callback = function()
                    UIManager:show(InfoMessage:new{ text = self:getStatusText() })
                end,
            },
            {
                text = _("Debug logging"),
                checked_func = function() return S:get("debug") end,
                callback = function() S:toggle("debug") end,
            },
        },
    }
end

return BookEntities
