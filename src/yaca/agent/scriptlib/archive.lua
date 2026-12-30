--[[
Author: WaterRun
Date: 2026-12-29
File: archive.lua
Description: The lua tool's archive module: lists and reads members of ZIP, RAR, RAR5, TAR (plain or gzip), CAB and ISO 9660 archives and single .gz files by streaming from disk, and writes ZIP files from workspace files with UTF-8 names.
]]

local native = require("yaca.native")
local util = require("yaca.util")

local M = {}

local MEMBER_LIMIT, ZIP_LIMIT = 33554432, 268435456

-- Normalize a member name for comparison.
--@param name string Member path.
--@return string Lower-case path with forward slashes and no leading "./" or "/".
local function key(name)
    return (name:gsub("\\", "/"):gsub("^%./", ""):gsub("^/+", ""):lower())
end

-- List the names outside ASCII that a ZIP file stores without saying that they are UTF-8.
--@param path string Absolute path of the archive.
--@return table Set of names as bytes. Empty without such names, and for a file with a ZIP64 or damaged directory.
--@effect Reads the directory at the end of the file.
local function unmarked(path)
    local names, info = {}, native.fs_stat(path)
    local first = math.max(0, (info and info.size or 0) - 65557)
    local tail = native.fs_read_at(path, first, 65557) or ""
    local at = tail:match(".*()PK\5\6")
    local length = at and #tail >= at + 21 and ("<I4"):unpack(tail, at + 12) or 0
    local start = first + (at or 1) - 1 - length
    if length == 0 or length > 16777216 or start < 0 then return names end
    local directory, position = native.fs_read_at(path, start, length) or "", 1
    while directory:sub(position, position + 3) == "PK\1\2" and #directory >= position + 45 do
        local flags = ("<I2"):unpack(directory, position + 8)
        local size, extra, comment = ("<I2I2I2"):unpack(directory, position + 28)
        local name = directory:sub(position + 46, position + 45 + size)
        if flags & 0x800 == 0 and name:find("[\128-\255]") then names[name] = true end
        position = position + 46 + size + extra + comment
    end
    return names
end

-- Turn a character of Latin-1 back into its byte.
--@param letter string Character in UTF-8.
--@return string One byte.
local function byte_of(letter) return string.char(utf8.codepoint(letter)) end

-- Give the name of a member as it was meant.
--@param name string Name from the native reader, in which every byte of an unmarked ZIP name is one character.
--@param format string Format name.
--@param known table Keeps the unmarked names of the archive between calls.
--@param path string Absolute path of the archive.
--@return string Name in UTF-8.
--@effect Reads the ZIP directory at the first name in doubt.
local function title(name, format, known, path)
    if not format:find("^ZIP") or not name:find("[\194\195]") or name:find("[\196-\244]") then return name end
    known.names = known.names or unmarked(path)
    local bytes = name:gsub(utf8.charpattern, byte_of)
    return known.names[bytes] and native.text_name(bytes) or name
end

-- Order directory entries by name without regard to case.
--@param a table First entry.
--@param b table Second entry.
--@return boolean True when a sorts first.
local function by_name(a, b)
    return a.name:lower() < b.name:lower()
end

