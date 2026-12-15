--[[
Author: WaterRun
Date: 2026-12-15
File: ini.lua
Description: Reads and writes the INI dialect of __yaca__/config.ini: [Section] headers, Key = Value lines and ; or # comments. Section and key order is kept so hand edits survive a save.
]]

local M = {}

-- Create an empty document.
--@param none No arguments.
--@return table Document with ordered sections.
function M.new()
    return { order = {}, sections = {} }
end

-- Return a section, creating it when missing.
--@param document table INI document.
--@param name string Section name.
--@return table Section with ordered keys and values.
--@effect Adds the missing section to the document and its section order.
local function section(document, name)
    local found = document.sections[name]
    if not found then
        found = { order = {}, values = {} }
        document.sections[name] = found
        document.order[#document.order + 1] = name
    end
    return found
end

-- Parse INI text.
--@param text string File contents; a UTF-8 byte order mark is ignored.
--@return table Parsed document; malformed lines are skipped.
function M.parse(text)
    local document = M.new()
    local current = section(document, "")
    local number = 0
    text = text:gsub("^\239\187\191", ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    for line in (text .. "\n"):gmatch("(.-)\n") do
        number = number + 1
        local stripped = line:match("^%s*(.-)%s*$")
        if stripped ~= "" and not stripped:match("^[;#]") then
            local name = stripped:match("^%[(.-)%]$")
            if name then
                name = name:match("^%s*(.-)%s*$")
                if document.sections[name] or name:find("[%[%]]") then document.invalid = number end
                current = section(document, name)
            else
                local key, value = stripped:match("^([^=]-)%s*=%s*(.*)$")
                if key and key ~= "" and not key:find("[%[%]]") then
                    if current.values[key] or current == document.sections[""] then document.invalid = number end
                    if not current.values[key] then current.order[#current.order + 1] = key end
                    current.values[key] = value
                else
                    document.invalid = number
                end
            end
        end
    end
    return document
end

-- Read a value.
--@param document table INI document.
--@param name string Section name.
--@param key string Key name.
--@return string|nil Stored value, or nil when absent.
function M.get(document, name, key)
    local found = document.sections[name]
    return found and found.values[key] or nil
end

-- Store a value, keeping the key's original position when it already exists.
--@param document table INI document, changed in place.
--@param name string Section name.
--@param key string Key name.
--@param value string|number|nil Value to store as a single line; nil removes the key.
--@return nil No return value.
--@effect Mutates the section's values and its ordered list of keys.
function M.set(document, name, key, value)
    local target = section(document, name)
    if value == nil then
        if target.values[key] ~= nil then
            target.values[key] = nil
            for index, existing in ipairs(target.order) do
                if existing == key then table.remove(target.order, index) break end
            end
        end
        return
    end
    value = tostring(value):gsub("[\r\n]", " ")
    if target.values[key] == nil then target.order[#target.order + 1] = key end
    target.values[key] = value
end

-- Count one series of sections with canonical, gap-free one-based indices.
--@param document table Parsed INI.
--@param prefix string Literal section prefix including the trailing dot.
--@param maximum integer Highest usable position.
--@return integer|nil Number of sections or nil on a malformed or missing index.
function M.count(document, prefix, maximum)
    local count, last = 0, 0
    for _, name in ipairs(document.order) do
        if name:sub(1, #prefix) == prefix then
            local suffix = name:sub(#prefix + 1)
            local index = tonumber(suffix:match("^[1-9]%d*$") or "")
            if not index or index > maximum then return nil end
            count, last = count + 1, math.max(last, index)
        end
    end
    if last == count then return count end
end

-- Remove complete surplus profiles including any credentials stored in those sections.
--@param document table Complete editable INI.
--@param prefix string Literal section prefix with its dot.
--@param keep integer Number of positions still in use.
--@return nil No return value.
--@effect Removes excess sections from the document and its ordered index.
function M.prune(document, prefix, keep)
    for i = #document.order, 1, -1 do
        local name = document.order[i]
        if name:sub(1, #prefix) == prefix and (tonumber(name:sub(#prefix + 1)) or 0) > keep then
            document.sections[name] = nil
            table.remove(document.order, i)
        end
    end
end

-- Serialize a document.
--@param document table INI document.
--@param header string|nil Comment text written before the first section.
--@return string INI text with CRLF line ends, as Notepad on old Windows expects.
function M.serialize(document, header)
    local out = {}
    if header then
        for line in (header .. "\n"):gmatch("(.-)\n") do out[#out + 1] = "; " .. line end
        out[#out + 1] = ""
    end
    for _, name in ipairs(document.order) do
        local target = document.sections[name]
        if #target.order > 0 then
            if name ~= "" then out[#out + 1] = "[" .. name .. "]" end
            for _, key in ipairs(target.order) do out[#out + 1] = key .. " = " .. target.values[key] end
            out[#out + 1] = ""
        end
    end
    return table.concat(out, "\r\n")
end

-- Merge known values into a validated document, keeping comments, unknown keys and original spellings.
--@param source string Original INI text.
--@param target table Complete edited document including retained user keys and defaults.
--@param fill boolean Whether to restrict changes to adding missing settings.
--@return string Patched text, byte-identical when there are no changes.
function M.merge(source, target, fill)
    local bom = source:match("^\239\187\191") or ""
    local out, visited, present, name, changed = {}, {}, {}, "", false
    -- Insert the missing values before leaving a section.
    --@param none Uses the current section and seen keys.
    --@return nil No return value.
    --@effect Appends default assignments to the output.
    local function finish()
        local group = target.sections[name]
        if not group then return end
        for _, key in ipairs(group.order) do
            if not present[key] then
                out[#out + 1] = key .. " = " .. group.values[key]
                changed = true
            end
        end
    end
    local body = source:sub(#bom + 1):gsub("\r\n", "\n"):gsub("\r", "\n"):gsub("\n$", "")
    for original in (body .. "\n"):gmatch("(.-)\n") do
        local line = original
        local section_name = line:match("^%s*%[%s*(.-)%s*%]%s*$")
        if section_name then
            finish()
            name, present = section_name, {}
            visited[name] = true
        elseif not line:match("^%s*[;#]") then
            local key, value = line:match("^%s*([^=]-)%s*=%s*(.-)%s*$")
            if key then
                present[key] = true
                local expected = M.get(target, name, key)
                if not fill and expected ~= value then
                    line, changed = expected and (key .. " = " .. expected) or nil, true
                end
            end
        end
        if not fill and not target.sections[name] then changed = true
        elseif line then out[#out + 1] = line end
    end
    finish()
    for _, group in ipairs(target.order) do
        if group ~= "" and not visited[group] then
            out[#out + 1] = ""
            out[#out + 1] = "[" .. group .. "]"
            name, present, changed = group, {}, true
            finish()
        end
    end
    if not changed then return source end
    return bom .. table.concat(out, "\r\n") .. "\r\n"
end

return M
