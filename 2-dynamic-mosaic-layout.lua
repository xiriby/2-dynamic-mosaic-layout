--[[
Dynamic mosaic layout + Home dashboard (KOReader user patch, mosaic view)

* Folders: as few pages as possible (12 books at most per page), then one of three layouts,
  chosen in the menu (Display mode > Folder layout):
  - Collage: the covers fill the screen, in blocks side by side and stacked; each cover
    keeps its 2:3 shape, and each book shows its number in the folder (not in folders with a
    single book, nor in Standalones and Anthologies & Collections: see no_numbers_in below).
  - Rows: rows read like text; the covers of a row have the same size, a row is at most
    1.35x larger than the next one, fewer books on top (a shorter first row is centered).
  - Grid: all covers the same size (does not always fill the screen).
  A bar above them, on every page, has a back button (tap: up one folder, long-press: home)
  instead of the "../" tile, and shows how many books of the folder (and its sub-folders)
  you have finished.
* Home folder: a dashboard is shown above your folders:
    - "Continue reading": the book you are reading, with its progress, the time left
      and a button that opens it where you left off
    - library stats: books, finished (and this year), in progress, reading streak
    - your reading time for the last 7 days (from the "Reading statistics" plugin)
    - your recently opened books
    - "Surprise me": suggests a random unread book
  Tap "Finished" / "Reading" to see those books, tap the streak or the week to open
  the reading calendar, long-press a cover for the usual book menu.

Don't edit "items per page in portrait/landscape mode" in KOReader while using this patch.
]]

local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local BookList = require("ui/widget/booklist")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local DocSettings = require("docsettings")
local DocumentRegistry = require("document/documentregistry")
local FileChooser = require("ui/widget/filechooser")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local ImageWidget = require("ui/widget/imagewidget")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local getMenuText = require("ui/widget/menu").getMenuText or function(item) return item.text end
local util = require("util")
local _ = require("gettext")
local N_ = _.ngettext
local T = ffiUtil.template
local Screen = Device.screen

-- Don't edit the "items per page in portrait mode" or "items per page in landscape mode" in KOReader while using this patch.

-- stylua: ignore start
--========================== [[Edit your preferences here]] ======================

-- Home Screen:
local home_dashboard = true         -- false = no dashboard, plain grid on the home folder (values below)
local home_shelf_columns = 5        -- dashboard: max. number of folders side by side under the dashboard
local home_cols_portrait = 4        -- plain grid only (home_dashboard = false)
local home_rows_portrait = 3
local home_cols_landscape = 4
local home_rows_landscape = 3

-- Dashboard sections (true / false):
local show_greeting = true          -- "Good morning" + date
local show_stats = true             -- books / finished / reading / streak
local show_week = true              -- reading time of the last 7 days (needs "Reading statistics")
local show_recent = true            -- recently opened books
local accent_color = "#2E7D5B"      -- color screens only (progress, buttons, today); gray screens use black

-- Folder Settings (Dynamic Folders) - Maximum Limits:
-- If you set this to 3,3 the layout will never exceed that, even in large folders.
local max_cols = 4
local max_rows = 3
local max_cols_landscape = 6
local max_rows_landscape = 2

-- Folders (true / false):
local folder_header = true          -- bar above the books: back button (tap: up one folder, hold: home) + folder progress
local hide_up_tile = true           -- no "⬆ ../" tile in the grid (the back button of the bar replaces it)
local folder_layout = "collage"     -- (also in the menu: Display mode > Folder layout)
                                    -- "collage": the covers fill the screen, numbered (the first books get the larger places)
                                    -- "rows": rows read like text; same size covers in a row, a row at most 1.35x larger
                                    -- "grid": all covers the same size, as before (the two settings below)
-- Collage numbers: only on books (not on folders), only when the folder has 2 books or more,
-- and never in these folders (nor in the folders inside them), where the order means nothing:
local no_numbers_in = { "Standalones", "Anthologies & Collections" }
local fill_screen = true            -- grid: covers as large as the screen allows, whatever the number of books
local center_last_row = false       -- grid: true = an incomplete last row is centered, false = it starts on the left

--================================================================================
-- stylua: ignore end

local DAY = 86400

---------------------------------------------------------------------------------------
-- Layout helpers
---------------------------------------------------------------------------------------
local function gridFor(count)
    local cols, rows
    if count < 4 then cols, rows = 2, 2
    elseif count < 6 then cols, rows = 3, 2
    elseif count < 9 then cols, rows = 3, 3
    elseif count < 12 then cols, rows = 4, 3
    elseif count < 16 then cols, rows = 4, 4
    elseif count < 20 then cols, rows = 5, 4
    else cols, rows = 5, 5 end
    return math.min(cols, max_cols), math.min(rows, max_rows)
end

local function setGrid(menu, cols, rows)
    menu.nb_cols, menu.nb_rows = cols, rows
    menu.nb_cols_portrait, menu.nb_rows_portrait = cols, rows
    menu.nb_cols_landscape, menu.nb_rows_landscape = cols, rows
    menu.perpage = cols * rows
end

local function realPath(path)
    return path and (ffiUtil.realpath(path) or path)
end

local function isHomePath(path)
    local home = G_reader_settings:readSetting("home_dir")
    if not home or not path then return false end
    return path == home or realPath(path) == realPath(home)
end

-- same computation as MosaicMenu:_recalculateDimen()
local function othersHeight(menu)
    local h = 0
    if menu.title_bar then
        if not menu.is_borderless then h = h + 2 end
        if not menu.no_title then h = h + menu.title_bar.dimen.h end
        if menu.page_info then h = h + menu.page_info:getSize().h end
    end
    return h
end

local function S(px) return Screen:scaleBySize(px) end

---------------------------------------------------------------------------------------
-- Library scan (cached) and book helpers
---------------------------------------------------------------------------------------
local function isShownDir(name)
    if name == "." or name == ".." then return false end
    if not FileChooser.show_hidden and name:sub(1, 1) == "." then return false end
    for _, pattern in ipairs(FileChooser.exclude_dirs) do
        if name:match(pattern) then return false end
    end
    return true
end

local function isBook(name, fullpath)
    if name:sub(1, 2) == "._" then return false end
    if not FileChooser.show_hidden and name:sub(1, 1) == "." then return false end
    for _, pattern in ipairs(FileChooser.exclude_files) do
        if name:match(pattern) then return false end
    end
    return DocumentRegistry:hasProvider(fullpath)
end

local Library = { books = nil, root = nil, time = 0, root_mtime = nil, folders = 0 }

