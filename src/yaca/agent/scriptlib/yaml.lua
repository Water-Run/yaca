--[[
Author: WaterRun
Date: 2026-12-25
File: yaml.lua
Description: The lua tool's YAML module: documents read by the bundled libyaml parser under the YAML 1.2 core schema, and block-style output with quoting where a plain scalar would change meaning.
]]

local native = require("yaca.native")
local json = require("yaca.json")

local M = { null = json.null, version = native.script_yaml_version }

local ESCAPES = { ["\n"] = "\\n", ["\t"] = "\\t", ["\r"] = "\\r", ['"'] = '\\"', ["\\"] = "\\\\" }

-- Characters outside ASCII that YAML treats as line breaks or refuses unescaped: C1 controls with NEL, the line and
-- paragraph separators, the byte order mark and the two noncharacters.
local UNUSUAL = { "\194[\128-\159]", "\226\128[\168\169]", "\239\187\191", "\239\191[\190\191]" }

-- Tell whether a string holds a character that must be escaped although it is not ASCII.
--@param text string String value.
--@return boolean True when only a double-quoted scalar keeps the string intact.
local function unusual(text)
    for _, pattern in ipairs(UNUSUAL) do
        if text:find(pattern) then return true end
    end
    return false
end

-- Parse the first YAML document. Mapping keys stay strings; null mapping values are left out and null
-- sequence items become yaml.null. Anchors and aliases share tables and "<<" merges mappings.
--@param text string YAML text in UTF-8 or UTF-16 with a signature.
--@return any First document, nil for an empty or null document.
--@error Raises "yaml: line L column C: problem" for invalid input.
function M.decode(text)
    if type(text) ~= "string" then error("yaml.decode expects a string", 2) end
    return native.script_yaml_decode(text, false, json.null)
end

-- Parse every document of a YAML stream.
--@param text string YAML text.
--@return table Documents in order; a null document is yaml.null.
--@error Raises for invalid input.
function M.decode_all(text)
    if type(text) ~= "string" then error("yaml.decode_all expects a string", 2) end
    return native.script_yaml_decode(text, true, json.null)
end

-- Tell whether a plain scalar would read back as something other than the same string, under either
-- YAML 1.1 or 1.2 rules.
--@param text string Candidate scalar.
--@return boolean True when the text must be quoted.
local function needs_quotes(text)
    if text == "" or text:find("^[%s%-%?:,%[%]{}#&%*!|>'\"%%@`]") or text:find("%s$") then return true end
    if text:find(": ", 1, true) or text:find(" #", 1, true) or text:find(":$") or text:find("[%c\127]") then return true end
    local lower = text:lower()
    if lower == "null" or lower == "~" or lower == "true" or lower == "false" or lower == "yes" or lower == "no"
        or lower == "on" or lower == "off" or lower == "y" or lower == "n" then
        return true
    end
    -- A plain "<<" key merges another mapping, and three dots at the start of a line end the document.
    if text == "<<" or text:sub(1, 3) == "..." then return true end
    return unusual(text) or text:find("^[%+%-]?%.?%d") ~= nil or text:find("^[%+%-]?%.inf$") ~= nil or lower == ".nan"
end

-- Escape one character inside a double-quoted scalar.
--@param char string One byte.
--@return string Escape sequence.
local function escape_char(char)
    return ESCAPES[char] or string.format("\\x%02X", char:byte())
end

-- Escape one character outside ASCII inside a double-quoted scalar.
--@param char string UTF-8 sequence of a character up to U+FFFF.
--@return string Escape sequence.
local function escape_wide(char)
    return string.format("\\u%04X", utf8.codepoint(char))
end

-- Write a string as a double-quoted YAML scalar.
--@param text string String value.
--@return string Quoted scalar with escapes.
local function quoted(text)
    text = text:gsub('[%c"\\\127]', escape_char)
    if unusual(text) then
        for _, pattern in ipairs(UNUSUAL) do text = text:gsub(pattern, escape_wide) end
    end
    return '"' .. text .. '"'
