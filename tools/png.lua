--[[
Author: WaterRun
Date: 2026-12-12
File: png.lua
Description: Encode lossless RGB, indexed or RGBA PNGs with the development host's static zlib. Screenshots retain their exact original colors and dimensions.
]]

local driver = require("yaca.test")
local M = {}

-- Encode one length-prefixed PNG chunk with the type included in its checksum.
--@param kind string Four-byte PNG chunk code.
--@param bytes string Raw payload.
--@return string Framed chunk.
local function chunk(kind, bytes)
    local data = kind .. bytes
    return string.pack(">I4", #bytes) .. data .. string.pack(">I4", driver.deflate(data, true))
end

-- Compare unfiltered scanlines with vertical prediction. Repeated rows are common in native controls.
--@param rows string PNG rows with a leading zero filter byte.
--@param stride integer Row size including the filter byte.
--@return string Smallest compressed representation, reversible under the PNG filter rules.
local function compress(rows, stride)
    local raw = driver.deflate(rows)
    local identical = "\2" .. string.rep("\0", stride - 1)
    local up, previous = {}, nil
    for pos = 1, #rows, stride do
        local row = rows:sub(pos, pos + stride - 1)
        up[#up + 1] = row == previous and identical or row
        previous = row
    end
    local predicted = driver.deflate(table.concat(up))
    return #predicted < #raw and predicted or raw
end

-- Convert to a palette only if every distinct color fits. No quantization or dithering.
--@param rows string RGB scanlines with a leading zero filter byte.
--@param w integer Pixel width.
--@return string|nil Palette bytes or nil when true color is required.
--@return string|nil Indexed scanlines, one byte per pixel, or nil.
local function indexed(rows, w)
    local stride = w * 3 + 1
    local palette, colors, lines = {}, {}, {}
    local previous, stored
    local pixels = { "\0" }
    for pos = 1, #rows, stride do
        local row = rows:sub(pos, pos + stride - 1)
        if row ~= previous then
            for x = 1, w do
                local color = row:sub(x * 3 - 1, x * 3 + 1)
                local index = colors[color]
                if not index then
                    if #palette >= 256 then return nil, nil end
                    index = string.char(#palette)
                    colors[color], palette[#palette + 1] = index, color
                end
                pixels[x + 1] = index
            end
            previous, stored = row, table.concat(pixels)
        end
        lines[#lines + 1] = stored
    end
    return table.concat(palette), table.concat(lines)
end

-- Save the shortest lossless encoding of an RGB or RGBA image supplied as zero-filtered rows.
--@param path string Destination file.
--@param w integer Width.
--@param h integer Height.
--@param rows string RGB or RGBA scanlines including one filter byte per row.
--@param alpha boolean|nil Whether to expect an alpha channel.
--@return nil No return value.
--@effect Writes the requested PNG.
--@error Rejects inconsistent dimensions, a compression failure or an unwritable target.
function M.write(path, w, h, rows, alpha)
    assert(#rows == (w * (alpha and 4 or 3) + 1) * h)
    local data, mode, palette = alpha and driver.deflate(rows) or nil, alpha and 6 or 2, ""
    if not alpha then
        data = compress(rows, w * 3 + 1)
        local colors, indices = indexed(rows, w)
        if colors then
            local smaller, table_chunk = compress(indices, w + 1), chunk("PLTE", colors)
            if #smaller + #table_chunk < #data then data, mode, palette = smaller, 3, table_chunk end
        end
    end
    local header = string.pack(">I4I4BBBBB", w, h, 8, mode, 0, 0, 0)
    local output <close> = assert(io.open(path, "wb"))
    assert(output:write("\137PNG\r\n\26\n", chunk("IHDR", header), palette, chunk("IDAT", data), chunk("IEND", "")))
end

return M
