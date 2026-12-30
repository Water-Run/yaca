--[[
Author: WaterRun
Date: 2026-12-30
File: glob.lua
Description: The lua tool's glob module: case-insensitive wildcard matching with *, ?, [...], {a,b} and ** directories, bounded recursive search and a depth-first directory walker that does not follow junctions or symbolic links. Returned paths use forward slashes.
]]

local native = require("yaca.native")
local util = require("yaca.util")

local M = {}

-- Expand {a,b} alternatives, innermost first, into separate patterns.
--@param pattern string Wildcard pattern.
--@return table Patterns without braces (at most 256).
--@error Raises when the expansion would exceed 256 patterns.
local function expand(pattern)
    local open = pattern:find("{", 1, true)
    if not open then return { pattern } end
    local depth, close, cuts = 0, nil, {}
    for at = open, #pattern do
        local char = pattern:sub(at, at)
        if char == "{" then depth = depth + 1
        elseif char == "}" then
            depth = depth - 1
            if depth == 0 then close = at break end
        elseif char == "," and depth == 1 then cuts[#cuts + 1] = at end
    end
    if not close then return { pattern } end
    local head, tail, results = pattern:sub(1, open - 1), pattern:sub(close + 1), {}
    local start = open + 1
    cuts[#cuts + 1] = close
    for _, cut in ipairs(cuts) do
        for _, option in ipairs(expand(head .. pattern:sub(start, cut - 1) .. tail)) do
            results[#results + 1] = option
            if #results > 256 then error("glob: too many {} alternatives", 4) end
        end
        start = cut + 1
    end
    return results
end

-- Convert one path segment of a wildcard pattern to an anchored Lua pattern for lower-case names.
--@param segment string Segment without slashes.
--@return string Lua pattern.
local function segment_pattern(segment)
    local out, at = { "^" }, 1
    segment = segment:lower()
    while at <= #segment do
        local char = segment:sub(at, at)
        if char == "*" then
            out[#out + 1] = ".*"
        elseif char == "?" then
            out[#out + 1] = "[%z\1-\127\194-\244][\128-\191]*"
        elseif char == "[" and segment:find("]", at + 2, true) then
            local close = segment:find("]", at + 2, true)
            local body = segment:sub(at + 1, close - 1)
            local negate = body:match("^[!^]")
            if negate then body = body:sub(2) end
            out[#out + 1] = "[" .. (negate and "^" or "") .. body:gsub("%%", "%%%%"):gsub("%]", "%%]") .. "]"
            at = close
        else
            out[#out + 1] = char:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
        end
        at = at + 1
    end
    out[#out + 1] = "$"
    return table.concat(out)
end

-- Split a path or pattern into segments, ignoring empty and "." segments.
--@param text string Path with / or \ separators.
--@return table Segments.
local function segments(text)
    local parts = {}
    for part in text:gsub("\\", "/"):gmatch("[^/]+") do
        if part ~= "." then parts[#parts + 1] = part end
    end
    return parts
end

-- Compile a wildcard pattern into alternatives of segment lists.
--@param pattern string Wildcard pattern.
--@return table Alternatives; each is a list whose items are "**" or anchored Lua patterns.
--@error Raises for a non-string pattern.
local function compile(pattern)
    if type(pattern) ~= "string" then error("glob: pattern must be a string", 3) end
    local alternatives = {}
    for _, option in ipairs(expand(pattern)) do
        local list = {}
        for _, part in ipairs(segments(option)) do
            list[#list + 1] = part == "**" and "**" or segment_pattern(part)
        end
        alternatives[#alternatives + 1] = list
    end
    return alternatives
end

-- Match path segments against compiled pattern segments.
--@param parts table Lower-case path segments.
--@param pi integer Next path segment.
--@param list table Compiled pattern segments.
--@param si integer Next pattern segment.
--@return boolean True when the remaining path matches.
local function match_parts(parts, pi, list, si)
    while true do
        local item = list[si]
        if item == nil then return pi > #parts end
        if item == "**" then
            if si == #list then return true end
            for k = pi, #parts do
                if match_parts(parts, k, list, si + 1) then return true end
            end
            return false
        end
        local part = parts[pi]
        if part == nil or not part:find(item) then return false end
        pi, si = pi + 1, si + 1
    end
end

-- Order directory entries by name without regard to case.
--@param a table First entry.
--@param b table Second entry.
--@return boolean True when a sorts first.
local function by_name(a, b)
    return a.name:lower() < b.name:lower()
end

-- Order paths without regard to case.
--@param a string First path.
--@param b string Second path.
--@return boolean True when a sorts first.
local function by_path(a, b)
    return a:lower() < b:lower()
end

-- Test a compiled pattern against a path.
--@param alternatives table Result of compile.
--@param path string Relative path with / or \ separators.
--@return boolean True when any alternative matches.
local function matches(alternatives, path)
    local parts = segments(path:lower())
    for _, list in ipairs(alternatives) do
        if match_parts(parts, 1, list, 1) then return true end
    end
    return false
end

-- Test whether a path matches a wildcard pattern, ignoring case. * and ? stay within one segment,
-- ** spans any number of directories, [abc] and [!a-z] are sets and {a,b} lists alternatives.
--@param path string Path to test, with / or \ separators.
--@param pattern string Wildcard pattern.
--@return boolean True when the whole path matches.
--@error Raises for a non-string pattern.
function M.match(path, pattern)
    return matches(compile(pattern), tostring(path))
end

-- Split a wildcard at semicolons and at commas outside braces, but only into parts that are wildcards themselves. A
-- comma also occurs in names, and a part of such a name must not choose other files.
--@param text string Lowercase wildcard.
--@return table Parts, or the whole text as the only one.
local function split(text)
    local parts, depth, from = {}, 0, 1
    for at = 1, #text + 1 do
        local char = text:sub(at, at)
        if char == "{" then depth = depth + 1
        elseif char == "}" then depth = depth - 1
        elseif char == "" or (char == ";" or char == ",") and depth <= 0 then
            parts[#parts + 1], from = util.trim(text:sub(from, at - 1)), at + 1
            if not parts[#parts]:find("[*?]") then return { text } end
        end
    end
    return parts
end

-- Prepare the wildcard with which the search and edit tools choose files. Beyond * and ? it understands sets, {a,b},
-- several wildcards separated by ; or a comma, and with a slash the path below the folder. A name that contains such
-- characters itself is chosen as well.
--@param pattern string Wildcard as the model wrote it.
--@return function Takes a lowercase file name, its full path and the folder searched. Returns true for a chosen file.
function M.filter(pattern)
    local literal, choices = pattern:lower(), {}
    if literal:find("[%[{;,/\\]") then
        for _, part in ipairs(split(literal)) do
            local ok, compiled = pcall(compile, part)
            if ok then
                choices[#choices + 1] = { compiled = compiled, absolute = util.is_absolute(part), path = part:find("[/\\]") }
            end
        end
    end
    -- Test one file.
    --@param name string Lowercase file name.
    --@param path string Full path of the file.
    --@param root string Folder that is searched.
    --@return boolean True when the wildcard chooses the file.
    return function(name, path, root)
        if util.glob_match(name, literal) then return true end
        for _, choice in ipairs(choices) do
            if matches(choice.compiled, choice.absolute and path or choice.path and path:sub(#root + 1) or name) then return true end
        end
        return false
    end
end

-- Create the module bound to one workspace.
--@param resolve function Maps a relative or absolute path to an absolute path in the workspace.
--@return table Module with match, find and walk.
function M.new(resolve)
    local module = { match = M.match }

    -- List one directory sorted by name, or report why it cannot be listed.
    --@param directory string Path as given by the script.
    --@return table|nil Entries {name, dir, reparse, size, mtime}.
    --@return string|nil Message when the directory cannot be listed.
    local function list(directory)
        local entries, message = native.fs_list(resolve(directory))
        if not entries then return nil, message end
        table.sort(entries, by_name)
        return entries
    end

    -- Walk a directory tree depth-first in name order. Junctions and symbolic links are reported but not entered.
    --@param directory string|nil Start directory, default the workspace.
    --@param options table|nil depth (default 64, 1 lists only the start directory) and max entries (default 100000).
    --@return function Iterator returning path and entry {name, dir, reparse, size, mtime} for each item.
    --@error Raises when the start directory cannot be listed.
    function module.walk(directory, options)
        directory = directory or "."
        local o = type(options) == "table" and options or {}
        local max_depth, limit = math.tointeger(o.depth) or 64, math.tointeger(o.max) or 100000
        local entries, message = list(directory)
        if not entries then error("glob.walk: " .. tostring(message), 2) end
        local prefix = directory:gsub("\\", "/"):gsub("/+$", "")
        prefix = (prefix == "." or prefix == "") and "" or prefix .. "/"
        local stack, seen = { { prefix = prefix, entries = entries, index = 0, depth = 1 } }, 0
        -- Return the next entry of the walk.
        --@param none Uses the enclosing stack.
        --@return string|nil Path of the entry, nil when the walk is complete.
        --@return table|nil Entry table.
        --@effect Lists directories as they are entered.
        return function()
            while #stack > 0 and seen < limit do
                local top = stack[#stack]
                top.index = top.index + 1
                local entry = top.entries[top.index]
                if not entry then
                    table.remove(stack)
                else
                    seen = seen + 1
                    local path = top.prefix .. entry.name
                    if entry.dir and not entry.reparse and top.depth < max_depth then
                        local children = list(path)
                        if children then
                            stack[#stack + 1] = { prefix = path .. "/", entries = children, index = 0, depth = top.depth + 1 }
                        end
                    end
                    return path, entry
                end
            end
            return nil
        end
    end

    -- Find files matching a wildcard pattern relative to the workspace or an absolute base.
    --@param pattern string Pattern such as "logs/**/*.log" or "C:/Windows/Logs/*.log".
    --@param options table|nil dirs = true to include directories, max results (default 10000), depth (default 64 for **).
    --@return table Matching paths in name order, with forward slashes, relative when the pattern is relative.
    --@return boolean True when the search stopped at max results.
    --@error Raises when the base directory cannot be listed.
    function module.find(pattern, options)
        local o = type(options) == "table" and options or {}
        local limit = math.tointeger(o.max) or 10000
        local results, seen, truncated = {}, {}, false
        for _, option in ipairs(expand(pattern)) do
            local normal = option:gsub("\\", "/")
            local drive = normal:match("^%a:/") or normal:match("^//[^/]+/[^/]+/") or (normal:sub(1, 1) == "/" and "/") or ""
            local parts, base = segments(normal:sub(#drive + 1)), {}
            while #parts > 1 and not parts[1]:find("[%*%?%[]") do base[#base + 1] = table.remove(parts, 1) end
            local root = drive .. table.concat(base, "/")
            if root == "" then root = "." end
            local compiled = compile(table.concat(parts, "/"))
            local deep = false
            for _, part in ipairs(parts) do if part == "**" then deep = true end end
            local depth = deep and (math.tointeger(o.depth) or 64) or #parts
            local entries = list(root)
            if not entries and not parts[1]:find("[%*%?%[]") then entries = {} end
            if not entries then error("glob.find: cannot list " .. root, 2) end
            if #parts == 1 and not parts[1]:find("[%*%?%[]") then
                local path = (root == "." and "" or root .. "/") .. parts[1]
                local info = native.fs_stat(resolve(path))
                if info and (o.dirs or not info.dir) and not seen[path:lower()] then
                    seen[path:lower()] = true
                    results[#results + 1] = path
                end
            else
                local prefix = root == "." and "" or root:gsub("/+$", "") .. "/"
                for path, entry in module.walk(root, { depth = depth, max = o.scan or 200000 }) do
                    local relative = path:sub(#prefix + 1)
                    if (o.dirs or not entry.dir) and matches(compiled, relative) and not seen[path:lower()] then
                        seen[path:lower()] = true
                        results[#results + 1] = path
                        if #results >= limit then truncated = true break end
                    end
                end
            end
            if truncated then break end
        end
        table.sort(results, by_path)
        return results, truncated
    end

    return module
end

return M
