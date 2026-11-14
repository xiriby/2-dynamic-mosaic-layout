--[[ User patch for Project Title plugin to replace with new status icons ]]
--
-- The "finished" check is drawn on the LEFT side of the cover
-- (the reading / on hold marks stay on the right).

local BD = require("ui/bidi")
local DataStorage = require("datastorage")
local IconWidget = require("ui/widget/iconwidget")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local userpatch = require("userpatch")

-- stylua: ignore start
--========================== Edit your preferences here ================================
local finished_check_side = "left"  -- "left":  finished check on the left  (folder book count on the right)
                                    -- "right": finished check on the right (folder book count on the left)
                                    -- (can also be changed from the menu: File browser settings >
                                    --  Mosaic and detailed list settings > Finished check position)
--======================================================================================
-- stylua: ignore end

-- Same setting as the "rounded folder covers" patch
local function checkOnLeft()
    local side = G_reader_settings:readSetting("finished_check_side")
    if side ~= "left" and side ~= "right" then side = finished_check_side end
    return side ~= "right"
end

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

-- Icon to use for the finished check, depending on the corner it goes to.
-- The ".rtl" variant is the one drawn for the left corner: use it only when it comes
-- from the same icon set as the regular one (a custom round check usually ships alone).
local complete_icon_left
local function completeIconName(on_left)
    local base, rtl = "dogear.complete", "dogear.complete.rtl"
    if not on_left then return base end
    if not complete_icon_left then
        local base_dir, rtl_dir = iconDir(base), iconDir(rtl)
        complete_icon_left = (rtl_dir and rtl_dir == base_dir) and rtl or base
    end
    return complete_icon_left
end

local function patchCoverBrowserStatusIcons(plugin)
    -- Store the original IconWidget.new
    local originalIconWidgetNew = IconWidget.new

    if not IconWidget.patched_new_status_icons then
        IconWidget.patched_new_status_icons = true

        -- Override IconWidget.new to automatically add alpha
        function IconWidget:new(o)
            -- Check if this is one of the corner mark icons
            local corner_icons = {
                "dogear.reading",
                "dogear.abandoned",
                "dogear.abandoned.rtl",
                "dogear.complete",
                "dogear.complete.rtl",
                "star.white",
            }

            -- If it's a corner mark icon, ensure alpha = true
            for _, icon_name in ipairs(corner_icons) do
                if o.icon == icon_name then
                    o.alpha = true
                    break
                end
            end

            return originalIconWidgetNew(self, o)
        end
    end

    local MosaicMenu = require("mosaicmenu")
    local MosaicMenuItem = userpatch.getUpValue(MosaicMenu._updateItemsBuildUI, "MosaicMenuItem")

    if not MosaicMenuItem or MosaicMenuItem.patched_new_status_icons then
        return
    end
    MosaicMenuItem.patched_new_status_icons = true

    local orig_MosaicMenuItem_paint = MosaicMenuItem.paintTo

    -- icons are cached by name and size (the file browser repaints often)
    local marks = {}
    local function getMark(icon, size, rotation)
        local key = icon .. "|" .. size .. "|" .. (rotation or 0)
        if not marks[key] then
            marks[key] = IconWidget:new({
                icon = icon,
                rotation_angle = rotation,
                width = size,
                height = size,
                alpha = true,
            })
        end
        return marks[key]
    end

    function MosaicMenuItem:paintTo(bb, x, y)
        local on_left = checkOnLeft()
        local complete_left = on_left and self.status == "complete"

        -- The stock corner mark is drawn at the bottom right: keep it away from finished
        -- books, since their check now lives on the other side.
        local saved_hint
        if complete_left then
            saved_hint = self.do_hint_opened
            self.do_hint_opened = false
        end

        -- Call original paintTo
        orig_MosaicMenuItem_paint(self, bb, x, y)

        if complete_left then
            self.do_hint_opened = saved_hint
        end

        -- Now draw our transparent status icons
        if
            self.status == "complete"
            or self.status == "abandoned"
            or (
                self.percent_finished
                and (
                    (self.do_hint_opened and self.been_opened)
                    or self.menu.name == "history"
                    or self.menu.name == "collections"
                )
            )
        then
            local target = self[1][1][1]
            if not target or not target.dimen then
                return
            end

            -- Calculate icon size
            local corner_mark_size = math.floor(math.min(self.width, self.height) / 8)

            -- Cover edges inside this item
            local left_x = math.floor((self.width - target.dimen.w) / 2)
            local right_x = self.width - math.ceil((self.width - target.dimen.w) / 2) - corner_mark_size
            local iy = self.height - math.ceil((self.height - target.dimen.h) / 2) - corner_mark_size

            local mirrored = BD.mirroredUILayout()
            local mark, ix

            if self.status == "complete" then
                -- finished: on the chosen side
                mark = getMark(completeIconName(on_left), corner_mark_size)
                ix = on_left and left_x or right_x
            elseif self.status == "abandoned" then
                mark = getMark(mirrored and "dogear.abandoned.rtl" or "dogear.abandoned", corner_mark_size)
                ix = mirrored and left_x or right_x
            else -- reading status or no status
                mark = getMark("dogear.reading", corner_mark_size, mirrored and 270 or 0)
                ix = mirrored and left_x or right_x
            end

            if mark then
                mark:paintTo(bb, x + ix, y + iy)
            end
        end
    end
end

userpatch.registerPatchPluginFunc("coverbrowser", patchCoverBrowserStatusIcons)
