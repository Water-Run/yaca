--[[
Author: WaterRun
Date: 2026-12-15
File: form_bounds.lua
Description: Compare visible settings controls and measure page scrolling on the private test desktop. Ignore scroll ranges belonging to lists and document text.
]]

local op = require("yaca.test").op
local util = require("yaca.util")
local reported = {}

-- Produce an identification label without reading editable values.
--@param hwnd integer Host-owned child.
--@param class string Native class name.
--@return string Short diagnostic name.
local function describe(hwnd, class)
    if class == "Static" or class == "Button" then return class .. " " .. util.truncate(op(hwnd, "text"), 44) end
    return class
end

-- Detect intersecting sibling rectangles. Some intentionally overlaid controls are checked visually.
--@param parent integer Private frame, page or panel.
--@param label string Display mode and selected category.
--@param dpi integer Simulated pixels per 96 design units.
--@return integer Horizontal scroll distance of nested forms, excluding text and list controls.
--@return integer Vertical scroll distance of nested forms.
--@return integer Number of intersecting control pairs.
--@effect Writes the first occurrence of each overlap for review, without collecting field values.
local function inspect(parent, label, dpi)
    local siblings = {}
    local horizontal, vertical, issues = 0, 0, 0
    for _, child in ipairs(op(parent, "children")) do
        local class = op(child, "class")
        local x, y, r, b = op(child, "bounds")
        if class == "YacaWindow" then
            local _, right = op(child, "viewport", 1)
            local _, bottom = op(child, "viewport", 0)
            local dx, dy, nested = inspect(child, label, dpi)
            horizontal = math.max(horizontal, right or 0, dx)
            vertical = math.max(vertical, bottom or 0, dy)
            issues = issues + nested
        elseif r > x and b > y then
            local name = describe(child, class)
            if class == "Edit" and (b - y) * 96 < 26 * dpi then
                local pad = (4 * dpi) // 96
                y, b = y - pad, b + pad
            end
            for _, peer in ipairs(siblings) do
                local dx, dy = math.min(peer.r, r) - math.max(peer.x, x), math.min(peer.b, b) - math.max(peer.y, y)
                local key = label .. "/" .. name .. "/" .. peer.name
                if dx > 2 and dy > 2 and not reported[key] then
                    print("overlap", dpi, label, name, peer.name, dx, dy)
                    reported[key] = true
                end
                if dx > 2 and dy > 2 then issues = issues + 1 end
            end
            siblings[#siblings + 1] = { name = name, x = x, y = y, r = r, b = b }
        end
    end
    return horizontal, vertical, issues
end

return inspect
