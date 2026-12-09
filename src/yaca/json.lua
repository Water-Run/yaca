--[[
Author: WaterRun
Date: 2026-12-09
File: json.lua
Description: Small JSON encoder and decoder for model API traffic and saved sessions. Arrays and objects created empty can be marked explicitly so they keep their JSON type.
]]

local M = {}

--@metatable kinds Weak-keyed registry remembering tables explicitly marked as JSON arrays or objects.
--@field __mode string Fixed "k": marked tables are not kept alive by the registry.
local kinds = setmetatable({}, { __mode = "k" })

-- Sentinel decoded from and encoded to JSON null.
M.null = {}

-- Mark a table as a JSON array, even when empty.
--@param value table|nil Table to mark; a new table when nil.
--@return table The same table.
function M.array(value)
    value = value or {}
    kinds[value] = "array"
    return value
end

-- Mark a table as a JSON object, even when empty.
--@param value table|nil Table to mark; a new table when nil.
--@return table The same table.
function M.object(value)
    value = value or {}
    kinds[value] = "object"
    return value
end

local ESCAPES = {
    ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
    ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

-- Escape one control, quote or backslash character.
--@param character string Single matched byte.
--@return string JSON escape sequence.
local function escape_character(character)
    return ESCAPES[character] or string.format("\\u%04x", character:byte())
end

-- Encode a Lua string as a JSON string literal.
--@param value string UTF-8 text.
--@return string Quoted and escaped JSON string.
local function encode_string(value)
    return '"' .. value:gsub('[%c"\\]', escape_character) .. '"'
end

-- Decide whether a table encodes as an array.
--@param value table Table to inspect.
--@return boolean True for marked arrays and non-empty tables with keys 1..n only.
local function is_array(value)
    local kind = kinds[value]
    if kind then return kind == "array" end
    local count = 0
    for key in pairs(value) do
        if math.type(key) ~= "integer" or key < 1 then return false end
        count = count + 1
    end
    return count > 0 and count == #value
end

local encode_value

-- Encode a table as a JSON array or object with sorted object keys.
--@param value table Table to encode.
--@param out table Output buffer receiving string fragments.
--@param depth integer Current nesting depth.
--@return nil No return value.
--@error Raises an error for cycles deeper than 200 levels or unsupported keys.
local function encode_table(value, out, depth)
    if depth > 200 then error("json: nesting too deep") end
    if is_array(value) then
        out[#out + 1] = "["
        for index = 1, #value do
            if index > 1 then out[#out + 1] = "," end
            encode_value(value[index], out, depth + 1)
        end
        out[#out + 1] = "]"
        return
    end
    local keys = {}
    for key in pairs(value) do
        if type(key) ~= "string" then error("json: object keys must be strings") end
        keys[#keys + 1] = key
    end
    table.sort(keys)
    out[#out + 1] = "{"
    for index, key in ipairs(keys) do
        if index > 1 then out[#out + 1] = "," end
        out[#out + 1] = encode_string(key)
        out[#out + 1] = ":"
        encode_value(value[key], out, depth + 1)
    end
    out[#out + 1] = "}"
end

-- Encode any supported Lua value.
--@param value any nil, boolean, number, string, table or json.null.
--@param out table Output buffer receiving string fragments.
--@param depth integer Current nesting depth.
--@return nil No return value.
--@error Raises an error for functions, userdata, NaN or infinity.
encode_value = function(value, out, depth)
    local kind = type(value)
    if value == nil or value == M.null then
        out[#out + 1] = "null"
    elseif kind == "boolean" then
        out[#out + 1] = value and "true" or "false"
    elseif kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then error("json: invalid number") end
        out[#out + 1] = math.type(value) == "integer" and tostring(value) or string.format("%.17g", value)
    elseif kind == "string" then
        out[#out + 1] = encode_string(value)
    elseif kind == "table" then
        encode_table(value, out, depth)
    else
        error("json: cannot encode " .. kind)
    end
end

-- Encode a Lua value as compact JSON text.
--@param value any Value to encode.
--@return string JSON text.
--@error Raises an error for unsupported values.
function M.encode(value)
    local out = {}
    encode_value(value, out, 0)
    return table.concat(out)
end

-- Encode a code point as UTF-8.
--@param code integer Unicode scalar value.
--@return string UTF-8 bytes.
local function utf8_char(code)
    return utf8.char(code)
end

-- Decode JSON text into Lua values.
--@param text string JSON text.
--@return any|nil Decoded value, or nil on malformed input.
--@return string|nil Error description on failure.
function M.decode(text)
    local position = 1
    local decode_value

    -- Skip whitespace.
    --@param none Uses the enclosing position.
    --@return nil No return value.
    local function skip()
        position = text:find("[^ \t\r\n]", position) or #text + 1
    end

    -- Raise a positioned decode error.
    --@param message string Description of the problem.
    --@return nil Does not return.
    --@error Always raises the message with the byte offset.
    local function fail(message)
        error({ json = message .. " at byte " .. position }, 0)
    end

    -- Decode a string literal starting at the current position.
    --@param none Uses the enclosing position.
    --@return string Decoded UTF-8 text.
    local function decode_string()
        local parts = {}
        position = position + 1
        while true do
            local start = position
            local stop = text:find('["\\]', position)
            if not stop then fail("unterminated string") end
            parts[#parts + 1] = text:sub(start, stop - 1)
            position = stop + 1
            if text:sub(stop, stop) == '"' then break end
            local escape = text:sub(position, position)
            position = position + 1
            if escape == "u" then
                local code = tonumber(text:sub(position, position + 3), 16)
                if not code then fail("bad unicode escape") end
                position = position + 4
                if code >= 0xD800 and code <= 0xDBFF and text:sub(position, position + 1) == "\\u" then
                    local low = tonumber(text:sub(position + 2, position + 5), 16)
                    if low and low >= 0xDC00 and low <= 0xDFFF then
                        code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
                        position = position + 6
                    end
                end
                if code >= 0xD800 and code <= 0xDFFF then code = 0xFFFD end
                parts[#parts + 1] = utf8_char(code)
            else
                local map = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
                if not map[escape] then fail("bad escape") end
                parts[#parts + 1] = map[escape]
            end
        end
        return table.concat(parts)
    end

    -- Decode the value starting at the current position.
    --@param depth integer Current nesting depth.
    --@return any Decoded value.
    decode_value = function(depth)
        if depth > 200 then fail("nesting too deep") end
        skip()
        local character = text:sub(position, position)
        if character == "{" then
            local result = M.object({})
            position = position + 1
            skip()
            if text:sub(position, position) == "}" then
                position = position + 1
                return result
            end
            while true do
                skip()
                if text:sub(position, position) ~= '"' then fail("expected key") end
                local key = decode_string()
                skip()
                if text:sub(position, position) ~= ":" then fail("expected ':'") end
                position = position + 1
                result[key] = decode_value(depth + 1)
                skip()
                local separator = text:sub(position, position)
                position = position + 1
                if separator == "}" then return result end
                if separator ~= "," then fail("expected ',' or '}'") end
            end
        elseif character == "[" then
            local result = M.array({})
            position = position + 1
            skip()
            if text:sub(position, position) == "]" then
                position = position + 1
                return result
            end
            while true do
                result[#result + 1] = decode_value(depth + 1)
                skip()
                local separator = text:sub(position, position)
                position = position + 1
                if separator == "]" then return result end
                if separator ~= "," then fail("expected ',' or ']'") end
            end
        elseif character == '"' then
            return decode_string()
        elseif text:find("^true", position) then
            position = position + 4
            return true
        elseif text:find("^false", position) then
            position = position + 5
            return false
        elseif text:find("^null", position) then
            position = position + 4
            return M.null
        else
            local number = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", position)
            if not number or number == "" then fail("unexpected character") end
            position = position + #number
            return math.tointeger(tonumber(number)) or tonumber(number)
        end
    end

    -- Decode one complete document and reject trailing bytes.
    --@param none Uses the enclosing text.
    --@return any Decoded document.
    local function decode_document()
        local value = decode_value(0)
        skip()
        if position <= #text then fail("trailing characters") end
        return value
    end

    local ok, result = pcall(decode_document)
    if ok then return result end
    if type(result) == "table" and result.json then return nil, result.json end
    return nil, tostring(result)
end

-- Return nil for json.null and the value itself otherwise.
--@param value any Decoded value.
--@return any Value with json.null mapped to nil.
function M.value(value)
    if value == M.null then return nil end
    return value
end

return M
