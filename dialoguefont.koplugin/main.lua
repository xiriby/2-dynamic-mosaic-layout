--[[--
Dialogue font: show spoken dialogue in a font of your choice.

How it works
  1. "Mark dialogue" scans an EPUB once and wraps spoken dialogue in
     <span class="dlgf">.  Only text is wrapped (never tags), the result is
     verified byte-for-byte against the original, and the original file is kept
     as a backup so it can be restored at any time.
  2. The font itself is applied live through KOReader's style-tweak CSS, so it
     can be changed instantly from the menu, for every book, without touching
     the files again.

Books processed by the desktop "dialogue typography" pipeline (spans with
class "dialogue-font") are recognised too, and can be switched to the font
chosen here.

@module koplugin.dialoguefont
--]]

local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local EpubIO = require("epub_io")
local Engine = require("dialogue_engine")

-- --------------------------------------------------------------- strings
-- English UI; Hebrew when KOReader's interface language is Hebrew.
local HE = {
    ["Dialogue font"] = "גופן דיאלוג",
    ["Show dialogue in its own font"] = "הצג דיאלוג בגופן נפרד",
    ["Font: %1"] = "גופן: %1",
    ["Font: (choose one)"] = "גופן: (יש לבחור)",
    ["Choose dialogue font"] = "בחירת גופן לדיאלוג",
    ["This book: dialogue marked (%1 passages)"] = "הספר הזה: הדיאלוג מסומן (%1 קטעים)",
    ["This book: marked by the desktop pipeline"] = "הספר הזה: סומן בתוכנה במחשב",
    ["This book: not marked yet"] = "הספר הזה: עדיין לא סומן",
    ["This book: only EPUB files are supported"] = "הספר הזה: נתמכים רק קובצי EPUB",
    ["Mark dialogue in this book"] = "סמן דיאלוג בספר הזה",
    ["Restore original book"] = "שחזר את הספר המקורי",
    ["Mark dialogue in all EPUBs in this folder"] = "סמן דיאלוג בכל קובצי ה-EPUB בתיקייה",
    ["Include subfolders"] = "כולל תיקיות משנה",
    ["Settings"] = "הגדרות",
    ["Keep a backup of each original book"] = "שמור גיבוי של כל ספר מקורי",
    ["Use this font for desktop-pipeline books too"] = "השתמש בגופן הזה גם לספרים שסומנו במחשב",
    ["Offer to mark dialogue when opening an unmarked book"] = "הצע לסמן דיאלוג בפתיחת ספר שלא סומן",
    ["About"] = "אודות",
    ["Marking dialogue…\n\nTap to cancel."] = "מסמן דיאלוג…\n\nהקש כדי לבטל.",
    ["Cancelled."] = "בוטל.",
    ["Could not mark dialogue:\n%1"] = "לא ניתן לסמן דיאלוג:\n%1",
    ["Dialogue marked: %1 passages in %2 chapters."] = "הדיאלוג סומן: %1 קטעים ב-%2 פרקים.",
    ["Original book restored."] = "הספר המקורי שוחזר.",
    ["Mark"] = "סמן",
    ["Restore"] = "שחזר",
    ["Not now"] = "לא עכשיו",
}
local function L(s)
    local lang = G_reader_settings and G_reader_settings:readSetting("language")
    if lang and lang:match("^he") and HE[s] then return HE[s] end
    return _(s)
end

-- --------------------------------------------------------------- settings
local SETTINGS_KEY = "dialoguefont"
local DEFAULTS = { enabled = true, font = nil, pipeline = true, backup = true, ask_on_open = false, recursive = true }
local PREFERRED_FONTS = { "Noto Sans", "Open Sans", "Fira Sans", "Source Sans 3", "Roboto", "FreeSans" }

local function getSettings()
    local s = G_reader_settings:readSetting(SETTINGS_KEY) or {}
    for k, v in pairs(DEFAULTS) do if s[k] == nil then s[k] = v end end
    return s
end
local function saveSettings(s) G_reader_settings:saveSetting(SETTINGS_KEY, s) end

