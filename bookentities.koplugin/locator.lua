--[[ Finds the entities file of a book inside the "Books Dictionaries" folder.

Matching order:
1. Exact/case-insensitive basename match.
2. Canonical basename match, tolerant of whitespace, Unicode dash/quote
   variants, zero-width characters and percent-encoded path characters.
3. Unique metadata-title match.

Returns:
    path | nil, match_kind | nil, matched_filename | nil
]]

local Locator = {}
local SUFFIX = ".entities.json"
local CHUNK = 4096
local DOUBLE_EXT = {
    kepub = true, fb2 = true, epub = true, mobi = true,
    azw3 = true, html = true,
}

local function percentDecode(s)
    if type(s) ~= "string" then return s end
    return (s:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

local function canonical(s)
    s = percentDecode(s or "")

    -- BOM / invisible format chars.
    s = s:gsub("\239\187\191", "")
    s = s:gsub("\226\128\139", "")
    s = s:gsub("\226\128\140", "")
    s = s:gsub("\226\128\141", "")
    s = s:gsub("\226\129\160", "")

    -- NBSP.
    s = s:gsub("\194\160", " ")

    -- Dash variants.
    s = s:gsub("–", "-")
         :gsub("—", "-")
         :gsub("−", "-")
         :gsub("‐", "-")
         :gsub("‑", "-")

    -- Quote variants.
    s = s:gsub("’", "'")
         :gsub("‘", "'")
         :gsub("“", '"')
         :gsub("”", '"')

    s = s:lower():gsub("%s+", " ")
    s = s:gsub("%s*%-%s*", " - ")
    s = s:gsub("%s+", " ")
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function basename(path)
    path = percentDecode(path or "")
    return path:match("([^/\\]+)$") or path
end

function Locator.stems(path)
    local name = basename(path)
    local s1 = name:gsub("%.[^.]*$", "")
    local stems = { s1 }
    local base, ext = s1:match("^(.+)%.(%w+)$")
    if base and DOUBLE_EXT[ext:lower()] then
        table.insert(stems, base)
    end
    return stems
end

function Locator.peekFile(path, open_fn)
    local f = (open_fn or io.open)(path, "rb")
    if not f then return nil end
    local size = f:seek("end") or 0
    f:seek("set", 0)
    if size <= 2 * CHUNK then
        local all = f:read("*a") or ""
        f:close()
        return all
    end
    local head = f:read(CHUNK) or ""
    f:seek("set", size - CHUNK)
    local tail = f:read(CHUNK) or ""
    f:close()
    return head .. "\n" .. tail
end

function Locator.extractTitle(chunk)
    local _, e = chunk:find('"title"%s*:%s*"')
    if not e then return nil end
    local out, i = {}, e + 1
    while i <= #chunk do
        local c = chunk:sub(i, i)
        if c == "\\" then
            out[#out + 1] = chunk:sub(i + 1, i + 1)
            i = i + 2
        elseif c == '"' then
            return table.concat(out)
        else
            out[#out + 1] = c
            i = i + 1
        end
    end
    return nil
end

local function stripEntitySuffix(name)
    if name:lower():sub(-#SUFFIX) ~= SUFFIX then return nil end
    return name:sub(1, #name - #SUFFIX)
end

function Locator.find(dir, book_path, book_title, fs)
    local names = fs.list(dir)
    if not names then return nil end
    table.sort(names)

    local exact_wanted = {}
    local canonical_wanted = {}
    for _, stem in ipairs(Locator.stems(book_path)) do
        exact_wanted[stem:lower() .. SUFFIX] = true
        canonical_wanted[canonical(stem)] = true
    end

    local candidates = {}

    -- 1. Strict filename equality.
    for _, name in ipairs(names) do
        local stem = stripEntitySuffix(name)
        if stem then
            if exact_wanted[name:lower()] then
                return dir .. "/" .. name, "filename-exact", name
            end
            candidates[#candidates + 1] = { name = name, stem = stem }
        end
    end

    -- 2. Canonical filename equality.
    local canonical_matches = {}
    for _, c in ipairs(candidates) do
        if canonical_wanted[canonical(c.stem)] then
            canonical_matches[#canonical_matches + 1] = c.name
        end
    end
    if #canonical_matches == 1 then
        local name = canonical_matches[1]
        return dir .. "/" .. name, "filename-canonical", name
    end

    -- 3. Metadata title.
    if book_title and book_title ~= "" then
        local wanted_title = canonical(book_title)
        local title_matches = {}
        for _, c in ipairs(candidates) do
            local chunk = fs.peek(dir .. "/" .. c.name)
            local t = chunk and Locator.extractTitle(chunk)
            if t and canonical(t) == wanted_title then
                title_matches[#title_matches + 1] = c.name
            end
        end
        if #title_matches == 1 then
            local name = title_matches[1]
            return dir .. "/" .. name, "metadata-title", name
        end
    end

    return nil
end

Locator.canonical = canonical

return Locator
