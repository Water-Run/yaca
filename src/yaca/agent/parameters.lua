--[[
Author: WaterRun
Date: 2026-12-22
File: parameters.lua
Description: Translate protocol arguments to typed XML fields and reconstruct their wire representation only at the model boundary.
]]

local wire = require("yaca.json")
local xml = require("yaca.xml")
local M = {}
local limit = require("yaca.native").xml_argument_nodes

-- Write typed, deterministic argument values without embedding a protocol envelope.
--@param value any Decoded tool input.
--@param depth integer Nesting level in the tool's input.
--@param budget table Remaining element count shared by sibling values.
--@return string|nil Complete fragment, or nil on an excessive depth or element count.
--@effect Charges the shared budget for each typed value, field and key.
--@error Propagates encoding and XML size failures.
local function encode(value, depth, budget)
    if depth > 4 or budget.left < 1 then return nil end
    budget.left = budget.left - 1
    if value == wire.null then return "<Null/>" end
    if type(value) == "string" then return xml.leaf("Text", value) end
    if type(value) == "number" then return xml.leaf("Number", wire.encode(value)) end
    if type(value) == "boolean" then return xml.leaf("Boolean", tostring(value)) end
    local fields = {}
    if wire.is_object(value) then
        local names = {}
        for name in pairs(value) do
            budget.left = budget.left - 2
            if budget.left < 1 then return nil end
            names[#names + 1] = name
        end
        table.sort(names)
        for _, name in ipairs(names) do
            local member = encode(value[name], depth + 1, budget)
            if not member then return nil end
            fields[#fields + 1] = "<Field>" .. xml.leaf("Key", name) .. member .. "</Field>"
        end
        return "<Object>" .. table.concat(fields) .. "</Object>"
    end
    if #value > budget.left then return nil end
    for index, item in ipairs(value) do
        fields[index] = encode(item, depth + 1, budget)
        if not fields[index] then return nil end
    end
    return "<Array>" .. table.concat(fields) .. "</Array>"
end

-- Convert a model call at the persistence boundary. Invalid calls remain non-executable.
--@param arguments string Tool arguments from the provider.
--@return string Arguments element with a single value or an invalid marker.
--@error Propagates encoding and XML size failures.
function M.write(arguments)
    local value = wire.decode(arguments)
    -- Preserve the call/result pairing even when the input cannot be represented.
    -- Dispatch still checks the original arguments against the tool's scalar schema.
    local fragment = value ~= nil and encode(value, 0, {left = limit})
    return "<Arguments>" .. (fragment or "<Invalid/>") .. "</Arguments>"
end

-- Restore a scalar or ordered collection within the same depth as the XML writer.
--@param node table Typed value element.
--@param depth integer Current nesting depth, starting at zero.
--@return any Protocol input value.
--@error Rejects unknown value types and malformed or duplicate fields.
local function decode(node, depth)
    assert(depth <= 4, "tool arguments too deeply nested")
    local kind = node.name
    if kind == "Object" then
        local object = wire.object()
        for _, pair in ipairs(node.children) do
            assert(pair.name == "Field" and #pair.children == 2 and pair.children[1].name == "Key", "bad field")
            local key = pair.children[1].value
            assert(object[key] == nil, "duplicate tool parameter")
            object[key] = decode(pair.children[2], depth + 1)
        end
        return object
    elseif kind == "Array" then
        local list = wire.array()
        for index, item in ipairs(node.children) do list[index] = decode(item, depth + 1) end
        return list
    end
    assert(#node.children == 0, "unexpected nested parameter")
    if kind == "Text" then return node.value end
    if kind == "Null" and node.value == "" then return wire.null end
    if kind == "Number" then
        local number = wire.decode(node.value)
        assert(type(number) == "number", "invalid numeric parameter")
        return number
    end
    assert(kind == "Boolean" and (node.value == "true" or node.value == "false"), "invalid tool parameter")
    return node.value == "true"
end

-- Reconstruct the argument string expected by the protocol adapters.
--@param node table Arguments element from a saved call.
--@return string Canonical protocol string or the empty invalid input marker.
--@error Raises on malformed argument nodes.
function M.read(node)
    if node.oversized then return "" end
    assert(#node.children == 1, "missing tool input")
    local value = node.children[1]
    if value.name == "Invalid" then
        assert(#value.children == 0 and value.value == "", "invalid tool input marker")
        return ""
    end
    return wire.encode(decode(value, 0))
end

return M
