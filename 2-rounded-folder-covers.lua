local AlphaContainer = require("ui/widget/container/alphacontainer")
local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local BookList = require("ui/widget/booklist")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local DataStorage = require("datastorage")
local Device = require("device")
local DocumentRegistry = require("document/documentregistry")
local FileChooser = require("ui/widget/filechooser")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local IconWidget = require("ui/widget/iconwidget")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TopContainer = require("ui/widget/container/topcontainer")
local VerticalSpan = require("ui/widget/verticalspan")
local lfs = require("libs/libkoreader-lfs")
local userpatch = require("userpatch")
local util = require("util")

local _ = require("gettext")
local Screen = Device.screen
local logger = require("logger")

--========================== Edit your preferences here ================================
local aspect_ratio = 2 / 3          -- adjust aspect ratio of folder cover
local stretch_limit = 50            -- adjust the stretching limit
local fill = false                  -- set true to fill the entire cell ignoring aspect ratio
local file_count_size = 18          -- font size of the file count badge
local folder_font_size = 18         -- font size of the folder name
local folder_border = 0.5           -- thickness of folder border
local folder_name = true            -- set to false to remove folder title from the center
local random_cover = true           -- show a random book cover each time a folder is displayed
                                    -- (false = always the first book, like before)
local search_subfolders = true      -- also look for covers in sub-folders (and sub-sub-folders...)
local extract_missing_covers = true -- extract (in the background) covers of books never displayed yet
local show_finished_check = true    -- show the "finished" check on folders where every book is finished
local finished_check_side = "left"  -- "left":  finished check on the left,  book count on the right
                                    -- "right": finished check on the right, book count on the left
                                    -- (can also be changed from the menu: File browser settings >
                                    --  Mosaic and detailed list settings > Finished check position)
--======================================================================================

local MAX_DEPTH = 8                 -- how deep sub-folders are searched

-- LuaJIT always starts with the same random sequence: seed it once.
math.randomseed(os.time() + math.floor((os.clock() * 1000000) % 100000))

local FolderCover = {
    name = ".cover",
    exts = { ".jpg", ".jpeg", ".png", ".webp", ".gif" },
}

local function findCover(dir_path)
    local path = dir_path .. "/" .. FolderCover.name
    for _, ext in ipairs(FolderCover.exts) do
        local fname = path .. ext
        if util.fileExists(fname) then return fname end
    end
end

local function getMenuItem(menu, ...)
    local function findItem(sub_items, texts)
        local find = {}
        for _, text in ipairs(type(texts) == "table" and texts or { texts }) do
            find[text] = true
        end
        for _, item in ipairs(sub_items) do
            local text = item.text or (item.text_func and item.text_func())
            if text and find[text] then return item end
        end
    end

    local sub_items, item
    for _, texts in ipairs { ... } do
        sub_items = (item or menu).sub_item_table
        if not sub_items then return end
        item = findItem(sub_items, texts)
        if not item then return end
    end
    return item
end

local function toKey(...)
    local keys = {}
    for _, key in pairs { ... } do
        if type(key) == "table" then
            table.insert(keys, "table")
            for k, v in pairs(key) do
                table.insert(keys, tostring(k))
                table.insert(keys, tostring(v))
            end
        else
            table.insert(keys, tostring(key))
        end
    end
    return table.concat(keys, "")
end

local orig_FileChooser_getListItem = FileChooser.getListItem
local cached_list = {}
function FileChooser:getListItem(dirpath, f, fullpath, attributes, collate)
    local key = toKey(dirpath, f, fullpath, attributes, collate, self.show_filter.status)
    cached_list[key] = cached_list[key] or orig_FileChooser_getListItem(self, dirpath, f, fullpath, attributes, collate)
    return cached_list[key]
end

-- Every time a folder listing is (re)generated we draw new random covers.
-- Within the same listing (page turns, background cover updates) the choice stays stable.
local visit_token = 0
local orig_FileChooser_refreshPath = FileChooser.refreshPath
function FileChooser:refreshPath(...)
    visit_token = visit_token + 1
    return orig_FileChooser_refreshPath(self, ...)
end

