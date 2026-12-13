--[[
Author: WaterRun
Date: 2026-12-14
File: regex.lua
Description: The lua tool's regex module: PCRE2 patterns with string-library style find, match, gmatch, gsub and split, plus exec for named groups. Byte positions are 1-based like string.find; compiled patterns are cached per run.
]]

local native = require("yaca.native")

local M = { version = native.script_pcre2_version }

--@metatable Pattern Compiled regex object returned by regex.compile.
--@field __index table The methods find, match, gmatch, gsub, split, exec and names.
--@field __tostring function Shows the source pattern.
local Pattern = {}
Pattern.__index = Pattern

local cache, cached = {}, 0

-- Compile a pattern, or reuse one compiled earlier in this run.
--@param pattern string|table Pattern text, or an object from regex.compile.
--@param flags string|nil Flag letters: i, m, s, x, u or b.
--@return table Compiled pattern object.
--@error Raises for a non-string pattern, an unknown flag or a syntax error.
local function compiled(pattern, flags)
    if getmetatable(pattern) == Pattern then return pattern end
    if type(pattern) ~= "string" then error("regex: pattern must be a string", 3) end
    if flags ~= nil and type(flags) ~= "string" then error("regex: flags must be a string", 3) end
    local key = (flags or "") .. "\0" .. pattern
    local object = cache[key]
    if not object then
        if cached >= 64 then cache, cached = {}, 0 end
        --@metatable Pattern Give the new pattern object the shared methods.
        object = setmetatable({ code = native.script_regex(pattern, flags), utf = not (flags or ""):find("b", 1, true),
            source = pattern }, Pattern)
        cache[key], cached = object, cached + 1
    end
    return object
end

-- Turn a string.find style start position into a 1-based byte position.
--@param subject string Subject text.
--@param init integer|nil Start position; negative values count from the end.
--@return integer Position from 1 through #subject + 1, or #subject + 2 when it lies beyond the end.
local function position(subject, init)
    init = math.tointeger(init) or 1
    if init < 0 then init = #subject + init + 1 end
    if init < 1 then init = 1 end
    if init > #subject + 1 then return #subject + 2 end
    return init
end

-- Advance one character after an empty match: one byte, then any UTF-8 continuation bytes.
--@param self table Pattern object.
--@param subject string Subject text.
--@param at integer Current position.
--@return integer Next position.
local function step(self, subject, at)
    at = at + 1
    if self.utf then
        while at <= #subject do
            local byte = subject:byte(at)
            if byte < 0x80 or byte > 0xbf then break end
            at = at + 1
        end
    end
    return at
end

-- Return the values a string.match style function yields for one match.
--@param subject string Subject text.
--@param first integer|nil First byte of the match, nil for no match.
--@param last integer|nil Last byte of the match.
--@param ... string|boolean Group values.
--@return string|boolean|nil The groups, or the whole match when the pattern has none; nil for no match.
local function captures(subject, first, last, ...)
    if not first then return nil end
    if select("#", ...) == 0 then return subject:sub(first, last) end
    return ...
end

-- Visit successive non-overlapping matches, retrying after an empty match as PCRE2 recommends.
--@param self table Pattern object.
--@param subject string Subject text.
--@return function Iterator returning the packed results of code:exec, or nil when done.
local function matches(self, subject)
    local at, retry = 1, false
    -- Find the next match after the previous one.
    --@param none Uses the enclosing position state.
    --@return table|nil Packed first, last and group values.
    --@effect Advances the enclosing position.
    return function()
        while at <= #subject + 1 do
            local result = table.pack(self.code:exec(subject, at, retry))
            if result[1] then
                if result[2] < result[1] then at, retry = result[1], true
                else at, retry = result[2] + 1, false end
                return result
            end
            if not retry then return nil end
            at, retry = step(self, subject, at), false
        end
        return nil
    end
end

-- Find the first match like string.find.
--@param self table Pattern object.
--@param subject string Subject text.
--@param init integer|nil Start position.
--@return integer|nil First byte, or nil when there is no match.
--@return integer|nil Last byte.
--@return ... string|boolean Group values; false for a group that did not take part.
function Pattern:find(subject, init)
    return self.code:exec(subject, position(subject, init))
end

-- Return the groups of the first match, or the whole match when the pattern has no groups.
--@param self table Pattern object.
--@param subject string Subject text.
--@param init integer|nil Start position.
--@return ... string|boolean|nil Match values, nil when there is no match.
function Pattern:match(subject, init)
    return captures(subject, self.code:exec(subject, position(subject, init)))
