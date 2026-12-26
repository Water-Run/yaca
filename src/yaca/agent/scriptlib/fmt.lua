--[[
Author: WaterRun
Date: 2026-12-26
File: fmt.lua
Description: The lua tool's fmt module: aligned text tables that count East Asian wide characters as two columns, byte sizes, durations, grouped numbers and hex dumps for compact reports.
]]

local M = {}

-- Code point ranges displayed two columns wide in a monospaced font.
local WIDE = {
    { 0x1100, 0x115F }, { 0x2E80, 0x303E }, { 0x3041, 0x33FF }, { 0x3400, 0x4DBF }, { 0x4E00, 0x9FFF },
    { 0xA000, 0xA4CF }, { 0xAC00, 0xD7A3 }, { 0xF900, 0xFAFF }, { 0xFE30, 0xFE4F }, { 0xFF00, 0xFF60 },
    { 0xFFE0, 0xFFE6 }, { 0x1F300, 0x1F64F }, { 0x1F900, 0x1F9FF }, { 0x20000, 0x3FFFD },
}

-- Count the columns a string occupies in a monospaced font.
--@param text string UTF-8 text; invalid bytes count one column each.
--@return integer Display width.
function M.width(text)
    if not text:find("[\128-\255]") then return #text end
    local width, at = 0, 1
    while at <= #text do
        local ok, code = pcall(utf8.codepoint, text, at)
        if not ok then
            width, at = width + 1, at + 1
        else
            local wide = false
            if code >= 0x1100 then
                for _, span in ipairs(WIDE) do
                    if code >= span[1] and code <= span[2] then wide = true break end
                end
            end
            if not (code >= 0x300 and code <= 0x36F) and code ~= 0x200B then width = width + (wide and 2 or 1) end
            at = utf8.offset(text, 2, at) or #text + 1
        end
    end
    return width
end