end

-- Write a scalar value.
--@param value any nil, yaml.null, boolean, number or string.
--@return string YAML scalar text.
--@error Raises for functions, userdata and threads.
local function scalar(value)
    if value == nil or value == json.null then return "null" end
    local kind = type(value)
    if kind == "boolean" then return tostring(value) end
    if kind == "number" then
        if value ~= value then return ".nan" end
        if value == math.huge then return ".inf" end
        if value == -math.huge then return "-.inf" end
        return tostring(value)
    end
    if kind == "string" then return needs_quotes(value) and quoted(value) or value end
    error("yaml.encode cannot encode a " .. kind, 4)
end

-- Order mapping keys: numbers first, then strings.
--@param a any First key.
--@param b any Second key.
--@return boolean True when a sorts first.
local function key_order(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then return ta == "number" end
    if ta == "number" or ta == "string" then return a < b end
    return tostring(a) < tostring(b)
end

-- Tell whether a multi-line string can be written as a literal block. The first line sets the block's indentation, so
-- a string that begins with a space or an empty line would lose part of its text.
--@param value string String value.
--@return boolean True when it contains a line feed, no other special characters and does not start with white space.
local function literal_block(value)
    return value:find("\n", 1, true) ~= nil and not value:find("[%z\1-\8\11-\31\127]") and not value:find("^%s")
        and not unusual(value)
end

-- Write a value in block style.
--@param value any Value to write.
--@param indent string Indentation of the current level.
--@param out table Output lines.
--@param active table Tables being written, for cycle detection.
--@param prefix string Text that starts the first line: "key:", "-" or "" for the document.
--@return nil No return value.
--@effect Appends lines to out.
--@error Raises for a cycle or an unsupported value type.
local function emit(value, indent, out, active, prefix)
    local lead = indent .. prefix .. (prefix ~= "" and " " or "")
    local inner = prefix ~= "" and indent .. "  " or indent
    if type(value) == "string" and literal_block(value) then
        local trailing = #value:match("\n*$")
        out[#out + 1] = lead .. (trailing == 0 and "|-" or trailing == 1 and "|" or "|+")
        local body = trailing > 0 and value:sub(1, -2) or value
        for line in (body .. "\n"):gmatch("(.-)\n") do
            out[#out + 1] = line == "" and "" or (prefix == "" and "  " or inner) .. line
        end
        return
    end
    if type(value) ~= "table" or value == json.null then
        out[#out + 1] = lead .. scalar(value)
        return
    end
    if active[value] then error("yaml.encode found a cycle", 3) end
    if next(value) == nil then
        out[#out + 1] = lead .. (json.is_object(value) and "{}" or "[]")
        return
    end
    active[value] = true
    local header = #out + 1
    if prefix ~= "" then out[header] = indent .. prefix end
    if not json.is_object(value) then
        for _, item in ipairs(value) do emit(item, inner, out, active, "-") end
    else
        local keys = {}
        for key in pairs(value) do keys[#keys + 1] = key end
        table.sort(keys, key_order)
        for _, key in ipairs(keys) do
            local name = type(key) == "string" and (needs_quotes(key) and quoted(key) or key) or tostring(key)
            emit(value[key], inner, out, active, name .. ":")
        end
    end
    if prefix == "-" then
        table.remove(out, header)
        out[header] = indent .. "- " .. out[header]:sub(#inner + 1)
    end
    active[value] = nil
end

-- Write a value as a YAML document in block style with sorted mapping keys.
--@param value any Table, string, number, boolean, nil or yaml.null.
--@return string YAML text ending with a line feed.
--@error Raises for a cycle or for functions, userdata and threads.
function M.encode(value)
    local out = {}
    emit(value, "", out, {}, "")
    return table.concat(out, "\n") .. "\n"
end

return M
