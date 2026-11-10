--[[ Parsing and validation of an entities file into an in-memory database (pure Lua, unit-testable).

CHAPTER MODEL
  The file defines its own logical chapters:  "chapters": [ {"id","label","order","href"} ].
  `order` (default: position in the array) is the ONLY number used for spoiler decisions.
  Everything else refers to chapters by id ("from_chapter_id": "ch08"). For convenience a bare
  "from_chapter" is accepted too: a string is treated as a chapter id, a number as an `order`.
  The book's TOC is never used as numbering (Phase 3 only uses it/hrefs to locate the reader).

SPOILER RULES (order = the reader's logical chapter order; math.huge = "Not First Time Read", no filter)
  - an entity, and each of its names/aliases, is visible only from a given order
  - definitions and category_history are "latest entry with order <= current"
  - an unresolvable chapter reference FAILS CLOSED: order = math.huge (shown only in reread mode)
]]

local Entities = {}
local HUGE = math.huge

local CATEGORY = { character = true, location = true, event = true, element = true }
Entities.MATCH_MODES = { exact = true, case_insensitive = true, whole_word = true }
Entities.REREAD = HUGE

local function isString(v) return type(v) == "string" and v:match("%S") ~= nil end

-- Effective match mode: explicit match_mode wins; otherwise derived from case_sensitive
-- (default true, the safer choice against false positives like Rose/May/Green).
-- Matching is ALWAYS on whole tokens: "Silk" never matches inside "Silken".
local function effectiveMode(e)
    if e.match_mode then return e.match_mode end
    return e.case_sensitive and "exact" or "case_insensitive"
end

local function parseChapters(raw, warnings)
    local list, by_id, by_order = {}, {}, {}
    if type(raw) ~= "table" then return list, by_id, by_order end
    for i, c in ipairs(raw) do
        if type(c) ~= "table" or not isString(c.id) then
            table.insert(warnings, string.format("chapter #%d skipped: missing id", i))
        elseif by_id[c.id] then
            table.insert(warnings, "chapter skipped: duplicate id " .. c.id)
        else
            local ch = { id = c.id, index = i, order = tonumber(c.order) or i,
                         label = isString(c.label) and c.label or nil,
                         href = isString(c.href) and c.href or nil }
            table.insert(list, ch)
            by_id[c.id] = ch
        end
    end
    table.sort(list, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.index < b.index
    end)
    for _, ch in ipairs(list) do
        if by_order[ch.order] then
            table.insert(warnings, string.format("chapters %s and %s share order %s",
                by_order[ch.order].id, ch.id, tostring(ch.order)))
        else
            by_order[ch.order] = ch
        end
    end
    return list, by_id, by_order
end

local function sortedBy(list, key)
    for i, item in ipairs(list) do item._i = i end
    table.sort(list, function(a, b)
        if a[key] ~= b[key] then return a[key] < b[key] end
        return a._i < b._i
    end)
end

-- Returns db, warnings. Invalid entries are skipped (with a warning), never fatal.
-- Returns nil, err only when the top-level structure is unusable.
function Entities.parse(data)
    if type(data) ~= "table" then return nil, "top-level value is not an object" end
    -- Accept both {"entities": [...]} and a bare top-level array [...]
    local list = data.entities
    if list == nil and data[1] ~= nil then list, data = data, {} end
    if type(list) ~= "table" then return nil, "missing \"entities\" array" end

    local warnings = {}
    local db = {
        title = type(data.title) == "string" and data.title or nil,
        entities = {}, by_id = {},
        counts = { total = 0, character = 0, location = 0, event = 0, element = 0 },
    }
    db.chapters, db.chapter_by_id, db.chapter_by_order = parseChapters(data.chapters, warnings)
    if #db.chapters == 0 then
        table.insert(warnings, "no \"chapters\" map: entity info is only available in Not First Time Read mode")
    end

    -- t[id_key] (chapter id) or t[num_key] (id if string, `order` if number) -> order | nil (absent) | HUGE (invalid)
    local function resolveRef(t, id_key, num_key, ctx)
        local v = t[id_key]
        if v == nil then v = t[num_key] end
        if v == nil then return nil end
        if type(v) == "number" then
            if #db.chapters > 0 and not db.chapter_by_order[v] then
                table.insert(warnings, string.format("%s: no chapter has order %s", ctx, tostring(v)))
            end
            return v
        elseif type(v) == "string" then
            local ch = db.chapter_by_id[v]
            if ch then return ch.order end
            table.insert(warnings, string.format("%s: unknown chapter id \"%s\" (hidden until reread mode)", ctx, v))
            return HUGE
        end
        table.insert(warnings, ctx .. ": invalid chapter reference")
        return HUGE
    end

    for i, e in ipairs(list) do
        local function skip(why) table.insert(warnings, string.format("entity #%d skipped: %s", i, why)) end
        if type(e) ~= "table" then skip("not an object")
        elseif not isString(e.id) then skip("missing id")
        elseif db.by_id[e.id] then skip("duplicate id " .. e.id)
        elseif not isString(e.name) then skip("missing name (" .. e.id .. ")")
        elseif not CATEGORY[e.category] then skip("bad category (" .. e.id .. ")")
        elseif e.match_mode ~= nil and not Entities.MATCH_MODES[e.match_mode] then skip("bad match_mode (" .. e.id .. ")")
        else
            local ctx = "entity " .. e.id
            local ent = {
                id = e.id, name = e.name, category = e.category, notes = e.notes,
                case_sensitive = e.case_sensitive ~= false,
                match_mode = e.match_mode, aliases = {}, definitions = {}, category_history = {},
            }
            ent.mode = effectiveMode(ent)
            if (e.match_mode == "exact" or e.match_mode == "case_insensitive") and e.case_sensitive ~= nil then
                if (e.match_mode == "case_insensitive") == (e.case_sensitive == true) then
                    table.insert(warnings, string.format("%s: match_mode=%s overrides case_sensitive", ctx, e.match_mode))
                end
            end

            -- definitions
            if type(e.definitions) == "table" then
                for _, d in ipairs(e.definitions) do
                    if type(d) == "table" and isString(d.text) then
                        local from = resolveRef(d, "from_chapter_id", "from_chapter", ctx .. " definition")
                        if from == nil then
                            table.insert(warnings, ctx .. ": definition without from_chapter_id skipped")
                        else
                            table.insert(ent.definitions, { order = from, text = d.text,
                                name = isString(d.name) and d.name or nil })
                        end
                    end
                end
                sortedBy(ent.definitions, "order")
            end

            -- when the entity first becomes known to the reader
            local first = resolveRef(e, "first_chapter_id", "first_chapter", ctx .. " first_chapter")
            if first == nil then
                if #ent.definitions > 0 then
                    first = ent.definitions[1].order
                else
                    first = HUGE
                    table.insert(warnings, ctx .. ": no first_chapter_id and no definitions; hidden until reread mode")
                end
            elseif #ent.definitions > 0 and ent.definitions[1].order < first then
                table.insert(warnings, string.format("%s: a definition starts before first_chapter_id; first_chapter_id wins", ctx))
            end
            ent.first_order = first
            if #ent.definitions == 0 then table.insert(warnings, ctx .. ": no valid definitions") end

            -- the canonical name can itself be a spoiler (identity revealed later)
            local name_from = resolveRef(e, "name_from_chapter_id", "name_from_chapter", ctx .. " name")
            ent.name_order = math.max(name_from or 0, first)

            -- aliases: "Patera"  or  {"text": "...", "from_chapter_id": "ch15"}
            if type(e.aliases) == "table" then
                for _, a in ipairs(e.aliases) do
                    if isString(a) then
                        table.insert(ent.aliases, { text = a, order = first })
                    elseif type(a) == "table" and isString(a.text) then
                        local from = resolveRef(a, "from_chapter_id", "from_chapter", ctx .. " alias \"" .. a.text .. "\"")
                        table.insert(ent.aliases, { text = a.text, order = math.max(from or 0, first) })
                    end
                end
            end

            -- surface forms the matcher/highlighter may use: name + aliases, deduped keeping the earliest order
            local seen = {}
            ent.forms = {}
            local function addForm(text, order, is_name)
                local f = seen[text]
                if f then
                    if order < f.order then f.order = order end
                    f.is_name = f.is_name or is_name
                else
                    f = { text = text, order = order, is_name = is_name or false }
                    seen[text] = f
                    table.insert(ent.forms, f)
                end
            end
            addForm(ent.name, ent.name_order, true)
            for _, a in ipairs(ent.aliases) do addForm(a.text, a.order, false) end

            -- category over time (the base `category` applies before the first history entry)
            if type(e.category_history) == "table" then
                for _, h in ipairs(e.category_history) do
                    if type(h) == "table" and CATEGORY[h.category] then
                        local from = resolveRef(h, "from_chapter_id", "from_chapter", ctx .. " category_history")
                        if from ~= nil then table.insert(ent.category_history, { order = from, category = h.category }) end
                    end
                end
                sortedBy(ent.category_history, "order")
            end
            local last = ent.category_history[#ent.category_history]
            ent.latest_category = last and last.category or ent.category

            table.insert(db.entities, ent)
            db.by_id[ent.id] = ent
            db.counts.total = db.counts.total + 1
            db.counts[ent.latest_category] = db.counts[ent.latest_category] + 1
        end
    end
    return db, warnings
end

---------------------------------------------------------------------------
-- Spoiler-aware queries. `order` = reader's logical chapter order, or Entities.REREAD (no filtering).
-- Callers must NOT query when the reader's position is unknown (fail closed: show nothing).
---------------------------------------------------------------------------

function Entities.isVisible(ent, order) return ent.first_order <= order end

function Entities.categoryAt(ent, order)
    local cat = ent.category
    for _, h in ipairs(ent.category_history) do
        if h.order <= order then cat = h.category end
    end
    return cat
end

-- Latest definition with order <= current (nil if none yet). REREAD -> the last one.
-- Definitions are STICKY: once a definition becomes available it remains the
-- active definition until a newer one becomes available. In particular, the
-- final definition remains active for every later chapter; reread mode is NOT
-- required to see it.
function Entities.definitionAt(ent, order)
    local defs = ent.definitions or {}
    if #defs == 0 then return nil end
    if order == Entities.REREAD then return defs[#defs] end
    for i = #defs, 1, -1 do
        local d = defs[i]
        if d.order <= order then return d end
    end
    return nil
end

-- Forms (name + aliases) the reader may know at this point.
function Entities.formsAt(ent, order)
    local out = {}
    for _, f in ipairs(ent.forms) do
        if f.order <= order then table.insert(out, f) end
    end
    return out
end

-- Title for the info popup, never revealing a name the reader has not met yet.
function Entities.displayNameAt(ent, order, matched_text)
    local d = Entities.definitionAt(ent, order)
    if d and d.name then return d.name end
    if ent.name_order <= order then return ent.name end
    return matched_text
end

---------------------------------------------------------------------------

-- Loads and parses a file. decode(str) -> table (KOReader's JSON in production).
-- Returns db, warnings | nil, err
function Entities.loadFile(path, decode, read_file)
    read_file = read_file or function(p)
        local f, err = io.open(p, "rb")
        if not f then return nil, err end
        local s = f:read("*a"); f:close(); return s
    end
    local content, err = read_file(path)
    if not content then return nil, "cannot read file: " .. tostring(err) end
    content = content:gsub("^\239\187\191", "") -- strip UTF-8 BOM
    local ok, data = pcall(decode, content)
    if not ok or type(data) ~= "table" then
        return nil, "malformed JSON: " .. tostring(ok and "not an object" or data)
    end
    return Entities.parse(data)
end

function Entities.statusLines(filename, db)
    return string.format("Loaded: %s\nEntities: %d\nCharacters: %d\nLocations: %d\nEvents: %d\nElements: %d\nChapters: %d",
        filename, db.counts.total, db.counts.character, db.counts.location, db.counts.event, db.counts.element, #db.chapters)
end

return Entities
