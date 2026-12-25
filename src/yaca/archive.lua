--[[
Author: WaterRun
Date: 2026-12-25
File: archive.lua
Description: Bounded ZIP directory reader and extraction into a new sibling staging directory. Checks member names, local headers, attributes and checksums before publication.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local text = require("yaca.text")
local M = { input = 64 * 1024 * 1024, member = 32 * 1024 * 1024, total = 256 * 1024 * 1024, count = 4096 }

-- Validate a single Windows component before it can be appended to the destination.
--@param part string UTF-8 file or directory name without separators.
--@return boolean False for device paths, traversal, alternate streams and names altered by Windows.
local function normal(part)
    if part == "" or #part > 255 or part:find('[%c<>:"/\\|?*]') or part:find("[. ]$") then return false end
    local stem = part:match("^[^.]*"):upper():gsub(" +$", "")
    return not (stem == "NUL" or stem == "AUX" or stem == "PRN" or stem == "CON" or stem == "CONIN$"
        or stem == "CONOUT$" or stem == "CLOCK$" or stem:match("^COM%d$") or stem:match("^LPT%d$") or
        stem:match("^COM\194[\185\178\179]$") or stem:match("^LPT\194[\185\178\179]$"))
end

-- Resolve a stored UTF-8 or legacy name without guessing through lossy conversions.
--@param raw string Central-directory name bytes.
--@param flags integer General-purpose ZIP flags.
--@param legacy string|nil Optional GBK, Big5 or ANSI override for unmarked entries.
--@return string|nil Safe normalized relative path.
--@return boolean|nil True for a directory entry.
function M.name(raw, flags, legacy)
    local path
    if flags & 0x800 ~= 0 then
        if utf8.len(raw) then path = raw end
    elseif legacy then path = text.decode(raw, legacy)
    elseif utf8.len(raw) then path = raw
    else path = text.decode(raw, "GBK") or text.decode(raw, "ANSI") end
    if not path then return nil end
    path = path:gsub("\\", "/")
    local dir = path:sub(-1) == "/"
    if dir then path = path:sub(1, -2) end
    local depth = 0
    for part in (path .. "/"):gmatch("(.-)/") do
        depth = depth + 1
        if depth > 32 or not normal(part) then return nil end
    end
    return (path:gsub("/", "\\")), dir
end

-- Record one validated archive path and reject case-insensitive duplicate or file/directory collisions.
--@param seen table Map of lower-case entry paths to "file" or "dir".
--@param path string Normalized Windows relative path.
--@param directory boolean True for a directory entry.
--@return boolean True when the entry does not collide with prior entries or their ancestor directories.
--@effect Updates seen with path and all implied ancestor directories.
local function reserve_path(seen, path, directory)
    local key = path:lower()
    if seen[key] then return false end
    local prefix = ""
    for part in path:gmatch("([^\\]+)\\") do
        prefix = prefix == "" and part:lower() or (prefix .. "\\" .. part:lower())
        if seen[prefix] == "file" then return false end
        seen[prefix] = "dir"
    end
    seen[key] = directory and "dir" or "file"
    return true
end

-- Inspect the same immutable snapshot using the built-in RAR, Cabinet and tar readers.
--@param bytes string Complete compressed input bounded by the caller.
--@return table|nil Validated listing and original bytes for a separate extraction pass.
--@return string|nil Error key on invalid or unsupported input.
--@effect Opens and closes a memory-only native reader, without invoking external programs.
local function inspect_stream(bytes)
    local stream <close> = native.archive_open(bytes)
    if not stream then return nil, "zip_unsupported" end
    local rows, seen, total = {}, {}, 0
    while true do
        local raw, directory, size = native.archive_next(stream)
        if not raw then
            if directory then return nil, directory end
            break
        end
        if #rows >= M.count or total + size > M.total then return nil, "zip_limit" end
        local relative = raw:gsub("^%./", "")
        local path = M.name(relative, 0x800)
        local root = relative == "" and directory
        if not root and (not path or not reserve_path(seen, path, directory)) then return nil, "zip_path" end
        rows[#rows + 1] = { path = root and "." or path, source = raw, directory = directory, size = size }
        total = total + size
    end
    return { bytes = bytes, entries = rows, total = total, streamed = true }
end

-- Parse an ordinary single-volume central directory and match every entry with its local header.
--@param bytes string Complete archive snapshot.
--@param legacy string|nil Encoding override for unmarked names.
--@return table|nil Snapshot, ordered entries and total uncompressed byte count.
--@return string|nil Short localized error key without the untrusted entry name.
function M.inspect(bytes, legacy)
    if #bytes > M.input then return nil, "zip_limit" end
    local head4 = bytes:sub(1, 4)
    if head4 ~= "PK\3\4" and head4 ~= "PK\5\6" and head4 ~= "PK\7\8" then return inspect_stream(bytes) end
    local at = math.max(1, #bytes - 65557 + 1)
    while true do
        at = bytes:find("PK\5\6", at, true)
        if not at or at + 21 > #bytes then return nil, "zip_bad" end
        if at + 21 + string.unpack("<I2", bytes, at + 20) == #bytes then break end
        at = at + 1
    end
    local disk, start, local_count, count, length, offset = string.unpack("<I2I2I2I2I4I4", bytes, at + 4)
    if disk ~= 0 or start ~= 0 or local_count ~= count or count == 65535 then return nil, "zip_unsupported" end
    if count > M.count then return nil, "zip_limit" end
    if offset + length + 1 ~= at then return nil, "zip_bad" end
    local rows, names, sum, cursor = {}, {}, 0, offset + 1
    for i = 1, count do
        if cursor + 46 > at or bytes:sub(cursor, cursor + 3) ~= "PK\1\2" then return nil, "zip_bad" end
        local flags, method = string.unpack("<I2I2", bytes, cursor + 8)
        local crc, compressed, plain, n, extra, comment, volume = string.unpack("<I4I4I4I2I2I2I2", bytes, cursor + 16)
        local attr, pos = string.unpack("<I4I4", bytes, cursor + 38)
        local kind = attr >> 28
        if volume ~= 0 or flags & ~0x80e ~= 0 or (method ~= 0 and method ~= 8) then return nil, "zip_unsupported" end
        if attr & 0x400 ~= 0 or kind ~= 0 and kind ~= 4 and kind ~= 8 then return nil, "zip_path" end
        if plain > M.member or plain + sum > M.total or n > 1024 then return nil, "zip_limit" end
        local raw = bytes:sub(cursor + 46, cursor + 45 + n)
        cursor = cursor + 46 + n + extra + comment
        if cursor > at or pos + 30 > offset or bytes:sub(pos + 1, pos + 4) ~= "PK\3\4" then return nil, "zip_bad" end
        local local_flags, local_method = string.unpack("<I2I2", bytes, pos + 7)
        local name_size, padding = string.unpack("<I2I2", bytes, pos + 27)
        local data = pos + 31 + name_size + padding
        if name_size ~= n or local_flags ~= flags or local_method ~= method or data - 1 + compressed > offset or
            bytes:sub(pos + 31, pos + 30 + n) ~= raw then return nil, "zip_bad" end
        local path, directory = M.name(raw, flags, legacy)
        if not path or directory and plain ~= 0 or not reserve_path(names, path, directory) then return nil, "zip_path" end
        rows[i] = { path = path, directory = directory, size = plain, offset = data,
            stored = compressed, method = method, crc = crc }
        sum = sum + plain
    end
    if cursor ~= at then return nil, "zip_bad" end
    return { bytes = bytes, entries = rows, total = sum }
end

-- Extract a verified snapshot to a new local folder without updating any existing target.
--@param archive table Immutable result from inspect.
--@param destination string Requested full path below an existing local parent.
--@param progress function|nil Callback with completed count, returning false to cancel between entries.
--@return boolean|nil True only after the whole staging tree has been renamed.
--@return string|nil Diagnostic key on failure.
--@return string|nil Staging path retained when cleanup detects external changes.
--@effect Creates one new tree. Failure cleanup touches only entries created in this invocation.
function M.extract(archive, destination, progress)
    local parent = util.dirname(destination)
    if not destination:match("^%a:\\") or not normal(util.basename(destination)) or
        util.canonical(destination) ~= destination or parent == destination then return nil, "zip_folder" end
    if native.fs_stat(destination) then return nil, "zip_exists" end
    local ancestor = parent
    while true do
        local info = native.fs_stat(ancestor)
        if not info or info.reparse or not info.dir then return nil, "zip_folder" end
        local above = util.dirname(ancestor)
        if above == ancestor then break end
        ancestor = above
    end
    local root = util.join(parent, "yaca-unzip-" .. util.hex(native.random_bytes(8)))
    if not native.fs_mkdir(root, true) then return nil, "zip_folder" end
    local created, dirs, counts, dir_paths = {}, {}, {}, {}
    -- Record the identity once, before allowing progress callbacks to run.
    --@param path string Newly created directory in the staging tree.
    --@return boolean Whether its identity could be recorded.
    --@effect Records ownership even when metadata cannot be read, so cleanup fails closed.
    local function remember(path)
        local key = path:lower()
        local identity = native.fs_identity(path)
        created[#created + 1] = { path = path, selection = identity }
        dirs[key] = identity
        dir_paths[key] = path
        counts[key] = 0
        if key ~= root:lower() then
            local above = util.dirname(path):lower()
            counts[above] = counts[above] + 1
        end
        return identity ~= nil
    end
    if not remember(root) then return nil, "zip_folder", root end

    -- Require the directory created by this extraction, including its volume and creation time.
    --@param path string Staging directory already in the journal.
    --@return boolean True only for the same ordinary directory.
    local function intact(path)
        local key = path:lower()
        local entry = dirs[key] and native.fs_stat(dir_paths[key] or path)
        return not not (entry and entry.dir and not entry.reparse and native.fs_identity(dir_paths[key] or path) == dirs[key])
    end

    -- Create each new component exactly once and refuse substituted parents.
    --@param path string Staging directory to verify or create.
    --@return boolean True after establishing ownership.
    --@effect Creates a missing component and records its identity.
    local function ensure(path)
        local key = path:lower()
        if dirs[key] then return intact(path) end
        return not not (native.fs_mkdir(path, true) and remember(path))
    end

    -- Extract and verify each member before publishing the completed tree.
    --@param none Captures the input archive, journal and progress callback.
    --@return boolean|nil True on publication.
    --@return string|nil Diagnostic key for failure or cancellation.
    --@effect Writes members exclusively and renames the complete directory on success.
    --@error Propagates reader errors to the outer rollback.
    local function unpack_all()
        local stream <close> = archive.streamed and native.archive_open(archive.bytes) or nil
        if archive.streamed and not stream then return nil, "zip_bad" end
        for i, item in ipairs(archive.entries) do
            if progress and not progress(i - 1) then return nil, "zip_cancel" end
            local raw
            if stream then
                local file, directory, size, contents = native.archive_next(stream, true)
                if file ~= item.source or directory ~= item.directory or size ~= item.size then return nil, "zip_bad" end
                raw = contents
            else
                local bytes = archive.bytes:sub(item.offset, item.offset + item.stored - 1)
                raw = native.zip_member(bytes, item.size, item.crc, item.method)
            end
            if not raw then return nil, "zip_bad" end
            local path = root
            if not ensure(path) then return nil, "zip_path" end
            for part in item.path:gmatch("([^\\]+)\\") do
                path = util.join(path, part)
                if not ensure(path) then return nil, "zip_path" end
            end
            path = util.join(root, item.path)
            if item.directory and item.path == "." then
                -- Conventional tar root, already created exclusively by this transaction.
            elseif item.directory then
                if not ensure(path) then return nil, "zip_path" end
            else
                local written, identity = native.fs_write(path, raw, true, true)
                if not written then return nil, "zip_folder" end
                local entry = native.fs_stat(path)
                local record = { path = path, digest = native.sha256(raw) }
                created[#created + 1] = record
                local above = util.dirname(path):lower()
                counts[above] = counts[above] + 1
                if not entry or not identity or entry.reparse or entry.dir then return nil, "zip_folder" end
                record.selection = identity .. entry.stamp
            end
        end
        if stream then
            local more, why = native.archive_next(stream)
            if more or why then return nil, "zip_bad" end
        end
        for _, record in ipairs(created) do
            if record.digest then
                if not native.fs_check_revision(record.path, record.digest, record.selection) then return nil, "zip_folder" end
            elseif not intact(record.path) then return nil, "zip_folder" end
        end
        -- Every expected name was verified above. An extra child makes the staged tree foreign.
        for key, count in pairs(counts) do
            local dir = dir_paths[key]
            local entries = intact(dir) and native.fs_list(dir)
            if not entries or #entries ~= count then return nil, "zip_folder" end
        end
        if not native.fs_rename(root, destination) then return nil, "zip_folder" end
        return true
    end
    local safe, ok, issue = pcall(unpack_all)
    if safe and ok then return true end
    local kept
    for i = #created, 1, -1 do
        local record = created[i]
        local directory = util.dirname(record.path)
        while directory ~= parent and intact(directory) do directory = util.dirname(directory) end
        if directory ~= parent or not record.selection or
            not native.fs_discard_copy(record.path, record.selection, record.digest) then kept = root end
    end
    return nil, issue or "zip_folder", kept
end

return M
