--[[
Author: WaterRun
Date: 2026-12-25
File: toml.lua
Description: The lua tool's TOML reader: TOML 1.0 documents (tables, arrays of tables, inline tables, dotted keys, all string forms, integers in four bases, floats, booleans) to Lua tables. Dates and times stay text; arrays are marked for json.encode.
]]

local json = require("yaca.json")

local M = {}

local ESCAPES = { b = "\b", t = "\t", n = "\n", f = "\f", r = "\r", e = "\27", ['"'] = '"', ["\\"] = "\\" }

-- Parse a TOML document.
--@param text string TOML text, optionally starting with a UTF-8 signature.
--@return table Root table.
--@error Raises "toml: line N: problem" for invalid syntax, duplicate keys or redefined tables.
function M.decode(text)
    if type(text) ~= "string" then error("toml.decode expects a string", 2) end
    if text:sub(1, 3) == "\239\187\191" then text = text:sub(4) end
    local pos, root = 1, {}
    local current = root
    local defined, inline, arrays = {}, {}, {}

    -- Raise an error that names the current line.
    --@param message string Problem description.
    --@return nil Does not return.
    --@error Always raises.
    local function fail(message)
        local _, lines = text:sub(1, pos - 1):gsub("\n", "")
        error("toml: line " .. (lines + 1) .. ": " .. message, 0)
    end

    -- Return the character at the current position.
    --@param none Uses the parser position.
    --@return string One byte, or "" at the end.
    local function char()
        return text:sub(pos, pos)
    end

    -- Skip spaces and tabs.
    --@param none Uses the parser position.
    --@return nil No return value.
    --@effect Advances the position.
    local function skip_space()
        pos = text:find("[^ \t]", pos) or #text + 1
    end

    -- Skip whitespace, line breaks and comments, as allowed inside arrays.
    --@param none Uses the parser position.
    --@return nil No return value.
    --@effect Advances the position.
    local function skip_blank()
        while true do
            skip_space()
            local c = char()
            if c == "#" then pos = text:find("\n", pos, true) or #text + 1
            elseif c == "\n" then pos = pos + 1
            elseif c == "\r" and text:sub(pos + 1, pos + 1) == "\n" then pos = pos + 2
            else return end
        end
    end

    -- Require the end of a line, allowing a trailing comment.
    --@param none Uses the parser position.
    --@return nil No return value.
    --@effect Advances past the line break.
    --@error Raises when other text follows.
    local function end_line()
        skip_space()
        if char() == "#" then pos = text:find("\n", pos, true) or #text + 1 end
        local c = char()
        if c == "\n" then pos = pos + 1
        elseif c == "\r" and text:sub(pos + 1, pos + 1) == "\n" then pos = pos + 2
        elseif c ~= "" then fail("unexpected text '" .. text:sub(pos, pos + 15) .. "'") end
    end

    -- Read one escape sequence after a backslash.
    --@param none Uses the parser position, which is at the backslash.
    --@return string Decoded UTF-8 text.
    --@effect Advances past the escape.
    --@error Raises for an unknown escape or an invalid code point.
    local function escape()
        local kind = text:sub(pos + 1, pos + 1)
        if ESCAPES[kind] then pos = pos + 2 return ESCAPES[kind] end
        local size = kind == "u" and 4 or kind == "U" and 8 or kind == "x" and 2 or nil
        local digits = size and text:sub(pos + 2, pos + 1 + size)
        if not digits or #digits ~= size or digits:find("%X") then fail("invalid escape \\" .. kind) end
        local code = tonumber(digits, 16)
        if code > 0x10FFFF or (code >= 0xD800 and code <= 0xDFFF) then fail("invalid code point \\" .. kind .. digits) end
        pos = pos + 2 + size
        return utf8.char(code)
    end

    -- Read a basic or literal string in single-line or multi-line form.
    --@param none Uses the parser position, which is at the opening quote.
    --@return string String value.
    --@effect Advances past the closing quote.
    --@error Raises for an unterminated string or a bad escape.
    local function read_string()
        local quote = char()
        local multi = text:sub(pos, pos + 2) == quote:rep(3)
        local parts = {}
        pos = pos + (multi and 3 or 1)
        if multi then
            if char() == "\n" then pos = pos + 1
            elseif text:sub(pos, pos + 1) == "\r\n" then pos = pos + 2 end
        end
        while true do
            local c = char()
            if c == "" then fail("unterminated string") end
            if c == quote then
                if not multi then pos = pos + 1 break end
                local run = text:match("^" .. quote .. "+", pos)
                if #run >= 3 then
                    parts[#parts + 1] = quote:rep(math.min(#run - 3, 2))
                    pos = pos + math.min(#run, 5)
                    break
                end
                parts[#parts + 1] = run
                pos = pos + #run
            elseif c == "\\" and quote == '"' then
                if multi and text:find("^\\[ \t]*\r?\n", pos) then
                    pos = text:find("[^ \t\r\n]", pos + 1) or #text + 1
                else
                    parts[#parts + 1] = escape()
                end
            elseif (c == "\n" or c == "\r") and not multi then
                fail("line break in a single-line string")
            else
                local stop = text:find(quote == '"' and '["\\\r\n]' or "['\r\n]", pos + 1) or #text + 1
                if multi and (c == "\n" or c == "\r") then stop = pos + 1 end
                parts[#parts + 1] = text:sub(pos, stop - 1)
                pos = stop
            end
        end
        return table.concat(parts)
    end

    -- Read a key, which may be dotted, bare or quoted.
    --@param none Uses the parser position.
    --@return table Key parts.
    --@effect Advances past the key.
    --@error Raises for an empty or invalid key.
    local function read_key()
        local parts = {}
        while true do
            skip_space()
            local c = char()
            if c == '"' or c == "'" then
                if text:sub(pos, pos + 2) == c:rep(3) then fail("multi-line strings cannot be keys") end
                parts[#parts + 1] = read_string()
            else
                local first, last = text:find("^[%w_%-]+", pos)
                if not first then fail("invalid key") end
                parts[#parts + 1] = text:sub(first, last)
                pos = last + 1
            end
            skip_space()
            if char() ~= "." then return parts end
            pos = pos + 1
        end
    end

    -- Convert a number, date or time token.
    --@param none Uses the parser position.
    --@return number|string Integer, float, or the text of a date or time.
    --@effect Advances past the token.
    --@error Raises for an invalid number.
    local function read_scalar()
        local day, clock = text:match("^(%d%d%d%d%-%d%d%-%d%d)[Tt ](%d%d:%d%d:?%d?%d?[%.%d]*)", pos)
        if day then
            local value = text:sub(pos, pos + #day + #clock)
            local after = pos + #value
            local zone = text:match("^[Zz]", after) or text:match("^[%+%-]%d%d:%d%d", after)
            if zone then value = value .. zone end
            pos = pos + #value
            return value
        end
        local plain = text:match("^%d%d%d%d%-%d%d%-%d%d", pos) or text:match("^%d%d:%d%d:%d%d[%.%d]*", pos)
        if plain then pos = pos + #plain return plain end
        local token = text:match("^[%w_%.%+%-]+", pos)
        if not token then fail("expected a value") end
        pos = pos + #token
        local sign, rest = token:match("^([%+%-]?)(.*)$")
        if rest == "inf" then return sign == "-" and -math.huge or math.huge end
        if rest == "nan" then return 0 / 0 end
        local base = token:match("^0([xob])")
        if base then
            local digits = token:sub(3)
            local valid = ({ x = "^[%x]+$", o = "^[0-7]+$", b = "^[01]+$" })[base]
            local clean = digits:gsub("_", "")
            if digits:find("^_") or digits:find("_$") or digits:find("__") or not clean:find(valid) then fail("invalid number " .. token) end
            return math.tointeger(tonumber(clean, ({ x = 16, o = 8, b = 2 })[base]))
        end
        if token:find("__") or token:find("_$") or token:find("[^%d]_") or token:find("_[^%d]") then fail("invalid number " .. token) end
        local clean = token:gsub("_", "")
        local int_part = clean:match("^[%+%-]?(%d+)")
        if not int_part or (#int_part > 1 and int_part:sub(1, 1) == "0") then fail("invalid number " .. token) end
        if clean:find("^[%+%-]?%d+$") then
            return math.tointeger(tonumber(clean)) or fail("integer out of range " .. token)
        end
        if not (clean:find("^[%+%-]?%d+%.%d+$") or clean:find("^[%+%-]?%d+[eE][%+%-]?%d+$")
            or clean:find("^[%+%-]?%d+%.%d+[eE][%+%-]?%d+$")) then
            fail("invalid number " .. token)
        end
        return tonumber(clean) + 0.0
    end

    local read_value

    -- Store a value under a dotted key, creating intermediate tables.
    --@param tbl table Table receiving the key.
    --@param keys table Key parts.
    --@param value any Value to store.
    --@return nil No return value.
    --@effect Modifies tbl and its subtables.
    --@error Raises for a duplicate key or a key that is not a table.
    local function assign(tbl, keys, value)
        for index = 1, #keys - 1 do
            local key = keys[index]
            local next_table = tbl[key]
            if next_table == nil then
                next_table = {}
                tbl[key] = next_table
            elseif type(next_table) ~= "table" or inline[next_table] or arrays[next_table] then
                fail("cannot add keys to '" .. key .. "'")
            end
            tbl = next_table
        end
        local last = keys[#keys]
        if tbl[last] ~= nil then fail("duplicate key '" .. last .. "'") end
        tbl[last] = value
    end

    -- Read an inline table and mark it and its subtables as closed.
    --@param none Uses the parser position, which is at "{".
    --@return table Table value.
    --@effect Advances past "}".
    --@error Raises for invalid syntax.
    local function read_inline()
        local result = {}
        pos = pos + 1
        skip_blank()
        if char() == "}" then pos = pos + 1 inline[result] = true return json.object(result) end
        while true do
            local keys = read_key()
            skip_space()
            if char() ~= "=" then fail("expected '=' in inline table") end
            pos = pos + 1
            skip_space()
            assign(result, keys, read_value())
            skip_blank()
            local c = char()
            if c == "," then
                pos = pos + 1
                skip_blank()
                if char() == "}" then pos = pos + 1 break end
            elseif c == "}" then pos = pos + 1 break
            else fail("expected ',' or '}' in inline table") end
        end
        -- Close a table and every table nested in it.
        --@param tbl table Table to mark.
        --@return nil No return value.
        --@effect Records the tables in the closed set.
        local function close(tbl)
            inline[tbl] = true
            for _, item in pairs(tbl) do if type(item) == "table" and not arrays[item] then close(item) end end
        end
        close(result)
        return result
    end

    -- Read any value.
    --@param none Uses the parser position.
    --@return any Lua value.
    --@effect Advances past the value.
    --@error Raises for invalid syntax.
    read_value = function()
        local c = char()
        if c == '"' or c == "'" then return read_string() end
        if c == "[" then
            -- A later [header] cannot reopen this array. Keys below it would vanish from the result.
            local items = json.array({})
            inline[items] = true
            pos = pos + 1
            while true do
                skip_blank()
                if char() == "]" then pos = pos + 1 return items end
                items[#items + 1] = read_value()
                skip_blank()
                local d = char()
                if d == "," then pos = pos + 1
                elseif d == "]" then pos = pos + 1 return items
                else fail("expected ',' or ']' in array") end
            end
        end
        if c == "{" then return read_inline() end
        if text:find("^true", pos) and not text:find("^[%w_]", pos + 4) then pos = pos + 4 return true end
        if text:find("^false", pos) and not text:find("^[%w_]", pos + 5) then pos = pos + 5 return false end
        return read_scalar()
    end

    -- Find or create the table a header names, descending into the last element of arrays of tables.
    --@param keys table Header key parts except the last.
    --@return table Parent table.
    --@error Raises when a part names a value that is not a table.
    local function walk(keys)
        local tbl = root
        for index = 1, #keys do
            local key = keys[index]
            local next_table = tbl[key]
            if next_table == nil then
                next_table = {}
                tbl[key] = next_table
            elseif arrays[next_table] then
                next_table = next_table[#next_table]
            elseif type(next_table) ~= "table" or inline[next_table] then
                fail("'" .. key .. "' is not a table")
            end
            tbl = next_table
        end
        return tbl
    end

    while pos <= #text do
        skip_blank()
        if pos > #text then break end
        if char() == "[" then
            local array = text:sub(pos, pos + 1) == "[["
            pos = pos + (array and 2 or 1)
            local keys = read_key()
            skip_space()
            if text:sub(pos, pos + (array and 1 or 0)) ~= (array and "]]" or "]") then fail("expected ']' after table name") end
            pos = pos + (array and 2 or 1)
            local last = table.remove(keys)
            local parent = walk(keys)
            local existing = parent[last]
            if array then
                if existing == nil then
                    existing = json.array({})
                    arrays[existing] = true
                    parent[last] = existing
                elseif not arrays[existing] then
                    fail("'" .. last .. "' is not an array of tables")
                end
                current = {}
                existing[#existing + 1] = current
            else
                if existing == nil then
                    existing = {}
                    parent[last] = existing
                elseif type(existing) ~= "table" or inline[existing] or arrays[existing] or defined[existing] then
                    fail("table '" .. last .. "' is defined twice")
                end
                defined[existing] = true
                current = existing
            end
            end_line()
        else
            local keys = read_key()
            skip_space()
            if char() ~= "=" then fail("expected '=' after key") end
            pos = pos + 1
            skip_space()
            assign(current, keys, read_value())
            end_line()
        end
    end
    return root
end

return M
