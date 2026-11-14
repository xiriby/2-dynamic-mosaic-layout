--[[--
EPUB reading/writing for the dialogue font plugin, built on KOReader's
ffi/archiver (libarchive).  Runs inside a Trapper subprocess, so it must not
touch the UI or KOReader settings.

@module dialoguefont.epub_io
--]]

local Engine = require("dialogue_engine")

local EpubIO = {}

local STORE_EXT = { jpg = true, jpeg = true, png = true, gif = true, webp = true, mp3 = true, mp4 = true, m4a = true,
                    ogg = true, woff = true, woff2 = true }

local function file_exists(p)
    local f = io.open(p, "rb")
    if f then f:close() return true end
    return false
end

--- Build a marked copy of `path` at `path .. ".dlgf-tmp"` and verify it.
-- @return table {ok=true, tmp=..., segments=..., spans=..., documents=..., convention=..., rejected=..., ambiguous=...}
--         or {ok=false, err=...}
function EpubIO.makeMarkedCopy(path, archiver)
    local Archiver = archiver or require("ffi/archiver")
    local reader = Archiver.Reader:new()
    if not reader:open(path) then
        return { ok = false, err = "cannot open the EPUB archive" }
    end
    local order, size, present = {}, {}, {}
    for entry in reader:iterate() do
        if entry.mode == "file" then
            order[#order + 1] = entry.path
            size[entry.path] = entry.size
            present[entry.path] = true
        end
    end
    local cache = {}
    local function read(p)
        if not present[p] then return nil end
        if cache[p] == nil then cache[p] = reader:extractToMemory(p) or false end
        return cache[p] or nil
    end

    local res, err = Engine.process_book(read)
    if not res then
        reader:close()
        return { ok = false, err = err }
    end

    local tmp = path .. ".dlgf-tmp"
    os.remove(tmp)
    local writer = Archiver.Writer:new{}
    if not writer:open(tmp, "epub") then
        reader:close()
        return { ok = false, err = "cannot create temporary file next to the book (is the folder writable?)" }
    end
    local function fail(msg)
        writer:close()
        reader:close()
        os.remove(tmp)
        return { ok = false, err = msg }
    end
    writer:setZipCompression("store")
    if not writer:addFileFromMemory("mimetype", "application/epub+zip") then return fail("write error (mimetype)") end
    local written = 1
    for _, p in ipairs(order) do
        if p ~= "mimetype" then
            local data = res.modified[p]
            if not data then
                data = cache[p]
                if not data then data = reader:extractToMemory(p) end
            end
            if not data then return fail("cannot read " .. p) end
            local ext = (p:lower():match("%.(%w+)$")) or ""
            writer:setZipCompression(STORE_EXT[ext] and "store" or "deflate")
            if not writer:addFileFromMemory(p, data) then return fail("write error (" .. p .. ")") end
            written = written + 1
        end
    end
    writer:close()
    reader:close()

    -- Independent verification of the written package
    local check = Archiver.Reader:new()
    if not check:open(tmp) then os.remove(tmp) return { ok = false, err = "verification: cannot reopen output" } end
    local seen, first = 0, nil
    local seen_paths = {}
    for entry in check:iterate() do
        if entry.mode == "file" then
            first = first or entry.path
            seen = seen + 1
            seen_paths[entry.path] = true
            local p = entry.path
            if res.modified[p] then
                local data = check:extractToMemory(p)
                if not data or Engine.strip(data) ~= cache[p] then
                    check:close() os.remove(tmp)
                    return { ok = false, err = "verification failed: text of " .. p .. " differs" }
                end
            elseif p ~= "mimetype" and entry.size ~= size[p] then
                check:close() os.remove(tmp)
                return { ok = false, err = "verification failed: size of " .. p .. " differs" }
            end
        end
    end
    check:close()
    if first ~= "mimetype" then os.remove(tmp) return { ok = false, err = "verification failed: mimetype not first" } end
    for _, p in ipairs(order) do
        if not seen_paths[p] then os.remove(tmp) return { ok = false, err = "verification failed: missing " .. p } end
    end
    if not file_exists(tmp) then return { ok = false, err = "output vanished" } end
    local st = res.stats
    return { ok = true, tmp = tmp, segments = st.segments, spans = st.spans, documents = res.documents,
             convention = res.convention, rejected = st.rejected, ambiguous = st.ambiguous,
             engine = Engine.VERSION }
end

--- True if the EPUB was processed by the desktop pipeline (has its dialogue-font.css).
function EpubIO.hasPipelineMarkup(path, archiver)
    local Archiver = archiver or require("ffi/archiver")
    local reader = Archiver.Reader:new()
    if not reader:open(path) then return false end
    local found = false
    for entry in reader:iterate() do
        if entry.path:match("dialogue%-fonts/dialogue%-font%.css$") then found = true break end
    end
    reader:close()
    return found
end

return EpubIO