function Library.scan(root)
    local now = os.time()
    local root_mtime = lfs.attributes(root, "modification")
    if Library.books and Library.root == root and Library.root_mtime == root_mtime and now - Library.time < 300 then
        return Library.books
    end
    local books, folders = {}, 0
    local stack = { root }
    while #stack > 0 and #books < 50000 do
        local dir = table.remove(stack)
        local ok, iter, dir_obj = pcall(lfs.dir, dir)
        if ok then
            for name in iter, dir_obj do
                if name ~= "." and name ~= ".." then
                    local fullpath = dir .. "/" .. name
                    local mode = lfs.attributes(fullpath, "mode")
                    if mode == "file" then
                        if isBook(name, fullpath) then books[#books + 1] = fullpath end
                    elseif mode == "directory" and isShownDir(name) then
                        stack[#stack + 1] = fullpath
                        folders = folders + 1
                    end
                end
            end
        end
    end
    Library.books, Library.root, Library.time, Library.root_mtime, Library.folders = books, root, now, root_mtime, folders
    return books
end

-- Reading status / progress of a book, with fallbacks for older KOReader versions
local function bookStatus(file)
    if BookList.getBookStatus then
        return BookList.getBookStatus(file)
    end
    if DocSettings:hasSidecarFile(file) then
        local summary = DocSettings:open(file):readSetting("summary")
        return summary and summary.status or "reading"
    end
    return "new"
end

local function bookProgress(file)
    if BookList.getBookInfo then
        local info = BookList.getBookInfo(file)
        return info.percent_finished, info.pages
    end
    if DocSettings:hasSidecarFile(file) then
        local ds = DocSettings:open(file)
        return ds:readSetting("percent_finished"), ds:readSetting("doc_pages")
    end
end

local finished_dates = {}
local function finishedDate(book)
    local v = finished_dates[book]
    if v == nil then
        v = false
        local ok, ds = pcall(DocSettings.open, DocSettings, book)
        if ok and ds then
            local summary = ds:readSetting("summary")
            v = summary and summary.modified or false
        end
        finished_dates[book] = v
    end
    return v or nil
end

local function libraryCounts(books)
    local c = { total = #books, complete = 0, reading = 0, abandoned = 0, new = 0, this_year = 0, unread = {} }
    local year = os.date("%Y")
    for _, book in ipairs(books) do
        local status = bookStatus(book)
        if status == "complete" then
            c.complete = c.complete + 1
            local d = finishedDate(book)
            if d and d:sub(1, 4) == year then c.this_year = c.this_year + 1 end
        elseif status == "reading" then
            c.reading = c.reading + 1
        elseif status == "abandoned" then
            c.abandoned = c.abandoned + 1
        else
            c.new = c.new + 1
            c.unread[#c.unread + 1] = book
        end
    end
    return c
end

local function getBookInfoManager()
    local ok, bim = pcall(require, "bookinfomanager")
    return ok and bim or nil
end

local function splitFileName(file)
    local name = file:match("([^/]+)$") or file
    name = name:gsub("%.[^.]+$", "")
    local title, author = name:match("^(.-) by (.+)$")
    return title or name, author
end

local function bookDetails(file)
    local d = { file = file }
    local bim = getBookInfoManager()
    local bookinfo = bim and bim:getBookInfo(file, false)
    if bookinfo and not bookinfo.ignore_meta then
        d.title = bookinfo.title
        d.authors = bookinfo.authors
        d.series = bookinfo.series
        d.series_index = bookinfo.series_index
    end
    if not d.title or not d.authors then
        local ok, ds = pcall(DocSettings.open, DocSettings, file)
        local props = ok and ds and ds:readSetting("doc_props")
        if props then
            d.title = d.title or (props.title ~= "" and props.title or nil)
            d.authors = d.authors or (props.authors ~= "" and props.authors or nil)
        end
    end
    local f_title, f_author = splitFileName(file)
    d.title = d.title or f_title
    d.authors = d.authors or f_author
    if d.authors then
        d.authors = d.authors:gsub("\n", ", ")
    end
    d.status = bookStatus(file)
    d.percent, d.pages = bookProgress(file)
    if d.status == "complete" then d.percent = 1 end
    return d
end

local function bookMd5(file)
    local ok, ds = pcall(DocSettings.open, DocSettings, file)
    return ok and ds and ds:readSetting("partial_md5_checksum") or nil
end

local function formatDuration(sec)
    sec = math.floor(sec or 0)
    if sec < 60 then
        return sec > 0 and _("< 1 min") or _("0 min")
    end
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    if h > 0 then
        return m > 0 and T(_("%1 h %2 min"), h, m) or T(_("%1 h"), h)
    end
    return T(_("%1 min"), m)
end

local function formatCount(n)
    local s = tostring(n)
    local formatted = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (formatted:gsub("^,", ""))
end

---------------------------------------------------------------------------------------
-- Reading statistics (statistics.sqlite3 of the "Reading statistics" plugin)
---------------------------------------------------------------------------------------
local Stats = { cache = nil, time = 0 }

local function dayKey(ts) return os.date("%Y-%m-%d", ts) end

local function todayNoon()
    local t = os.date("*t")
    return os.time({ year = t.year, month = t.month, day = t.day, hour = 12 })
end

function Stats.read(md5)
    local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if lfs.attributes(db_path, "mode") ~= "file" then return end
    local now = os.time()
    if Stats.cache and Stats.cache.md5 == md5 and now - Stats.time < 60 then
        return Stats.cache
    end
    local SQ3 = require("lua-ljsqlite3/init")
    local res = { md5 = md5, week = {}, days_read = {} }
    local ok, err = pcall(function()
        local conn = SQ3.open(db_path, "ro")
        local noon = todayNoon()
        local t6 = os.date("*t", noon - 6 * DAY)
        local start = os.time({ year = t6.year, month = t6.month, day = t6.day, hour = 0 })
        local per_day = {}
        local stmt = conn:prepare("SELECT strftime('%Y-%m-%d', start_time, 'unixepoch', 'localtime') AS d, sum(duration) FROM page_stat_data WHERE start_time >= ? GROUP BY d;")
        stmt:bind(start)
        local row = stmt:step()
        while row do
            per_day[row[1]] = tonumber(row[2]) or 0
            row = stmt:step()
        end
        stmt:close()
        res.week_total = 0
        for i = 6, 0, -1 do
            local ts = noon - i * DAY
            local secs = per_day[dayKey(ts)] or 0
            res.week_total = res.week_total + secs
            table.insert(res.week, { ts = ts, secs = secs, today = (i == 0) })
        end
        res.today = res.week[7].secs

        -- reading days of the last ~13 months, for the streaks
        stmt = conn:prepare("SELECT DISTINCT strftime('%Y-%m-%d', start_time, 'unixepoch', 'localtime') FROM page_stat_data WHERE start_time >= ?;")
        stmt:bind(now - 400 * DAY)
        row = stmt:step()
        while row do
            res.days_read[row[1]] = true
            row = stmt:step()
        end
        stmt:close()

        local total = conn:rowexec("SELECT sum(duration) FROM page_stat_data;")
        res.total = tonumber(total) or 0

        if md5 then
            stmt = conn:prepare("SELECT total_read_time, total_read_pages FROM book WHERE md5 = ? ORDER BY last_open DESC LIMIT 1;")
            stmt:bind(md5)
            row = stmt:step()
            if row then
                res.book_time = tonumber(row[1]) or 0
                res.book_pages = tonumber(row[2]) or 0
            end
            stmt:close()
        end
        conn:close()
    end)
    if not ok then
        logger.warn("HomeDashboard: could not read statistics:", err)
        return
    end
    -- current streak (still alive if you haven't read yet today), and best streak
    local probe = todayNoon()
    if not res.days_read[dayKey(probe)] then probe = probe - DAY end
    local streak = 0
    while res.days_read[dayKey(probe)] do
        streak = streak + 1
        probe = probe - DAY
    end
    res.streak = streak
    local days = {}
    for d in pairs(res.days_read) do days[#days + 1] = d end
    table.sort(days)
    local best, run, prev = 0, 0, nil
    for _, d in ipairs(days) do
        local y, m, dd = d:match("(%d+)-(%d+)-(%d+)")
        local ts = os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(dd), hour = 12 })
        if prev and math.abs(ts - prev - DAY) < 4 * 3600 then run = run + 1 else run = 1 end
        if run > best then best = run end
        prev = ts
    end
    res.best_streak = best
    Stats.cache, Stats.time = res, now
    return res
end

---------------------------------------------------------------------------------------
-- Colors, fonts, icons
---------------------------------------------------------------------------------------
local C = {
    black = Blitbuffer.COLOR_BLACK,
    white = Blitbuffer.COLOR_WHITE,
    text2 = Blitbuffer.COLOR_GRAY_3,  -- secondary text
    text3 = Blitbuffer.COLOR_GRAY_5,  -- labels
    text4 = Blitbuffer.COLOR_GRAY_7,  -- hints
    line = Blitbuffer.COLOR_GRAY_9,   -- card borders
    track = Blitbuffer.COLOR_GRAY_D,  -- empty part of bars
    shadow = Blitbuffer.COLOR_GRAY_B,
    bar = Blitbuffer.COLOR_GRAY_7,    -- week bars (other days)
}

local function isColor()
    return Screen.isColorEnabled and Screen:isColorEnabled() or false
end

local function accent()
    if isColor() then
        return Blitbuffer.colorFromString(accent_color) or C.black
    end
    return C.black
end

local function fillRect(bb, x, y, w, h, color, r)
    if w <= 0 or h <= 0 then return end
    if Blitbuffer.isColor8(color) then
        bb:paintRoundedRect(x, y, w, h, color, r or 0)
    else
        bb:paintRoundedRectRGB32(x, y, w, h, color, r or 0)
    end
end

local function face(name, size)
    return Font:getFace(name, size) or Font:getFace("cfont", size)
end

local F -- fonts, (re)built for the current screen size
local function initFonts()
    F = {
        greet = face("NotoSerif-Bold.ttf", 20),
        date = face("cfont", 12),
        label = face("cfont", 10),
        title = face("cfont", 17),
        author = face("cfont", 13),
        pct = face("cfont", 13),
        meta = face("cfont", 11),
        button = face("cfont", 13),
        stat = face("cfont", 20),
        stat_label = face("cfont", 10),
        tiny = face("cfont", 9),
        week_total = face("cfont", 17),
        cover_title = face("NotoSerif-Bold.ttf", 11),
        bar_back = face("cfont", 13),
        bar_info = face("cfont", 12),
    }
end

-- Small line icons, drawn for this patch (rendered with NanoSVG from a cache folder)
local ICON_DIR = DataStorage:getDataDir() .. "/cache/home-dashboard"
local ICONS = {
    play = '<path d="M8 5.2v13.6c0 .8.9 1.3 1.6.9l10.6-6.8c.6-.4.6-1.3 0-1.7L9.6 4.3C8.9 3.9 8 4.4 8 5.2z" fill="%s"/>',
    book = '<path d="M5 19.5V5.5A2.5 2.5 0 0 1 7.5 3H19v14H7.5A2.5 2.5 0 0 0 5 19.5zM5 19.5A2.5 2.5 0 0 0 7.5 22H19v-5" fill="none" stroke="%s" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
    check = '<circle cx="12" cy="12" r="9.2" fill="none" stroke="%s" stroke-width="2"/><path d="M7.8 12.4l2.8 2.8 5.6-5.8" fill="none" stroke="%s" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/>',
    reading = '<path d="M2.5 5.5C5 4.3 8.6 4.3 12 6.5c3.4-2.2 7-2.2 9.5-1v13c-2.5-1.2-6.1-1.2-9.5 1-3.4-2.2-7-2.2-9.5-1z" fill="none" stroke="%s" stroke-width="2" stroke-linejoin="round"/><path d="M12 6.5v13" fill="none" stroke="%s" stroke-width="2"/>',
    flame = '<path d="M12 2.8c.6 3.1 4.9 5.3 4.9 10.4a4.9 4.9 0 0 1-9.8 0c0-2.4 1.1-4 2.5-5.3.1 1.8 1 2.9 2.2 3.3.5-2.8-.6-5.6.2-8.4z" fill="none" stroke="%s" stroke-width="2" stroke-linejoin="round"/>',
    dice = '<rect x="3.5" y="3.5" width="17" height="17" rx="3.5" fill="none" stroke="%s" stroke-width="2"/><circle cx="8.5" cy="8.5" r="1.5" fill="%s"/><circle cx="15.5" cy="8.5" r="1.5" fill="%s"/><circle cx="12" cy="12" r="1.5" fill="%s"/><circle cx="8.5" cy="15.5" r="1.5" fill="%s"/><circle cx="15.5" cy="15.5" r="1.5" fill="%s"/>',
    chevron = '<path d="M9 5.5l6.5 6.5L9 18.5" fill="none" stroke="%s" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>',
    back = '<path d="M15 5.5L8.5 12l6.5 6.5" fill="none" stroke="%s" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/>',
    home = '<path d="M3.8 10.6L12 3.9l8.2 6.7V19a1.6 1.6 0 0 1-1.6 1.6h-3.9v-5.9H9.3v5.9H5.4A1.6 1.6 0 0 1 3.8 19z" fill="none" stroke="%s" stroke-width="2.1" stroke-linejoin="round"/>',
}

local function iconFile(name, color)
    local path = ICON_DIR .. "/" .. name .. "-" .. color:gsub("#", "") .. ".svg"
    if lfs.attributes(path, "mode") ~= "file" then
        if lfs.attributes(ICON_DIR, "mode") ~= "directory" then
            util.makePath(ICON_DIR)
        end
        local f = io.open(path, "w")
        if not f then return end
        f:write('<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">')
        f:write((ICONS[name]:gsub("%%s", color)))
        f:write("</svg>")
        f:close()
    end
    return path
end

local function icon(name, size, color)
    local file = iconFile(name, color or "#333333")
    if not file then return HorizontalSpan:new{ width = size } end
    return ImageWidget:new{ file = file, width = size, height = size, alpha = true }
end

local function accentHex()
    return isColor() and accent_color or "#000000"
end

-- Rounded corner masks of the "stretched rounded covers" patch, if installed
local corner_icons
local function getCorners()
    if corner_icons == nil then
        corner_icons = false
        local user_icons = DataStorage:getDataDir() .. "/icons"
        if lfs.attributes(user_icons .. "/rounded.corner.tl.svg", "mode") == "file" then
            corner_icons = {}
            for _, k in ipairs({ "tl", "tr", "bl", "br" }) do
                corner_icons[k] = IconWidget:new{ icon = "rounded.corner." .. k, alpha = true }
            end
        end
    end
    return corner_icons or nil
end

---------------------------------------------------------------------------------------
-- Small building blocks
---------------------------------------------------------------------------------------
-- A widget that paints itself with a function
local PaintBox = Widget:extend{ width = 0, height = 0, painter = nil }
function PaintBox:getSize() return Geom:new{ w = self.width, h = self.height } end
function PaintBox:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    if self.painter then self.painter(bb, x, y, self.width, self.height) end
end

-- Makes its content tappable / long-pressable
local Tappable = InputContainer:extend{ callback = nil, hold_callback = nil }
function Tappable:init()
    local size = self[1]:getSize()
    self.dimen = Geom:new{ x = 0, y = 0, w = size.w, h = size.h }
    self.ges_events = {
        TapDashboard = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        HoldDashboard = { GestureRange:new{ ges = "hold", range = function() return self.dimen end } },
    }
end
function Tappable:onTapDashboard()
    if self.callback then
        self.callback()
        return true
    end
end
function Tappable:onHoldDashboard()
    if self.hold_callback then
        self.hold_callback()
        return true
    end
end

local function progressBar(width, height, percent, color)
    return PaintBox:new{
        width = width, height = height,
        painter = function(bb, x, y, w, h)
            local r = math.floor(h / 2)
            fillRect(bb, x, y, w, h, C.track, r)
            if percent and percent > 0 then
                local fw = math.max(h, math.floor(w * math.min(1, percent) + 0.5))
                fillRect(bb, x, y, fw, h, color or accent(), r)
            end
        end,
    }
end

local function textBlock(text, fnt, width, max_lines, opts)
    opts = opts or {}
    local args = {
        text = text, face = fnt, width = width, bold = opts.bold,
        fgcolor = opts.fgcolor, bgcolor = opts.bgcolor,
        alignment = opts.alignment or "left", alignment_strict = true,
        auto_para_direction = true,
    }
    local w = TextBoxWidget:new(args)
    if max_lines and w:getSize().h > w.line_height_px * max_lines + 1 then
        w:free()
        args.height = w.line_height_px * max_lines
        args.height_adjust = true
        args.height_overflow_show_ellipsis = true
        w = TextBoxWidget:new(args)
    end
    return w
end

-- A book cover, with the same rounded corners as the mosaic when available
local CoverView = Widget:extend{ width = 0, height = 0, book = nil, shadow = 0 }

function CoverView:init()
    local bim = getBookInfoManager()
    local bookinfo = bim and self.book and bim:getBookInfo(self.book.file, true)
    if bookinfo and bookinfo.has_cover and bookinfo.cover_bb and not bookinfo.ignore_cover then
        self.image = ImageWidget:new{
            image = bookinfo.cover_bb,
            width = self.width, height = self.height,
            stretch_limit_percentage = 50,
        }
        self.image_size = self.image:getSize()
        self.has_cover = true
    else
        if bookinfo and bookinfo.cover_bb then bookinfo.cover_bb:free() end
        -- not extracted yet (or no cover): elegant placeholder
        local pad = math.max(S(4), math.floor(self.width / 10))
        local title = textBlock(self.book and self.book.title or "", F.cover_title, self.width - 2 * pad, 5,
            { alignment = "center", bgcolor = Blitbuffer.COLOR_GRAY_E })
        self.image = FrameContainer:new{
            width = self.width, height = self.height,
            background = Blitbuffer.COLOR_GRAY_E, bordersize = 0, padding = 0,
            CenterContainer:new{ dimen = Geom:new{ w = self.width, h = self.height }, title },
        }
        self.image_size = Geom:new{ w = self.width, h = self.height }
        self.needs_cover = bookinfo == nil or not bookinfo.cover_fetched
    end
end

function CoverView:getSize()
    return Geom:new{ w = self.width + self.shadow, h = self.height + self.shadow }
end

function CoverView:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width + self.shadow, h = self.height + self.shadow }
    local iw, ih = self.image_size.w, self.image_size.h
    local ix = x + math.floor((self.width - iw) / 2)
    local iy = y + math.floor((self.height - ih) / 2)
    if self.shadow > 0 then
        local s = self.shadow
        fillRect(bb, ix + s, iy + s, iw, ih, C.shadow, S(3))
    end
    self.image:paintTo(bb, ix, iy)
    bb:paintBorder(ix, iy, iw, ih, Size.border.thin, C.line, 0, false)
    local corners = getCorners()
    if corners then
        local cs = corners.tl:getSize()
        if iw > 2 * cs.w and ih > 2 * cs.h then
            corners.tl:paintTo(bb, ix, iy)
            corners.tr:paintTo(bb, ix + iw - cs.w, iy)
            corners.bl:paintTo(bb, ix, iy + ih - cs.h)
            corners.br:paintTo(bb, ix + iw - cs.w, iy + ih - cs.h)
        end
    end
end

function CoverView:free()
    if self.image then self.image:free() end
end

local function sectionLabel(text, color)
    return TextWidget:new{ text = text, face = F.label, bold = true, fgcolor = color or C.text3, padding = 0 }
end

local function pillButton(text, icon_name, height, callback)
    local label = TextWidget:new{ text = text, face = F.button, bold = true, fgcolor = C.white, padding = 0 }
    local ic = icon(icon_name, math.floor(height * 0.42), "#FFFFFF")
    local content = HorizontalGroup:new{ align = "center", ic, HorizontalSpan:new{ width = S(5) }, label }
    local w = content:getSize().w + 2 * S(14)
    local frame = FrameContainer:new{
        width = w, height = height,
        background = accent(), bordersize = 0, padding = 0,
        radius = math.floor(height / 2),
        CenterContainer:new{ dimen = Geom:new{ w = w, h = height }, content },
    }
    return Tappable:new{ frame, callback = callback }
end

local function card(width, height, content, opts)
    opts = opts or {}
    local border = Size.border.thin
    return FrameContainer:new{
        width = width, height = height,
        bordersize = border, color = C.line,
        radius = S(9), padding = 0, background = opts.background or C.white,
        CenterContainer:new{ dimen = Geom:new{ w = width - 2 * border, h = height - 2 * border }, content },
    }
end

local function greeting()
    local hour = tonumber(os.date("%H"))
    if hour >= 5 and hour < 12 then return _("Good morning")
    elseif hour >= 12 and hour < 17 then return _("Good afternoon")
    elseif hour >= 17 and hour < 22 then return _("Good evening")
    end
    return _("Good night")
end

local function dateString()
    local s = os.date("%A, %d %B")
    return (s:gsub(" 0(%d)", " %1"))
end

---------------------------------------------------------------------------------------
-- The dashboard
---------------------------------------------------------------------------------------
local HomeDashboard = InputContainer:extend{
    menu = nil,   -- the file browser (FileChooser)
    width = nil,
    height = nil,
}

function HomeDashboard:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self:build()
end

function HomeDashboard:build()
    if self[1] then
        self[1]:free()
        self[1] = nil
    end
    initFonts()
    local ok, content = pcall(self.buildContent, self)
    if not ok then
        logger.warn("HomeDashboard: could not build the dashboard:", content)
        content = VerticalSpan:new{ width = self.height }
    end
    self[1] = FrameContainer:new{
        width = self.width, height = self.height,
        bordersize = 0, padding = 0, margin = 0,
        content,
    }
end

function HomeDashboard:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function HomeDashboard:openBook(file)
    local ui = self.menu.ui or require("apps/filemanager/filemanager").instance
    local ok, filemanagerutil = pcall(require, "apps/filemanager/filemanagerutil")
    if ui and ok and filemanagerutil.openFile then
        filemanagerutil.openFile(ui, file, nil, true)
    elseif ui and ui.openFile then
        ui:openFile(file)
    else
        require("apps/reader/readerui"):showReader(file)
    end
end

function HomeDashboard:bookMenu(file)
    local item = { path = file, is_file = true, text = file:match("([^/]+)$") }
    if self.menu.showFileDialog then
        self.menu:showFileDialog(item)
    elseif self.menu.onFileHold then
        self.menu:onFileHold(item)
    end
end

function HomeDashboard:showHistory(filter)
    local ui = self.menu.ui
    if not (ui and ui.history) then return end
    -- show History with this filter, but keep your usual history filter afterwards
    local prev = G_reader_settings:readSetting("history_filter")
    local function restore()
        if prev ~= nil then
            G_reader_settings:saveSetting("history_filter", prev)
        else
            G_reader_settings:delSetting("history_filter")
        end
    end
    G_reader_settings:saveSetting("history_filter", filter)
    ui.history:onShowHist()
    restore()
    local booklist = ui.history.booklist_menu
    if booklist then
        local orig_close = booklist.close_callback
        booklist.close_callback = function(...)
            if orig_close then orig_close(...) end
            restore()
        end
    end
end

function HomeDashboard:showCalendar()
    local ui = self.menu.ui
    if ui and ui.statistics and ui.statistics.onShowCalendarView then
        ui.statistics:onShowCalendarView()
    end
end

function HomeDashboard:surprise()
    local counts = self.data and self.data.counts
    local unread = counts and counts.unread or {}
    if #unread == 0 then
        UIManager:show(InfoMessage:new{ text = _("No unread books left. Impressive!") })
        return
    end
    local file = unread[math.random(#unread)]
    local d = bookDetails(file)
    local home = self.data.home
    local where = file:sub(#home + 2):match("^(.*)/[^/]+$")
    local text = d.title .. (d.authors and ("\n" .. d.authors) or "")
    if where then
        text = text .. "\n\n" .. where:gsub("/", " › ")
    end
    UIManager:show(ConfirmBox:new{
        text = T(_("How about this one?\n\n%1"), BD.auto(text)),
        ok_text = _("Open"),
        ok_callback = function() self:openBook(file) end,
        cancel_text = _("Not now"),
        other_buttons = { { { text = _("Another one"), callback = function()
            UIManager:nextTick(function() self:surprise() end)
        end } } },
    })
end

-- Have CoverBrowser extract a missing cover in the background, then redraw the dashboard
function HomeDashboard:queueCover(file, w, h)
    local list = self.menu.items_to_update
    if not list or self._rebuilding then return end
    for _, it in ipairs(list) do
        if it.filepath == file then return end
    end
    local bim = getBookInfoManager()
    if not bim then return end
    local proxy = { filepath = file, cover_specs = { max_cover_w = w, max_cover_h = h }, text = file }
    proxy[1] = self
    proxy.update = function(p)
        local bookinfo = bim:getBookInfo(file, false)
        if bookinfo and bookinfo.cover_fetched then
            self._rebuilding = true
            self:build()
            self._rebuilding = false
            p._has_cover_image = true
            p.bookinfo_found = true
        end
    end
    table.insert(list, proxy)
end

function HomeDashboard:collect()
    local data = { home = realPath(G_reader_settings:readSetting("home_dir")) or self.menu.path }
    local ReadHistory = require("readhistory")
    pcall(ReadHistory.reload, ReadHistory)
    data.history = {}
    for _, entry in ipairs(ReadHistory.hist or {}) do
        if not entry.dim and entry.file and lfs.attributes(entry.file, "mode") == "file" then
            data.history[#data.history + 1] = entry.file
            if #data.history >= 12 then break end
        end
    end
    -- the book to continue: the most recent one not finished yet
    for _, file in ipairs(data.history) do
        if bookStatus(file) ~= "complete" then
            data.current = file
            break
        end
    end
    data.current = data.current or data.history[1]
    data.books = Library.scan(data.home)
    data.folders = Library.folders
    data.counts = libraryCounts(data.books)
    if data.current then
        data.current_details = bookDetails(data.current)
    elseif #data.counts.unread > 0 then
        -- nothing to continue: suggest something (the same one until you ask for another)
        local pick = self.menu._dashboard_pick
        if not pick or bookStatus(pick) ~= "new" or lfs.attributes(pick, "mode") ~= "file" then
            pick = data.counts.unread[math.random(#data.counts.unread)]
            self.menu._dashboard_pick = pick
        end
        data.current_details = bookDetails(pick)
        data.discover = true
    end
    if show_week or show_stats then
        data.stats = Stats.read(data.current and bookMd5(data.current))
    end
    return data
end

function HomeDashboard:buildContent()
    local data = self:collect()
    self.data = data
    local W, H = self.width, self.height
    local side = S(10) -- same as the mosaic item margin
    local inner_w = W - 2 * side
    local gap = S(9)

    local header_h = show_greeting and math.max(F.greet.size, F.date.size) + S(10) or 0
    local lib_label = sectionLabel(_("LIBRARY"))
    local lib_h = lib_label:getSize().h + S(12)

    local recent_list = {}
    for _, file in ipairs(data.history) do
        if file ~= data.current then recent_list[#recent_list + 1] = file end
    end
    local has_week = show_week and data.stats ~= nil
    local has_recent = show_recent and #recent_list > 0

    -- Wide dashboard (landscape): continue reading + stats side by side
    if W > H * 2 then
        return self:buildWide(W, H, side, inner_w, gap, header_h, lib_h, lib_label)
    end

    -- Sections: { id, weight, min, max }; "duo" = week + recent side by side
    local has_duo = has_week or has_recent
    local sections = {
        { id = "hero", weight = 0.46, min = S(112), max = has_duo and S(205) or S(240) },
    }
    if show_stats then
        table.insert(sections, { id = "stats", weight = 0.17, min = S(56), max = has_duo and S(74) or S(84) })
    end
    if has_duo then
        table.insert(sections, { id = "duo", weight = 0.37, min = S(92), max = S(150) })
    end

    local function fixedHeight()
        local n = #sections + (show_greeting and 1 or 0)
        return S(4) + header_h + lib_h + gap * n
    end
    local function sumMin()
        local sum = 0
        for _, sec in ipairs(sections) do sum = sum + sec.min end
        return sum
    end
    -- not enough room (e.g. landscape): drop the optional sections
    for _, id in ipairs({ "duo", "stats" }) do
        if sumMin() <= H - fixedHeight() then break end
        for i, sec in ipairs(sections) do
            if sec.id == id then
                table.remove(sections, i)
                break
            end
        end
    end
    local flex = H - fixedHeight()
    local total_weight = 0
    for _, sec in ipairs(sections) do total_weight = total_weight + sec.weight end
    local used = 0
    for _, sec in ipairs(sections) do
        sec.h = math.max(sec.min, math.min(sec.max, math.floor(flex * sec.weight / total_weight)))
        used = used + sec.h
    end
    local leftover = flex - used
    for _, id in ipairs({ "hero", "duo", "stats" }) do
        for _, sec in ipairs(sections) do
            if sec.id == id and leftover > 0 then
                local add = math.min(leftover, math.max(0, sec.max - sec.h))
                sec.h = sec.h + add
                leftover = leftover - add
            end
        end
    end

    -- still some room: spread it between the sections rather than leaving a hole
    local n_gaps = #sections + (show_greeting and 1 or 0)
    if leftover > 0 and n_gaps > 0 then
        gap = gap + math.min(S(14), math.floor(leftover / n_gaps))
    end

    local vg = VerticalGroup:new{ align = "left" }
    local used_h = 0
    local function add(widget, h)
        table.insert(vg, HorizontalGroup:new{ HorizontalSpan:new{ width = side }, widget })
        used_h = used_h + h
    end
    local function space(h)
        table.insert(vg, VerticalSpan:new{ width = h })
        used_h = used_h + h
    end
    space(S(4))
    if show_greeting then
        add(self:buildHeader(inner_w, header_h), header_h)
        space(gap)
    end
    for _, sec in ipairs(sections) do
        if sec.id == "hero" then
            add(self:buildHero(inner_w, sec.h), sec.h)
        elseif sec.id == "stats" then
            add(self:buildStats(inner_w, sec.h), sec.h)
        elseif sec.id == "duo" then
            add(self:buildDuo(inner_w, sec.h, has_week, has_recent and recent_list), sec.h)
        end
        space(gap)
    end
    -- whatever is left goes before the library header
    local rest = H - used_h - lib_h
    if rest > 0 then space(rest) end
    add(self:buildLibraryHeader(inner_w, lib_h, lib_label), lib_h)
    return vg
end

function HomeDashboard:buildWide(W, H, side, inner_w, gap, header_h, lib_h, lib_label)
    local vg = VerticalGroup:new{ align = "left" }
    local function add(widget)
        table.insert(vg, HorizontalGroup:new{ HorizontalSpan:new{ width = side }, widget })
    end
    table.insert(vg, VerticalSpan:new{ width = S(4) })
    local used = S(4)
    if show_greeting then
        add(self:buildHeader(inner_w, header_h))
        table.insert(vg, VerticalSpan:new{ width = gap })
        used = used + header_h + gap
    end
    local row_h = H - used - gap - lib_h
    if show_stats then
        local hero_w = math.floor((inner_w - gap) * 0.58)
        add(HorizontalGroup:new{
            align = "top",
            self:buildHero(hero_w, row_h),
            HorizontalSpan:new{ width = gap },
            self:buildStats(inner_w - gap - hero_w, row_h, 2),
        })
    else
        add(self:buildHero(inner_w, row_h))
    end
    table.insert(vg, VerticalSpan:new{ width = gap })
    add(self:buildLibraryHeader(inner_w, lib_h, lib_label))
    return vg
end

-- Week chart and recent books, side by side (or alone, full width)
function HomeDashboard:buildDuo(w, h, has_week, recent_list)
    if has_week and recent_list then
        local dgap = S(9)
        local week_w = math.floor((w - dgap) * 0.43)
        return HorizontalGroup:new{
            align = "top",
            self:buildWeek(week_w, h),
            HorizontalSpan:new{ width = dgap },
            self:buildRecent(w - dgap - week_w, h, recent_list),
        }
    elseif has_week then
        return self:buildWeek(w, h)
    end
    return self:buildRecent(w, h, recent_list)
end

function HomeDashboard:buildHeader(w, h)
    local greet = TextWidget:new{ text = greeting(), face = F.greet, padding = 0 }
    local date = TextWidget:new{ text = dateString(), face = F.date, fgcolor = C.text3, padding = 0 }
    local dimen = Geom:new{ w = w, h = h }
    return OverlapGroup:new{
        dimen = dimen,
        LeftContainer:new{ dimen = dimen, greet },
        RightContainer:new{ dimen = dimen, date },
    }
end

function HomeDashboard:buildHero(w, h)
    local d = self.data.current_details
    local border = Size.border.thin
    local pad = S(9)
    local shadow = S(3)
    local inner_h = h - 2 * border - 2 * pad
    local cover_h = inner_h - shadow
    local cover_w = math.floor(cover_h * 2 / 3)
    local col_w = w - 2 * border - 3 * pad - cover_w - shadow

    if not d then
        -- nothing read yet: welcome card
        local col = VerticalGroup:new{
            align = "left",
            sectionLabel(_("WELCOME"), accent()),
            VerticalSpan:new{ width = S(6) },
            textBlock(_("Your library is ready. Pick a folder below, or let chance decide."), F.title, w - 4 * pad, 3, { bold = true }),
            VerticalSpan:new{ width = S(12) },
            pillButton(_("Surprise me"), "dice", S(26), function() self:surprise() end),
        }
        return card(w, h, LeftContainer:new{ dimen = Geom:new{ w = w - 2 * pad, h = inner_h }, col })
    end

    local file = d.file
    local cover = CoverView:new{ book = d, width = cover_w, height = cover_h, shadow = shadow }
    if cover.needs_cover then self:queueCover(file, cover_w, cover_h) end

    local finished = d.status == "complete"
    local discover = self.data.discover
    local label_text = discover and _("START SOMETHING NEW") or (finished and _("LAST READ") or _("CONTINUE READING"))
    local label = sectionLabel(label_text, isColor() and accent() or C.text3)
    local author = d.authors and TextWidget:new{
        text = BD.auto(d.authors), face = F.author, fgcolor = C.text2, max_width = col_w, padding = 0,
    }
    local series
    if d.series then
        local s = d.series .. (d.series_index and (" #" .. tostring(d.series_index):gsub("%.0$", "")) or "")
        series = TextWidget:new{ text = BD.auto(s), face = F.meta, fgcolor = C.text3, max_width = col_w, padding = 0 }
    end

    -- progress
    local percent = d.percent or 0
    local pct = TextWidget:new{ text = string.format("%d%%", math.floor(percent * 100 + 0.5)), face = F.pct, bold = true, padding = 0 }
    local bar = progressBar(col_w - pct:getSize().w - S(10), S(7), percent)
    local bar_row = HorizontalGroup:new{ align = "center", bar, HorizontalSpan:new{ width = S(10) }, pct }

    local meta_parts = {}
    if discover then
        local where = file:sub(#self.data.home + 2):match("^(.*)/[^/]+$")
        if where then table.insert(meta_parts, BD.auto((where:gsub("/", " › ")))) end
    elseif d.pages and d.pages > 0 then
        local page = math.max(1, math.min(d.pages, math.floor(percent * d.pages + 0.5)))
        table.insert(meta_parts, T(_("Page %1 of %2"), page, d.pages))
    end
    local stats = self.data.stats
    if finished then
        table.insert(meta_parts, _("Finished"))
    elseif stats and stats.book_pages and stats.book_pages > 0 and d.pages and d.pages > 0 then
        local per_page = stats.book_time / stats.book_pages
        local left = per_page * d.pages * (1 - percent)
        if left > 0 then
            table.insert(meta_parts, T(_("about %1 left"), formatDuration(left)))
        end
    end
    local meta = #meta_parts > 0 and TextWidget:new{
        text = table.concat(meta_parts, "  ·  "), face = F.meta, fgcolor = C.text3, max_width = col_w, padding = 0,
    }

    local button_h = S(27)
    local button_text = discover and _("Start reading") or (finished and _("Open") or _("Continue reading"))
    local button = pillButton(button_text, "play", button_h, function()
        self:openBook(file)
    end)
    if discover then
        -- "Pick another" next to the button
        local another = Tappable:new{
            HorizontalGroup:new{
                align = "center",
                HorizontalSpan:new{ width = S(14) },
                icon("dice", S(13), isColor() and accentHex() or "#333333"),
                HorizontalSpan:new{ width = S(5) },
                TextWidget:new{ text = _("Pick another"), face = F.meta, bold = true, padding = 0 },
            },
            callback = function()
                self.menu._dashboard_pick = nil
                self.menu:updateItems(1, true) -- rebuild (and extract the new cover if needed)
            end,
        }
        button = HorizontalGroup:new{ align = "center", button, another }
    end

    -- fit everything: the title gets 1 to 3 lines, small screens lose the extra lines first
    local s4, s6 = S(4), S(6)
    local button_gap = S(12)
    local probe = TextBoxWidget:new{ text = "X", face = F.title, width = col_w, bold = true }
    local line_h = probe.line_height_px
    probe:free()
    local function fixedHeight()
        return label:getSize().h + s6 + (author and author:getSize().h + s4 or 0)
            + (series and series:getSize().h + S(2) or 0)
            + (discover and 0 or bar_row:getSize().h) + (meta and meta:getSize().h + s6 or 0) + button_gap + button_h + s4
    end
    if inner_h - fixedHeight() < line_h and series then series = nil end
    if inner_h - fixedHeight() < line_h and meta then meta = nil end
    if inner_h - fixedHeight() < line_h then button_gap = s6 end
    local max_lines = math.max(1, math.min(3, math.floor((inner_h - fixedHeight()) / line_h)))
    local title = textBlock(d.title, F.title, col_w, max_lines, { bold = true })

    local top = VerticalGroup:new{ align = "left", label, VerticalSpan:new{ width = s6 }, title }
    if author then
        table.insert(top, VerticalSpan:new{ width = s4 })
        table.insert(top, author)
    end
    if series then
        table.insert(top, VerticalSpan:new{ width = S(2) })
        table.insert(top, series)
    end
    local bottom = VerticalGroup:new{ align = "left" }
    if not discover then table.insert(bottom, bar_row) end
    if meta then
        if not discover then table.insert(bottom, VerticalSpan:new{ width = s6 }) end
        table.insert(bottom, meta)
    end
    table.insert(bottom, VerticalSpan:new{ width = button_gap })
    table.insert(bottom, button)
    local spacer = math.max(s4, inner_h - top:getSize().h - bottom:getSize().h)
    local col = VerticalGroup:new{ align = "left", top, VerticalSpan:new{ width = spacer }, bottom }

    local row = HorizontalGroup:new{
        align = "top",
        cover,
        HorizontalSpan:new{ width = pad },
        col,
    }
    local frame = FrameContainer:new{
        width = w, height = h,
        bordersize = border, color = C.line, radius = S(9),
        padding = pad, background = C.white,
        row,
    }
    return Tappable:new{
        frame,
        callback = function() self:openBook(file) end,
        hold_callback = function() self:bookMenu(file) end,
    }
end

function HomeDashboard:buildStats(w, h, cols)
    local c = self.data.counts
    local stats = self.data.stats
    local tiles = {
        { icon = "book", value = formatCount(c.total), label = _("Books"),
          sub = T(_("%1 unread"), formatCount(c.new)) },
        { icon = "check", value = formatCount(c.complete), label = _("Finished"),
          sub = c.this_year > 0 and T(_("%1 this year"), c.this_year) or nil,
          callback = function() self:showHistory("complete") end },
        { icon = "reading", value = formatCount(c.reading), label = _("Reading"),
          sub = c.abandoned > 0 and T(_("%1 on hold"), c.abandoned) or _("in progress"),
          callback = function() self:showHistory("reading") end },
    }
    if stats then
        table.insert(tiles, { icon = "flame",
            value = stats.streak == 1 and _("1 day") or T(_("%1 days"), stats.streak),
            label = _("Streak"),
            sub = stats.best_streak > stats.streak and T(_("best %1"), stats.best_streak) or nil,
            callback = function() self:showCalendar() end })
    else
        table.insert(tiles, { icon = "dice", value = formatCount(c.new), label = _("Unread"),
            callback = function() self:surprise() end })
    end
    local n = #tiles
    cols = cols or n
    local nrows = math.ceil(n / cols)
    local tgap = S(8)
    local tw = math.floor((w - (cols - 1) * tgap) / cols)
    local th = math.floor((h - (nrows - 1) * tgap) / nrows)
    local grid = VerticalGroup:new{ align = "left" }
    local row
    local icon_color = isColor() and accentHex() or "#333333"
    for i, t in ipairs(tiles) do
        if (i - 1) % cols == 0 then
            if row then table.insert(grid, VerticalSpan:new{ width = tgap }) end
            row = HorizontalGroup:new{ align = "center" }
            table.insert(grid, row)
        end
        local value = TextWidget:new{ text = t.value, face = F.stat, bold = true, padding = 0, max_width = tw - S(16) }
        local label = TextWidget:new{ text = t.label, face = F.stat_label, fgcolor = C.text3, padding = 0, max_width = tw - S(12) }
        local head = HorizontalGroup:new{ align = "center", icon(t.icon, S(13), icon_color), HorizontalSpan:new{ width = S(5) }, label }
        local vg = VerticalGroup:new{ align = "center", head, VerticalSpan:new{ width = S(3) }, value }
        if t.sub and th > S(64) then
            table.insert(vg, TextWidget:new{ text = t.sub, face = F.tiny, fgcolor = C.text4, padding = 0, max_width = tw - S(12) })
        end
        local tile = card(tw, th, vg)
        if t.callback then
            tile = Tappable:new{ tile, callback = t.callback }
        end
        table.insert(row, tile)
        if i % cols ~= 0 and i < n then table.insert(row, HorizontalSpan:new{ width = tgap }) end
    end
    return grid
end

function HomeDashboard:buildWeek(w, h)
    local stats = self.data.stats
    local border = Size.border.thin
    local pad = S(9)
    local inner_w, inner_h = w - 2 * border - 2 * pad, h - 2 * border - 2 * pad

    local label = sectionLabel(_("THIS WEEK"))
    local total = TextWidget:new{ text = formatDuration(stats.week_total), face = F.week_total, bold = true, padding = 0 }
    local today = TextWidget:new{ text = T(_("today %1"), formatDuration(stats.today)), face = F.tiny, fgcolor = C.text3, padding = 0 }
    local head_h = label:getSize().h + S(3) + total:getSize().h
    local head = VerticalGroup:new{ align = "left", label, VerticalSpan:new{ width = S(3) }, total }
    local today_box = RightContainer:new{ dimen = Geom:new{ w = inner_w - head:getSize().w, h = head_h }, today }
    local top = HorizontalGroup:new{ align = "bottom", head, today_box }

    local day_labels, value_labels = {}, {}
    local max_secs = 0
    for _, d in ipairs(stats.week) do
        if d.secs > max_secs then max_secs = d.secs end
    end
    for i, d in ipairs(stats.week) do
        day_labels[i] = TextWidget:new{
            text = os.date("%a", d.ts):sub(1, 2), face = F.tiny, bold = d.today,
            fgcolor = d.today and C.black or C.text4, padding = 0,
        }
        local minutes = math.floor(d.secs / 60 + 0.5)
        if minutes > 0 then
            value_labels[i] = TextWidget:new{ text = tostring(minutes), face = F.tiny, fgcolor = C.text3, padding = 0 }
        end
    end
    local chart_h = inner_h - head_h - S(8)
    local chart = PaintBox:new{
        width = inner_w, height = chart_h,
        painter = function(bb, x, y, cw, ch)
            local n = #stats.week
            local col_w = cw / n
            local label_h = day_labels[1]:getSize().h
            local value_h = F.tiny.size + S(4)
            local base_y = y + ch - label_h - S(4)
            local max_bar = base_y - (y + value_h)
            local bar_w = math.max(S(6), math.floor(col_w * 0.38))
            for i, d in ipairs(stats.week) do
                local cx = x + math.floor((i - 0.5) * col_w)
                local bx = cx - math.floor(bar_w / 2)
                local bh = max_secs > 0 and math.floor(max_bar * d.secs / max_secs + 0.5) or 0
                if bh > 0 then
                    bh = math.max(bh, S(3))
                    fillRect(bb, bx, base_y - bh, bar_w, bh, d.today and accent() or C.bar, math.min(S(3), math.floor(bar_w / 2)))
                    local vl = value_labels[i]
                    if vl then
                        vl:paintTo(bb, cx - math.floor(vl:getSize().w / 2), base_y - bh - vl:getSize().h - S(2))
                    end
                else
                    fillRect(bb, bx, base_y - S(2), bar_w, S(2), C.track, 0)
                end
                local dl = day_labels[i]
                dl:paintTo(bb, cx - math.floor(dl:getSize().w / 2), base_y + S(4))
            end
        end,
    }
    local content = VerticalGroup:new{ align = "left", top, VerticalSpan:new{ width = S(8) }, chart }
    local frame = FrameContainer:new{
        width = w, height = h,
        bordersize = border, color = C.line, radius = S(9), padding = pad, background = C.white,
        content,
    }
    return Tappable:new{ frame, callback = function() self:showCalendar() end }
end

function HomeDashboard:buildRecent(w, h, files)
    local border = Size.border.thin
    local pad = S(9)
    local inner_w, inner_h = w - 2 * border - 2 * pad, h - 2 * border - 2 * pad
    local label = sectionLabel(_("RECENTLY OPENED"))
    local label_h = label:getSize().h
    local bar_h = S(4)
    local cover_h = inner_h - label_h - S(8) - bar_h - S(5)
    local cover_w = math.floor(cover_h * 2 / 3)
    local n = math.min(#files, 6, math.max(1, math.floor((inner_w + S(8)) / (cover_w + S(8)))))
    -- spread the covers over the whole width
    local cgap = n > 1 and math.floor((inner_w - n * cover_w) / (n - 1)) or 0
    cgap = math.min(cgap, S(16))
    local row = HorizontalGroup:new{ align = "top" }
    for i = 1, n do
        local file = files[i]
        local d = bookDetails(file)
        local cover = CoverView:new{ book = d, width = cover_w, height = cover_h }
        if cover.needs_cover then self:queueCover(file, cover_w, cover_h) end
        local bar
        if d.status == "complete" then
            bar = progressBar(cover_w, bar_h, 1, isColor() and accent() or C.text3)
        else
            bar = progressBar(cover_w, bar_h, d.percent or 0)
        end
        local item = VerticalGroup:new{ align = "left", cover, VerticalSpan:new{ width = S(5) }, bar }
        table.insert(row, Tappable:new{
            item,
            callback = function() self:openBook(file) end,
            hold_callback = function() self:bookMenu(file) end,
        })
        if i < n then table.insert(row, HorizontalSpan:new{ width = cgap }) end
    end
    local content = VerticalGroup:new{ align = "left", label, VerticalSpan:new{ width = S(8) }, row }
    return FrameContainer:new{
        width = w, height = h,
        bordersize = border, color = C.line, radius = S(9), padding = pad, background = C.white,
        content,
    }
end

function HomeDashboard:buildLibraryHeader(w, h, label)
    local count = TextWidget:new{
        text = T(_("%1 books"), formatCount(self.data.counts.total)),
        face = F.tiny, fgcolor = C.text4, padding = 0,
    }
    local left = HorizontalGroup:new{ align = "center", label, HorizontalSpan:new{ width = S(8) }, count }
    local surprise = HorizontalGroup:new{
        align = "center",
        icon("dice", S(13), isColor() and accentHex() or "#333333"),
        HorizontalSpan:new{ width = S(5) },
        TextWidget:new{ text = _("Surprise me"), face = F.meta, bold = true, padding = 0 },
    }
    local dimen = Geom:new{ w = w, h = h }
    return OverlapGroup:new{
        dimen = dimen,
        LeftContainer:new{ dimen = dimen, left },
        RightContainer:new{ dimen = dimen, Tappable:new{ surprise, callback = function() self:surprise() end } },
    }
end

---------------------------------------------------------------------------------------
-- Folders: a bar with a back button and the progress of the folder, covers sized
-- to the screen
---------------------------------------------------------------------------------------
local COVER_RATIO = 3 / 2 -- tile height / width (book covers are about 2:3)

local function barHeight() return S(40) end

local function parentOf(path)
    if not path or path == "/" then return end
    local parent = path:match("^(.*)/[^/]*$")
    if not parent then return end
    return parent == "" and "/" or parent
end

-- Books below a folder (all levels) and how many are finished; cached per visit
local folder_stats = {}
local function folderStats(path, token)
    local c = folder_stats[path]
    if c and c.token == token then return c end
    c = { token = token, books = 0, finished = 0, reading = 0 }
    -- recent scan of the library (made by the dashboard): no need to read the folder again
    local root = Library.root
    if Library.books and root and os.time() - Library.time < 300 and path:sub(1, #root + 1) == root .. "/" then
        local prefix = path .. "/"
        local n = #prefix
        for _, book in ipairs(Library.books) do
            if book:sub(1, n) == prefix then
                c.books = c.books + 1
                local ok, status = pcall(bookStatus, book)
                if ok and status == "complete" then
                    c.finished = c.finished + 1
                elseif ok and status == "reading" then
                    c.reading = c.reading + 1
                end
            end
        end
        folder_stats[path] = c
        return c
    end
    local stack, seen = { { path, 0 } }, 0
    while #stack > 0 and seen < 4000 do
        local dir, depth = unpack(table.remove(stack))
        local ok, iter, dir_obj = pcall(lfs.dir, dir)
        if ok then
            for name in iter, dir_obj do
                if name ~= "." and name ~= ".." then
                    seen = seen + 1
                    local fullpath = dir .. "/" .. name
                    local mode = lfs.attributes(fullpath, "mode")
                    if mode == "file" then
                        if isBook(name, fullpath) then
                            c.books = c.books + 1
                            local ok2, status = pcall(bookStatus, fullpath)
                            if ok2 and status == "complete" then
                                c.finished = c.finished + 1
                            elseif ok2 and status == "reading" then
                                c.reading = c.reading + 1
                            end
                        end
                    elseif mode == "directory" and depth < 6 and isShownDir(name) then
                        stack[#stack + 1] = { fullpath, depth + 1 }
                    end
                end
            end
        end
    end
    folder_stats[path] = c
    return c
end

local FolderBar = InputContainer:extend{
    menu = nil,   -- the file browser
    width = 0,
    height = 0,
}

function FolderBar:init()
    if not F then initFonts() end
    local menu = self.menu
    local W, H = self.width, self.height
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }
    local side = S(10)
    local inner_w = W - 2 * side

    -- Right: how far you are in this folder
    local right
    local st = folderStats(menu.path, menu._fh_token)
    if st.books > 0 then
        local done = st.finished >= st.books
        local txt, mark
        if done then
            txt = st.books == 1 and _("Finished") or T(_("All %1 finished"), st.books)
            mark = icon("check", S(17), accentHex())
        elseif st.finished > 0 then
            txt = T(_("%1 of %2 finished"), st.finished, st.books)
            mark = progressBar(S(52), S(6), st.finished / st.books)
        elseif st.reading > 0 then
            txt = T(N_("1 book", "%1 books", st.books), st.books) .. " · " .. T(_("%1 reading"), st.reading)
        else
            txt = T(N_("1 book", "%1 books", st.books), st.books)
        end
        local label = TextWidget:new{
            text = txt, face = F.bar_info, fgcolor = done and C.black or C.text2, bold = done, padding = 0,
            max_width = math.floor(inner_w * 0.4),
        }
        if mark then
            right = HorizontalGroup:new{ align = "center", label, HorizontalSpan:new{ width = S(9) }, mark }
        else
            right = label
        end
    end
    local right_w = right and right:getSize().w or 0

    -- Left: back to the parent folder (long-press: home)
    local left
    local parent = parentOf(menu.path)
    local locked = G_reader_settings:isTrue("lock_home_folder") and isHomePath(menu.path)
    if parent and not locked then
        local to_home = isHomePath(parent)
        local name = to_home and _("Home") or (parent == "/" and "/" or parent:match("([^/]+)$"))
        local pill_h = math.min(H - S(8), S(30))
        local b = Size.border.thin
        local arrow = BD.mirroredUILayout() and "chevron" or "back"
        local ic = icon(to_home and "home" or arrow, math.floor(pill_h * (to_home and 0.56 or 0.6)), "#222222")
        local pad_l, pad_r = S(8), S(14)
        local max_text = inner_w - right_w - S(24) - ic:getSize().w - S(5) - pad_l - pad_r - 2 * b
        local text = TextWidget:new{
            text = name, face = F.bar_back, bold = true, fgcolor = C.black, padding = 0,
            max_width = math.max(S(40), math.min(max_text, math.floor(inner_w * 0.62))),
        }
        local content = HorizontalGroup:new{
            align = "center",
            HorizontalSpan:new{ width = pad_l }, ic, HorizontalSpan:new{ width = S(5) }, text,
        }
        local pill_w = content:getSize().w + pad_r + 2 * b
        local pill = FrameContainer:new{
            width = pill_w, height = pill_h,
            bordersize = b, color = C.line, background = C.white,
            radius = math.floor(pill_h / 2), padding = 0,
            LeftContainer:new{ dimen = Geom:new{ w = pill_w - 2 * b, h = pill_h - 2 * b }, content },
        }
        left = Tappable:new{
            -- the whole height of the bar reacts, not only the pill
            CenterContainer:new{ dimen = Geom:new{ w = pill_w + side, h = H }, pill },
            callback = function()
                if menu.onFolderUp then
                    menu:onFolderUp()
                else
                    menu:changeToPath(menu.path .. "/..", menu.path)
                end
            end,
            hold_callback = function() menu:goHome() end,
        }
    end

    local dimen = Geom:new{ w = W, h = H }
    self[1] = OverlapGroup:new{
        dimen = dimen,
        allow_mirroring = false,
        left and LeftContainer:new{ dimen = dimen, HorizontalGroup:new{ HorizontalSpan:new{ width = math.floor(side / 2) }, left } }
            or VerticalSpan:new{ width = 0 },
        right and RightContainer:new{ dimen = dimen, HorizontalGroup:new{ align = "center", right, HorizontalSpan:new{ width = side } } }
            or VerticalSpan:new{ width = 0 },
    }
end

function FolderBar:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

local function gridLimits()
    if Screen:getWidth() > Screen:getHeight() then
        return math.max(2, max_cols_landscape), math.max(1, max_rows_landscape)
    end
    return math.max(2, max_cols), math.max(1, max_rows)
end

-- Largest covers for n books in a W x H area: columns, rows, cover width, gap
local function bestGrid(n, W, H)
    n = math.max(1, n)
    local mc, mr = gridLimits()
    local function tileWidth(c, r, m)
        local w = math.min((W - (c + 1) * m) / c, (H - (r + 1) * m) / (r * COVER_RATIO))
        if c == 1 then w = math.min(w, W * 0.5) end -- a single book: big, but not the whole screen
        return math.max(1, math.floor(w))
    end
    local best_c, best_r, best_w, best_empty
    if n <= mc * mr then
        for c = 1, math.min(mc, n) do
            local r = math.ceil(n / c)
            if r <= mr and (c > 1 or n == 1) then
                local w = tileWidth(c, r, S(10))
                local empty = c * r - n
                -- larger covers win; the same size (give or take rounding): fewer empty places
                if not best_w or w > best_w * 1.015 or (w * 1.015 >= best_w and empty < best_empty) then
                    best_c, best_r, best_w, best_empty = c, r, w, empty
                end
            end
        end
    end
    if not best_c then -- several pages
        best_c, best_r = mc, mr
    end
    -- the space between covers grows with them
    local m = math.max(S(8), math.min(S(18), math.floor(tileWidth(best_c, best_r, S(10)) * 0.07 + 0.5)))
    return best_c, best_r, tileWidth(best_c, best_r, m), m
end

---------------------------------------------------------------------------------------
-- Collage: the covers of a page fill the screen. A page is cut into blocks side by side
-- ("h") or stacked ("v"); every cover keeps its 2:3 shape, later books are never larger
-- than earlier ones, and the reading order stays left to right, top to bottom as much as
-- possible. The patterns below were searched offline for 1 to 12 books on screens from
-- tall to wide; the best one for this screen is chosen when a page is shown.
---------------------------------------------------------------------------------------
local COLLAGE_PATTERNS = {
    [1] = { "o" },
    [2] = { "h(o,o)", "v(o,o)" },
    [3] = { "h(o,o,o)", "h(o,v(o,o))", "v(o,h(o,o))", "v(o,o,o)" },
    [4] = { "h(o,o,o,o)", "h(o,o,v(o,o))", "v(h(o,o),h(o,o))", "v(o,o,h(o,o))" },
    [5] = {
        "h(o,o,o,o,o)", "h(o,o,o,v(o,o))", "h(o,v(h(o,o),h(o,o)))", "h(v(o,o),v(o,o,o))",
        "v(h(o,o),h(o,o,o))", "v(o,h(o,o),h(o,o))",
    },
    [6] = {
        "h(o,o,o,o,v(o,o))", "h(o,o,v(h(o,o),h(o,o)))", "h(v(o,h(o,o)),v(o,o,o))",
        "h(v(o,o),v(h(o,o),h(o,o)))", "h(v(o,o),v(o,o,o,o))", "v(h(o,o),h(o,o),h(o,o))",
        "v(h(o,o),h(o,o,o,o))", "v(h(o,o,o),h(o,o,o))", "v(h(o,v(o,o)),h(o,o,o))",
    },
    [7] = {
        "h(o,o,o,v(h(o,o),h(o,o)))", "h(o,v(h(o,o,o),h(o,o,o)))", "h(o,v(o,o),v(h(o,o),h(o,o)))",
        "h(v(h(o,o),h(o,o)),v(o,o,o))", "h(v(o,o),v(o,h(o,o),h(o,o)))", "v(h(o,o),h(o,o),h(o,o,o))",
        "v(h(o,o),h(o,v(h(o,o),h(o,o))))", "v(h(o,o,o),h(o,o,o,o))",
    },
    [8] = {
        "h(o,o,v(h(o,o),h(o,o)),v(o,o))", "h(o,o,v(h(o,o,o),h(o,o,o)))",
        "h(v(h(o,o),h(o,o)),v(o,o,o,o))", "h(v(h(o,o),h(o,o,o)),v(o,o,o))",
        "h(v(o,o),v(h(o,o),h(o,o),h(o,o)))", "h(v(o,o),v(h(o,o,o),h(o,o,o)))",
        "v(h(o,o),h(o,o),h(o,o,o,o))", "v(h(o,o),h(o,o,o),h(o,o,o))", "v(h(o,o,o),h(o,o,o,o,o))",
        "v(h(o,o,o,o),h(o,o,o,o))",
    },
    [9] = {
        "h(o,v(h(o,o,o,o),h(o,o,o,o)))", "h(o,v(o,o),v(h(o,o,o),h(o,o,o)))",
        "h(v(h(o,o),h(o,o)),v(o,h(o,o),h(o,o)))", "h(v(h(o,o),h(o,o,o,o)),v(o,o,o))",
        "h(v(h(o,o,o),h(o,o,o)),v(o,o,o))", "h(v(o,h(o,o)),v(h(o,o),h(o,o),h(o,o)))",
        "h(v(o,o),v(h(o,o),h(o,o),h(o,o,o)))", "h(v(o,o),v(o,o,o),v(o,o,o,o))",
        "v(h(o,o),h(o,o,o),h(o,o,o,o))", "v(h(o,o),h(v(h(o,o),h(o,o)),v(o,o,o)))",
        "v(h(o,o,o),h(o,o,o),h(o,o,o))", "v(h(o,o,o),h(o,o,o,o,o,o))",
        "v(h(o,o,o),h(o,o,v(h(o,o),h(o,o))))", "v(h(o,o,o,o),h(o,o,o,o,o))",
        "v(h(o,o,v(o,o)),h(o,o,o,o,o))", "v(h(o,v(h(o,o),h(o,o))),h(o,o,o,o))",
        "v(h(o,v(o,o)),h(o,o,o),h(o,o,o))",
    },
    [10] = {
        "h(o,o,v(h(o,o,o,o),h(o,o,o,o)))", "h(o,o,v(o,o),v(h(o,o,o),h(o,o,o)))",
        "h(v(h(o,o),h(o,o)),v(h(o,o),h(o,o),h(o,o)))", "h(v(h(o,o),h(o,o)),v(o,o),v(o,o,o,o))",
        "h(v(h(o,o),h(o,o),h(o,o)),v(o,o,o,o))", "h(v(h(o,o,o),h(o,o,o)),v(o,o,o,o))",
        "h(v(h(o,o,o),h(o,o,o,o)),v(o,o,o))", "h(v(o,o),v(h(o,o),h(o,o),h(o,o),h(o,o)))",
        "h(v(o,o),v(h(o,o),h(o,o,o),h(o,o,o)))", "v(h(o,o),h(o,o,o,o),h(o,o,o,o))",
        "v(h(o,o),h(v(o,o),v(h(o,o),h(o,o),h(o,o))))", "v(h(o,o,o),h(o,o,o),h(o,o,o,o))",
        "v(h(o,o,o,o),h(o,o,o,o,o,o))", "v(h(o,o,o,o,o),h(o,o,o,o,o))",
    },
    [11] = {
        "h(o,v(h(o,o,o,o,o),h(o,o,o,o,o)))", "h(v(h(o,o),h(o,o)),v(o,o,o),v(o,o,o,o))",
        "h(v(h(o,o),h(o,o),h(o,o)),v(o,o,o,o,o))", "h(v(h(o,o),h(o,o),h(o,o,o)),v(o,o,o,o))",
        "h(v(h(o,o),h(o,o,o)),v(h(o,o),h(o,o),h(o,o)))", "h(v(h(o,o,o),h(o,o,o)),v(o,h(o,o),h(o,o)))",
        "h(v(o,o),v(h(o,o,o),h(o,o,o),h(o,o,o)))", "h(v(o,o,o),v(h(o,o),h(o,o),h(o,o),h(o,o)))",
        "v(h(o,o),h(o,v(h(o,o),h(o,o))),h(o,o,o,o))", "v(h(o,o,o),h(o,o,o),h(o,o,o,o,o))",
        "v(h(o,o,o),h(o,o,o,o),h(o,o,o,o))", "v(h(o,o,o,o),h(o,o,o,v(h(o,o),h(o,o))))",
        "v(h(o,o,o,o,o),h(o,o,o,o,o,o))", "v(h(v(h(o,o),h(o,o)),v(o,o,o)),h(o,o,o,o))",
    },
    [12] = {
        "h(o,o,v(h(o,o,o,o,o),h(o,o,o,o,o)))", "h(v(h(o,o),h(o,o)),v(h(o,o),h(o,o,o),h(o,o,o)))",
        "h(v(h(o,o),h(o,o),h(o,o)),v(o,o,h(o,o),h(o,o)))", "h(v(h(o,o),h(o,o),h(o,o)),v(o,o,o,o,o,o))",
        "h(v(h(o,o),h(o,o,o),h(o,o,o)),v(o,o,o,o))", "h(v(o,o),v(h(o,o),h(o,o,o,o),h(o,o,o,o)))",
        "h(v(o,o),v(h(o,o,o),h(o,o,o),h(o,o,o,o)))", "v(h(o,o,o),h(o,o,o),h(o,o,o),h(o,o,o))",
        "v(h(o,o,o),h(o,o,o),h(o,o,o,o,o,o))", "v(h(o,o,o),h(o,o,o),h(o,o,v(h(o,o),h(o,o))))",
        "v(h(o,o,o),h(o,o,o,o),h(o,o,o,o,o))", "v(h(o,o,o),h(o,v(h(o,o,o,o),h(o,o,o,o))))",
        "v(h(o,o,o,o),h(o,o,o,o),h(o,o,o,o))", "v(h(o,o,o,o,o,o),h(o,o,o,o,o,o))",
        "v(h(o,o,v(h(o,o),h(o,o))),h(o,o,o,o,o,o))", "v(h(o,v(h(o,o,o),h(o,o,o))),h(o,o,o,o,o))",
        "v(h(v(o,o),v(h(o,o),h(o,o),h(o,o))),h(o,o,o,o))",
    },
}
local COLLAGE_MAX = 12

local function parsePattern(str)
    local pos = 1
    local function node()
        if str:sub(pos, pos) == "o" then
            pos = pos + 1
            return { leaf = true }
        end
        local kind = str:sub(pos, pos)
        pos = pos + 2 -- "h(" or "v("
        local kids = { node() }
        while str:sub(pos, pos) == "," do
            pos = pos + 1
            kids[#kids + 1] = node()
        end
        pos = pos + 1 -- ")"
        local flat = { kind = kind }
        for _, kid in ipairs(kids) do
            if kid.kind == kind then
                for _, sub in ipairs(kid) do flat[#flat + 1] = sub end
            else
                flat[#flat + 1] = kid
            end
        end
        return flat
    end
    return node()
end

-- Width of a block as a function of its height: w = a * h + b (b: the gaps inside)
local function affine(n, m)
    if n.leaf then return 2 / 3, 0 end
    local count = #n
    if n.kind == "h" then
        local a, b = 0, (count - 1) * m
        for i = 1, count do
            local ai, bi = affine(n[i], m)
            a, b = a + ai, b + bi
        end
        return a, b
    end
    local inv, sum = 0, 0
    for i = 1, count do
        local ai, bi = affine(n[i], m)
        inv, sum = inv + 1 / ai, sum + bi / ai
    end
    local a = 1 / inv
    return a, a * (sum - (count - 1) * m)
end

local function place(n, x, y, w, h, m, out)
    if n.leaf then
        out[#out + 1] = { x, y, w, h }
        return
    end
    for i = 1, #n do
        local a, b = affine(n[i], m)
        if n.kind == "h" then
            local cw = a * h + b
            place(n[i], x, y, cw, h, m, out)
            x = x + cw + m
        else
            local ch = (w - b) / a
            place(n[i], x, y, w, ch, m, out)
            y = y + ch + m
        end
    end
end

-- Score of a pattern in a W x H area: covered part of the area, minus a little for
-- covers of very different sizes and for an order that is not read row by row
local function evaluateCollage(tree, W, H, m, relaxed)
    local a, b = affine(tree, m)
    local AW, AH = W - 2 * m, H - 2 * m
    local h = math.min(AH, (AW - b) / a)
    local w = a * h + b
    if h <= 0 or w <= 0 then return end
    local rects = {}
    place(tree, m + (AW - w) / 2, m + (AH - h) * 0.42, w, h, m, rects)
    local area, wmin, wmax, hmin = 0, math.huge, 0, math.huge
    for i, r in ipairs(rects) do
        area = area + r[3] * r[4]
        wmin, wmax, hmin = math.min(wmin, r[3]), math.max(wmax, r[3]), math.min(hmin, r[4])
        if not relaxed and i > 1 and r[3] > rects[i - 1][3] * 1.02 then return end
    end
    if wmin < 1 or (not relaxed and (wmin < S(30) or wmax / wmin > 2.2)) then return end
    local n, inv = #rects, 0
    local tol = hmin * 0.5
    for i = 1, n do
        local bi = math.floor(rects[i][2] / tol + 0.5)
        for j = i + 1, n do
            local bj = math.floor(rects[j][2] / tol + 0.5)
            if bj < bi or (bj == bi and rects[j][1] < rects[i][1]) then inv = inv + 1 end
        end
    end
    local inv_n = n > 1 and inv / (n * (n - 1) / 2) or 0
    local cov = area / (W * H)
    return cov - 0.05 * (wmax / wmin - 1) - 0.04 * inv_n, rects, cov
end

-- Rows read like text: the covers of a row have the same size; a row with fewer covers
-- either keeps that size (centered, as the first row: 3 books = 1 on top, 2 below) or gets
-- larger covers, at most `cap` times larger, so that it is as wide as the others.
-- Later rows never larger.
local function evaluateRows(parts, W, H, m, cap)
    local AW, AH = W - 2 * m, H - 2 * m
    local r = #parts
    local just, wmin = {}, math.huge
    for i, j in ipairs(parts) do
        just[i] = (AW - (j - 1) * m) / j
        if just[i] < wmin then wmin = just[i] end
    end
    local sizes, sum = {}, 0
    for i = 1, r do
        sizes[i] = math.min(just[i], cap * wmin)
        sum = sum + sizes[i] * COVER_RATIO
    end
    local total = sum + (r - 1) * m
    if total > AH then -- too tall: all a bit smaller (the gaps stay)
        local f = (AH - (r - 1) * m) / sum
        for i = 1, r do sizes[i] = sizes[i] * f end
        total = AH
    end
    for i = 2, r do
        if sizes[i] > sizes[i - 1] * 1.02 then return end
    end
    local rects, area, smin, smax = {}, 0, math.huge, 0
    local widths, wmax = {}, 0
    for i, j in ipairs(parts) do
        widths[i] = j * sizes[i] + (j - 1) * m
        if widths[i] > wmax then wmax = widths[i] end
    end
    local penalty = 0
    local y = m + (AH - total) * 0.42
    for i, j in ipairs(parts) do
        local sz = sizes[i]
        local x = m + (AW - widths[i]) / 2
        for _ = 1, j do
            rects[#rects + 1] = { x, y, sz, sz * COVER_RATIO }
            area = area + sz * sz * COVER_RATIO
            x = x + sz + m
        end
        y = y + sz * COVER_RATIO + m
        smin, smax = math.min(smin, sz), math.max(smax, sz)
        if widths[i] < wmax * 0.97 then -- a short row: better as the first one (fewer books on top)
            penalty = penalty + (i > 1 and 0.012 or 0.002)
        end
    end
    if smin < S(30) then return end
    local cov = area / (W * H)
    return cov - 0.15 * (smax / smin - 1) - penalty, rects, cov
end

local layout_cache, parsed_patterns = {}, {}
local function bestLayout(mode, k, W, H, m)
    k = math.max(1, math.min(COLLAGE_MAX, k))
    local key = mode .. ":" .. k .. ":" .. W .. "x" .. H .. ":" .. m
    local best = layout_cache[key]
    if best then return best end
    if mode == "rows" then
        local mc, mr = gridLimits()
        local parts = {}
        local function rec(n)
            if n == 0 then
                for _, cap in ipairs({ 1, 1.35 }) do
                    local score, rects, cov = evaluateRows(parts, W, H, m, cap)
                    if score and (not best or score > best.score + 1e-9) then
                        best = { score = score, rects = rects, cov = cov }
                    end
                end
                return
            end
            if #parts >= mr + 1 then return end
            for p = 1, math.min(n, mc) do
                parts[#parts + 1] = p
                rec(n - p)
                parts[#parts] = nil
            end
        end
        rec(k)
    else
        local trees = parsed_patterns[k]
        if not trees then
            trees = {}
            for i, str in ipairs(COLLAGE_PATTERNS[k]) do trees[i] = parsePattern(str) end
            parsed_patterns[k] = trees
        end
        for _, tree in ipairs(trees) do
            local score, rects, cov = evaluateCollage(tree, W, H, m)
            if score and (not best or score > best.score) then
                best = { score = score, rects = rects, cov = cov }
            end
        end
        if not best then -- (a very unusual screen) the first pattern, whatever it looks like
            for _, tree in ipairs(trees) do
                local score, rects, cov = evaluateCollage(tree, W, H, m, true)
                if score then best = { score = score, rects = rects, cov = cov } break end
            end
        end
    end
    if not best then -- (should not happen) one row
        best = { score = -1, rects = {}, cov = 0 }
        local w = math.max(1, (W - (k + 1) * m) / k)
        for i = 1, k do best.rects[i] = { m + (i - 1) * (w + m), m, w, w * COVER_RATIO } end
    end
    if not best.avg_w then
        local sum = 0
        for _, r in ipairs(best.rects) do sum = sum + r[3] end
        best.avg_w = #best.rects > 0 and sum / #best.rects or 1
    end
    layout_cache[key] = best
    return best
end

-- Books per page: fewest pages, then the books shared out evenly between them:
-- 26 books, 12 at most per page -> 26 / 12 = 2.17 -> 3 pages -> 26 / 3 = 8.67 -> 9 per page
-- -> 9 + 9 + 8. (13 -> 7 + 6, 19 -> 10 + 9)
local function layoutPerPage(mode, n, W, H, m, page_max)
    if n <= page_max then return math.max(1, n) end
    local pages = math.ceil(n / page_max)
    return math.ceil(n / pages)
end

local LAYOUTS = { collage = true, rows = true, grid = true }
local function currentLayout()
    local mode = G_reader_settings:readSetting("dml_folder_layout")
    if LAYOUTS[mode] then return mode end
    return LAYOUTS[folder_layout] and folder_layout or "grid"
end

-- Number of a book in its folder, in a corner of its cover (collage)
local number_badges = {}
local function numberBadge(num, d)
    local key = num .. ":" .. d
    local badge = number_badges[key]
    if badge then return badge end
    local px = math.floor(d * 0.56)
    local face = Font:getFace("cfont", math.max(6, math.floor(px / (Screen:scaleBySize(100) / 100) + 0.5)))
    local text = TextWidget:new{ text = tostring(num), face = face, bold = true, fgcolor = Blitbuffer.COLOR_WHITE, padding = 0 }
    local ring = math.max(1, math.floor(d / 14))
    local w = math.max(d, text:getSize().w + math.floor(d * 0.62))
    badge = FrameContainer:new{
        width = w, height = d,
        bordersize = ring, color = Blitbuffer.COLOR_WHITE,
        background = Blitbuffer.Color8(0x26),
        radius = math.floor(d / 2), padding = 0,
        CenterContainer:new{ dimen = Geom:new{ w = w - 2 * ring, h = d - 2 * ring }, text },
    }
    number_badges[key] = badge
    return badge
end

-- Numbers of the books of the folder shown (folders are not counted), or nil: no numbers
local function bookNumbers(menu)
    local items = menu.item_table or {}
    local books = 0
    for _, entry in ipairs(items) do
        if entry.is_file then books = books + 1 end
    end
    if books < 2 then return end
    local path = menu.path or ""
    local home = G_reader_settings:readSetting("home_dir")
    if home and path:sub(1, #home + 1) == home .. "/" then
        path = path:sub(#home + 2)
    end
    for part in path:gmatch("[^/]+") do
        local lower = part:lower()
        for _, name in ipairs(no_numbers_in) do
            if lower == name:lower() then return end
        end
    end
    local numbers, n = {}, 0
    for _, entry in ipairs(items) do
        if entry.is_file then
            n = n + 1
            numbers[entry] = n
        end
    end
    return numbers
end

local function paintNumber(item, bb, x, y)
    local num = item._dml_number
    if not num then return end
    local target = item[1] and item[1][1] and item[1][1][1]
    local cw, ch = item.width, item.height
    if target and target.dimen and target.dimen.w > 0 then
        cw, ch = target.dimen.w, target.dimen.h
    end
    local cx = x + math.floor((item.width - cw) / 2)
    local cy = y + math.floor((item.height - ch) / 2)
    local d = math.max(S(17), math.min(S(30), math.floor(math.min(cw, ch) * 0.15)))
    local badge = numberBadge(num, d)
    local inset = math.max(S(4), math.floor(d * 0.28))
    local bw = badge:getSize().w
    local bx = BD.mirroredUILayout() and (cx + cw - inset - bw) or (cx + inset)
    badge:paintTo(bb, bx, cy + inset)
end

local MosaicMenuItem
local function getMosaicMenuItem(menu)
    if MosaicMenuItem then return MosaicMenuItem end
    local fns = {}
    local cls = getmetatable(menu)
    if cls and cls._updateItemsBuildUI then fns[#fns + 1] = cls._updateItemsBuildUI end
    local mm = package.loaded["mosaicmenu"]
    if type(mm) == "table" and mm._updateItemsBuildUI then fns[#fns + 1] = mm._updateItemsBuildUI end
    for _, fn in ipairs(fns) do
        for i = 1, 255 do
            local name, value = debug.getupvalue(fn, i)
            if not name then break end
            if name == "MosaicMenuItem" then
                MosaicMenuItem = value
                return value
            end
        end
    end
end

-- The books of the current page, each at its place of the collage
local function buildCollage(menu, folder)
    local ItemClass = getMosaicMenuItem(menu)
    if not ItemClass then error("MosaicMenuItem not found") end
    local W, H, m = folder.area_w, folder.area_h, folder.m
    local per_page = menu.perpage
    local offset = (menu.page - 1) * per_page
    local k = math.min(per_page, #menu.item_table - offset)
    local group = OverlapGroup:new{ dimen = Geom:new{ w = W, h = H }, allow_mirroring = false }
    local placed, select_number = {}, nil
    if k >= 1 then
        local lay = bestLayout(folder.mode, k, W, H, m)
        local mirrored = BD.mirroredUILayout()
        local numbers = folder.mode == "collage" and bookNumbers(menu)
        for i = 1, k do
            local index = offset + i
            local entry = menu.item_table[index]
            entry.idx = index
            if index == menu.itemnumber then select_number = i end
            local shortcut, shortcut_style
            if menu.is_enable_shortcut and menu.item_shortcuts then
                shortcut = menu.item_shortcuts[i]
                shortcut_style = (i < 11 or i > 20) and "square" or "grey_square"
            end
            local r = lay.rects[i]
            local x0, y0 = math.floor(r[1] + 0.5), math.floor(r[2] + 0.5)
            local x1, y1 = math.floor(r[1] + r[3] + 0.5), math.floor(r[2] + r[4] + 0.5)
            local w, h = x1 - x0, y1 - y0
            local item = ItemClass:new{
                width = w,
                height = h,
                entry = entry,
                text = getMenuText(entry),
                show_parent = menu.show_parent,
                mandatory = entry.mandatory,
                dimen = Geom:new{ x = 0, y = 0, w = w, h = h },
                shortcut = shortcut,
                shortcut_style = shortcut_style,
                menu = menu,
                do_cover_image = menu._do_cover_images,
                do_hint_opened = menu._do_hint_opened,
            }
            local x = mirrored and (W - x1) or x0
            item.overlap_offset = { x, y0 }
            item._dml_number = numbers and numbers[entry]
            if item._dml_number then
                item.paintTo = function(this, bb, px, py)
                    ItemClass.paintTo(this, bb, px, py)
                    pcall(paintNumber, this, bb, px, py)
                end
            end
            group[#group + 1] = item
            placed[#placed + 1] = { item = item, x = x, y = y0 }
            if not item.bookinfo_found and not item.is_directory and not item.file_deleted then
                table.insert(menu.items_to_update, item)
            end
        end
    end
    table.insert(menu.item_group, group)
    -- rows for the focus manager (keys), from top to bottom
    table.sort(placed, function(p1, p2)
        if p1.y ~= p2.y then return p1.y < p2.y end
        return p1.x < p2.x
    end)
    local row, row_y
    for _, pl in ipairs(placed) do
        if not row or pl.y - row_y > S(4) then
            row, row_y = {}, pl.y
            table.insert(menu.layout, row)
        end
        table.insert(row, pl.item)
    end
    return select_number
end

local function needsGoUp(menu, path)
    return path and path ~= "/"
        and not (G_reader_settings:isFalse("show_parent_folder") and menu.is_fm)
        and not (G_reader_settings:isTrue("lock_home_folder") and path == G_reader_settings:readSetting("home_dir"))
end

local function stripGoUp(menu, items)
    if not items then return end
    for i = #items, 1, -1 do
        if items[i].is_go_up then
            table.remove(items, i)
            menu._up_stripped = true
        end
    end
end

-- Back to another display mode: give "../" back to the current folder
local function restoreGoUp(menu)
    local items = menu.item_table
    if not menu._up_stripped or not items then return end
    menu._up_stripped = nil
    if (items[1] and items[1].is_go_up) or not needsGoUp(menu, menu.path) then return end
    table.insert(items, 1, {
        text = BD.mirroredUILayout() and BD.ltr("../ ⬆") or "⬆ ../",
        path = menu.path .. "/..",
        is_go_up = true,
    })
end

---------------------------------------------------------------------------------------
-- Hooking into the file browser
---------------------------------------------------------------------------------------
local function isMosaic(menu)
    return menu.display_mode_type == "mosaic" and menu._updateItemsBuildUI ~= nil
end

local visit_counter = 0

local function isFolderView(menu, path)
    return path ~= nil and not isHomePath(path)
end

-- Grid of the folder currently in the file browser (its item_table and path).
-- Returns cols, rows, dashboard (home), folder (layout of a folder view)
local function computeGrid(menu)
    local count = 0
    for _, item in ipairs(menu.item_table or {}) do
        if not item.is_go_up then count = count + 1 end
    end
    local portrait = Screen:getWidth() <= Screen:getHeight()
    local at_home = isHomePath(menu.path)
    if at_home and home_dashboard then
        return math.min(home_shelf_columns, math.max(3, count)), 1, true
    elseif at_home then
        if portrait then return home_cols_portrait, home_rows_portrait end
        return home_cols_landscape, home_rows_landscape
    end

    local folder = { bar_h = folder_header and barHeight() or 0 }
    -- As few pages as possible, then covers as large as possible: 13 books (12 per page
    -- at most) need 2 pages, and 7 per page already fit in 4x2, which has larger covers
    -- than 4x3 -> 8 + 5 in 4x2. 19 books need 10 per page -> 4x3 -> 12 + 7.
    local entries = #(menu.item_table or {})
    local mode = currentLayout()
    if mode ~= "grid" and menu.inner_dimen then
        local W = menu.inner_dimen.w
        local H = menu.inner_dimen.h - othersHeight(menu) - folder.bar_h
        local mc, mr = gridLimits()
        local m = S(10)
        folder.collage, folder.mode = true, mode
        folder.area_w, folder.area_h, folder.m = W, H, m
        folder.per_page = layoutPerPage(mode, entries, W, H, m, math.min(COLLAGE_MAX, mc * mr))
        -- (columns and rows only matter for KOReader's own bookkeeping here)
        return 2, math.max(1, math.ceil(folder.per_page / 2)), false, folder
    end
    if not fill_screen or not menu.inner_dimen then
        local cols, rows = gridFor(entries)
        local pages = math.max(1, math.ceil(entries / (cols * rows)))
        if pages > 1 then
            local c2, r2 = gridFor(math.ceil(entries / pages))
            if c2 * r2 * pages >= entries then cols, rows = c2, r2 end
        end
        return cols, rows, false, folder
    end
    local mc, mr = gridLimits()
    local pages = math.max(1, math.ceil(entries / (mc * mr)))
    local W = menu.inner_dimen.w
    local H = menu.inner_dimen.h - othersHeight(menu) - folder.bar_h
    local c, r, w, m = bestGrid(math.ceil(entries / pages), W, H)
    folder.w, folder.h, folder.m = w, math.floor(w * COVER_RATIO), m
    folder.block_w = (c + 1) * m + c * w
    -- a bit above the middle (looks centered to the eye)
    folder.top_pad = math.max(0, math.floor((H - r * folder.h - (r + 1) * m) * 0.42))
    -- MosaicMenu needs at least 2 columns (a single book is still alone on its row)
    return math.max(2, c), r, false, folder
end

local function installHooks(fc)
    -- The original methods are looked up at call time: they change with the display mode.

    -- No "../" tile in folders (the bar has a back button)
    fc.genItemTable = function(this, dirs, files, path)
        local cls = getmetatable(this)
        local items = cls.genItemTable(this, dirs, files, path)
        this._up_stripped = nil
        if folder_header and hide_up_tile and path and isMosaic(cls) and isFolderView(this, path) then
            stripGoUp(this, items)
        end
        return items
    end

    -- Each visit of a folder (or refresh) gets new stats
    fc.refreshPath = function(this, ...)
        visit_counter = visit_counter + 1
        this._fh_token = visit_counter
        return getmetatable(this).refreshPath(this, ...)
    end

    -- When going back up, KOReader finds the page of the folder you came from *before*
    -- the grid of the new folder is set up, i.e. with the previous folder's items per page
    -- (Blacktongue: item 7 with 4 per page -> page 2 instead of page 1).
    -- So pages are always computed with the grid of the folder being shown.
    fc.getPageNumber = function(this, item_number)
        local cls = getmetatable(this)
        local orig = cls and cls.getPageNumber
        if not orig then return 1 end
        if not isMosaic(cls) then
            return orig(this, item_number)
        end
        local cols, rows, _, folder = computeGrid(this)
        local saved = this.perpage
        this.perpage = folder and folder.per_page or cols * rows
        local ok, page = pcall(orig, this, item_number)
        this.perpage = saved
        if not ok then error(page) end
        return page
    end

    fc._recalculateDimen = function(this, ...)
        local cls = getmetatable(this)
        local orig = cls and cls._recalculateDimen
        if not orig then return end
        this._dash_h, this._folder = nil, nil
        if not isMosaic(cls) then
            restoreGoUp(this)
            return orig(this, ...)
        end

        local folder_view = isFolderView(this, this.path)
        if folder_view and folder_header and hide_up_tile then
            stripGoUp(this, this.item_table) -- (coming from another display mode)
        elseif not folder_view then
            restoreGoUp(this)
        end

        local cols, rows, dashboard, folder = computeGrid(this)
        setGrid(this, cols, rows)

        if folder and folder.collage then
            -- KOReader's own bookkeeping (cover marks...) done for the largest tile of the page
            local n = #this.item_table
            local per_page = folder.per_page
            local page_num = math.max(1, math.ceil(n / per_page))
            local page = math.min(math.max(1, this.page or 1), page_num)
            local lay = bestLayout(folder.mode, math.max(1, math.min(per_page, n - (page - 1) * per_page)), folder.area_w, folder.area_h, folder.m)
            local tw, th = 1, 1
            for _, r in ipairs(lay and lay.rects or {}) do
                if r[3] > tw then tw, th = r[3], r[4] end
            end
            local saved_w, saved_h = this.inner_dimen.w, this.inner_dimen.h
            local m0 = S(10)
            setGrid(this, 2, 1)
            this.inner_dimen.w = 3 * m0 + 2 * math.floor(tw)
            this.inner_dimen.h = othersHeight(this) + 2 * m0 + math.floor(th)
            local ok, res = pcall(orig, this, ...)
            this.inner_dimen.w, this.inner_dimen.h = saved_w, saved_h
            setGrid(this, cols, rows)
            if not ok then error(res) end
            this.perpage = per_page
            this.page_num = math.ceil(n / per_page)
            if this.page_num > 0 and this.page > this.page_num then this.page = this.page_num end
            this.item_margin = folder.m
            this._folder = folder
            return res
        end

        if folder then
            local saved_w, saved_h = this.inner_dimen.w, this.inner_dimen.h
            if folder.w then
                -- let the original compute our tile size (and the size of its marks)
                local m0 = S(10)
                this.inner_dimen.w = (cols + 1) * m0 + cols * folder.w
                this.inner_dimen.h = othersHeight(this) + (rows + 1) * m0 + rows * folder.h
            else
                this.inner_dimen.h = saved_h - folder.bar_h
            end
            local ok, res = pcall(orig, this, ...)
            this.inner_dimen.w, this.inner_dimen.h = saved_w, saved_h
            setGrid(this, cols, rows)
            if not ok then error(res) end
            if folder.m then this.item_margin = folder.m end
            this._folder = folder
            return res
        end

        if not dashboard then
            local res = orig(this, ...)
            setGrid(this, cols, rows)
            return res
        end

        -- Dashboard: the folders get one row at the bottom, the rest is ours
        local margin = S(10)
        local avail = this.inner_dimen.h - othersHeight(this)
        local tile_w = math.floor((this.inner_dimen.w - (cols + 1) * margin) / cols)
        local tile_h = math.floor(tile_w * 3 / 2) + 2
        local shelf_h = rows * tile_h + (rows + 1) * margin
        local min_dash = math.floor(avail * 0.5)
        if avail - shelf_h < min_dash then
            shelf_h = avail - min_dash
        end
        local dash_h = avail - shelf_h
        this._dash_h = dash_h
        local saved_h = this.inner_dimen.h
        this.inner_dimen.h = saved_h - dash_h -- so the original computes the shelf tile size
        local ok, res = pcall(orig, this, ...)
        this.inner_dimen.h = saved_h
        setGrid(this, cols, rows)
        if not ok then error(res) end
        return res
    end

    fc._updateItemsBuildUI = function(this, ...)
        local cls = getmetatable(this)
        local orig = cls and cls._updateItemsBuildUI
        if not orig then return end
        if not isMosaic(cls) then
            return orig(this, ...)
        end
        if this._dash_h then
            local ok, dash = pcall(HomeDashboard.new, HomeDashboard, {
                menu = this,
                width = this.inner_dimen.w,
                height = this._dash_h,
                show_parent = this.show_parent,
            })
            if ok then
                table.insert(this.item_group, dash)
            else
                logger.warn("HomeDashboard:", dash)
                table.insert(this.item_group, VerticalSpan:new{ width = this._dash_h })
            end
            return orig(this, ...)
        end

        local folder = this._folder
        if not folder then
            return orig(this, ...)
        end
        local W = this.inner_dimen.w
        -- full width, so that the grid below is centered
        table.insert(this.item_group, HorizontalSpan:new{ width = W })
        if folder.bar_h > 0 then
            local ok, bar = pcall(FolderBar.new, FolderBar, {
                menu = this,
                width = W,
                height = folder.bar_h,
                show_parent = this.show_parent,
            })
            if ok then
                table.insert(this.item_group, bar)
            else
                logger.warn("FolderBar:", bar)
                table.insert(this.item_group, VerticalSpan:new{ width = folder.bar_h })
            end
        end

        if folder.collage then
            local ok, res = pcall(buildCollage, this, folder)
            if ok then return res end
            logger.warn("collage:", res)
            return orig(this, ...)
        end

        if #this.item_table == 0 then -- (KOReader says "No items" at the bottom)
            local res = orig(this, ...)
            for i = #this.layout, 1, -1 do -- no empty row for the focus manager
                if #this.layout[i] == 0 then table.remove(this.layout, i) end
            end
            return res
        end

        if folder.top_pad and folder.top_pad > 0 then
            table.insert(this.item_group, VerticalSpan:new{ width = folder.top_pad })
        end
        local saved_w = this.inner_dimen.w
        if folder.block_w then
            if center_last_row then
                this._do_center_partial_rows = true
            else
                -- rows as wide as the grid: an incomplete last row starts under the first column
                this.inner_dimen.w = math.min(saved_w, folder.block_w)
            end
        end
        local ok, res = pcall(orig, this, ...)
        this.inner_dimen.w = saved_w
        this._do_center_partial_rows = nil
        if not ok then error(res) end
        return res
    end
end

local orig_FileChooser_init = FileChooser.init
function FileChooser:init(...)
    if self.name == "filemanager" then
        installHooks(self)
    end
    return orig_FileChooser_init(self, ...)
end

-- Menu: Display mode > Folder layout (mosaic)
local ok_userpatch, userpatch = pcall(require, "userpatch")
if ok_userpatch and type(userpatch) == "table" and userpatch.registerPatchPluginFunc then
    userpatch.registerPatchPluginFunc("coverbrowser", function(plugin)
        local orig_addToMainMenu = plugin.addToMainMenu
        function plugin:addToMainMenu(menu_items)
            orig_addToMainMenu(self, menu_items)
            local display_mode = menu_items.filemanager_display_mode
            if not display_mode or not display_mode.sub_item_table then return end
            local ui = self.ui
            local function layoutItem(text, mode)
                return {
                    text = text,
                    radio = true,
                    checked_func = function() return currentLayout() == mode end,
                    callback = function()
                        G_reader_settings:saveSetting("dml_folder_layout", mode)
                        local fc = ui and ui.file_chooser
                        if fc then fc:refreshPath() end
                    end,
                }
            end
            local items = display_mode.sub_item_table
            items[#items].separator = true
            table.insert(items, {
                text = _("Folder layout"),
                sub_item_table = {
                    layoutItem(_("Collage: fill the screen, numbered covers"), "collage"),
                    layoutItem(_("Rows: fill the screen, covers of the same size in a row"), "rows"),
                    layoutItem(_("Grid: all covers the same size (as before)"), "grid"),
                },
            })
        end
    end)
end