local function capitalize(sentence)
    local words = {}
    for word in sentence:gmatch("%S+") do
        table.insert(words, word:sub(1, 1):upper() .. word:sub(2):lower())
    end
    return table.concat(words, " ")
end

local Folder = {
    face = {
        border_size = 1,
        alpha = 0.75,
        nb_items_font_size = file_count_size,
        nb_items_margin = Screen:scaleBySize(5),
        dir_max_font_size = folder_font_size,
    },
}

local function svg_widget(icon)
    return IconWidget:new{ icon = icon, alpha = true }
end

local icons = { tl = "rounded.corner.tl", tr = "rounded.corner.tr", bl = "rounded.corner.bl", br = "rounded.corner.br" }
local corners = {}
for k, name in pairs(icons) do
    -- only when the icon really exists (otherwise KOReader would draw its "icon not found" sign)
    if util.fileExists(DataStorage:getDataDir() .. "/icons/" .. name .. ".svg")
            or util.fileExists(DataStorage:getDataDir() .. "/icons/" .. name .. ".png") then
        corners[k] = svg_widget(name)
    end
    if not corners[k] then
        logger.warn("Failed to load SVG icon: " .. tostring(name))
    end
end

---------------------------------------------------------------------------------------
-- Walking the books of a folder (and its sub-folders), with the file browser's rules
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