local function fontFaces()
    local ok, cre = pcall(function() return require("document/credocument"):engineInit() end)
    if not ok or not cre then return {} end
    return cre.getFontFaces() or {}
end

local function isEpub(path) return path and path:lower():match("%.epub$") ~= nil end

local function backupDir()
    local d = DataStorage:getDataDir() .. "/dialoguefont/originals"
    util.makePath(d)
    return d
end

local function backupIndex()
    return LuaSettings:open(backupDir() .. "/index.lua")
end

local function copyFile(src, dst)
    local fi = io.open(src, "rb")
    if not fi then return false end
    local fo = io.open(dst, "wb")
    if not fo then fi:close() return false end
    while true do
        local chunk = fi:read(1024 * 1024)
        if not chunk then break end
        if not fo:write(chunk) then fi:close() fo:close() os.remove(dst) return false end
    end
    fi:close()
    fo:close()
    return lfs.attributes(src, "size") == lfs.attributes(dst, "size")
end

local function moveFile(src, dst)
    if os.rename(src, dst) then return true end
    if copyFile(src, dst) then os.remove(src) return true end
    return false
end

-- ------------------------------------------------------------------ plugin
local DialogueFont = WidgetContainer:extend{
    name = "dialoguefont",
    is_doc_only = false,
}

function DialogueFont:init()
    self.settings = getSettings()
    if not self.settings.font then
        local faces = {}
        for _, f in ipairs(fontFaces()) do faces[f] = true end
        for _, f in ipairs(PREFERRED_FONTS) do
            if faces[f] then self.settings.font = f break end
        end
        saveSettings(self.settings)
    end
    -- Inject our CSS into the style-tweak CSS that ReaderTypeset applies.
    if self.ui and self.ui.styletweak and not self.ui.styletweak._dialoguefont_patched then
        local st = self.ui.styletweak
        local orig = st.getCssText
        local plugin = self
        st.getCssText = function(this)
            local base = orig(this)
            local extra = plugin:getCss()
            if extra then
                return base and (base .. "\n" .. extra) or extra
            end
            return base
        end
        st._dialoguefont_patched = true
    end
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
end

function DialogueFont:onDispatcherRegisterActions()
    Dispatcher:registerAction("dialoguefont_toggle", { category = "none", event = "ToggleDialogueFont",
        title = _("Toggle dialogue font"), reader = true })
end

