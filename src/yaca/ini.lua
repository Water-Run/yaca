--[[
Author: WaterRun
Date: 2026-12-10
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
    text = text:gsub("^\239\187\191", ""):gsub("\r\n", "\n")
    for line in (text .. "\n"):gmatch("(.-)\n") do
        local stripped = line:match("^%s*(.-)%s*$")
        if stripped ~= "" and not stripped:match("^[;#]") then
            local name = stripped:match("^%[(.-)%]$")
            if name then
                current = section(document, name:match("^%s*(.-)%s*$"))
            else
                local key, value = stripped:match("^([^=]-)%s*=%s*(.*)$")
                if key and key ~= "" then
                    if not current.values[key] then current.order[#current.order + 1] = key end
                    current.values[key] = value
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

return M
