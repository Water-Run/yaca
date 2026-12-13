--[[
Author: WaterRun
Date: 2026-12-14
File: scriptlib.lua
Description: Bundled libraries behind the lua tool's private require: workspace-bound SQLite, LPeg and re, CSV, timestamps, bounded dumps, XML, Base64 and the text, INI, JSON, path, hash and zlib helpers. No search path or DLL is involved.
]]

local native = require("yaca.native")
local util = require("yaca.util")

local M = {}

-- CSV ----------------------------------------------------------------------

-- Read the separator and header options shared by csv.parse and csv.format.
--@param options string|table|nil Separator, or a table with sep and header fields.
--@return string One-byte separator.
--@return any The header option, nil when absent.
--@error Rejects a separator that is not one byte, or is a quote or line break.
local function csv_options(options)
    local sep, header = ",", nil
    if type(options) == "string" then sep = options
    elseif type(options) == "table" then sep, header = options.sep or ",", options.header
    elseif options ~= nil then error("csv options must be a separator or a table", 3) end
    if type(sep) ~= "string" or #sep ~= 1 or sep:find('[\r\n"]') then
        error("csv separator must be one byte other than a quote or line break", 3)
    end
    return sep, header
end

-- Parse RFC 4180 text. Quoted fields may hold separators, quotes and line breaks. Blank lines are skipped.
--@param text string CSV bytes, with an optional UTF-8 signature.
--@param options string|table|nil Separator, or {sep = ",", header = true} to key rows by the first row.
--@return table Rows as arrays of strings, or records keyed by header name.
--@return table|nil Header names when header is true.
--@error Raises on a non-string input or an unterminated quoted field.
local function csv_parse(text, options)
    if type(text) ~= "string" then error("csv.parse expects a string", 2) end
    local sep, header = csv_options(options)
    local stop, delimiter = "[" .. sep:gsub("%W", "%%%0") .. "\r\n]", sep:byte()
    local rows, row, pos, len = {}, {}, 1, #text
    if text:sub(1, 3) == "\239\187\191" then pos = 4 end
    while pos <= len do
        local first = text:byte(pos)
        if #row == 0 and (first == 13 or first == 10) then
            pos = pos + 1
        else
            local field
            if first == 34 then
                local parts, at = {}, pos + 1
                while true do
                    local quote = text:find('"', at, true)
                    if not quote then error("csv: unterminated quoted field", 2) end
                    parts[#parts + 1] = text:sub(at, quote - 1)
                    if text:byte(quote + 1) ~= 34 then pos = quote + 1 break end
                    parts[#parts + 1], at = '"', quote + 2
                end
                local after = text:find(stop, pos) or len + 1
                parts[#parts + 1] = text:sub(pos, after - 1)
                field, pos = table.concat(parts), after
            else
                local after = text:find(stop, pos) or len + 1
                field, pos = text:sub(pos, after - 1), after
            end
            row[#row + 1] = field
            local mark = text:byte(pos)
            if mark == delimiter and pos < len then
                pos = pos + 1
            else
                if mark == delimiter then row[#row + 1] = "" end
                pos = pos + ((mark == 13 and text:byte(pos + 1) == 10) and 2 or (mark and 1 or 0))
                rows[#rows + 1], row = row, {}
            end
        end
    end
    if header ~= true then return rows end
    local names = table.remove(rows, 1) or {}
    for index, values in ipairs(rows) do
        local record = {}
        for column, name in ipairs(names) do record[name] = values[column] end
        rows[index] = record
    end
    return rows, names
end

-- Format rows as CSV with CRLF line ends, quoting fields that contain a separator, quote or line break.
--@param rows table Arrays of values, or records when options.header lists the field names.
--@param options string|table|nil Separator, or {sep = ",", header = {"name", ...}} to write a header row.
--@return string CSV text, empty for no rows.
--@error Raises on invalid options.
local function csv_format(rows, options)
    local sep, header = csv_options(options)
    local special, lines = "[" .. sep:gsub("%W", "%%%0") .. '"\r\n]', {}
    -- Append one row of cells to the output lines.
    --@param values table Cell values indexed from one.
    --@param count integer Number of cells to write.
    --@return nil No return value.
    --@effect Adds one line to the enclosing list.
    local function line(values, count)
        local cells = {}
        for column = 1, count do
            local value = values[column] == nil and "" or tostring(values[column])
            if value:find(special) or (count == 1 and value == "") then value = '"' .. value:gsub('"', '""') .. '"' end
            cells[column] = value
        end
        lines[#lines + 1] = table.concat(cells, sep)
    end
    if type(header) == "table" then
        line(header, #header)
        for _, record in ipairs(rows) do
            local values = {}
            for column, name in ipairs(header) do values[column] = record[name] end
            line(values, #header)
        end
    else
        for _, values in ipairs(rows) do line(values, #values) end
    end
    return #lines > 0 and table.concat(lines, "\r\n") .. "\r\n" or ""
end

-- Dates --------------------------------------------------------------------

local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }

-- Count days from 1970-01-01 to a date of the proleptic Gregorian calendar.
--@param year integer Year.
--@param month integer Month from 1 to 12.
--@param day integer Day of the month.
--@return integer Days since the Unix epoch, negative before 1970.
local function days_from_civil(year, month, day)
    year = month <= 2 and year - 1 or year
    local era = year // 400
    local within = year - era * 400
    local offset = (153 * (month > 2 and month - 3 or month + 9) + 2) // 5 + day - 1
    return era * 146097 + within * 365 + within // 4 - within // 100 + offset - 719468
end

-- Convert a zone designator to seconds east of UTC.
--@param zone string Empty, Z, UTC, GMT, +hh, +hhmm or +hh:mm.
--@return integer|nil Offset in seconds, nil when unrecognized.
local function zone_offset(zone)
    local upper = zone:upper()
    if zone == "" or upper == "Z" or upper == "UTC" or upper == "GMT" then return 0 end
    local sign, hours, minutes = zone:match("^([+-])(%d%d):?(%d?%d?)$")
    if not sign or #minutes == 1 then return nil end
    local seconds = tonumber(hours) * 3600 + (tonumber(minutes) or 0) * 60
    return sign == "-" and -seconds or seconds
end

-- Parse a common timestamp into seconds since 1970-01-01 UTC. A timestamp without a zone is read as UTC.
--@param text string ISO 8601 or SQL style (2026-12-14 08:30:00, slashes allowed), Common Log Format
-- (14/Dec/2026:08:30:00 +0800) or RFC 1123 (Mon, 14 Dec 2026 08:30:00 GMT), with optional fraction and zone.
--@return number|nil Integer seconds, or a float when a fraction is present; nil when unrecognized.
--@return string|nil Message when the text is not a valid timestamp.
local function date_parse(text)
    if type(text) ~= "string" then return nil, "date.parse expects a string" end
    local value = text:match("^%s*%[?(.-)%]?%s*$")
    local year, month, day, rest = value:match("^(%d%d%d%d)[-/](%d%d?)[-/](%d%d?)(.*)$")
    local hour, minute, second, fraction, zone = "0", "0", "", "", ""
    if year then
        if rest ~= "" then
            hour, minute, second, fraction, zone = rest:match("^[Tt ]%s*(%d%d?):(%d%d):?(%d?%d?)([.,]?%d*)%s*(.-)$")
            if not hour then return nil, "unrecognized time: " .. text end
        end
    else
        local name
        day, name, year, hour, minute, second, fraction, zone =
            value:match("^(%d%d?)/(%a%a%a)/(%d%d%d%d):(%d%d):(%d%d):(%d%d)([.,]?%d*)%s*(.-)$")
        if not day then
            day, name, year, hour, minute, second, fraction, zone =
                value:match("^%a*,?%s*(%d%d?)[%s-]+(%a%a%a)%a*[%s-]+(%d%d%d%d)%s+(%d%d?):(%d%d):?(%d?%d?)([.,]?%d*)%s*(.-)$")
        end
        if not day then return nil, "unrecognized date: " .. text end
        month = MONTHS[name:lower()]
        if not month then return nil, "unknown month: " .. name end
    end
    year, month, day = tonumber(year), tonumber(month), tonumber(day)
    hour, minute, second = tonumber(hour), tonumber(minute), tonumber(second) or 0
    local leap = year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0)
    local last = month == 2 and (leap and 29 or 28) or ((month == 4 or month == 6 or month == 9 or month == 11) and 30 or 31)
    if month < 1 or month > 12 or day < 1 or day > last or hour > 23 or minute > 59 or second > 60 then
        return nil, "date out of range: " .. text
    end
    local offset = zone_offset(zone)
    if not offset then return nil, "unknown time zone: " .. zone end
    local seconds = days_from_civil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second - offset
    local digits = fraction:sub(2)
    if digits ~= "" then return seconds + tonumber("0." .. digits) end
    return seconds
end

-- Turn a timestamp argument into epoch seconds.
--@param value number|string Epoch seconds or a timestamp accepted by date.parse.
--@return number Epoch seconds.
--@error Raises when the text cannot be parsed.
local function seconds_of(value)
    if type(value) == "number" then return value end
    local seconds, message = date_parse(value)
    if not seconds then error(message, 3) end
    return seconds
end

-- Lua -------------------------------------------------------------------

local KEYWORDS = {}
for word in ("and break do else elseif end false for function global goto if in local nil not or repeat return then true until while"):gmatch("%a+") do
    KEYWORDS[word] = true
end

-- Render nested values as readable, bounded Lua-like text with sorted keys.
--@param value any Value to describe. Cycles print as <cycle>.
--@param options table|nil depth (default 6), items per table (200), text bytes per string (200), limit total bytes (65536).
--@return string Multi-line description.
local function dump(value, options)
    local o = type(options) == "table" and options or {}
    local max_depth, max_items, max_text, limit = o.depth or 6, o.items or 200, o.text or 200, o.limit or 65536
    local parts, size, active = {}, 0, {}
    -- Append text unless the output limit has been reached.
    --@param piece string Text to append.
    --@return nil No return value.
    --@effect Extends the enclosing buffer and byte count.
    local function put(piece)
        if size < limit then
            parts[#parts + 1] = piece
            size = size + #piece
        end
    end
    -- Describe a value that is not a table.
    --@param item any Scalar value.
    --@return string Quoted and clipped strings, otherwise tostring.
    local function scalar(item)
        if type(item) ~= "string" then return tostring(item) end
        local clipped = #item > max_text and item:sub(1, max_text) or item
        local quoted = string.format("%q", clipped):gsub("\\\n", "\\n")
        return #item > max_text and quoted .. "..(" .. #item .. " bytes)" or quoted
    end
    -- Order the keys outside the array part: numbers first, then strings, then other types by their text.
    --@param a any First key.
    --@param b any Second key.
    --@return boolean True when a sorts before b.
    local function before(a, b)
        local ta, tb = type(a), type(b)
        if ta ~= tb then return ta == "number" or (ta == "string" and tb ~= "number") end
        if ta == "number" or ta == "string" then return a < b end
        return tostring(a) < tostring(b)
    end
    -- Write a key as a bare name when it is a valid identifier, otherwise in brackets.
    --@param key any Table key outside the array part.
    --@return string Key text followed by " = ".
    local function label(key)
        local bare = type(key) == "string" and key:match("^[%a_][%w_]*$") and not KEYWORDS[key]
        return (bare and key or "[" .. scalar(key) .. "]") .. " = "
    end
    -- Write one value at the given nesting level.
    --@param item any Value to write.
    --@param indent integer Current indentation level.
    --@return nil No return value.
    --@effect Appends to the enclosing buffer and tracks the tables being written.
    local function walk(item, indent)
        if type(item) ~= "table" then return put(scalar(item)) end
        if active[item] then return put("<cycle>") end
        if next(item) == nil then return put("{}") end
        if indent >= max_depth then return put("{...}") end
        local count = 0
        while rawget(item, count + 1) ~= nil do count = count + 1 end
        local keys = {}
        for key in next, item do
            if not (math.type(key) == "integer" and key >= 1 and key <= count) then keys[#keys + 1] = key end
        end
        local total = count + #keys
        table.sort(keys, before)
        local inline, width = {}, indent * 2 + 4
        for index = 1, math.min(total, 9) do
            local key = index <= count and index or keys[index - count]
            local entry = rawget(item, key)
            if type(entry) == "table" or total > 8 then inline = nil break end
            local text = index > count and label(key) .. scalar(entry) or scalar(entry)
            inline[#inline + 1], width = text, width + #text + 2
        end
        if inline and width <= 100 then return put("{ " .. table.concat(inline, ", ") .. " }") end
        active[item] = true
        put("{\n")
        local pad, shown = string.rep("  ", indent + 1), 0
        for index = 1, total do
            if shown >= max_items or size >= limit then break end
            local key = index <= count and index or keys[index - count]
            put(index > count and pad .. label(key) or pad)
            walk(rawget(item, key), indent + 1)
            put(",\n")
            shown = shown + 1
        end
        if total > shown then put(pad .. "-- " .. (total - shown) .. " more\n") end
        put(string.rep("  ", indent) .. "}")
        active[item] = nil
    end
    walk(value, 0)
    local text = table.concat(parts)
    if size >= limit then text = text:sub(1, limit) .. "\n-- output truncated" end
    return text
end

-- XML ---------------------------------------------------------------------

-- Collect descendant elements in document order.
--@param node table Element from xml.parse or xml.read.
--@param name string|nil Element name to match, or nil for all elements.
--@return table Matching descendants, excluding node itself.
local function xml_all(node, name)
    local found, stack = {}, {}
    for index = #(node.children or {}), 1, -1 do stack[#stack + 1] = node.children[index] end
    while #stack > 0 do
        local item = table.remove(stack)
        if type(item) == "table" then
            if name == nil or item.name == name then found[#found + 1] = item end
            for index = #item.children, 1, -1 do stack[#stack + 1] = item.children[index] end
        end
    end
    return found
end

-- Create the private require function for one lua tool run.
--@param resolve function Maps a script path to an absolute path in the workspace, as the fs helpers do.
--@param print function The script's captured print, used by re's debugging pattern.
--@return function Loader returning a bundled module by name.
function M.loader(resolve, print)
    local loaded, factories = {}, {}
    -- Return a bundled module, creating it once per run.
    --@param name string Public module name.
    --@return any Module table or function.
    --@error Rejects names outside the bundled set. No file or DLL search is attempted.
    local function load_module(name)
        local make = type(name) == "string" and rawget(factories, name)
        if not make then error("Unknown built-in module: " .. tostring(name), 2) end
        if loaded[name] == nil then loaded[name] = make() end
        return loaded[name]
    end
    factories = {
        -- Path helpers for Windows paths.
        --@param none No arguments.
        --@return table join, dirname, basename and canonical.
        path = function()
            return { join = util.join, dirname = util.dirname, basename = util.basename, canonical = util.canonical }
        end,
        -- Code page conversion for UTF-8, GBK and Big5.
        --@param none No arguments.
        --@return table The shared text module.
        text = function() return require("yaca.text") end,
        -- Order-preserving INI editing.
        --@param none No arguments.
        --@return table The shared INI module.
        ini = function() return require("yaca.ini") end,
        -- JSON decoding and encoding.
        --@param none No arguments.
        --@return table The shared JSON module.
        json = function() return require("yaca.json") end,
        -- Deflate compression.
        --@param none No arguments.
        --@return table compress and decompress(bytes, limit).
        zlib = function() return { compress = native.deflate, decompress = native.inflate } end,
        -- Digests as conventional values.
        --@param none No arguments.
        --@return table sha256 and crc32.
        hash = function()
            return {
                -- Present the built-in binary digest as hexadecimal text.
                --@param value string Bytes supplied by the script.
                --@return string Lowercase SHA-256 digest.
                sha256 = function(value) return util.hex(native.sha256(value)):lower() end,
                -- Compute a CRC for a small local buffer.
                --@param value string Input through four MiB.
                --@return integer Unsigned CRC-32.
                --@error Rejects a larger buffer.
                crc32 = function(value) return native.deflate(value, true) end,
            }
        end,
        -- Base64 text for binary data.
        --@param none No arguments.
        --@return table encode and decode.
        base64 = function()
            return {
                -- Encode bytes as Base64 without line breaks.
                --@param value string Bytes.
                --@return string Base64 text.
                encode = function(value) return native.base64(value, false) end,
                -- Decode Base64 text.
                --@param value string Base64 text; line breaks are ignored.
                --@return string Decoded bytes.
                --@error Raises on malformed input.
                decode = function(value) return native.base64(value, true) end,
            }
        end,
        -- CSV parsing and formatting.
        --@param none No arguments.
        --@return table parse and format.
        csv = function() return { parse = csv_parse, format = csv_format } end,
        -- Timestamp parsing, differences and formatting in UTC.
        --@param none No arguments.
        --@return table parse, diff and format.
        date = function()
            return {
                parse = date_parse,
                -- Subtract two timestamps.
                --@param a number|string Later time.
                --@param b number|string Earlier time.
                --@return number Seconds from b to a.
                --@error Raises when either text cannot be parsed.
                diff = function(a, b) return seconds_of(a) - seconds_of(b) end,
                -- Format epoch seconds as UTC text with os.date conversions.
                --@param value number|string Epoch seconds or a timestamp.
                --@param format string|nil os.date pattern, default %Y-%m-%d %H:%M:%S.
                --@return string Formatted time.
                --@error Raises when the text cannot be parsed or the time cannot be represented.
                format = function(value, format)
                    return os.date("!" .. (format or "%Y-%m-%d %H:%M:%S"), math.floor(seconds_of(value)))
                end,
            }
        end,
        -- Bounded readable dumps.
        --@param none No arguments.
        --@return function dump(value, options).
        dump = function() return dump end,
        -- XML parsing to element tables.
        --@param none No arguments.
        --@return table parse, read and all.
        xml = function()
            return {
                -- Parse an XML document held in memory.
                --@param text string UTF-8, UTF-16 or ISO-8859-1 XML without a DTD.
                --@return table Root element {name, attrs, children, value}.
                --@error Raises on malformed XML, a DTD or the 32 MiB limit.
                parse = function(text)
                    if type(text) ~= "string" then error("xml.parse expects a string", 2) end
                    return (native.xml_parse(text, false, true))
                end,
                -- Parse an XML file relative to the workspace while streaming it.
                --@param path string File path.
                --@return table Root element.
                --@effect Opens and closes the file.
                --@error Raises on I/O errors, malformed XML, a DTD or the 32 MiB limit.
                read = function(path)
                    local file <close> = assert(native.fs_open_read(resolve(path)))
                    return (native.xml_parse(file, false, true))
                end,
                all = xml_all,
            }
        end,
        -- SQLite databases relative to the workspace.
        --@param none No arguments.
        --@return table open and version.
        sqlite = function()
            return {
                version = native.sqlite_version,
                -- Open a database, read-only unless "rw" is requested.
                --@param path string|nil Database path, or nil or ":memory:" for a private in-memory database.
                --@param mode string|nil "r" (default) or "rw" to allow changes and create a missing file.
                --@return userdata|nil Database object.
                --@return string|nil Message when the database cannot be opened.
                --@effect Creates the file in "rw" mode when missing.
                --@error Rejects an unknown mode or a path that is not a string.
                open = function(path, mode)
                    if mode ~= nil and mode ~= "r" and mode ~= "rw" then error('sqlite.open mode must be "r" or "rw"', 2) end
                    if path == nil or path == ":memory:" then return native.sqlite_open(":memory:", true) end
                    if type(path) ~= "string" then error("sqlite.open expects a path", 2) end
                    return native.sqlite_open(resolve(path), mode == "rw")
                end,
            }
        end,
        -- LPeg pattern matching.
        --@param none No arguments.
        --@return table The LPeg 1.1 module.
        lpeg = function() return native.lpeg_open() end,
        -- Regex-like syntax on top of LPeg.
        --@param none No arguments.
        --@return table The re module.
        --@error Raises if the embedded source cannot be loaded.
        re = function()
            local lpeg = load_module("lpeg")
            local environment = { tonumber = tonumber, type = type, print = print, error = error,
                setmetatable = setmetatable, getmetatable = getmetatable, _VERSION = _VERSION }
            -- Give re.lua the bundled LPeg and nothing else.
            --@param name string Module requested by re.lua.
            --@return table LPeg module.
            --@error Rejects any other name.
            environment.require = function(name)
                if name ~= "lpeg" then error("re may only load lpeg", 2) end
                return lpeg
            end
            return assert(load(native.lpeg_re, "=re", "t", environment))()
        end,
    }
    return load_module
end

return M
