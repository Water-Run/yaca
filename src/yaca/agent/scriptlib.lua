--[[
Author: WaterRun
Date: 2026-12-26
File: scriptlib.lua
Description: Bundled libraries behind the lua tool's private require: workspace-bound SQLite, LPeg and re, PCRE2 regex, CSV, timestamps, bounded dumps, XML, YAML, TOML, diff, glob, fmt, archives, PE files, URLs, versions, UUIDs, read-only Windows inspection, web pages and downloads, DNS and TCP checks, Base64 and the text, INI, JSON, path, hash and zlib helpers. Larger modules live in yaca.agent.scriptlib.* and load on first use. No search path or DLL is involved.
]]

local native = require("yaca.native")
local util = require("yaca.util")

local M = {}

-- Text, URL and version helpers ---------------------------------------------------------------------

local CODEPAGES = { shift_jis = 932, sjis = 932, ["euc-kr"] = 949, gb2312 = 936, gb18030 = 54936, ["koi8-r"] = 20866,
    ["koi8-u"] = 21866, ["euc-jp"] = 20932, latin1 = 28591, ["utf-7"] = 65000, ["us-ascii"] = 20127 }

-- Find the Windows code page for a legacy encoding name or number.
--@param encoding any Number, or a name such as cp932, windows-1252, iso-8859-2, shift_jis or koi8-r.
--@return integer|nil Code page, nil when the name is not recognized.
local function codepage(encoding)
    if math.type(encoding) == "integer" then return encoding end
    if type(encoding) ~= "string" then return nil end
    local name = encoding:lower():gsub("_", "-")
    if CODEPAGES[name] or CODEPAGES[name:gsub("%-", "_")] then return CODEPAGES[name] or CODEPAGES[name:gsub("%-", "_")] end
    local number = name:match("^cp%-?(%d+)$") or name:match("^windows%-(%d+)$") or name:match("^ibm%-?(%d+)$")
    if number then return tonumber(number) end
    local part = name:match("^iso%-?8859%-(%d+)$")
    return part and 28590 + tonumber(part) or nil
end

-- Report or convert line endings.
--@param text string Text to inspect or convert.
--@param style string|nil "lf", "crlf" or "cr" to convert; nil to detect.
--@return string Converted text, or "crlf", "lf", "cr", "mixed" or "none" when detecting.
--@error Raises for an unknown style.
local function text_eol(text, style)
    if style == nil then
        local _, crlf = text:gsub("\r\n", "")
        local _, lf = text:gsub("\n", "")
        local _, cr = text:gsub("\r", "")
        lf, cr = lf - crlf, cr - crlf
        local kinds = (crlf > 0 and 1 or 0) + (lf > 0 and 1 or 0) + (cr > 0 and 1 or 0)
        if kinds == 0 then return "none" end
        if kinds > 1 then return "mixed" end
        return crlf > 0 and "crlf" or lf > 0 and "lf" or "cr"
    end
    local ending = ({ lf = "\n", crlf = "\r\n", cr = "\r" })[tostring(style):lower()]
    if not ending then error('text.eol style must be "lf", "crlf" or "cr"', 2) end
    local normal = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    return (normal:gsub("\n", ending))
end

-- Percent-encode one byte.
--@param char string One byte.
--@return string %XX escape.
local function percent(char)
    return string.format("%%%02X", char:byte())
end

-- Decode one %XX escape.
--@param digits string Two hexadecimal digits.
--@return string The byte.
local function unpercent(digits)
    return string.char(tonumber(digits, 16))
end

-- Percent-encode text for a URL component, keeping only unreserved characters.
--@param text string Raw text.
--@return string Encoded text.
local function url_encode(text)
    return (tostring(text):gsub("[^%w%-%._~]", percent))
end

-- Decode percent escapes, optionally treating plus signs as spaces as forms do.
--@param text string Encoded text.
--@param plus boolean|nil True to turn "+" into a space.
--@return string Decoded text.
local function url_decode(text, plus)
    text = tostring(text)
    if plus then text = text:gsub("%+", " ") end
    return (text:gsub("%%(%x%x)", unpercent))