end

-- Iterate over all matches like string.gmatch.
--@param self table Pattern object.
--@param subject string Subject text.
--@return function Iterator returning the groups, or the whole match, of each match.
function Pattern:gmatch(subject)
    local next_match = matches(self, subject)
    -- Return the values of the next match.
    --@param none Uses the enclosing iterator.
    --@return ... string|boolean|nil Match values, nil when finished.
    return function()
        local result = next_match()
        if result then return captures(subject, table.unpack(result, 1, result.n)) end
        return nil
    end
end

-- Split a replacement template into literal text and group references.
--@param template string Text with $0..$99, ${number}, ${name} and $$.
--@return table Parts: strings for literal text, numbers or {name} tables for references.
--@error Raises on a malformed reference.
local function parse_template(template)
    local parts, at = {}, 1
    while at <= #template do
        local dollar = template:find("$", at, true)
        if not dollar then parts[#parts + 1] = template:sub(at) break end
        if dollar > at then parts[#parts + 1] = template:sub(at, dollar - 1) end
        local digits = template:match("^%d%d?", dollar + 1)
        local braced = template:match("^{([%w_]+)}", dollar + 1)
        if template:sub(dollar + 1, dollar + 1) == "$" then
            parts[#parts + 1], at = "$", dollar + 2
        elseif digits then
            parts[#parts + 1], at = tonumber(digits), dollar + 1 + #digits
        elseif braced then
            parts[#parts + 1], at = tonumber(braced) or { braced }, dollar + 3 + #braced
        else
            error("regex: invalid replacement reference at position " .. dollar .. " (use $1, ${name} or $$)", 4)
        end
    end
    return parts
end

-- Replace matches like string.gsub. Templates use $0 for the match, $1..$99 and ${name} for groups.
--@param self table Pattern object.
--@param subject string Subject text.
--@param repl string|table|function Template, lookup table keyed by the first group (or match), or function
-- receiving the groups (or match). A false or nil lookup or result keeps the original text.
--@param limit integer|nil Maximum number of replacements.
--@return string Resulting text.
--@return integer Number of matches replaced.
--@error Raises for an invalid replacement type, template or value.
function Pattern:gsub(subject, repl, limit)
    local kind = type(repl)
    if kind ~= "string" and kind ~= "table" and kind ~= "function" and kind ~= "number" then
        error("regex: replacement must be a string, table or function", 2)
    end
    local template = (kind == "string" or kind == "number") and parse_template(tostring(repl))
    local names = template and self.code:names()
    local out, copied, count = {}, 1, 0
    for result in matches(self, subject) do
        if limit and count >= limit then break end
        local first, last = result[1], result[2]
        local whole, value = subject:sub(first, last), nil
        if template then
            local pieces = {}
            for index, part in ipairs(template) do
                if type(part) == "string" then pieces[index] = part
                else
                    local group = type(part) == "table" and names[part[1]] or part
                    if group == nil then error("regex: unknown group name " .. tostring(part[1]), 2) end
                    local text = group == 0 and whole or result[group + 2]
                    if text == nil and group > result.n - 2 then error("regex: no group " .. group, 2) end
                    pieces[index] = text or ""
                end
            end
            value = table.concat(pieces)
        else
            if kind == "table" then value = repl[result.n > 2 and result[3] or whole]
            elseif result.n > 2 then value = repl(table.unpack(result, 3, result.n))
            else value = repl(whole) end
            if value == nil or value == false then value = whole
            elseif type(value) == "number" then value = tostring(value)
            elseif type(value) ~= "string" then error("regex: invalid replacement value (a " .. type(value) .. ")", 2) end
        end
        out[#out + 1] = subject:sub(copied, first - 1)
        out[#out + 1] = value
        copied = math.max(copied, last + 1)
        count = count + 1
    end
    out[#out + 1] = subject:sub(copied)
    return table.concat(out), count
end

-- Split text at each non-empty match. Group values are not included.
--@param self table Pattern object.
--@param subject string Subject text.
--@param limit integer|nil Maximum number of pieces; the last piece keeps the rest of the text.
--@return table Pieces in order, including empty pieces between adjacent separators.
function Pattern:split(subject, limit)
    local pieces, start = {}, 1
    for result in matches(self, subject) do
        if limit and #pieces >= limit - 1 then break end
        if result[2] >= result[1] then
            pieces[#pieces + 1] = subject:sub(start, result[1] - 1)
            start = result[2] + 1
        end
    end
    pieces[#pieces + 1] = subject:sub(start)
    return pieces
end

-- Describe the first match in a table.
--@param self table Pattern object.
--@param subject string Subject text.
--@param init integer|nil Start position.
--@return table|nil {[0] = match, [1..n] = groups (false when unset), name = group, start =, stop =}; nil for no match.
function Pattern:exec(subject, init)
    local result = table.pack(self.code:exec(subject, position(subject, init)))
    if not result[1] then return nil end
    local found = { [0] = subject:sub(result[1], result[2]), start = result[1], stop = result[2] }
    for index = 3, result.n do found[index - 2] = result[index] end
    for name, group in pairs(self.code:names()) do found[name] = found[group] end
    return found
end

-- Map named groups to their numbers.
--@param self table Pattern object.
--@return table Group numbers keyed by name.
function Pattern:names()
    return self.code:names()
end

-- Show the pattern text.
--@param self table Pattern object.
--@return string Description including the source pattern.
function Pattern.__tostring(self)
    return "regex(" .. self.source .. ")"
end

-- Compile a pattern for repeated use.
--@param pattern string PCRE2 pattern.
--@param flags string|nil Flag letters.
--@return table Pattern object with the same methods as the module, without the pattern argument.
--@error Raises for an unknown flag or a syntax error.
function M.compile(pattern, flags)
    return compiled(pattern, flags)
end

-- Module form of Pattern:find.
--@param subject string Subject text.
--@param pattern string|table Pattern text or compiled pattern.
--@param init integer|nil Start position.
--@param flags string|nil Flag letters.
--@return integer|nil First byte, or nil when there is no match.
--@return integer|nil Last byte.
--@return ... string|boolean Group values.
--@error Raises for an invalid pattern.
function M.find(subject, pattern, init, flags)
    return compiled(pattern, flags):find(subject, init)
end

-- Module form of Pattern:match.
--@param subject string Subject text.
--@param pattern string|table Pattern text or compiled pattern.
--@param init integer|nil Start position.
--@param flags string|nil Flag letters.
--@return ... string|boolean|nil Groups or the whole match; nil when there is no match.
--@error Raises for an invalid pattern.
function M.match(subject, pattern, init, flags)
    return compiled(pattern, flags):match(subject, init)
end

-- Module form of Pattern:gmatch.
--@param subject string Subject text.
--@param pattern string|table Pattern text or compiled pattern.
--@param flags string|nil Flag letters.
--@return function Iterator over matches.
--@error Raises for an invalid pattern.
function M.gmatch(subject, pattern, flags)
    return compiled(pattern, flags):gmatch(subject)
end

-- Module form of Pattern:gsub.
--@param subject string Subject text.
--@param pattern string|table Pattern text or compiled pattern.
--@param repl string|table|function Replacement.
--@param limit integer|nil Maximum number of replacements.
--@param flags string|nil Flag letters.
--@return string Resulting text.
--@return integer Number of replacements.
--@error Raises for an invalid pattern or replacement.
function M.gsub(subject, pattern, repl, limit, flags)
    return compiled(pattern, flags):gsub(subject, repl, limit)
end

-- Module form of Pattern:split.
--@param subject string Subject text.
--@param pattern string|table Separator pattern or compiled pattern.
--@param limit integer|nil Maximum number of pieces.
--@param flags string|nil Flag letters.
--@return table Pieces.
--@error Raises for an invalid pattern.
function M.split(subject, pattern, limit, flags)
    return compiled(pattern, flags):split(subject, limit)
end

-- Module form of Pattern:exec.
--@param subject string Subject text.
--@param pattern string|table Pattern text or compiled pattern.
--@param init integer|nil Start position.
--@param flags string|nil Flag letters.
--@return table|nil Match table, or nil.
--@error Raises for an invalid pattern.
function M.exec(subject, pattern, init, flags)
    return compiled(pattern, flags):exec(subject, init)
end

-- Escape text so it matches literally inside a pattern.
--@param text string Literal text.
--@return string Pattern text.
function M.escape(text)
    return (text:gsub("[%^%$%\\%.%*%+%?%(%)%[%]%{%}%|%-/#%s]", "\\%0"))
end

return M
