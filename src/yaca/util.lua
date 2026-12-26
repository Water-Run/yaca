--[[
Author: WaterRun
Date: 2026-12-26
File: util.lua
Description: Pure string and Windows path helpers shared by the agent, tools and user interface. No I/O.
]]

local native = require("yaca.native")
local M = {}

-- Normalize a single optional token counter before arithmetic or persistence.
--@param value any Provider counter or decimal XML attribute.
--@return integer|nil Nonnegative portable count, nil when omitted or invalid.
function M.token_count(value)
    local n = math.tointeger(value)
    if n and n >= 0 and n <= 2147483647 then return n end
    return nil
end

-- Measure an interval shorter than one full 32-bit system tick cycle.
--@param start integer First reading of the Windows millisecond counter.
--@param now integer Current reading, possibly after a wrap.
--@return integer Unsigned elapsed milliseconds.
function M.elapsed_ms(start, now)
    return (now - start) & 0xffffffff
end

-- Remove leading and trailing whitespace.
--@param text string Input text.
--@return string Trimmed text.
function M.trim(text)
    local first = text:find("%S")
    if not first then return "" end
    local last = text:find("%s", #text) and text:match("^.*()%S") or #text
    return first == 1 and last == #text and text or text:sub(first, last)
end

-- Normalize CRLF and lone CR line ends to LF.
--@param text string Input text.
--@return string Text with LF line ends only.
function M.lf(text)
    return native.text_lf(text)
end

-- Replace invalid UTF-8 sequences with U+FFFD so text is safe for JSON and the UI.
--@param text string Possibly invalid byte string.
--@return string Valid UTF-8 text.
function M.valid_utf8(text)
    local valid, stop = utf8.len(text)
    if valid then return text end
    local out, position = {}, 1
    while not valid do
        out[#out + 1] = text:sub(position, stop - 1)
        out[#out + 1] = "\239\191\189"
        position = stop + 1
        valid, stop = utf8.len(text, position)
    end
    out[#out + 1] = text:sub(position)
    return table.concat(out)
end

-- Cut text to at most a byte budget without splitting a UTF-8 sequence.
--@param text string Valid UTF-8 text.
--@param limit integer Maximum number of bytes to keep.
--@return string Possibly shortened text.
--@return boolean True when text was shortened.
function M.truncate(text, limit)
    if #text <= limit then return text, false end
    local stop = math.max(0, limit)
    while stop > 0 do
        local byte = text:byte(stop + 1)
        if not byte or byte < 0x80 or byte >= 0xC0 then break end
        stop = stop - 1
    end
    return text:sub(1, stop), true
end

-- Keep the head and tail of long text within the budget, including the omission marker.
--@param text string Valid UTF-8 text.
--@param limit integer Maximum number of bytes to keep in total.
--@return string Shortened text, or just a UTF-8 prefix when the marker would consume the budget.
function M.clip_middle(text, limit)
    if #text <= limit then return text end
    local marker = "\n\n[... %d bytes omitted ...]\n\n"
    local available = limit - #string.format(marker, #text)
    if available <= 0 then return (M.truncate(text, limit)) end
    local head = M.truncate(text, math.floor(available * 0.6))
    local tail_budget = available - #head
    local tail_start = #text - tail_budget + 1
    while tail_start <= #text do
        local byte = text:byte(tail_start)
        if byte < 0x80 or byte >= 0xC0 then break end
        tail_start = tail_start + 1
    end
    return head .. string.format(marker, tail_start - #head - 1) .. text:sub(tail_start)
end

-- Split text into lines without their terminators.
--@param text string Text with LF line ends.
--@return table Array of lines; a trailing newline does not create an extra empty line.
function M.lines(text)
    local result = {}
    for line in (text .. (text:sub(-1) == "\n" and "" or "\n")):gmatch("(.-)\n") do
        result[#result + 1] = line
    end
    return result
end

-- Escape Lua pattern magic characters.
--@param text string Literal text.
--@return string Pattern matching text literally.
function M.escape_pattern(text)
    return (text:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

-- Convert a path to Windows separators and remove a trailing separator (except for drive roots).
--@param path string Windows or mixed path.
--@return string Normalized path.
function M.normalize(path)
    path = path:gsub("/", "\\")
    if #path > 3 then path = path:gsub("\\+$", "") end
    return path
end

-- Tell whether a path is absolute (drive or UNC).
--@param path string Path to test.
--@return boolean True for C:\... or \\server\... paths.
function M.is_absolute(path)
    return path:match("^%a:[\\/]") ~= nil or path:match("^[\\/][\\/]") ~= nil
end

-- Join a base directory and a relative path.
--@param base string Absolute directory.
--@param relative string|nil Relative or absolute path; nil retains the base.
--@return string Joined path; an absolute relative argument wins.
function M.join(base, relative)
    if relative == nil or relative == "" or relative == "." then return M.normalize(base) end
    if M.is_absolute(relative) then return M.normalize(relative) end
    base = M.normalize(base)
    if base:sub(-1) ~= "\\" then base = base .. "\\" end
    return M.normalize(base .. relative)
end

-- Resolve "." and ".." components of an absolute path.
--@param path string Absolute path.
--@return string Canonical absolute path.
function M.canonical(path)
    path = M.normalize(path)
    local prefix, rest = path:match("^(%a:)\\?(.*)$")
    if not prefix then prefix, rest = path:match("^(\\\\[^\\]+\\[^\\]+)\\?(.*)$") end
    if not prefix then return path end
    local parts = {}
    for part in rest:gmatch("[^\\]+") do
        if part == ".." then
            if #parts > 0 then parts[#parts] = nil end
        elseif part ~= "." then
            parts[#parts + 1] = part
        end
    end
    return prefix .. "\\" .. table.concat(parts, "\\")
end

-- Strip trailing dots and spaces Windows ignores on path segments when comparing containment.
--@param path string Normalized path.
--@return string Lower-case path with per-segment trailing dots and spaces removed.
local function containment_key(path)
    local normalized = M.normalize(path):lower()
    local prefix, rest = normalized:match("^(%a:\\)(.*)$")
    if not prefix then prefix, rest = normalized:match("^(\\\\[^\\]+\\[^\\]+\\?)(.*)$") end
    if not prefix then return normalized end
    local parts = {}
    for part in rest:gmatch("[^\\]+") do
        local clean = part:gsub("[. ]+$", "")
        if clean ~= "" then parts[#parts + 1] = clean end
    end
    if #parts == 0 then return prefix end
    if prefix:sub(-1) ~= "\\" then prefix = prefix .. "\\" end
    return prefix .. table.concat(parts, "\\")
end

-- Tell whether a path lies inside a directory (case-insensitive, as Windows paths are).
--@param path string Canonical absolute path.
--@param root string Canonical absolute directory.
--@return boolean True when path equals root or is below it.
function M.is_within(path, root)
    local lower_path, lower_root = containment_key(path), containment_key(root)
    if lower_path == lower_root then return true end
    if lower_root:sub(-1) ~= "\\" then lower_root = lower_root .. "\\" end
    return lower_path:sub(1, #lower_root) == lower_root
end

-- Return the directory part of a path.
--@param path string Path.
--@return string Parent directory, or the path itself for a drive root.
function M.dirname(path)
    path = M.normalize(path)
    local parent = path:match("^(.*)\\[^\\]*$")
    if not parent or parent == "" then return path end
    if parent:match("^%a:$") then return parent .. "\\" end
    return parent
end

-- Return the final component of a path.
--@param path string Path.
--@return string File or directory name.
function M.basename(path)
    return M.normalize(path):match("([^\\]+)$") or path
end

-- Convert a shell-style wildcard (* and ?) to an anchored, case-insensitive Lua pattern.
--@param glob string Wildcard such as "*.lua".
--@return string Lua pattern for lower-cased names.
function M.glob_pattern(glob)
    local pattern = M.escape_pattern(glob:lower()):gsub("%%%*", ".*"):gsub("%%%?", ".")
    return "^" .. pattern .. "$"
end

-- Compare a lowercased file name to a lowercased wildcard, counting one scalar per question mark.
--@param name string Valid UTF-8 single-component name.
--@param glob string Literal text with optional star and question-mark wildcards.
--@return boolean True when the whole file name matches.
function M.glob_match(name, glob)
    local at, pattern, fallback, retry = 1, 1
    while at <= #name do
        local byte = glob:byte(pattern)
        if byte == 42 then
            pattern = pattern + 1
            if pattern > #glob then return true end
            fallback, retry = pattern, at
        elseif byte == 63 then
            at, pattern = utf8.offset(name, 2, at) or #name + 1, pattern + 1
        elseif byte == name:byte(at) then
            at, pattern = at + 1, pattern + 1
        elseif fallback then
            retry = utf8.offset(name, 2, retry) or #name + 1
            at, pattern = retry, fallback
        else return false end
    end
    while glob:byte(pattern) == 42 do pattern = pattern + 1 end
    return pattern > #glob
end

-- Format a byte count for people.
--@param bytes integer Size in bytes.
--@return string Size such as "512 B" or "3.4 MB".
function M.format_size(bytes)
    if bytes < 1024 then return bytes .. " B" end
    local units = { "KB", "MB", "GB", "TB" }
    local value, unit = bytes / 1024, 1
    while value >= 1024 and unit < #units do
        value = value / 1024
        unit = unit + 1
    end
    return string.format("%.1f %s", value, units[unit])
end

-- Format one byte as two hexadecimal digits.
--@param byte string One byte.
--@return string Two hexadecimal digits.
local function hex_byte(byte)
    return string.format("%02x", byte:byte())
end

-- Convert bytes to hexadecimal text.
--@param bytes string Raw bytes.
--@return string Lower-case hexadecimal text, two digits per byte.
function M.hex(bytes)
    return (bytes:gsub(".", hex_byte))
end

-- Take the named fields out of a list, for use as the __index of its metatable. They can still be read by name, but a script
-- that walks the list with pairs sees nothing but entries.
--@param list table List with entries and named fields such as a total.
--@return table The named fields.
--@effect Removes the named fields from the list.
function M.aside(list)
    local named = {}
    for key, value in pairs(list) do
        if type(key) == "string" then named[key] = value end
    end
    for key in pairs(named) do list[key] = nil end
    return named
end

return M