end

-- Split a URL into its parts.
--@param text string URL such as https://user:pw@host:8443/a/b?x=1#top.
--@return table {scheme, user, password, host, port, path, query, fragment}; absent parts are nil, port is a number,
-- user and password are decoded, an IPv6 host has no brackets.
local function url_parse(text)
    local result, rest = {}, tostring(text)
    local hash = rest:find("#", 1, true)
    if hash then result.fragment, rest = rest:sub(hash + 1), rest:sub(1, hash - 1) end
    local mark = rest:find("?", 1, true)
    if mark then result.query, rest = rest:sub(mark + 1), rest:sub(1, mark - 1) end
    local scheme, after = rest:match("^(%a[%w+.%-]*):(.*)$")
    if scheme then result.scheme, rest = scheme:lower(), after end
    if rest:sub(1, 2) == "//" then
        local authority, path = rest:match("^//([^/]*)(.*)$")
        rest = path
        local userinfo, hostport = authority:match("^(.*)@(.*)$")
        if userinfo then
            local user, password = userinfo:match("^([^:]*):(.*)$")
            result.user = url_decode(user or userinfo)
            result.password = password and url_decode(password)
        else
            hostport = authority
        end
        local host, port = hostport:match("^%[(.-)%]:?(%d*)$")
        if not host then host, port = hostport:match("^([^:]*):?(%d*)$") end
        result.host, result.port = host, tonumber(port)
    end
    result.path = rest
    return result
end

