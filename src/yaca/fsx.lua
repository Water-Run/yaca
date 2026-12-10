--[[
Author: WaterRun
Date: 2026-12-10
File: fsx.lua
Description: File system conveniences over yaca.native: recursive directory creation, text reads with encoding repair and cooperative recursive walks for search.
]]

local native = require("yaca.native")
local util = require("yaca.util")

local M = {}

-- Directories that searches and listings skip because they are large and rarely relevant.
M.SKIP_DIRECTORIES = {
    [".git"] = true, [".svn"] = true, [".hg"] = true, ["node_modules"] = true,
    ["__yaca__"] = true, ["__pycache__"] = true, [".venv"] = true,
}

-- Order directory entries by name, ignoring case, so listings are stable.
--@param left table First directory entry.
--@param right table Second directory entry.
--@return boolean True when left sorts before right.
function M.by_name(left, right)
    return left.name:lower() < right.name:lower()
end

-- Create a directory and any missing parents.
--@param path string Absolute directory path.
--@return boolean|nil True on success, nil on failure.
--@return string|nil Error message on failure.
--@effect Creates directories.
function M.mkdirs(path)
    path = util.normalize(path)
    local existing = native.fs_stat(path)
    if existing then
        if existing.dir then return true end
        return nil, "not a directory: " .. path
    end
    local parent = util.dirname(path)
    if parent ~= path then
        local ok, err = M.mkdirs(parent)
        if not ok then return nil, err end
    end
    return native.fs_mkdir(path)
end

-- Tell whether a path exists.
--@param path string Absolute path.
--@return table|nil Stat table (dir, reparse, size, mtime) when it exists and is accessible.
function M.stat(path)
    return (native.fs_stat(path))
end

-- Read a file as UTF-8 text, converting legacy ANSI text when it is not valid UTF-8.
--@param path string Absolute file path.
--@param limit integer|nil Maximum number of bytes to read.
--@return string|nil Text with LF line ends, or nil on failure.
--@return boolean|string Truncated flag on success, error message on failure.
--@return boolean|nil True when the file looks binary.
function M.read_text(path, limit)
    local bytes, truncated = native.fs_read(path, limit)
    if not bytes then return nil, truncated end
    if bytes:find("\0", 1, true) then return "", truncated, true end
    bytes = bytes:gsub("^\239\187\191", "")
    local valid, invalid = utf8.len(bytes)
    if not valid and truncated and #bytes - invalid < 3 then
        -- Preserve a valid prefix if the read stopped partway through its next character.
        local lead = bytes:byte(invalid)
        local width
        if lead >= 0xC2 and lead <= 0xDF then width = 2
        elseif lead >= 0xE0 and lead <= 0xEF then width = 3
        elseif lead >= 0xF0 and lead <= 0xF4 then width = 4 end
        if width and #bytes - invalid + 1 < width and not bytes:find("[^\128-\191]", invalid + 1) then
            bytes = bytes:sub(1, invalid - 1)
            valid = true
        end
    end
    if not valid then
        local decoded = native.text_decode(bytes, "ansi")
        bytes = utf8.len(decoded) and decoded or util.valid_utf8(bytes)
    end
    return util.lf(bytes), truncated, false
end

-- Walk readable directories depth-first, skipping configured directory names and reparse points.
--@param root string Absolute directory to start from.
--@param visit function Called as visit(path, entry); returning false stops the walk.
--@param yield function|nil Called every few hundred entries so long walks keep the UI responsive.
--@return integer Number of files visited.
--@effect Reads directories; may yield the running coroutine through the supplied function.
function M.walk(root, visit, yield)
    local stack, count, seen = { util.normalize(root) }, 0, 0
    while #stack > 0 do
        local directory = table.remove(stack)
        local entries = native.fs_list(directory) or {}
        table.sort(entries, M.by_name)
        for index = #entries, 1, -1 do
            local entry = entries[index]
            local path = util.join(directory, entry.name)
            seen = seen + 1
            if yield and seen % 300 == 0 then yield() end
            if not entry.reparse then
                if entry.dir then
                    if not M.SKIP_DIRECTORIES[entry.name] then stack[#stack + 1] = path end
                else
                    count = count + 1
                    if visit(path, entry) == false then return count end
                end
            end
        end
    end
    return count
end

return M