-- Calls callback(book_path) for each book, depth first, files before sub-folders.
-- Stops (and returns true) as soon as callback returns true.
local function walkBooks(dir, callback, max_depth)
    max_depth = max_depth or MAX_DEPTH
    local stack = { { dir, 0 } }
    while #stack > 0 do
        local top = table.remove(stack)
        local path, depth = top[1], top[2]
        local names = {}
        local ok, iter, dir_obj = pcall(lfs.dir, path)
        if ok then
            for name in iter, dir_obj do
                names[#names + 1] = name
            end
        end
        table.sort(names)
        local subdirs = {}
        for _, name in ipairs(names) do
            if name ~= "." and name ~= ".." then
                local fullpath = path .. "/" .. name
                local mode = lfs.attributes(fullpath, "mode")
                if mode == "file" then
                    if isBook(name, fullpath) and callback(fullpath) then
                        return true
                    end
                elseif mode == "directory" and depth < max_depth and isShownDir(name) then
                    subdirs[#subdirs + 1] = fullpath
                end
            end
        end
        for i = #subdirs, 1, -1 do
            table.insert(stack, { subdirs[i], depth + 1 })
        end
    end
    return false
end

-- Reading status of a book ("new", "reading", "abandoned", "complete")
local function bookStatus(file)
    if BookList.getBookStatus then
        return BookList.getBookStatus(file)
    end
    -- older KOReader versions
    local DocSettings = require("docsettings")
    if DocSettings:hasSidecarFile(file) then
        local summary = DocSettings:open(file):readSetting("summary")
        return summary and summary.status or "reading"
    end
    return "new"
end

-- A folder is "finished" when it contains at least one book and every book in it
-- (sub-folders included) is marked as finished.
local function isFolderFinished(dir)
    local has_books = false
    local unfinished = walkBooks(dir, function(book)
        has_books = true
        return bookStatus(book) ~= "complete"
    end, search_subfolders and MAX_DEPTH or 0)
    return has_books and not unfinished
end

---------------------------------------------------------------------------------------
-- The "finished" check mark (same icon as the one shown on finished books)
---------------------------------------------------------------------------------------
local user_icons_dir = DataStorage:getDataDir() .. "/icons"
local function iconDir(name)
    for _, dir in ipairs({ user_icons_dir, "resources/icons/mdlight", "resources/icons" }) do
        for _, ext in ipairs({ ".svg", ".png" }) do
            if lfs.attributes(dir .. "/" .. name .. ext, "mode") == "file" then
                return dir
            end
        end
    end
end

-- On the left side we prefer the variant drawn for the left corner (".rtl"), but only
-- when it comes from the same icon set as the regular one.
local function finishedIconName(on_left)
    local base, rtl = "dogear.complete", "dogear.complete.rtl"
    local base_dir, rtl_dir = iconDir(base), iconDir(rtl)
    if on_left then
        return (rtl_dir and rtl_dir == base_dir) and rtl or base
    end
    return base
end

-- Shared with the "new status icons" patch (same setting)
local function checkSide()
    local side = G_reader_settings:readSetting("finished_check_side")
    if side == "left" or side == "right" then return side end
    return finished_check_side == "right" and "right" or "left"
end

local finished_marks = {}
local function getFinishedMark(size)
    local on_left = checkSide() == "left"
    local key = size .. (on_left and "L" or "R")
    if not finished_marks[key] then
        finished_marks[key] = IconWidget:new{
            icon = finishedIconName(on_left),
            width = size,
            height = size,
            alpha = true,
        }
    end
    return finished_marks[key]
end

local function patchCoverBrowser(plugin)
    local MosaicMenu = require("mosaicmenu")
    local MosaicMenuItem = userpatch.getUpValue(MosaicMenu._updateItemsBuildUI, "MosaicMenuItem")
    if not MosaicMenuItem or MosaicMenuItem.rounded_folder_covers then return end
    MosaicMenuItem.rounded_folder_covers = true

    local BookInfoManager = userpatch.getUpValue(MosaicMenuItem.update, "BookInfoManager") or require("bookinfomanager")
    local original_update = MosaicMenuItem.update

    local max_img_w, max_img_h

    if not MosaicMenuItem.patched_aspect_ratio then
        MosaicMenuItem.patched_aspect_ratio = true

        local local_ImageWidget
        local n = 1
        while true do
            local name, value = debug.getupvalue(MosaicMenuItem.update, n)
            if not name then break end
            if name == "ImageWidget" then
                local_ImageWidget = value
                break
            end
            n = n + 1
        end

        if not local_ImageWidget then
            logger.warn("Could not find ImageWidget in MosaicMenuItem.update closure")
        else
            local setupvalue_n = n
            local orig_MosaicMenuItem_init = MosaicMenuItem.init

            function MosaicMenuItem:init()
                if self.width and self.height then
                    local border_size = Size.border.thin
                    max_img_w = self.width - 2 * border_size
                    max_img_h = self.height - 2 * border_size
                end
                if orig_MosaicMenuItem_init then orig_MosaicMenuItem_init(self) end
            end

            local StretchingImageWidget = local_ImageWidget:extend({})
            StretchingImageWidget.init = function(self)
                if local_ImageWidget.init then local_ImageWidget.init(self) end
                if not max_img_w and not max_img_h then return end

                self.scale_factor = nil
                self.stretch_limit_percentage = stretch_limit

                local ratio = fill and (max_img_w / max_img_h) or aspect_ratio
                if max_img_w / max_img_h > ratio then
                    self.height = max_img_h
                    self.width = max_img_h * ratio
                else
                    self.width = max_img_w
                    self.height = max_img_w / ratio
                end
            end

            debug.setupvalue(MosaicMenuItem.update, setupvalue_n, StretchingImageWidget)
            logger.info("Aspect ratio control applied successfully")
        end
    end

    local function getAspectRatioAdjustedDimensions(width, height, border_size)
        local available_w = width - 2 * border_size
        local available_h = height - 2 * border_size
        local ratio = fill and (available_w / available_h) or aspect_ratio

        local frame_w, frame_h
        if available_w / available_h > ratio then
            frame_h = available_h
            frame_w = available_h * ratio
        else
            frame_w = available_w
            frame_h = available_w / ratio
        end

        return { w = frame_w + 2 * border_size, h = frame_h + 2 * border_size }
    end

    local function BooleanSetting(text, name, default)
        local self = { text = text }
        self.get = function()
            local setting = BookInfoManager:getSetting(name)
            if default then return not setting end
            return setting
        end
        self.toggle = function() return BookInfoManager:toggleSetting(name) end
        return self
    end

    local settings = {
        name_centered = BooleanSetting(_("Folder name centered"), "folder_name_centered", true),
        show_folder_name = BooleanSetting(_("Show folder name"), "folder_name_show", folder_name),
    }

    -----------------------------------------------------------------------------------
    -- Cover candidates
    -----------------------------------------------------------------------------------
    -- All books under dir_path (or only directly inside it) that have a cached cover.
    -- One indexed query on the cover cache, no file system walk.
    local function getBooksWithCachedCover(dir_path)
        local books = {}
        local ok, err = pcall(function()
            BookInfoManager:openDbConnection()
            local sql, arg1, arg2
            if search_subfolders then
                -- "dir/" <= directory < "dir0" selects dir/ and everything below it
                sql = "SELECT directory, filename FROM bookinfo WHERE directory >= ? AND directory < ?"
                    .. " AND has_cover = 'Y' AND ignore_cover IS NULL AND in_progress = 0;"
                arg1, arg2 = dir_path .. "/", dir_path .. "0"
            else
                sql = "SELECT directory, filename FROM bookinfo WHERE directory = ?"
                    .. " AND has_cover = 'Y' AND ignore_cover IS NULL AND in_progress = 0;"
                arg1 = dir_path .. "/"
            end
            local stmt = BookInfoManager.db_conn:prepare(sql)
            if arg2 then stmt:bind(arg1, arg2) else stmt:bind(arg1) end
            local row = stmt:step()
            while row do
                books[#books + 1] = row[1] .. row[2]
                row = stmt:step()
            end
            stmt:close()
        end)
        if not ok then
            logger.warn("FolderCover: cover cache query failed:", err)
        end
        table.sort(books) -- deterministic order when random_cover is off
        return books
    end

    local chosen = {} -- dir_path -> { token = visit_token, file = book path or nil }

    local function loadCover(file)
        if lfs.attributes(file, "mode") ~= "file" then return end
        local bookinfo = BookInfoManager:getBookInfo(file, true)
        if bookinfo and bookinfo.cover_bb and bookinfo.has_cover and not bookinfo.ignore_cover then
            return bookinfo
        end
        if bookinfo and bookinfo.cover_bb then bookinfo.cover_bb:free() end
    end

    -- Returns book path + its bookinfo (with cover_bb), or nil.
    local function pickCover(dir_path)
        local prev = chosen[dir_path]
        if prev and prev.token == visit_token then
            if prev.file then
                local bookinfo = loadCover(prev.file)
                if bookinfo then return prev.file, bookinfo end
            else
                return
            end
        end
        local candidates = getBooksWithCachedCover(dir_path)
        while #candidates > 0 do
            local idx = random_cover and math.random(#candidates) or 1
            local file = table.remove(candidates, idx)
            local bookinfo = loadCover(file)
            if bookinfo then
                chosen[dir_path] = { token = visit_token, file = file }
                return file, bookinfo
            end
        end
        chosen[dir_path] = { token = visit_token }
    end

    -----------------------------------------------------------------------------------
    -- Background extraction of covers that were never extracted (or are too small)
    -----------------------------------------------------------------------------------
    -- We hand the books over to CoverBrowser's own background extraction job (the one
    -- that extracts the covers of the books shown on the page), through small proxy
    -- objects that look like MosaicMenuItems to it.
    local function queueExtraction(item, filepath, cover_specs, refresh_tile)
        local list = item.menu and item.menu.items_to_update
        if not list then return false end
        for _, it in ipairs(list) do
            if it.filepath == filepath then return false end
        end
        local proxy = {
            filepath = filepath,
            cover_specs = cover_specs,
            text = filepath,
        }
        proxy[1] = item[1] -- the tile's container: its dimen is the area to refresh
        proxy.update = function(p)
            local bookinfo = BookInfoManager:getBookInfo(filepath, false)
            if not bookinfo or not bookinfo.cover_fetched then return end -- not yet
            if refresh_tile and not item._fc_cover_file then
                item._fc_force_repick = true
                item:update()
                p._has_cover_image = item._fc_cover_file ~= nil
                p.bookinfo_found = true -- have CoverMenu refresh the tile
            end
            -- otherwise: silent, nothing to redraw now
        end
        table.insert(list, proxy)
        return true
    end

    local function queueMissingCovers(item, dir_path, cover_specs)
        local queued = 0
        walkBooks(dir_path, function(book)
            local bookinfo = BookInfoManager:getBookInfo(book, false)
            if not bookinfo or (not bookinfo.cover_fetched and not bookinfo.ignore_cover) then
                if queueExtraction(item, book, cover_specs, true) then
                    queued = queued + 1
                end
            end
            return queued >= 3
        end, search_subfolders and MAX_DEPTH or 0)
    end

    function MosaicMenuItem:update(...)
        original_update(self, ...)
        if self.menu.no_refresh_covers or not self.do_cover_image then return end
        if self.entry.is_file or self.entry.file or not self.mandatory then return end

        local dir_path = self.entry and self.entry.path
        if not dir_path then return end

        self._folder_frame_dimen = nil
        self._folder_image_size = nil
        self._fc_cover_file = nil
        if self._fc_force_repick then
            -- a cover we were waiting for has just been extracted
            self._fc_force_repick = nil
            chosen[dir_path] = nil
        end

        local ok, err = pcall(function()
            if show_finished_check then
                local ok_f, finished = pcall(isFolderFinished, dir_path)
                self._fc_finished = ok_f and finished or false
            end

            local cover_file = findCover(dir_path)
            if cover_file then
                local success, w, h = pcall(function()
                    local tmp_img = ImageWidget:new { file = cover_file, scale_factor = 1 }
                    tmp_img:_render()
                    local orig_w = tmp_img:getOriginalWidth()
                    local orig_h = tmp_img:getOriginalHeight()
                    tmp_img:free()
                    return orig_w, orig_h
                end)
                if success then
                    self._fc_cover_file = cover_file
                    self:_setFolderCover { file = cover_file, w = w, h = h }
                    return
                end
            end

            local frame_dimen = getAspectRatioAdjustedDimensions(self.width, self.height, 0)
            local cover_specs = { max_cover_w = math.floor(frame_dimen.w), max_cover_h = math.floor(frame_dimen.h) }

            local book, bookinfo = pickCover(dir_path)
            if book then
                self._fc_cover_file = book
                -- Any cached cover is fine here, even if it was cached smaller than this tile
                -- (that is what made some folders appear without cover). A sharper copy is
                -- extracted silently in the background for the next time.
                if extract_missing_covers and not self.init_done and bookinfo.cover_sizetag
                        and BookInfoManager.isCachedCoverInvalid
                        and BookInfoManager.isCachedCoverInvalid(bookinfo, cover_specs) then
                    queueExtraction(self, book, cover_specs, false)
                end
                self:_setFolderCover { data = bookinfo.cover_bb, w = bookinfo.cover_w, h = bookinfo.cover_h }
            elseif extract_missing_covers and not self.init_done then
                queueMissingCovers(self, dir_path, cover_specs)
            end
        end)
        if not ok then
            logger.warn("FolderCover: could not build folder cover for", dir_path, err)
        end
    end

    function MosaicMenuItem:_setFolderCover(img)
        local border_size = 0
        local frame_dimen = getAspectRatioAdjustedDimensions(self.width, self.height, border_size)
        local image_width = frame_dimen.w - 2 * border_size
        local image_height = frame_dimen.h - 2 * border_size

        local image = img.file and
            ImageWidget:new { file = img.file, width = image_width, height = image_height, stretch_limit_percentage = stretch_limit } or
            ImageWidget:new { image = img.data, width = image_width, height = image_height, stretch_limit_percentage = stretch_limit }

        local image_widget = FrameContainer:new {
            padding = 0, bordersize = border_size, image, overlap_align = "center",
        }

        local image_size = image:getSize()
        local directory = self:_getTextBox { w = image_size.w, h = image_size.h }

        local folder_name_widget
        if settings.show_folder_name.get() then
            folder_name_widget = (settings.name_centered.get() and CenterContainer or TopContainer):new {
                dimen = frame_dimen,
                FrameContainer:new {
                    padding = -1, bordersize = 1,
                    AlphaContainer:new { alpha = Folder.face.alpha, directory },
                },
                overlap_align = "center",
            }
        else
            folder_name_widget = VerticalSpan:new { width = 0 }
        end

        local nbitems_widget
        local item_count = 0
        if self.mandatory then
            local count_str = self.mandatory:match("(%d+)")
            if count_str then item_count = tonumber(count_str) end
        end

        if item_count > 0 then
            local nbitems = TextWidget:new {
                text = tostring(item_count),
                face = Font:getFace("cfont", Folder.face.nb_items_font_size),
                bold = true, padding = 0
            }

            local nb_size = math.max(nbitems:getSize().w, nbitems:getSize().h)
            local badge = FrameContainer:new {
                padding = 2, bordersize = Folder.face.border_size,
                radius = math.ceil(nb_size), background = Blitbuffer.COLOR_GRAY_E,
                CenterContainer:new { dimen = { w = nb_size, h = nb_size }, nbitems },
            }
            local badge_h = nb_size + Folder.face.nb_items_margin * 2
            local placed
            if checkSide() == "left" then
                -- book count on the right (check on the left)
                placed = RightContainer:new {
                    dimen = { w = frame_dimen.w - Folder.face.nb_items_margin, h = badge_h },
                    badge,
                }
            else
                -- book count on the left (check on the right)
                placed = LeftContainer:new {
                    dimen = { w = frame_dimen.w, h = badge_h },
                    HorizontalGroup:new { HorizontalSpan:new { width = Folder.face.nb_items_margin }, badge },
                }
            end
            nbitems_widget = BottomContainer:new {
                dimen = frame_dimen,
                placed,
                overlap_align = "center",
            }
        else
            nbitems_widget = VerticalSpan:new { width = 0 }
        end

        self._folder_frame_dimen = frame_dimen
        self._folder_image_size = image_size

        local widget = CenterContainer:new {
            dimen = { w = self.width, h = self.height },
            CenterContainer:new {
                dimen = { w = self.width, h = self.height },
                OverlapGroup:new {
                    dimen = frame_dimen,
                    image_widget,
                    folder_name_widget,
                    nbitems_widget,
                },
            },
        }

        if self._underline_container[1] then
            self._underline_container[1]:free()
        end
        self._underline_container[1] = widget
    end

    function MosaicMenuItem:_getTextBox(dimen)
        local text = self.text
        if text:match("/$") then text = text:sub(1, -2) end
        text = BD.directory(capitalize(text))

        local available_height = dimen.h
        -- narrower tiles than a 4-column grid (e.g. the home dashboard shelf) get a smaller font
        local dir_font_size = math.max(10, math.min(Folder.face.dir_max_font_size,
            math.floor(Folder.face.dir_max_font_size * dimen.w / Screen:scaleBySize(137))))
        local directory

        -- Narrow tiles: shrink the font until the longest word fits (instead of splitting it)
        local max_word_w = dimen.w - Screen:scaleBySize(4)
        while dir_font_size > 10 do
            local fits = true
            for word in text:gmatch("%S+") do
                local tw = TextWidget:new { text = word, face = Font:getFace("cfont", dir_font_size), bold = true, padding = 0 }
                local word_w = tw:getSize().w
                tw:free()
                if word_w > max_word_w then
                    fits = false
                    break
                end
            end
            if fits then break end
            dir_font_size = dir_font_size - 1
        end

        while true do
            if directory then directory:free(true) end
            directory = TextBoxWidget:new {
                text = text,
                face = Font:getFace("cfont", dir_font_size),
                width = dimen.w,
                alignment = "center",
                bold = true,
            }
            if directory:getSize().h <= available_height then break end
            dir_font_size = dir_font_size - 1
            if dir_font_size < 10 then
                directory:free()
                directory.height = available_height
                directory.height_adjust = true
                directory.height_overflow_show_ellipsis = true
                directory:init()
                break
            end
        end
        return directory
    end

    local orig_MosaicMenuItem_paintTo = MosaicMenuItem.paintTo
    function MosaicMenuItem:paintTo(bb, x, y)
        orig_MosaicMenuItem_paintTo(self, bb, x, y)

        if self.entry.is_file or self.entry.file then return end

        local mark_size = math.floor(math.min(self.width, self.height) / 8)

        if not self._folder_frame_dimen or not self._folder_image_size then
            -- Folder without cover image (KOReader's default folder tile)
            if self._fc_finished and show_finished_check then
                local inset = Screen:scaleBySize(5) + Size.border.thick + Screen:scaleBySize(3)
                local ix = checkSide() == "right" and (x + self.width - inset - mark_size) or (x + inset)
                local iy = y + self.height - inset - mark_size
                getFinishedMark(mark_size):paintTo(bb, ix, iy)
            end
            return
        end

        local frame_dimen = self._folder_frame_dimen
        local image_size = self._folder_image_size

        local fx = x + math.floor((self.width - frame_dimen.w) / 2)
        local fy = y + math.floor((self.height - frame_dimen.h) / 2)
        local image_x = fx + math.floor((frame_dimen.w - image_size.w) / 2)
        local image_y = fy + math.floor((frame_dimen.h - image_size.h) / 2)

        local cover_border = Screen:scaleBySize(folder_border)
        bb:paintBorder(image_x, image_y, image_size.w, image_size.h, cover_border, Blitbuffer.COLOR_BLACK, 0, false)

        local TL, TR, BL, BR = corners.tl, corners.tr, corners.bl, corners.br
        if TL and TR and BL and BR then
            local function _sz(w)
                if w.getSize then local s = w:getSize(); return s.w, s.h end
                if w.getWidth then return w:getWidth(), w:getHeight() end
                return 0, 0
            end

            local trw = _sz(TR)
            local _, blh = _sz(BL)
            local brw, brh = _sz(BR)

            if TL.paintTo then TL:paintTo(bb, image_x, image_y) else bb:blitFrom(TL, image_x, image_y) end
            if TR.paintTo then TR:paintTo(bb, image_x + image_size.w - trw, image_y) else bb:blitFrom(TR, image_x + image_size.w - trw, image_y) end
            if BL.paintTo then BL:paintTo(bb, image_x, image_y + image_size.h - blh) else bb:blitFrom(BL, image_x, image_y + image_size.h - blh) end
            if BR.paintTo then BR:paintTo(bb, image_x + image_size.w - brw, image_y + image_size.h - brh) else bb:blitFrom(BR, image_x + image_size.w - brw, image_y + image_size.h - brh) end
        end

        -- Every book inside is finished: same check as on finished books
        if self._fc_finished and show_finished_check then
            local ix = checkSide() == "right" and (image_x + image_size.w - mark_size) or image_x
            local iy = image_y + image_size.h - mark_size
            getFinishedMark(mark_size):paintTo(bb, ix, iy)
        end
    end

    local orig_CoverBrowser_addToMainMenu = plugin.addToMainMenu
    function plugin:addToMainMenu(menu_items)
        orig_CoverBrowser_addToMainMenu(self, menu_items)
        if menu_items.filebrowser_settings == nil then return end

        local item = getMenuItem(menu_items.filebrowser_settings, _("Mosaic and detailed list settings"))
        if item then
            item.sub_item_table[#item.sub_item_table].separator = true
            for i, setting in pairs(settings) do
                if not getMenuItem(menu_items.filebrowser_settings, _("Mosaic and detailed list settings"), setting.text) then
                    table.insert(item.sub_item_table, {
                        text = setting.text,
                        checked_func = function() return setting.get() end,
                        callback = function()
                            setting.toggle()
                            self.ui.file_chooser:updateItems()
                        end,
                    })
                end
            end
            local side_text = _("Finished check position")
            if not getMenuItem(menu_items.filebrowser_settings, _("Mosaic and detailed list settings"), side_text) then
                local ui = self.ui
                local function sideItem(text, side)
                    return {
                        text = text,
                        radio = true,
                        checked_func = function() return checkSide() == side end,
                        callback = function()
                            G_reader_settings:saveSetting("finished_check_side", side)
                            if ui.file_chooser then ui.file_chooser:updateItems() end
                        end,
                    }
                end
                table.insert(item.sub_item_table, {
                    text = side_text,
                    sub_item_table = {
                        sideItem(_("Check on the left, book count on the right"), "left"),
                        sideItem(_("Check on the right, book count on the left"), "right"),
                    },
                })
            end
        end
    end
end

userpatch.registerPatchPluginFunc("coverbrowser", patchCoverBrowser)