-- Encode a table as form data.
--@param fields table Keys and values; a list value repeats its key.
--@return string Text such as "a=1&b=x%20y" with sorted keys.
local function url_form(fields)
    local keys, out = {}, {}
    for name in pairs(fields) do keys[#keys + 1] = tostring(name) end
    table.sort(keys)
    for _, name in ipairs(keys) do
        local value = fields[name]
        if value == nil then value = fields[tonumber(name)] end
        if type(value) == "table" then
            for _, item in ipairs(value) do out[#out + 1] = url_encode(name) .. "=" .. url_encode(item) end
        else
            out[#out + 1] = url_encode(name) .. "=" .. url_encode(value)
        end
    end
    return table.concat(out, "&")
end

-- Parse a query string.
--@param text string Query such as "a=1&b=2&b=3", with or without a leading "?".
--@return table Decoded values by name; a repeated name gives a list.
local function url_query(text)
    local result = {}
    for pair in tostring(text):gsub("^%?", ""):gmatch("[^&;]+") do
        local name, value = pair:match("^([^=]*)=?(.*)$")
        name, value = url_decode(name, true), url_decode(value, true)
        local old = result[name]
        if old == nil then result[name] = value
        elseif type(old) == "table" then old[#old + 1] = value
        else result[name] = { old, value } end
    end
    return result
end

-- Join URL parts.
--@param parts table Fields as returned by url.parse; query may be a string or a table of form fields.
--@return string URL text.
local function url_build(parts)
    local out = {}
    if parts.scheme then out[#out + 1] = parts.scheme .. ":" end
    if parts.host then
        out[#out + 1] = "//"
        if parts.user then
            out[#out + 1] = url_encode(parts.user) .. (parts.password and ":" .. url_encode(parts.password) or "") .. "@"
        end
        out[#out + 1] = parts.host:find(":", 1, true) and "[" .. parts.host .. "]" or parts.host
        if parts.port then out[#out + 1] = ":" .. parts.port end
    end
    out[#out + 1] = parts.path or ""
    if parts.query then out[#out + 1] = "?" .. (type(parts.query) == "table" and url_form(parts.query) or parts.query) end
    if parts.fragment then out[#out + 1] = "#" .. parts.fragment end
    return table.concat(out)
end

-- Compare two version fragments in natural order: digit runs by value, other characters by byte, digits before letters.
--@param a string First fragment.
--@param b string Second fragment.
--@return integer -1, 0 or 1.
local function natural(a, b)
    local ia, ib = 1, 1
    while ia <= #a and ib <= #b do
        local da, db = a:match("^%d+", ia), b:match("^%d+", ib)
        if da and db then
            local na, nb = da:gsub("^0+", ""), db:gsub("^0+", "")
            if #na ~= #nb then return #na < #nb and -1 or 1 end
            if na ~= nb then return na < nb and -1 or 1 end
            ia, ib = ia + #da, ib + #db
        elseif da or db then
            return da and -1 or 1
        else
            local ca, cb = a:sub(ia, ia):lower(), b:sub(ib, ib):lower()
            if ca ~= cb then return ca < cb and -1 or 1 end
            ia, ib = ia + 1, ib + 1
        end
    end
    if ia <= #a then return 1 end
    if ib <= #b then return -1 end
    return 0
end

-- Compare two version strings: dotted numbers (1.2.10 > 1.2.9, 1.0 == 1.0.0), Windows build numbers and
-- semantic versions where a pre-release (1.0.0-rc.1) sorts before the release. A leading "v" and
-- build metadata after "+" are ignored.
--@param a string|number First version.
--@param b string|number Second version.
--@return integer -1 when a is older, 0 when equal, 1 when newer.
local function version_compare(a, b)
    -- Split a version into release fields and pre-release identifiers.
    --@param text string|number Version text.
    --@return table Release fields.
    --@return table|nil Pre-release identifiers.
    local function parts(text)
        text = tostring(text):gsub("^%s*[vV]", ""):gsub("%+.*$", ""):gsub("%s+$", "")
        local release, pre = text:match("^([^%-]*)%-(.*)$")
        release = release or text
        local fields, identifiers = {}, nil
        for field in release:gmatch("[^%._]+") do fields[#fields + 1] = field end
        if pre and pre ~= "" then
            identifiers = {}
            for identifier in pre:gmatch("[^%.]+") do identifiers[#identifiers + 1] = identifier end
        end
        return fields, identifiers
    end
    local fa, pa = parts(a)
    local fb, pb = parts(b)
    for index = 1, math.max(#fa, #fb) do
        local order = natural(fa[index] or "0", fb[index] or "0")
        if order ~= 0 then return order end
    end
    if not pa or not pb then return pa and -1 or pb and 1 or 0 end
    for index = 1, math.max(#pa, #pb) do
        local x, y = pa[index], pb[index]
        if x == nil or y == nil then return x == nil and -1 or 1 end
        local nx, ny = x:find("^%d+$"), y:find("^%d+$")
        local order = (nx and not ny) and -1 or (ny and not nx) and 1 or natural(x, y)
        if order ~= 0 then return order end
    end
    return 0
end

-- Sort version strings in place.
--@param list table Versions.
--@param descending boolean|nil True for newest first.
--@return table The same list.
local function version_sort(list, descending)
    -- Order two versions.
    --@param a string First version.
    --@param b string Second version.
    --@return boolean True when a sorts first.
    table.sort(list, function(a, b)
        local order = version_compare(a, b)
        if descending then return order > 0 end
        return order < 0
    end)
    return list
end

-- Create a random (version 4) UUID.
--@param none No arguments.
--@return string Lower-case UUID such as 0f8fad5b-d9cb-469f-a165-70867728950e.
--@error Raises when the system random source fails.
local function uuid()
    local bytes = { assert(native.random_bytes(16)):byte(1, 16) }
    bytes[7] = (bytes[7] & 0x0f) | 0x40
    bytes[9] = (bytes[9] & 0x3f) | 0x80
    return string.format("%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x", table.unpack(bytes))
end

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

-- Describe the same factories for private execution and settings without opening any library.
--@param resolve function|nil Path resolver for a script, absent during enumeration.
--@param print function|nil Script output for re debugging, absent during enumeration.
--@return function Loader returning a bundled module by name.
--@return table Factories that the loader actually accepts.
local function registry(resolve, print)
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
        -- Encoding detection and conversion: UTF-8, UTF-16 with or without BOM, GBK, Big5, ANSI and any
        -- installed Windows code page, plus line-ending conversion.
        --@param none No arguments.
        --@return table A copy of the shared text module with decode, encode and eol extended for scripts.
        text = function()
            local shared = require("yaca.text")
            local module = {}
            for name, value in pairs(shared) do module[name] = value end
            module.names = { table.unpack(shared.names) }
            module.eol = text_eol
            -- Decode bytes to UTF-8. Without an encoding a BOM decides, then UTF-8, ANSI, GBK and Big5 are tried
            -- and only exact round trips are accepted. A code page number or name decodes leniently.
            --@param bytes string Encoded bytes.
            --@param encoding string|integer|nil UTF-8, UTF-8 BOM, UTF-16 LE, UTF-16 BE, ANSI, GBK, Big5, a code page
            -- number, or a name such as cp932, shift_jis, windows-1252, iso-8859-2 or koi8-r.
            --@return string|nil UTF-8 text, nil when no encoding was given and none fits.
            --@return string|nil Encoding used.
            --@return boolean|nil True when some bytes did not fit the given encoding and were replaced.
            --@error Raises for an unknown encoding name.
            module.decode = function(bytes, encoding)
                if encoding == nil then return shared.decode(bytes) end
                local name = shared.name(encoding)
                if name then
                    local value, used = shared.decode(bytes, name)
                    if value then return value, used end
                    -- A download or a piece of a log is often cut inside a character.
                    if name:find("^UTF%-16") then return shared.decode(bytes:sub(1, #bytes - #bytes % 2), name) end
                    if name:find("^UTF%-8") then return util.valid_utf8(bytes), name, true end
                    return util.valid_utf8(native.text_decode(bytes, ({ GBK = 936, Big5 = 950 })[name] or "ansi")), name, true
                end
                local page = codepage(encoding)
                if not page then error("text: unknown encoding " .. tostring(encoding), 2) end
                return native.text_decode(bytes, page), "CP" .. page
            end
            -- Encode UTF-8 text. Named Unicode and editor encodings are exact; a code page may substitute characters.
            --@param value string UTF-8 text.
            --@param encoding string|integer Encoding as for decode.
            --@return string|nil Encoded bytes, nil when a named encoding cannot represent the text.
            --@return boolean|nil For code pages, true when the bytes decode back to the same text.
            --@error Raises for an unknown encoding name or invalid UTF-8.
            module.encode = function(value, encoding)
                local name = shared.name(encoding)
                if name then return shared.encode(value, name) end
                local page = codepage(encoding)
                if not page then error("text: unknown encoding " .. tostring(encoding), 2) end
                local bytes = native.text_ansi(value, page)
                return bytes, bytes ~= nil and native.text_decode(bytes, page) == value
            end
            return module
        end,
        -- Order-preserving INI editing.
        --@param none No arguments.
        --@return table The shared INI module.
        ini = function() return require("yaca.ini") end,
        -- JSON decoding and encoding.
        --@param none No arguments.
        --@return table The shared JSON module.
        json = function() return require("yaca.json") end,
        -- Deflate compression in zlib, gzip and raw formats.
        --@param none No arguments.
        --@return table compress, decompress, gzip, gunzip, deflate and inflate.
        zlib = function()
            return {
                -- Compress to the zlib format.
                --@param value string Bytes, at most 256 MiB.
                --@param level integer|nil 0..9, default 6.
                --@return string Compressed bytes.
                --@error Raises for oversized input or an invalid level.
                compress = function(value, level) return native.script_deflate(value, "zlib", level) end,
                -- Decompress zlib or gzip data, including concatenated gzip members.
                --@param value string Compressed bytes.
                --@param limit integer|nil Largest accepted output, default and maximum 256 MiB.
                --@return string|nil Decompressed bytes.
                --@return string|nil Message for damaged, truncated or oversized data.
                decompress = function(value, limit) return native.script_inflate(value, "auto", limit) end,
                -- Compress to the gzip format.
                --@param value string Bytes, at most 256 MiB.
                --@param level integer|nil 0..9, default 6.
                --@return string gzip bytes.
                --@error Raises for oversized input or an invalid level.
                gzip = function(value, level) return native.script_deflate(value, "gzip", level) end,
                -- Decompress gzip (or zlib) data.
                --@param value string Compressed bytes.
                --@param limit integer|nil Largest accepted output.
                --@return string|nil Decompressed bytes.
                --@return string|nil Message on failure.
                gunzip = function(value, limit) return native.script_inflate(value, "auto", limit) end,
                -- Compress to a raw deflate stream without header, as stored in ZIP members.
                --@param value string Bytes.
                --@param level integer|nil 0..9, default 6.
                --@return string Raw deflate bytes.
                --@error Raises for oversized input or an invalid level.
                deflate = function(value, level) return native.script_deflate(value, "raw", level) end,
                -- Decompress a raw deflate stream.
                --@param value string Raw deflate bytes.
                --@param limit integer|nil Largest accepted output.
                --@return string|nil Decompressed bytes.
                --@return string|nil Message on failure.
                inflate = function(value, limit) return native.script_inflate(value, "raw", limit) end,
            }
        end,
        -- Digests as lowercase hexadecimal text, CRC-32 as an integer.
        --@param none No arguments.
        --@return table md5, sha1, sha256, sha512, crc32, hmac and file.
        hash = function()
            -- Build a function that hashes a string with one algorithm.
            --@param name string Algorithm name.
            --@return function Hashing function returning hexadecimal text.
            local function digest(name)
                -- Hash a string.
                --@param value string Bytes.
                --@return string Lowercase hexadecimal digest.
                return function(value) return util.hex(native.script_digest(name, value)) end
            end
            return {
                md5 = digest("md5"), sha1 = digest("sha1"), sha256 = digest("sha256"), sha512 = digest("sha512"),
                -- Compute the CRC-32 used by ZIP and gzip.
                --@param value string Bytes of any size.
                --@return integer Unsigned CRC-32.
                crc32 = function(value) return native.script_digest("crc32", value) end,
                -- Compute an HMAC.
                --@param name string md5, sha1, sha224, sha256, sha384 or sha512.
                --@param key string Key bytes.
                --@param value string Message bytes.
                --@return string Lowercase hexadecimal HMAC.
                --@error Raises for an unknown algorithm.
                hmac = function(name, key, value) return util.hex(native.script_hmac(name, key, value)) end,
                -- Hash a file of any size without loading it into memory.
                --@param path string File path.
                --@param name string|nil md5, sha1, sha224, sha256 (default), sha384, sha512 or crc32.
                --@return string|integer|nil Hexadecimal digest, or the CRC-32 integer; nil when the file cannot be read.
                --@return integer|string File size in bytes, or the message on failure.
                --@effect Reads the file.
                --@error Raises for an unknown algorithm.
                file = function(path, name)
                    local value, size = native.script_digest_file(name or "sha256", resolve(path))
                    if value == nil then return nil, size end
                    return type(value) == "string" and util.hex(value) or value, size
                end,
            }
        end,
        -- PCRE2 regular expressions.
        --@param none No arguments.
        --@return table The regex module.
        regex = function() return require("yaca.agent.scriptlib.regex") end,
        -- Line diffs, unified output and patch application.
        --@param none No arguments.
        --@return table The diff module.
        diff = function() return require("yaca.agent.scriptlib.diff") end,
        -- Wildcard matching, recursive search and directory walking.
        --@param none No arguments.
        --@return table The glob module bound to this run's workspace.
        glob = function() return require("yaca.agent.scriptlib.glob").new(resolve) end,
        -- Text tables, sizes, durations, numbers and hex dumps.
        --@param none No arguments.
        --@return table The fmt module.
        fmt = function() return require("yaca.agent.scriptlib.fmt") end,
        -- TOML documents.
        --@param none No arguments.
        --@return table The toml module.
        toml = function() return require("yaca.agent.scriptlib.toml") end,
        -- YAML documents.
        --@param none No arguments.
        --@return table The yaml module.
        yaml = function() return require("yaca.agent.scriptlib.yaml") end,
        -- Windows PE executables and DLLs.
        --@param none No arguments.
        --@return table The pe module bound to this run's workspace.
        pe = function() return require("yaca.agent.scriptlib.pe").new(resolve) end,
        -- Archive listing, member reads and ZIP creation.
        --@param none No arguments.
        --@return table The archive module bound to this run's workspace.
        archive = function() return require("yaca.agent.scriptlib.archive").new(resolve) end,
        -- URL parsing, building and percent-encoding.
        --@param none No arguments.
        --@return table parse, build, encode, decode, query and form.
        url = function()
            return { parse = url_parse, build = url_build, encode = url_encode, decode = url_decode,
                query = url_query, form = url_form }
        end,
        -- Version string comparison.
        --@param none No arguments.
        --@return table compare and sort.
        version = function() return { compare = version_compare, sort = version_sort } end,
        -- Random UUIDs.
        --@param none No arguments.
        --@return function uuid() returning a version 4 UUID.
        uuid = function() return uuid end,
        -- Read-only Windows inspection.
        --@param none No arguments.
        --@return table reg, processes, services, events, info and drives.
        win = function()
            return {
                reg = native.script_reg,
                processes = native.script_processes,
                services = native.script_services,
                drives = native.script_drives,
                -- Read a classic event log, newest first.
                --@param log string|nil Application, System (default), Security or another classic log.
                --@param options table|nil max (default 50), since (epoch seconds or timestamp text), level
                -- ("error", "warning", "information", "audit_success", "audit_failure" or a list), source, id, scan (default 20000).
                --@return table|nil Records {record, time, type, source, id, category, computer, message, strings}.
                --@return string|nil Message when the log cannot be read.
                --@error Raises for an unparsable since value.
                events = function(log, options)
                    local o = type(options) == "table" and options or {}
                    local level = type(o.level) == "table" and table.concat(o.level, ",") or o.level
                    local since = o.since ~= nil and math.floor(seconds_of(o.since)) or 0
                    return native.script_events(log or "System", o.max or 50, o.scan or 20000, since, level,
                        o.source, o.id)
                end,
                -- Describe the system.
                --@param none No arguments.
                --@return table Version, build, service pack, computer, user, language, code page, CPUs, uptime,
                -- memory and the Windows, system and temporary folders.
                info = function()
                    local info = native.sys_info()
                    for name, value in pairs(native.script_win_info()) do info[name] = value end
                    return info
                end,
            }
        end,
        -- Network diagnostics.
        --@param none No arguments.
        --@return table resolve(host) and tcp(host, port[, timeout_ms]).
        net = function() return { resolve = native.script_resolve, tcp = native.script_tcp } end,
        -- Web pages and downloads.
        --@param none No arguments.
        --@return table get, text, links and join.
        http = function()
            return require("yaca.agent.scriptlib.http").new(resolve, print, load_module("text").decode)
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
    return load_module, factories
end

-- Create an isolated require function with no access to the private factory map.
--@param resolve function Resolves paths against this script's workspace.
--@param print function Captures output from the script.
--@return function Loader with a per-run cache.
function M.loader(resolve, print)
    return (registry(resolve, print))
end

-- List every supported require name in a stable order without initializing the modules.
--@param none Reads only the built-in registry.
--@return table Alphabetical list for the settings hint and its coverage check.
function M.names()
    local _, factories = registry()
    local names = {}
    for name in pairs(factories) do names[#names + 1] = name end
    table.sort(names)
    return names
end

return M
