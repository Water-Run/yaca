--[[
Author: WaterRun
Date: 2026-12-12
File: make_icon.lua
Description: Render the circular logo.svg artwork into six XP-compatible 32-bit DIB icon frames, with optional PNG and animated GIF previews using the Lua development host.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local png = require("tools.png")
local source = assert(native.fs_read("logo.svg"))
local layers, tau = {}, math.pi * 2
for tag in source:gmatch("<circle%s+([^>]+)/>") do
    local a = {}
    for name, value in tag:gmatch('([%w%-]+)="([^"]+)"') do a[name] = value end
    local dx, off = (a["stroke-dasharray"] or "0 0"):match("^(%S+) (%S+)$")
    layers[#layers + 1] = { x = tonumber(a.cx), y = tonumber(a.cy), radius = tonumber(a.r),
        fill = tonumber((a.stroke or a.fill):sub(2), 16), weight = tonumber(a["stroke-width"]) or 0,
        on = tonumber(dx), off = tonumber(off), ratio = a.transform and tonumber(a.transform:match("scale%(1 ([%d.]+)")) or 1 }
end
assert(#layers == 9, "unexpected logo layers")

-- Transform the eye, pupil, mouth and orbit using the application's animation parameters.
--@param angle number Orbital angle in radians.
--@param blink number Planet eyelid closure.
--@param wink number Satellite eyelid closure.
--@param gaze number Pupil direction offset.
--@param mouth number Planet mouth opening.
--@param small number Satellite mouth opening.
--@return table Geometry in original SVG units for this frame.
local function pose(angle, blink, wink, gaze, mouth, small)
    local result = {}
    local x, y = layers[6].x - 128, layers[6].y - 128
    for i, layer in ipairs(layers) do
        local a = {}
        for key, value in pairs(layer) do a[key] = value end
        local open = i == 5 and mouth or i == 9 and small or 1
        if i == 3 or i == 4 then open = 1 - blink end
        if i == 7 or i == 8 then open = 1 - wink end
        if i == 4 or i == 8 then
            local dx, dy = layer.x - layers[i - 1].x, layer.y - layers[i - 1].y
            local c, s = math.cos(angle + gaze), math.sin(angle + gaze)
            a.x = a.x + dx * c - dy * s - dx
            a.y = a.y + (dx * s + dy * c) * open - dy
            a.hidden = open < 0.16
        end
        if i >= 6 then
            a.x = a.x + x * math.cos(angle) - y * math.sin(angle) - x
            a.y = a.y + x * math.sin(angle) + y * math.cos(angle) - y
        end
        a.bend = layer.ratio < 1 and math.max(0, 1 - open) or 0
        a.height = a.radius * math.max(0.08, a.ratio * open + 0.12 * a.bend)
        result[i] = a
    end
    return result
end

-- Find the topmost filled circle or orbital dash covering a subpixel.
--@param picture table Transformed frame.
--@param x number Horizontal SVG coordinate.
--@param y number Vertical SVG coordinate.
--@param orbit boolean Whether dashes are visible at this size.
--@return integer|nil RGB or nil for transparency.
local function pixel(picture, x, y, orbit)
    for i = #picture, orbit and 1 or 2, -1 do
        local a = picture[i]
        local dx, dy, r = x - a.x, y - a.y, a.radius
        if i == 1 then
            if math.abs(math.sqrt(dx * dx + dy * dy) - r) <= a.weight / 2
                and (math.atan(dy, dx) % tau) * r % (a.on + a.off) < a.on then return a.fill end
        elseif not a.hidden and math.abs(dx) <= r then
            dy = dy - a.bend * (0.18 * r - 0.42 * dx * dx / r)
            if dx * dx / (r * r) + dy * dy / (a.height * a.height) <= 1 then return a.fill end
        end
    end
end

-- Render a supersampled frame using straight alpha and the original blue/white palette.
--@param n integer Edge in output pixels.
--@param picture table Frame geometry.
--@param animated boolean Whether to include orbital motion padding.
--@return table Array of top-down RGBA scanlines.
local function render(n, picture, animated)
    local s = animated and 2 or n <= 128 and 6 or 3
    local step = (animated and 304 or 256) / n / s
    local origin = animated and -24 or 0
    local rows = {}
    for y = 0, n - 1 do
        local line = {}
        for x = 0, n - 1 do
            local r, g, b, hits = 0, 0, 0, 0
            for dy = 0, s - 1 do
                for dx = 0, s - 1 do
                    local value = pixel(picture, origin + (x * s + dx + 0.5) * step, origin + (y * s + dy + 0.5) * step, n >= 32)
                    if value then
                        r, g, b, hits = r + (value >> 16), g + ((value >> 8) & 255), b + (value & 255), hits + 1
                    end
                end
            end
            local divisor = math.max(1, hits)
            line[x + 1] = string.char(r // divisor, g // divisor, b // divisor, (255 * hits + s * s // 2) // (s * s))
        end
        rows[y + 1] = table.concat(line)
    end
    return rows
end

-- Convert RGBA into bottom-up DIB bytes followed by the one-bit transparency mask.
--@param rows table Raw image rows.
--@return string Complete XP icon payload without its directory entry.
local function dib(rows)
    local n, out, mask = #rows, {}, {}
    for i = n, 1, -1 do
        local row, bits, value = rows[i], {}, 0
        for x = 0, n - 1 do
            local r, g, b, a = row:byte(x * 4 + 1, x * 4 + 4)
            out[#out + 1] = string.char(b, g, r, a)
            if a == 0 then value = value | (128 >> (x % 8)) end
            if x % 8 == 7 then bits[#bits + 1] = string.char(value) value = 0 end
        end
        mask[#mask + 1] = table.concat(bits) .. string.rep("\0", (-#bits) % 4)
    end
    return string.pack("<I4I4I4I2I2I4I4I4I4I4I4", 40, n, 2 * n, 1, 32, 0, 4 * n * n, 0, 0, 0, 0)
        .. table.concat(out) .. table.concat(mask)
end

-- Write the six icon entries using the same resting expression as the program.
--@param target string Destination ICO path.
--@return nil No return value.
--@effect Replaces only the requested icon.
--@error Raises on rendering or publication errors.
local function icon(target)
    local entries, payload, offset = { string.pack("<I2I2I2", 0, 1, 6) }, {}, 102
    local picture = pose(0, 0, 0, 0, 1, 1)
    for _, n in ipairs({ 16, 24, 32, 48, 64, 128 }) do
        local bytes = dib(render(n, picture, false))
        entries[#entries + 1] = string.pack("<BBBBI2I2I4I4", n, n, 0, 0, 1, 32, #bytes, offset)
        payload[#payload + 1] = bytes
        offset = offset + #bytes
    end
    assert(native.fs_write(target, table.concat(entries) .. table.concat(payload)))
end

-- Encode a short GIF with fixed-width literal codes and regular dictionary resets.
--@param target string Output animation path.
--@return nil No return value.
--@effect Writes a preview of the same orbital, blink and speech timing used by yaca.
--@error Raises for an unwritable output.
local function animate(target)
    local motion = require("yaca.ui.motion")
    local n, out = 128, { "GIF89a", string.pack("<I2I2BBB", 128, 128, 0xf6, 0, 0) }
    for i = 0, 127 do
        local level = math.floor(255 * (i % 64) / 63)
        out[#out + 1] = string.char(level, level, i < 64 and 128 + level // 2 or level)
    end
    out[#out + 1] = "\x21\xff\x0bNETSCAPE2.0\x03\x01\0\0\0"
    for k = 0, 49 do
        local tick = k * 60
        local turn, blink, wink, gaze, mouth, small = motion.pose("welcome", tick, 0)
        local frame = render(n, pose(turn * tau, blink, wink, gaze, mouth, small), true)
        local codes = {}
        for _, row in ipairs(frame) do
            for p = 1, #row, 4 do
                if (p - 1) % 256 == 0 then codes[#codes + 1] = "\128" end
                local r, _, b, a = row:byte(p, p + 3)
                local level = 255 - ((255 - r) * a // 255)
                codes[#codes + 1] = string.char((b > r and 0 or 64) + level * 63 // 255)
            end
        end
        local stream = table.concat(codes) .. "\129"
        out[#out + 1] = "\x21\xf9\x04\0\6\0\0\0\x2c" .. string.pack("<I2I2I2I2BB", 0, 0, n, n, 0, 7)
        for i = 1, #stream, 255 do
            local block = stream:sub(i, i + 254)
            out[#out + 1] = string.char(#block) .. block
        end
        out[#out + 1] = "\0"
    end
    assert(native.fs_write(target, table.concat(out) .. ";"))
end

local M = { icon = icon }
-- Create a transparent PNG for the optional HTML manual.
--@param path string Destination image path.
--@param size integer Desired edge in pixels.
--@return nil No return value.
--@effect Writes a static rendering of logo.svg.
--@error Propagates image encoding failures.
function M.preview(path, size)
    local rows = render(size, pose(0, 0, 0, 0, 1, 1), false)
    png.write(path, size, size, "\0" .. table.concat(rows, "\0"), true)
end

if ... == "tools.make_icon" then return M end
icon(arg[1] or "native/yaca.ico")
if arg[2] then M.preview(arg[2], 512) end
if arg[3] then animate(arg[3]) end
