--[[
Author: WaterRun
Date: 2026-12-13
File: layout.lua
Description: Computes the main window geometry in 96-DPI units. Each document uses the full width underneath the tab strip.
]]

local M = {}

-- Fit the centered welcome illustration, example strip and history columns between header and composer.
--@param width integer Available width in logical pixels.
--@param room integer Available height.
--@param setup boolean True when the primary connection action is needed.
--@param count integer Largest number of visible recent entries.
--@return table Coordinates relative to the bottom of the document header.
function M.welcome(width, room, setup, count)
    local hero = math.max(32, math.min(156, room * 23 // 100))
    local action = setup and 40 or 0
    local intro = room >= 255 and 28 or 0
    local titles = room >= 192 and 32 or 0
    local examples = room >= 355 and width >= 540 and 48 or 0
    local gap = math.max(6, math.min(24, room // 35))
    local base = hero + 35 + intro + action + gap + examples + titles
    local wanted = count == 0 and 37 or math.min(6, count) * 64
    local visible = math.max(0, math.min(wanted, room - base - 12))
    if count > 0 then visible = visible // 64 * 64 end
    local top = math.max(3, (room - base - visible) // 2)
    local y = top + hero
    return { top = top, hero = hero, title = y, intro = y + 35, show_intro = intro > 0,
        setup = y + 35 + intro, tiles = y + 35 + intro + action + gap, show_tiles = examples > 0,
        lists = top + base - titles, show_headers = titles > 0 and top + base <= room,
        list_height = visible }
end

-- Fit the shell, editor, and example grid to the actual client area below the menu.
--@param width integer Client width in device-independent pixels.
--@param height integer Client height in device-independent pixels.
--@param setup boolean|nil Whether the welcome page needs a connection action.
--@param compact boolean|nil Reduce header and editor spacing.
--@return table Layout in 96-DPI units including example tile rectangles and breakpoints.
function M.measure(width, height, setup, compact)
    local margin = width >= 720 and 20 or 14
    local left, right = margin, width - margin
    local header = compact and 54 or height >= 528 and 64 or 60
    local bottom = height - 28
    local editor = compact and 96 or height >= 664 and 112 or height >= 504 and 100 or 96
    local top = bottom - editor
    local available = top - header
    local full = right - left >= 608 and available >= (setup and 328 or 288)
    local block_width = math.min(right - left, 720)
    local block_x = (left + right - block_width) // 2
    local hero = full and 96 or 60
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
        left = left, right = right, width = right - left, header = header,
        top = top, bottom = bottom, footer = bottom + 4, actions = bottom - 44,
        block_x = block_x, block_y = y, block_width = block_width,
        hero = hero, full = full, tiles = tiles, tile_y = tile_y,
    }
end

return M
