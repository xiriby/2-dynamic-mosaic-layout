--[[ Small "Entity Info" popup built from stock KOReader widgets (ButtonDialog, TextViewer).
It is placed above/below the tapped word (like the highlight menu) so it does not cover it.
opts: name, category, definition (string|nil), boxes (screen rects of the word), on_dictionary(), on_close() ]]

local ButtonDialog = require("ui/widget/buttondialog")
local Screen = require("device").screen
local Size = require("ui/size")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local EntityDialog = {}

EntityDialog.MAX_CHARS = 600

function EntityDialog.categoryLabel(category)
    local labels = {
        character = _("Character"), location = _("Location"),
        event = _("Event"), element = _("Element"),
    }
    return labels[category] or tostring(category)
end

-- Cut at a word boundary; returns text, was_truncated
function EntityDialog.truncate(text, max)
    if #text <= max then return text, false end
    local cut = text:sub(1, max)
    local at_space = cut:match("^(.*)%s[^%s]*$")
    return (at_space or cut) .. "…", true
end

function EntityDialog.buildTitle(name, category, definition)
    local body = definition and definition ~= "" and definition
        or _("No spoiler-free description yet.")
    local shown, truncated = EntityDialog.truncate(body, EntityDialog.MAX_CHARS)
    return name .. "  ·  " .. EntityDialog.categoryLabel(category) .. "\n\n" .. shown, truncated, body
end

function EntityDialog.show(opts)
    local title, truncated, full_text = EntityDialog.buildTitle(opts.name, opts.category, opts.definition)
    local dialog
    local function closeDialog() UIManager:close(dialog) end

    local action_row = {}
    if opts.on_translate then
        table.insert(action_row, { text = _("Translate"), callback = function()
            closeDialog()
            opts.on_translate()
        end })
    end
    if opts.on_dictionary then
        table.insert(action_row, { text = _("Dictionary"), callback = function()
            closeDialog()
            opts.on_dictionary()
        end })
    end
    table.insert(action_row, { text = _("Close"), callback = function()
        closeDialog()
        if opts.on_close then opts.on_close() end
    end })
    local buttons = { action_row }
    if truncated then
        table.insert(buttons, 1, {{ text = _("Full text"), callback = function()
            UIManager:show(TextViewer:new{ title = opts.name, text = full_text })
        end }})
    end

    dialog = ButtonDialog:new{
        title = title,
        title_align = "left",
        buttons = buttons,
        tap_close_callback = function() if opts.on_close then opts.on_close() end end,
        anchor = function()
            local boxes = opts.boxes
            if not boxes or #boxes == 0 or not dialog then return end
            local y0, y1 = math.huge, 0
            for _idx, b in ipairs(boxes) do
                y0 = math.min(y0, b.y); y1 = math.max(y1, b.y + b.h)
            end
            local pad = Size.padding.small
            local h = dialog:getContentSize().h + 2 * pad
            if y1 + h <= Screen:getHeight() then
                return { y = y1 + pad }, true -- below the word, popping down
            elseif h <= y0 then
                return { y = y0 - pad }        -- above the word
            end
        end,
    }
    UIManager:show(dialog)
    return dialog
end

return EntityDialog
