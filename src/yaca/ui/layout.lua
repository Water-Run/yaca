--[[
Author: WaterRun
Date: 2026-12-12
File: layout.lua
Description: Computes the main window geometry in 96-DPI units. Narrow windows keep the task editor and all essential actions visible without a sidebar.
]]

local M = {}

-- Fit the shell, editor, and example grid to the actual client area below the menu.
--@param width integer Client width in device-independent pixels.
--@param height integer Client height in device-independent pixels.
--@param collapsed boolean|nil Whether the user folded the navigation column.
--@param setup boolean|nil Whether the welcome page needs a connection action.
--@return table Layout in 96-DPI units including example tile rectangles and breakpoints.
function M.measure(width, height, collapsed, setup)
    local wide = width >= 800
    local rail = wide and not collapsed and (width >= 960 and 244 or 214) or 0
    local margin = width - rail >= 720 and 20 or 14
    local left, right = rail + margin, width - margin
    local header = height >= 528 and 64 or 60
    local bottom = height - 28
    local editor = height >= 664 and 112 or height >= 504 and 100 or 96
    local top = bottom - editor
    local available = top - header
    local full = right - left >= 608 and available >= (setup and 328 or 288)
    local block_width = math.min(right - left, 720)
    local block_x = (left + right - block_width) // 2
    local hero = full and 96 or 64
    local intro = full and (setup and 128 or 96) or (setup and 104 or 64)
    local room = available - intro - 32
    local tiles = {}
    local rows = full and 1 or math.max(0, math.min(3, room // 44))
    local tile_height = full and 112 or 40
    local gap = full and 48 or 12
    local block_height = intro + gap + rows * (tile_height + (full and 0 or 4))
    local y = header + math.max(8, (available - block_height) // 2)
    local tile_y = y + intro + gap
    for index = 1, full and 3 or rows do
        local start = full and ((index - 1) * (block_width + 2)) // 3 or 0
        local finish = full and (index * (block_width + 2)) // 3 - 2 or block_width
        tiles[index] = { block_x + start, tile_y + (full and 0 or (index - 1) * 44),
            finish - start, tile_height }
    end
    return {
        rail = rail, wide = wide, left = left, right = right, width = right - left, header = header,
        top = top, bottom = bottom, footer = bottom + 4, actions = bottom - 44,
        block_x = block_x, block_y = y, block_width = block_width,
        hero = hero, full = full, tiles = tiles, tile_y = tile_y,
    }
end

return M