-- Cut text to at most the given display width, ending with an ellipsis when shortened.
--@param text string UTF-8 text.
--@param limit integer Maximum width.
--@return string Text that fits.
local function clip(text, limit)
    if M.width(text) <= limit then return text end
    local out, width = {}, 0
    for char in text:gmatch("[%z\1-\127\192-\255][\128-\191]*") do
        local size = M.width(char)
        if width + size > limit - 1 then break end
        out[#out + 1], width = char, width + size
    end
    return table.concat(out) .. "…"
end

-- Turn a cell value into single-line text.
--@param value any Cell value.
--@return string Text with line breaks and tabs replaced by spaces.
local function cell(value)
    if value == nil then return "" end
    local text = math.type(value) == "float" and string.format("%.6g", value) or tostring(value)
    return (text:gsub("[\r\n\t]", " "))
end

-- Collect the column names of records that came without them.
--@param rows table Rows of any kind.
--@return table|nil Names in alphabetical order after "name", nil when the first row is no record.
local function columns_of(rows)
    local first = rows[1]
    if type(first) ~= "table" or first[1] ~= nil or next(first) == nil then return nil end
    local seen, names = {}, {}
    for _, row in ipairs(rows) do
        for name in pairs(type(row) == "table" and row or {}) do
            if type(name) == "string" and not seen[name] then seen[name], names[#names + 1] = true, name end
        end
    end
    -- Put the name first.
    --@param left string Column name.
    --@param right string Column name.
    --@return boolean True when the first one comes first.
    table.sort(names, function(left, right)
        if (left == "name") ~= (right == "name") then return left == "name" end
        return left < right
    end)
    return names
end

-- Format rows as an aligned text table.
--@param rows table Arrays of values, records, or single values. Without options.header all fields of records are shown.
--@param options table|nil header (column names; for records also the keys), align (string of l, r or c per
-- column; numbers align right by default), max (column width limit, default 60), sep (default two spaces).
--@return string Table text without trailing spaces; a dashed rule separates the header.
function M.table(rows, options)
    local o = type(options) == "table" and options or {}
    local header, limit, sep = o.header or o[1] and o or columns_of(rows), math.tointeger(o.max) or 60, o.sep or "  "
    local grid, numeric, columns = {}, {}, header and #header or 0
    for index, row in ipairs(rows) do
        local line = {}
        if type(row) ~= "table" then row = { row } end
        if header and row[1] == nil and next(row) ~= nil then
            for column, name in ipairs(header) do line[column] = row[name] end
        else
            for column = 1, math.max(#row, columns) do line[column] = row[column] end
        end
        columns = math.max(columns, #row)
        grid[index] = line
    end
    local texts, widths = {}, {}
    for column = 1, columns do
        numeric[column] = true
        widths[column] = header and M.width(clip(cell(header[column]), limit)) or 0
    end
    for index, line in ipairs(grid) do
        local text = {}
        for column = 1, columns do
            local value = line[column]
            if value ~= nil and type(value) ~= "number" then numeric[column] = false end
            text[column] = clip(cell(value), limit)
            widths[column] = math.max(widths[column], M.width(text[column]))
        end
        texts[index] = text
    end
    -- Join one row of cells with padding.
    --@param values table Cell texts.
    --@return string Row text with trailing spaces removed.
    local function render(values)
        local parts = {}
        for column = 1, columns do
            local text = values[column] or ""
            local mode = o.align and o.align:sub(column, column) or ""
            if mode == "" then mode = numeric[column] and "r" or "l" end
            local pad = widths[column] - M.width(text)
            if mode == "r" then text = string.rep(" ", pad) .. text
            elseif mode == "c" then text = string.rep(" ", pad // 2) .. text .. string.rep(" ", pad - pad // 2)
            else text = text .. string.rep(" ", pad) end
            parts[column] = text
        end
        return (table.concat(parts, sep):gsub("%s+$", ""))
    end
    local out = {}
    if header then
        local names = {}
        for column = 1, columns do names[column] = clip(cell(header[column]), limit) end
        out[#out + 1] = render(names)
        local rule = {}
        for column = 1, columns do rule[column] = string.rep("-", widths[column]) end
        out[#out + 1] = table.concat(rule, sep)
    end
    for _, text in ipairs(texts) do out[#out + 1] = render(text) end
    return table.concat(out, "\n")
end

-- Format a byte count with binary units as Windows does (1 KB = 1024 bytes).
--@param bytes number Byte count.
--@param decimals integer|nil Digits after the point for KB and larger, default 1.
--@return string Text such as "512 B" or "1.5 MB".
function M.size(bytes, decimals)
    local units, value, unit = { "B", "KB", "MB", "GB", "TB", "PB" }, tonumber(bytes) or 0, 1
    local sign = value < 0 and "-" or ""
    value = math.abs(value)
    while value >= 1024 and unit < #units do value, unit = value / 1024, unit + 1 end
    if unit == 1 then return sign .. string.format("%d B", math.floor(value)) end
    return sign .. string.format("%." .. (math.tointeger(decimals) or 1) .. "f %s", value, units[unit])
end

-- Format a duration for people.
--@param seconds number Duration in seconds.
--@return string Text such as "850 ms", "12.3 s", "5m 03s", "2h 05m" or "3d 04h".
function M.duration(seconds)
    local value = tonumber(seconds) or 0
    local sign = value < 0 and "-" or ""
    value = math.abs(value)
    if value < 1 then return sign .. string.format("%d ms", math.floor(value * 1000 + 0.5)) end
    if value < 60 then return sign .. string.format("%.1f s", value) end
    local whole = math.floor(value + 0.5)
    if whole < 3600 then return sign .. string.format("%dm %02ds", whole // 60, whole % 60) end
    if whole < 86400 then return sign .. string.format("%dh %02dm", whole // 3600, whole % 3600 // 60) end
    return sign .. string.format("%dd %02dh", whole // 86400, whole % 86400 // 3600)
end

-- Format a number with thousands separators.
--@param value number Number to format.
--@param decimals integer|nil Digits after the point; integers keep none by default, floats two.
--@return string Text such as "1,234,567.89".
function M.number(value, decimals)
    local number = tonumber(value) or 0
    local places = math.tointeger(decimals) or (math.type(number) == "integer" and 0 or 2)
    local exact = places == 0 and math.type(number) == "integer"
    local text = exact and tostring(number) or string.format("%." .. places .. "f", number)
    local sign, whole, fraction = text:match("^(-?)(%d+)(.*)$")
    if not whole then return text end
    whole = whole:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
    return sign .. whole .. fraction
end

-- Show bytes as offset, hexadecimal and printable ASCII columns.
--@param bytes string Data to show.
--@param options table|nil offset (first address label, default 0), width (bytes per line, default 16),
-- limit (bytes shown, default 4096).
--@return string Dump lines; a final note counts the bytes not shown.
function M.hexdump(bytes, options)
    local o = type(options) == "table" and options or {}
    local base, width = math.tointeger(o.offset) or 0, math.tointeger(o.width) or 16
    local limit = math.min(#bytes, math.tointeger(o.limit) or 4096)
    local out = {}
    for start = 1, limit, width do
        local stop = math.min(start + width - 1, limit)
        local hex, text = {}, {}
        for at = start, stop do
            local byte = bytes:byte(at)
            hex[#hex + 1] = string.format("%02x", byte)
            text[#text + 1] = (byte >= 32 and byte < 127) and string.char(byte) or "."
        end
        out[#out + 1] = string.format("%08x  %-" .. (width * 3 - 1) .. "s  |%s|", base + start - 1,
            table.concat(hex, " "), table.concat(text))
    end
    if #bytes > limit then out[#out + 1] = "... " .. (#bytes - limit) .. " more bytes" end
    return table.concat(out, "\n")
end

return M