-- Convert seconds since 1970 to MS-DOS date and time fields in local time.
--@param seconds integer|nil Modification time.
--@return integer DOS time.
--@return integer DOS date.
local function dos_stamp(seconds)
    local t = os.date("*t", seconds or os.time())
    if t.year < 1980 then return 0, 33 end
    return (t.hour << 11) | (t.min << 5) | (t.sec // 2), ((t.year - 1980) << 9) | (t.month << 5) | t.day
end

-- Create the module bound to one workspace.
--@param resolve function Maps a relative or absolute path to an absolute path in the workspace.
--@return table Module with list, read and zip.
function M.new(resolve)
    local module = {}

    -- List the members of an archive.
    --@param path string Archive file.
    --@param options table|nil max entries (default 100000).
    --@return table|nil Entries {name, type = "file", "dir", "link" or "other", size, mtime, target}.
    --@return string Format name, or the message when the archive cannot be read.
    --@effect Opens and reads the archive file.
    function module.list(path, options)
        local limit = type(options) == "table" and math.tointeger(options.max) or 100000
        path = resolve(path)
        local reader <close>, message = native.script_archive_open(path)
        if not reader then return nil, message end
        local entries, format, known = {}, "", {}
        while #entries < limit do
            local name, kind, size, mtime, name_of_format, target = native.script_archive_next(reader)
            if not name then
                if kind then return nil, kind end
                break
            end
            format = name_of_format
            entries[#entries + 1] = { name = title(name, format, known, path), type = kind, size = size, mtime = mtime, target = target }
        end
        return entries, format
    end

    -- Read one member of an archive into memory.
    --@param path string Archive file.
    --@param name string|nil Member path (case and slash direction ignored); nil reads the only member of a .gz file.
    --@param limit integer|nil Number of bytes wanted from the beginning, at most 256 MiB. Without it a member may have 32 MiB.
    --@return string|nil Member bytes, or the link target for a link.
    --@return boolean|string|nil True when the member goes on after the limit, or the message without bytes.
    --@effect Opens and reads the archive file.
    function module.read(path, name, limit)
        path = resolve(path)
        local reader <close>, message = native.script_archive_open(path)
        if not reader then return nil, message end
        local wanted, known = name and key(name), {}
        while true do
            local member, kind, _, _, format, target = native.script_archive_next(reader)
            if not member then return nil, kind or ("archive: no member named " .. tostring(name)) end
            member = title(member, format, known, path)
            if wanted == nil and format ~= "raw" then
                return nil, "archive: name a member to read from a " .. format .. " archive"
            end
            if wanted == nil or key(member) == wanted then
                if target then return target end
                if kind ~= "file" then return nil, "archive: " .. member .. " is a " .. kind end
                return native.script_archive_data(reader, limit or MEMBER_LIMIT, limit ~= nil)
            end
        end
    end

    -- Collect the files to store, walking directories without entering junctions or links.
    --@param sources table Paths given by the script.
    --@param base string Absolute base directory for entry names.
    --@param skip string Absolute path of the archive being written.
    --@return table Items {path = absolute path, name = entry name, mtime}.
    --@error Raises when a source is missing or a directory cannot be listed.
    local function collect(sources, base, skip)
        local items, prefix = {}, base:lower():gsub("\\+$", "") .. "\\"
        -- Add one file or directory tree.
        --@param absolute string Absolute path.
        --@param info table fs.stat result.
        --@return nil No return value.
        --@effect Appends to items.
        local function add(absolute, info)
            if info.dir then
                if info.reparse then return end
                local entries, message = native.fs_list(absolute)
                if not entries then error("archive.zip: cannot list " .. absolute .. ": " .. tostring(message), 4) end
                table.sort(entries, by_name)
                for _, entry in ipairs(entries) do
                    add(util.join(absolute, entry.name), entry)
                end
            elseif absolute:lower() ~= skip:lower() then
                local name = absolute:lower():sub(1, #prefix) == prefix and absolute:sub(#prefix + 1) or util.basename(absolute)
                items[#items + 1] = { path = absolute, name = name:gsub("\\", "/"), mtime = info.mtime }
                if #items > 65535 then error("archive.zip: more than 65535 files", 4) end
            end
        end
        for _, source in ipairs(sources) do
            local absolute = resolve(source)
            local info, message = native.fs_stat(absolute)
            if not info then error("archive.zip: " .. tostring(message), 3) end
            add(absolute, info)
        end
        return items
    end

    -- Write a ZIP archive from files and directories (recursively). Deflate is used where it saves space.
    --@param output string Archive path to create or replace.
    --@param sources string|table One path or a list of files and directories.
    --@param options table|nil base directory for entry names (default the workspace; files outside it keep
    -- only their names) and level 0..9 (default 6).
    --@return integer|nil Number of files stored, nil on failure.
    --@return integer|string Total uncompressed bytes, or the message on failure.
    --@return integer|nil Archive size in bytes.
    --@effect Reads the sources and writes the archive file.
    --@error Raises for a missing source or more than 65535 files.
    function module.zip(output, sources, options)
        local o = type(options) == "table" and options or {}
        if type(sources) == "string" then sources = { sources } end
        local level = math.tointeger(o.level) or 6
        if level < 0 or level > 9 then error("archive.zip: level must be 0..9", 2) end
        local target = resolve(output)
        local items = collect(sources, resolve(o.base or "."), target)
        local names, parents = {}, {}
        for _, item in ipairs(items) do
            local member = key(item.name)
            local collision = names[member] or parents[member]
            for prefix in member:gmatch("()/") do
                local directory = member:sub(1, prefix - 1)
                collision = collision or names[directory]
                parents[directory] = item.path
            end
            if collision then
                return nil, "archive.zip: conflicting member " .. item.name .. " (" .. collision .. ", " .. item.path .. ")"
            end
            names[member] = item.path
        end
        local parts, central, offset, total = {}, {}, 0, 0
        for _, item in ipairs(items) do
            local data, message = native.fs_read(item.path)
            if not data then return nil, item.path .. ": " .. tostring(message) end
            total = total + #data
            if total > ZIP_LIMIT then return nil, "archive.zip: more than 256 MiB of input" end
            local crc = native.script_digest("crc32", data)
            local stored, method = data, 0
            if level > 0 and #data > 0 then
                local packed = native.script_deflate(data, "raw", level)
                if #packed < #data then stored, method = packed, 8 end
            end
            local time, date = dos_stamp(item.mtime)
            local header = string.pack("<I4I2I2I2I2I2I4I4I4I2I2", 0x04034b50, 20, 0x0800, method, time, date, crc,
                #stored, #data, #item.name, 0)
            parts[#parts + 1] = header .. item.name
            parts[#parts + 1] = stored
            central[#central + 1] = string.pack("<I4I2I2I2I2I2I2I4I4I4I2I2I2I2I2I4I4", 0x02014b50, 20, 20, 0x0800,
                method, time, date, crc, #stored, #data, #item.name, 0, 0, 0, 0, 0x20, offset) .. item.name
            offset = offset + #header + #item.name + #stored
        end
        local directory = table.concat(central)
        parts[#parts + 1] = directory
        parts[#parts + 1] = string.pack("<I4I2I2I2I2I4I4I2", 0x06054b50, 0, 0, #items, #items, #directory, offset, 0)
        local bytes = table.concat(parts)
        local ok, message = native.fs_write(target, bytes)
        if not ok then return nil, message end
        return #items, total, #bytes
    end

    return module
end

return M
