--[[ Exact matching of a selected text against the entities database (pure Lua, no KOReader deps).

  Matcher.build(db)                      -> matcher (lookup tables, built once per book)
  Matcher.lookup(m, text, order)         -> result | nil
        result = { entity, form, matched }            unique entity
               | { ambiguous = true, entities = {...} } several equally good entities: do NOT guess
  order = reader's logical chapter order, or Entities.REREAD (no spoiler filtering).

Rules
  * The WHOLE selection must equal a known form (name or alias). Never a partial/substring match:
    "Silk" does not match "Silken", "Silk road" does not match "Silk", "inside House Absolute" does not match.
  * Case: `exact` forms live in `exact`, case-insensitive forms in `ci` (lower-cased key).
  * Spoilers: forms/entities not yet known at `order` are ignored BEFORE ranking, so a hidden
    entity can neither match nor create an ambiguity.
  * Ranking (best first): exact-case match, then name over alias. If several different entities remain
    tied, the result is ambiguous (the caller falls back to the normal dictionary).
]]

local Matcher = {}

-- Unicode punctuation stripped from the ends of a selection (UTF-8 byte strings)
local UNI_PUNCT = {
    "\226\128\152", "\226\128\153", "\226\128\156", "\226\128\157", -- ‘ ’ “ ”
    "\226\128\148", "\226\128\147", "\226\128\166", "\194\171", "\194\187", -- — – … « »
}
local INVISIBLE = { "\194\173", "\226\128\139", "\226\128\140", "\226\128\141", "\239\187\191" } -- soft hyphen, ZW*, BOM

local function replaceAll(s, from, to)
    local out, i = {}, 1
    while true do
        local a, b = s:find(from, i, true)
        if not a then out[#out + 1] = s:sub(i); break end
        out[#out + 1] = s:sub(i, a - 1); out[#out + 1] = to; i = b + 1
    end
    return table.concat(out)
end

-- Whitespace/quote normalisation applied to BOTH database forms and selections.
function Matcher.normalize(s)
    if type(s) ~= "string" then return "" end
    for _, inv in ipairs(INVISIBLE) do s = replaceAll(s, inv, "") end
    s = replaceAll(s, "\194\160", " ")           -- NBSP
    s = replaceAll(s, "\226\128\153", "'")       -- ’ -> '
    s = replaceAll(s, "\226\128\152", "'")       -- ‘ -> '
    s = replaceAll(s, "\202\188", "'")           -- ʼ -> '
    s = s:gsub("%s+", " ")
    s = s:gsub("^ ", ""):gsub(" $", "")
    return s
end

local function stripEnds(s)
    local changed = true
    while changed and s ~= "" do
        changed = false
        local first = s:sub(1, 1)
        if first:match("[%s%p]") then s = s:sub(2); changed = true end
        local last = s:sub(-1)
        if s ~= "" and last:match("[%s%p]") then s = s:sub(1, -2); changed = true end
        for _, u in ipairs(UNI_PUNCT) do
            if s:sub(1, #u) == u then s = s:sub(#u + 1); changed = true end
            if s ~= "" and s:sub(-#u) == u then s = s:sub(1, -#u - 1); changed = true end
        end
    end
    return s
end

-- Candidate spellings of a selection, most specific first, deduplicated:
--   as typed (normalised) -> without surrounding punctuation -> without possessive 's / s'
function Matcher.candidates(text)
    local out, seen = {}, {}
    local function add(s) if s ~= "" and not seen[s] then seen[s] = true; out[#out + 1] = s end end
    local base = Matcher.normalize(text)
    add(base)
    local stripped = stripEnds(base)
    add(stripped)
    local poss = stripped:match("^(.-)'[sS]$")
    if poss then add(poss) end
    return out
end

function Matcher.tokenCount(s)
    local n = 0
    for _ in Matcher.normalize(s):gmatch("%S+") do n = n + 1 end
    return n
end

local function useCaseInsensitive(ent)
    return ent.mode == "case_insensitive" or (ent.mode == "whole_word" and not ent.case_sensitive)
end

function Matcher.build(db)
    local m = { exact = {}, ci = {}, forms = 0 }
    for _, ent in ipairs(db.entities) do
        local ci = useCaseInsensitive(ent)
        for _, form in ipairs(ent.forms) do
            local key = Matcher.normalize(form.text)
            if key ~= "" then
                local map, k = m.exact, key
                if ci then map, k = m.ci, key:lower() end
                local bucket = map[k]
                if not bucket then bucket = {}; map[k] = bucket end
                bucket[#bucket + 1] = { entity = ent, form = form, key = key }
                m.forms = m.forms + 1
            end
        end
    end
    return m
end

local function collect(bucket, order, into, cand)
    for _, c in ipairs(bucket or {}) do
        if c.form.order <= order then
            local rank = (c.key == cand and 2 or 0) + (c.form.is_name and 1 or 0)
            local prev = into[c.entity.id]
            if not prev or rank > prev.rank then
                into[c.entity.id] = { entity = c.entity, form = c.form, rank = rank }
            end
        end
    end
end

function Matcher.lookup(m, text, order)
    for _, cand in ipairs(Matcher.candidates(text)) do
        local hits = {}
        collect(m.exact[cand], order, hits, cand)
        collect(m.ci[cand:lower()], order, hits, cand)
        local best, best_rank, list = nil, -1, {}
        for _, h in pairs(hits) do
            if h.rank > best_rank then best_rank = h.rank; best = h; list = { h }
            elseif h.rank == best_rank then list[#list + 1] = h end
        end
        if best then
            if #list > 1 then
                table.sort(list, function(a, b) return a.entity.id < b.entity.id end)
                local ents = {}
                for _, h in ipairs(list) do ents[#ents + 1] = h.entity end
                return { ambiguous = true, entities = ents, matched = cand }
            end
            return { entity = best.entity, form = best.form, matched = cand }
        end
    end
    return nil
end

return Matcher
