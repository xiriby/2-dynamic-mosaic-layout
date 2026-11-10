--[[ Book Entities settings: a single table stored in G_reader_settings.
`store` needs readSetting(key, default) and saveSetting(key, value), so tests can inject a fake. ]]

local Settings = {}
Settings.__index = Settings

Settings.KEY = "book_entities"
Settings.CATEGORIES = { "character", "location", "event", "element" }
Settings.DEFAULT_COLORS = { -- names of KOReader highlight colors (built-in or user-customized)
    character = "yellow", location = "green", event = "orange", element = "cyan",
}

local function defaults()
    local d = {
        enabled = true,
        highlighting = true,        -- master switch, does not affect tap-info
        highlight_category = {},
        colors = {},
        reread_mode = false,        -- "Not First Time Read"
        reread_warning_shown = false,
        debug = false,
        dictionaries_dir = nil,     -- nil => <datadir>/Books Dictionaries
    }
    for _, c in ipairs(Settings.CATEGORIES) do
        d.highlight_category[c] = true
        d.colors[c] = Settings.DEFAULT_COLORS[c]
    end
    return d
end

function Settings.new(store, default_dir)
    local self = setmetatable({ store = store, default_dir = default_dir }, Settings)
    local saved = store:readSetting(Settings.KEY) or {}
    self.data = defaults()
    for k, v in pairs(saved) do
        if type(v) == "table" and type(self.data[k]) == "table" then
            for k2, v2 in pairs(v) do self.data[k][k2] = v2 end
        else
            self.data[k] = v
        end
    end
    return self
end

function Settings:get(key) return self.data[key] end
function Settings:set(key, value)
    self.data[key] = value
    self.store:saveSetting(Settings.KEY, self.data)
end
function Settings:toggle(key) self:set(key, not self.data[key]); return self.data[key] end

function Settings:getCategory(category, field) -- field: "highlight_category" or "colors"
    return self.data[field][category]
end
function Settings:setCategory(category, field, value)
    self.data[field][category] = value
    self.store:saveSetting(Settings.KEY, self.data)
end
function Settings:toggleCategory(category)
    local v = not self.data.highlight_category[category]
    self:setCategory(category, "highlight_category", v)
    return v
end

function Settings:getDir()
    return self.data.dictionaries_dir or self.default_dir
end

return Settings
