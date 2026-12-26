--[[
Author: WaterRun
Date: 2026-12-26
File: fsx.lua
Description: File system conveniences over yaca.native: recursive directory creation, text reads with encoding repair and cooperative recursive walks for search.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local codec = require("yaca.text")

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

-- Decode a byte string without mistaking a cut UTF-8 suffix for a legacy code page.
--@param bytes string Raw bytes without an initial BOM.
--@param truncated boolean True when a read limit may have split the last character.
--@return string UTF-8 text, using the Windows ANSI code page for legacy files.
local function decode(bytes, truncated)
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
    return bytes
end

-- Read a file as UTF-8 text, converting legacy ANSI text when it is not valid UTF-8.
--@param path string Absolute file path.
--@param limit integer|nil Maximum number of bytes to read.
--@param encoding string|nil Explicit text format for an unsigned full document.
--@return string|nil Text with LF line ends, or nil on failure.
--@return boolean|string Truncated flag on success, error message on failure.
--@return boolean|nil True when the file looks binary.
function M.read_text(path, limit, encoding)
    local bytes, truncated = native.fs_read(path, limit)
    if not bytes then return nil, truncated end
    if not truncated then
        local preferred, err = codec.name(encoding)
        if err then return nil, err end
        local text = codec.decode(bytes, codec.signature(bytes) or preferred)
        if text then return util.lf(text), false, false end
        if preferred or codec.signature(bytes) then return "", false, true end
    end
    if bytes:sub(1, 2) == "\255\254" or bytes:sub(1, 2) == "\254\255" then
        local source = bytes:sub(3)
        if truncated then source = source:sub(1, #source - #source % 2) end
        local decoded = native.text_utf16(source, false, bytes:byte(1) == 254)
        if not decoded and truncated and #source >= 2 then
            decoded = native.text_utf16(source:sub(1, -3), false, bytes:byte(1) == 254)
        end
        if decoded then return util.lf(decoded), truncated, false end
        return "", truncated, true
    end
    if bytes:find("\0", 1, true) then return "", truncated, true end
    bytes = bytes:gsub("^\239\187\191", "")
    return util.lf(decode(bytes, truncated)), truncated, false
end

-- Tell text in an older code page from UTF-8 by one block of a file.
--@param block string Bytes as read, possibly beginning or ending inside a character.
--@param first boolean True for the first block.
--@param last boolean True for the final block.
--@return boolean True when the block cannot be part of a UTF-8 file.
local function foreign(block, first, last)
    local from = first and 1 or #block:match("^[\128-\191]?[\128-\191]?[\128-\191]?") + 1
    local length, at = utf8.len(block, from)
    if length then return false end
    -- A character cut off by the end of the block goes on in the next one.
    return last or #block - at > 2 or not block:find("^[\194-\244][\128-\191]*$", at)
end

-- Visit a page of lines without retaining skipped text or a long unterminated line.
--@param path string Absolute UTF-8 path.
--@param size integer Byte length at the start of the operation; ignore subsequent appends.
--@param offset integer First requested line, starting at one.
--@param visit function Receives the line number and a UTF-8 preview, returning false when full.
--@param checkpoint function Returns false on cancellation and may yield between blocks.
--@param encoding string|nil Optional encoding hint for unsigned logs. A file signature takes precedence.
--@return integer|nil Last accepted or skipped line number; nil on failure.
--@return boolean|string True when more lines remain, false at EOF or an error message on failure.
--@return string|nil Encoding of the file as far as it was read, "ANSI" for unsigned text that is not UTF-8. A page
-- without any special character says nothing about the encoding, so skipped lines and the rest of the block count.
--@return string|nil First line ending found: CRLF, LF or CR; nil for a single line without one.
--@effect Reads a single file handle in bounded blocks and closes it on every exit.
--@error Propagates callback failures after closing the reader.
function M.read_lines(path, size, offset, visit, checkpoint, encoding)
    local preferred, unsupported = codec.name(encoding)
    if unsupported then return nil, unsupported end
    local file <close>, err = native.fs_open_read(path)
    if not file then return nil, err end
    local remaining, number, prefix = size, 0, ""
    local after_cr, pending, carry, wide, failure = false, false, "", false, nil
    local legacy, newline = false, nil
    -- Complete one logical line, keeping its preview in the result only if space remains.
    --@param none Uses the current prefix and line counter.
    --@return boolean True when scanning should continue.
    --@effect Delivers the line, increments the counter and discards its buffered bytes.
    local function finish()
        local next_line = number + 1
        if next_line >= offset then
            local value
            if preferred and not wide then
                local format = preferred == "UTF-8 BOM" and "UTF-8" or preferred
                for bytes = #prefix, math.max(0, #prefix - (#prefix > 2000 and 3 or 0)), -1 do
                    value = codec.decode(prefix:sub(1, bytes), format)
                    if value then break end
                end
                if not value then failure = "Line " .. next_line .. " is not valid " .. format return false end
            else
                value = decode(prefix, #prefix > 2000)
            end
            local text, clipped = util.truncate(value, 2000)
            if not visit(next_line, text .. (clipped and " [...]" or "")) then return false end
        end
        number, prefix, pending = next_line, "", false
        return true
    end
    while remaining > 0 do
        if remaining < size and not checkpoint() then return nil, "cancelled" end
        local block, reason = file:read(math.min(65536, remaining))
        if reason then return nil, util.valid_utf8(reason) end
        if not block or #block == 0 then return nil, "File changed while it was being read." end
        local first = remaining == size
        remaining = remaining - #block
        if first then
            local signed, skip = codec.signature(block)
            preferred = signed or preferred
            wide = preferred == "UTF-16 LE" or preferred == "UTF-16 BE"
            block = block:sub(skip + 1)
        end
        if wide then
            block, carry = carry .. block, ""
            local length = #block - #block % 2
            local big = preferred == "UTF-16 BE"
            if length >= 2 then
                local high = block:byte(big and length - 1 or length)
                if high >= 0xD8 and high <= 0xDB then length = length - 2 end
            end
            carry = block:sub(length + 1)
            if remaining == 0 and carry ~= "" then return nil, "Incomplete " .. preferred .. " character at EOF." end
            block = native.text_utf16(block:sub(1, length), false, big)
            if not block then return nil, "Invalid " .. preferred .. " text." end
        elseif block:find("\0", 1, true) then return nil, "looks like a binary file"
        elseif not preferred then legacy = legacy or foreign(block, first, remaining == 0) end
        local pos = 1
        while pos <= #block do
            if after_cr and block:byte(pos) == 10 then pos = pos + 1 end
            after_cr = false
            if pos > #block then break end
            local stop = block:find("[\r\n]", pos)
            if stop and not newline then
                newline = block:byte(stop) == 10 and "LF" or (stop == #block or block:byte(stop + 1) == 10) and "CRLF" or "CR"
            end
            pending = true
            if number + 1 >= offset and #prefix < 2004 then
                local last = stop and stop - 1 or #block
                prefix = prefix .. block:sub(pos, math.min(last, pos + 2003 - #prefix))
            end
            if not stop then break end
            if not finish() then
                if failure then return nil, failure end
                return number, true, preferred or legacy and "ANSI" or "UTF-8", newline
            end
            after_cr, pos = block:byte(stop) == 13, stop + 1
        end
    end
    if pending or number == 0 then
        if not finish() then
            if failure then return nil, failure end
            return number, true, preferred or legacy and "ANSI" or "UTF-8", newline
        end
    end
    return number, false, preferred or legacy and "ANSI" or "UTF-8", newline
end

-- Walk readable directories depth-first, skipping configured directory names and reparse points.
--@param root string Absolute directory to start from.
--@param visit function Called as visit(path, entry); returning false stops the walk.
--@param yield function|nil Called periodically. Returning false cancels the remaining walk.
--@param excluded string|nil Application-owned data folder omitted from a workspace scan.
--@return integer Number of files visited.
--@return integer Count of directories that could not be enumerated.
--@return table Counts of deliberately omitted directory names, links and private data.
--@effect Reads directories; may yield the running coroutine through the supplied function.
function M.walk(root, visit, yield, excluded)
    local stack, count, seen, skipped = { util.normalize(root) }, 0, 0, 0
    local omitted = {}
    while #stack > 0 do
        local directory = table.remove(stack)
        local entries = native.fs_list(directory)
        if not entries then entries, skipped = {}, skipped + 1 end
        table.sort(entries, M.by_name)
        for index = #entries, 1, -1 do
            local entry = entries[index]
            local path = util.join(directory, entry.name)
            seen = seen + 1
            if yield and seen % 256 == 0 and yield() == false then return count, skipped, omitted end
            local name = entry.name:lower()
            local reason = entry.reparse and "links" or entry.dir and
                ((excluded and util.is_within(path, excluded) and "private data") or (M.SKIP_DIRECTORIES[name] and name))
            if reason then
                omitted[reason] = (omitted[reason] or 0) + 1
            elseif entry.dir then
                stack[#stack + 1] = path
            else
                count = count + 1
                if visit(path, entry) == false then return count, skipped, omitted end
            end
        end
    end
    return count, skipped, omitted
end

return M
