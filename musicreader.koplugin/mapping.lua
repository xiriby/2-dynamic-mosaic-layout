--[[--
Parses the per-book chapter-music mapping file.

Mapping files live in the device Music folder and are named:
    <Book Name>.music.txt

Supported keys:
    1 = tracks/intro.mp3
    2 = tracks/calm.mp3
    Chapter Three = tracks/mystery.mp3

Numeric keys address the 1-based KOReader ToC entry index. Text keys address
an exact ToC title (ignoring leading/trailing whitespace and letter case).
Relative audio paths are resolved relative to the Music folder containing the mapping file.
--]]--

local logger = require("logger")

local M = {}

local function trim(s)
    return (s and s:match("^%s*(.-)%s*$")) or ""
end

local function normalizeTitle(s)
    s = trim(s)
    if s == "" then return nil end
    return s:lower()
end

local function deviceMusicDir()
    -- BOOX/Android shared storage normally exposes Music here.  Keep a few
    -- common Android aliases so the plugin remains portable across devices.
    local candidates = {
        "/storage/emulated/0/Music/",
        "/sdcard/Music/",
        "/mnt/sdcard/Music/",
    }

    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok_lfs and lfs and lfs.attributes then
        for _, dir in ipairs(candidates) do
            local attr = lfs.attributes(dir)
            if attr and attr.mode == "directory" then
                return dir
            end
        end
    end

    -- The user's target device is Android/BOOX; return the canonical shared
    -- storage path even if directory probing is unavailable.  This also makes
    -- the expected location explicit in logs instead of silently falling back
    -- beside the book.
    return candidates[1]
end

function M.mappingPathForBook(book_path)
    if not book_path then return nil end
    local base = book_path:match("([^/]+)$") or book_path
    local stem = base:match("^(.*)%.[^.]+$") or base
    return deviceMusicDir() .. stem .. ".music.txt"
end

local function resolveTrackPath(track, mapping_dir)
    track = trim(track)
    if track == "" then return nil end

    -- Allow a quoted path so users can write:
    -- 1 = "tracks/My Theme.mp3"
    if #track >= 2 then
        local first = track:sub(1, 1)
        local last = track:sub(-1)
        if (first == '"' and last == '"') or (first == "'" and last == "'") then
            track = track:sub(2, -2)
        end
    end

    -- Absolute Unix/Android path, or content/file URI.
    if track:match("^/") or track:match("^[%a][%w+.-]*://") then
        return track
    end
    return mapping_dir .. track
end

-- Returns:
-- {
--   by_index = { [1] = "/abs/track.mp3" },
--   by_title = { ["chapter one"] = "/abs/track.mp3" },
--   source_path = "/path/Book.music.txt",
--   count = N,
-- }
-- or nil when the file does not exist / contains no valid entries.
function M.load(mapping_path)
    if not mapping_path then return nil end
    local f = io.open(mapping_path, "r")
    if not f then
        logger.info("musicreader: no mapping file at", mapping_path)
        return nil
    end

    local dir = mapping_path:match("^(.*/)[^/]+$") or ""
    local result = {
        by_index = {},
        by_title = {},
        source_path = mapping_path,
        count = 0,
    }

    local line_no = 0
    for line in f:lines() do
        line_no = line_no + 1
        -- Some Windows/editor configurations write a UTF-8 BOM. Without
        -- stripping it, the first numeric key becomes a text key ("\239...").
        if line_no == 1 then
            line = line:gsub("^\239\187\191", "")
        end
        local trimmed = trim(line)
        if trimmed ~= "" and not trimmed:match("^[#;]") then
            local key, track = trimmed:match("^(.-)%s*=%s*(.+)$")
            key = trim(key)
            local path = resolveTrackPath(track, dir)
            if key ~= "" and path then
                local index = tonumber(key)
                if index and index >= 1 and index == math.floor(index) then
                    result.by_index[index] = path
                    result.count = result.count + 1
                else
                    local title_key = normalizeTitle(key)
                    if title_key then
                        result.by_title[title_key] = path
                        result.count = result.count + 1
                    end
                end
            else
                logger.warn("musicreader: ignoring malformed mapping line",
                    mapping_path, "line", line_no, ":", line)
            end
        end
    end
    f:close()

    if result.count == 0 then
        logger.info("musicreader: mapping file had no valid entries:", mapping_path)
        return nil
    end

    logger.info("musicreader: loaded", result.count,
        "chapter music entries from", mapping_path)
    return result
end

function M.trackForChapter(map, chapter_index, chapter_title)
    if not map then return nil end

    if chapter_index and map.by_index then
        local by_index = map.by_index[chapter_index]
        if by_index then return by_index end
    end

    local title_key = normalizeTitle(chapter_title)
    if title_key and map.by_title then
        return map.by_title[title_key]
    end

    return nil
end

return M