function DialogueFont:getCss()
    local s = self.settings
    if not s.enabled or not s.font then return nil end
    local fam = string.format('font-family: "%s" !important;', s.font:gsub('"', ""))
    local css = {
        "span.dlgf { " .. fam .. " }",
        "span.dlgf-i { font-style: italic; }",
        "span.dlgf-b { font-weight: bold; }",
    }
    if s.pipeline then
        css[#css + 1] = "span.dialogue-font, span.dialogue-font * { " .. fam .. " }"
    end
    return table.concat(css, "\n")
end

function DialogueFont:applyCss()
    if self.ui and self.ui.document and self.ui.styletweak then
        self.ui:handleEvent(Event:new("ApplyStyleSheet"))
    end
end

function DialogueFont:onToggleDialogueFont()
    self.settings.enabled = not self.settings.enabled
    saveSettings(self.settings)
    self:applyCss()
    return true
end

-- ------------------------------------------------------------- book state
function DialogueFont:bookInfo()
    if not (self.ui and self.ui.document and self.ui.doc_settings) then return nil end
    return self.ui.doc_settings:readSetting(SETTINGS_KEY)
end

function DialogueFont:bookStatusText()
    local file = self.ui.document and self.ui.document.file
    if not isEpub(file) then return L("This book: only EPUB files are supported") end
    local info = self:bookInfo()
    if info and info.processed then
        return T(L("This book: dialogue marked (%1 passages)"), info.segments or "?")
    end
    if self._pipeline_cache == nil then
        self._pipeline_cache = EpubIO.hasPipelineMarkup(file) or false
    end
    if self._pipeline_cache then return L("This book: marked by the desktop pipeline") end
    return L("This book: not marked yet")
end

--- Run the marking in a subprocess. Returns result table or nil if cancelled.
local function runMarking(path, text)
    local completed, res = Trapper:dismissableRunInSubprocess(function()
        local ok, r = pcall(EpubIO.makeMarkedCopy, path)
        if not ok then return { ok = false, err = tostring(r) } end
        return r
    end, text or L("Marking dialogue…\n\nTap to cancel."))
    if not completed then
        os.remove(path .. ".dlgf-tmp")
        return nil
    end
    return res
end

--- Replace `path` with the verified marked copy; keep a backup if wanted.
local function swapIn(path, res, keep_backup)
    local backup
    if keep_backup then
        backup = string.format("%s/%s.epub", backupDir(), util.partialMD5 and util.partialMD5(path) or tostring(os.time()))
        if lfs.attributes(backup, "mode") then backup = backup:gsub("%.epub$", "-" .. os.time() .. ".epub") end
        if not moveFile(path, backup) then
            os.remove(res.tmp)
            return false, "could not back up the original"
        end
    else
        os.remove(path)
    end
    if not moveFile(res.tmp, path) then
        if backup then moveFile(backup, path) end
        return false, "could not replace the book file"
    end
    if backup then
        local idx = backupIndex()
        idx:saveSetting(path, backup)
        idx:flush()
    end
    return true, backup
end

local function recordInfo(res, backup)
    return { processed = true, segments = res.segments, spans = res.spans, documents = res.documents,
             convention = res.convention, engine = res.engine, date = os.date("%Y-%m-%d %H:%M"), backup = backup }
end

function DialogueFont:markCurrentBook()
    local file = self.ui.document.file
    local warn = ""
    local annotations = self.ui.doc_settings:readSetting("annotations")
    if annotations and #annotations > 0 then
        warn = "\n\n" .. T(_("This book has %1 highlights or notes. Their positions may shift slightly, because marking splits some text into pieces."), #annotations)
    end
    UIManager:show(ConfirmBox:new{
        text = _("Mark spoken dialogue in this book?\n\nThe book file is rewritten once (text and layout stay identical; the result is verified before it replaces the original).") ..
            (self.settings.backup and _("\nThe original is kept as a backup and can be restored from this menu.") or _("\nNo backup will be kept (see Settings).")) .. warn,
        ok_text = L("Mark"),
        ok_callback = function()
            Trapper:wrap(function()
                local res = runMarking(file)
                if not res then
                    UIManager:show(InfoMessage:new{ text = L("Cancelled."), timeout = 2 })
                    return
                end
                if not res.ok then
                    UIManager:show(InfoMessage:new{ text = T(L("Could not mark dialogue:\n%1"), res.err) })
                    return
                end
                local keep = self.settings.backup
                local msg = T(L("Dialogue marked: %1 passages in %2 chapters."), res.segments, res.documents)
                -- record now: settings are flushed when the document closes for reload
                local pending = recordInfo(res, nil)
                self.ui.doc_settings:saveSetting(SETTINGS_KEY, pending)
                self.ui:reloadDocument(function(path)
                    local ok, backup_or_err = swapIn(path, res, keep)
                    local ds = DocSettings:open(path)
                    if ok then
                        pending.backup = backup_or_err
                        ds:saveSetting(SETTINGS_KEY, pending)
                    else
                        ds:delSetting(SETTINGS_KEY)
                        msg = T(L("Could not mark dialogue:\n%1"), backup_or_err)
                    end
                    ds:flush()
                end, nil, function()
                    UIManager:show(InfoMessage:new{ text = msg, timeout = 4 })
                end)
            end)
        end,
    })
end

function DialogueFont:restoreCurrentBook()
    local info = self:bookInfo()
    local file = self.ui.document.file
    local backup = info and info.backup or backupIndex():readSetting(file)
    if not backup or not lfs.attributes(backup, "mode") then
        UIManager:show(InfoMessage:new{ text = _("No backup of the original was found for this book.") })
        return
    end
    UIManager:show(ConfirmBox:new{
        text = _("Restore the original, unmarked book?"),
        ok_text = L("Restore"),
        ok_callback = function()
            self.ui.doc_settings:delSetting(SETTINGS_KEY)
            self.ui:reloadDocument(function(path)
                local tmp = path .. ".dlgf-old"
                if os.rename(path, tmp) or copyFile(path, tmp) then
                    if moveFile(backup, path) then
                        os.remove(tmp)
                        local idx = backupIndex()
                        idx:delSetting(path)
                        idx:flush()
                    else
                        moveFile(tmp, path)
                    end
                end
                local ds = DocSettings:open(path)
                ds:delSetting(SETTINGS_KEY)
                ds:flush()
            end, nil, function()
                UIManager:show(InfoMessage:new{ text = L("Original book restored."), timeout = 3 })
            end)
        end,
    })
end

-- --------------------------------------------------------------- batch mode
local function collectEpubs(dir, recursive, out)
    out = out or {}
    for name in lfs.dir(dir) do
        if name ~= "." and name ~= ".." and not name:match("^%.") then
            local p = dir .. "/" .. name
            local mode = lfs.attributes(p, "mode")
            if mode == "directory" and recursive and not name:match("%.sdr$") then
                collectEpubs(p, recursive, out)
            elseif mode == "file" and isEpub(name) then
                out[#out + 1] = p
            end
        end
    end
    return out
end

function DialogueFont:markFolder()
    local dir = self.ui.file_chooser and self.ui.file_chooser.path
    if not dir then return end
    local files = collectEpubs(dir, self.settings.recursive)
    table.sort(files)
    local todo = {}
    for _, f in ipairs(files) do
        local ds = DocSettings:open(f)
        local info = ds:readSetting(SETTINGS_KEY)
        if not (info and (info.processed or info.unsupported)) then todo[#todo + 1] = f end
    end
    if #todo == 0 then
        UIManager:show(InfoMessage:new{ text = _("Every EPUB in this folder is already marked.") })
        return
    end
    UIManager:show(ConfirmBox:new{
        text = T(_("Mark dialogue in %1 EPUB files?\n\nEach book is verified before it replaces the original.%2\nYou can cancel at any time; books already done stay done."),
            #todo, self.settings.backup and _("\nOriginals are kept as backups.") or ""),
        ok_text = L("Mark"),
        ok_callback = function()
            Trapper:wrap(function()
                local done, skipped, failed = 0, 0, 0
                for i, f in ipairs(todo) do
                    local name = f:match("([^/]+)$")
                    local res = runMarking(f, T(_("Marking dialogue… (%1 / %2)\n%3\n\nTap to cancel."), i, #todo, name))
                    if not res then break end
                    local ds = DocSettings:open(f)
                    if res.ok then
                        local ok, backup_or_err = swapIn(f, res, self.settings.backup)
                        if ok then
                            ds:saveSetting(SETTINGS_KEY, recordInfo(res, backup_or_err))
                            done = done + 1
                        else
                            failed = failed + 1
                            logger.warn("dialoguefont: swap failed", f, backup_or_err)
                        end
                    else
                        if res.err and (res.err:find("convention") or res.err:find("no passages")
                                or res.err:find("already processed") or res.err:find("DRM")) then
                            ds:saveSetting(SETTINGS_KEY, { unsupported = true, reason = res.err })
                            skipped = skipped + 1
                        else
                            failed = failed + 1
                            logger.warn("dialoguefont: failed", f, res.err)
                        end
                    end
                    ds:flush()
                end
                UIManager:show(InfoMessage:new{
                    text = T(_("Finished.\nMarked: %1\nSkipped (no usable dialogue convention): %2\nFailed: %3"), done, skipped, failed),
                })
                if self.ui.file_chooser then self.ui.file_chooser:refreshPath() end
            end)
        end,
    })
end

-- --------------------------------------------------------------- ask on open
function DialogueFont:onReaderReady()
    if not self.settings.ask_on_open then return end
    local file = self.ui.document and self.ui.document.file
    if not isEpub(file) then return end
    local info = self:bookInfo()
    if info then return end
    if (self.ui.doc_settings:readSetting("percent_finished") or 0) > 0.01 then return end
    if EpubIO.hasPipelineMarkup(file) then return end
    UIManager:scheduleIn(1, function()
        UIManager:show(ConfirmBox:new{
            text = _("Mark spoken dialogue in this book so it can be shown in its own font?"),
            ok_text = L("Mark"),
            cancel_text = L("Not now"),
            ok_callback = function() self:markCurrentBook() end,
            cancel_callback = function()
                self.ui.doc_settings:saveSetting(SETTINGS_KEY, { declined = true })
            end,
        })
    end)
end

-- --------------------------------------------------------------------- menu
function DialogueFont:fontMenu()
    local items = {}
    for _, face in ipairs(fontFaces()) do
        items[#items + 1] = {
            text = face,
            checked_func = function() return self.settings.font == face end,
            radio = true,
            callback = function()
                self.settings.font = face
                saveSettings(self.settings)
                self:applyCss()
            end,
        }
    end
    return items
end

function DialogueFont:settingsMenu()
    local s = self.settings
    local function toggle(key, reapply)
        return function()
            s[key] = not s[key]
            saveSettings(s)
            if reapply then self:applyCss() end
        end
    end
    return {
        { text = L("Keep a backup of each original book"), checked_func = function() return s.backup end,
          callback = toggle("backup") },
        { text = L("Use this font for desktop-pipeline books too"), checked_func = function() return s.pipeline end,
          callback = toggle("pipeline", true) },
        { text = L("Offer to mark dialogue when opening an unmarked book"), checked_func = function() return s.ask_on_open end,
          callback = toggle("ask_on_open") },
        { text = L("Include subfolders"), checked_func = function() return s.recursive end,
          callback = toggle("recursive") },
    }
end

function DialogueFont:aboutText()
    return T(_([[Dialogue font %1

Marks spoken dialogue in EPUB books once, then shows it in the font you choose. Change the font at any time; it applies instantly.

• Only text is wrapped, never markup; every marked book is verified against the original before it replaces it.
• Quoted thoughts, signs, titles and scare quotes are left alone; ambiguous passages too.
• Supports “double”, ‘single’ and straight quotation marks (English conventions).
• KOReader settings needed: Style tweaks on, Embedded style on.

Backups: %2]]), Engine.VERSION, backupDir())
end

function DialogueFont:addToMainMenu(menu_items)
    local s = self.settings
    local in_reader = self.ui and self.ui.document ~= nil
    local sub = {
        { text = L("Show dialogue in its own font"),
          checked_func = function() return s.enabled end,
          callback = function() self:onToggleDialogueFont() end },
        { text_func = function()
              return s.font and T(L("Font: %1"), s.font) or L("Font: (choose one)")
          end,
          sub_item_table_func = function() return self:fontMenu() end },
    }
    if in_reader then
        sub[#sub].separator = true
        sub[#sub + 1] = { text_func = function() return self:bookStatusText() end, enabled = false }
        sub[#sub + 1] = {
            text = L("Mark dialogue in this book"),
            enabled_func = function()
                local info = self:bookInfo()
                return isEpub(self.ui.document.file) and not (info and info.processed)
            end,
            callback = function() self:markCurrentBook() end,
        }
        sub[#sub + 1] = {
            text = L("Restore original book"),
            enabled_func = function()
                local info = self:bookInfo()
                return info and info.processed and info.backup and lfs.attributes(info.backup, "mode") ~= nil or false
            end,
            callback = function() self:restoreCurrentBook() end,
            separator = true,
        }
    else
        sub[#sub].separator = true
        sub[#sub + 1] = {
            text = L("Mark dialogue in all EPUBs in this folder"),
            callback = function() self:markFolder() end,
            separator = true,
        }
    end
    sub[#sub + 1] = { text = L("Settings"), sub_item_table_func = function() return self:settingsMenu() end }
    sub[#sub + 1] = { text = L("About"), keep_menu_open = true,
        callback = function() UIManager:show(InfoMessage:new{ text = self:aboutText() }) end }
    menu_items.dialogue_font = {
        text = L("Dialogue font"),
        sorting_hint = in_reader and "typeset" or "tools",
        sub_item_table = sub,
    }
end

return DialogueFont
