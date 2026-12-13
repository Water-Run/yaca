--[[
Author: WaterRun
Date: 2026-12-13
File: png.lua
Description: Encode lossless RGB, indexed or RGBA PNGs and animated PNG recordings with the development host's static zlib. Screenshots retain their exact original colors and dimensions.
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

-- Reduce a capture by an integer factor, averaging each square of pixels. Documentation figures do
-- not need the full device resolution of a high-DPI desktop.
--@param w integer Source width.
--@param h integer Source height.
--@param rows string RGB scanlines including one filter byte per row.
--@param factor integer Edge of the averaged square, one to keep the image.
--@return integer Reduced width.
--@return integer Reduced height.
--@return string Reduced RGB scanlines with zero filter bytes.
function M.shrink(w, h, rows, factor)
    if factor <= 1 then return w, h, rows end
    local stride, nw, nh, area = w * 3 + 1, w // factor, h // factor, factor * factor
    local out = {}
    for y = 0, nh - 1 do
        local line, sums = { "\0" }, {}
        for x = 1, nw * 3 do sums[x] = 0 end
        for dy = 0, factor - 1 do
            local base = (y * factor + dy) * stride + 1
            for x = 0, nw - 1 do
                local first = base + x * factor * 3 + 1
                for dx = 0, factor - 1 do
                    local r, g, b = rows:byte(first + dx * 3, first + dx * 3 + 2)
                    local s = x * 3
                    sums[s + 1], sums[s + 2], sums[s + 3] = sums[s + 1] + r, sums[s + 2] + g, sums[s + 3] + b
                end
            end
        end
        for x = 1, nw * 3, 3 do
            line[#line + 1] = string.char((sums[x] + area // 2) // area, (sums[x + 1] + area // 2) // area,
                (sums[x + 2] + area // 2) // area)
        end
        out[y + 1] = table.concat(line)
    end
    return nw, nh, table.concat(out)
end

-- Limit an RGB image to its 256 most frequent colors so it can be stored with a palette. Interface
-- captures are mostly flat fills; only blended edges move to the nearest kept color.
--@param w integer Width.
--@param h integer Height.
--@param rows string RGB scanlines including one filter byte per row.
--@return string Scanlines whose colors all belong to one palette of at most 256 entries.
function M.reduce(w, h, rows)
    local stride, counts, distinct = w * 3 + 1, {}, 0
    for y = 0, h - 1 do
        local base = y * stride + 2
        for x = 0, w - 1 do
            local color = rows:sub(base + x * 3, base + x * 3 + 2)
            local n = counts[color]
            if not n then distinct = distinct + 1 end
            counts[color] = (n or 0) + 1
        end
    end
    if distinct <= 256 then return rows end
    local ranked = {}
    for color, n in pairs(counts) do ranked[#ranked + 1] = { color, n } end
    -- Order colors by use, breaking ties by value so the palette is reproducible.
    --@param a table Color and count.
    --@param b table Color and count.
    --@return boolean True when a comes first.
    local function by_use(a, b) return a[2] > b[2] or a[2] == b[2] and a[1] < b[1] end
    table.sort(ranked, by_use)
    local palette, map = {}, {}
    for i = 1, 256 do
        local r, g, b = ranked[i][1]:byte(1, 3)
        palette[i] = { r, g, b, ranked[i][1] }
        map[ranked[i][1]] = ranked[i][1]
    end
    -- Choose the kept color closest to a rare one, weighting green as the eye does.
    --@param color string Three RGB bytes.
    --@return string Replacement from the palette.
    local function nearest(color)
        local r, g, b = color:byte(1, 3)
        local best, score = nil, math.huge
        for _, entry in ipairs(palette) do
            local dr, dg, db = r - entry[1], g - entry[2], b - entry[3]
            local d = 3 * dr * dr + 4 * dg * dg + 2 * db * db
            if d < score then best, score = entry[4], d end
        end
        return best
    end
    -- Replace one pixel, remembering the choice for every later pixel of the same color.
    --@param color string Three RGB bytes.
    --@return string Palette color.
    local function snap(color)
        local kept = map[color]
        if not kept then kept = nearest(color) map[color] = kept end
        return kept
    end
    local out = {}
    for y = 0, h - 1 do
        local base = y * stride + 1
        out[y + 1] = "\0" .. rows:sub(base + 1, base + stride - 1):gsub("...", snap)
    end
    return table.concat(out)
end

-- Start an animated PNG that keeps only the previous frame in memory. Each later frame covers the
-- rectangle that changed and leaves unchanged runs transparent, so a recording of a mostly static
-- window stays small even when changes occur far apart.
--@param w integer Width of every frame.
--@param h integer Height of every frame.
--@return table Recorder with add(rows), hold(milliseconds) and save(path) methods.
function M.recorder(w, h)
    local stride = w * 3 + 1
    local frames, previous = {}, nil
    local recorder = {}
    -- Convert packed RGB pixels to opaque RGBA.
    --@param rgb string Whole pixels in RGB order.
    --@return string The same pixels with an alpha byte of 255.
    local function opaque(rgb)
        return (rgb:gsub("...", "%0\255"))
    end
    -- Extend the display time of the newest frame.
    --@param milliseconds integer Time the newest frame stays on screen.
    --@return nil No return value.
    --@effect Updates the stored delay.
    function recorder.hold(milliseconds)
        if #frames > 0 then frames[#frames].delay = frames[#frames].delay + milliseconds end
    end
    -- Append one RGB frame captured with zero filter bytes. An unchanged frame only extends the previous one.
    --@param rows string RGB scanlines including one filter byte per row.
    --@return boolean True when the frame differed from the previous one and was stored.
    --@error Rejects a frame with the wrong dimensions.
    function recorder.add(rows)
        assert(#rows == stride * h, "frame size changed")
        if previous == rows then return false end
        local lines = {}
        if not previous then
            for y = 0, h - 1 do
                local a = y * stride + 2
                lines[#lines + 1] = "\0" .. opaque(rows:sub(a, a + stride - 2))
            end
            frames[1] = { x = 0, y = 0, w = w, h = h, delay = 0, blend = 0,
                data = compress(table.concat(lines), w * 4 + 1) }
            previous = rows
            return true
        end
        local spans, top, bottom, left, right = {}, nil, nil, w, -1
        for y = 0, h - 1 do
            local a = y * stride + 2
            local row, old = rows:sub(a, a + stride - 2), previous:sub(a, a + stride - 2)
            if row ~= old then
                local first, last = 0, w - 1
                while row:sub(first * 3 + 1, first * 3 + 3) == old:sub(first * 3 + 1, first * 3 + 3) do first = first + 1 end
                while row:sub(last * 3 + 1, last * 3 + 3) == old:sub(last * 3 + 1, last * 3 + 3) do last = last - 1 end
                spans[y] = { first, last, row }
                top, bottom = top or y, y
                left, right = math.min(left, first), math.max(right, last)
            end
        end
        local width = right - left + 1
        local clear = string.rep("\0", width * 4)
        for y = top, bottom do
            local span = spans[y]
            if span then
                local first, last, row = span[1], span[2], span[3]
                lines[#lines + 1] = "\0" .. string.rep("\0", (first - left) * 4)
                    .. opaque(row:sub(first * 3 + 1, last * 3 + 3)) .. string.rep("\0", (right - last) * 4)
            else
                lines[#lines + 1] = "\0" .. clear
            end
        end
        frames[#frames + 1] = { x = left, y = top, w = width, h = bottom - top + 1, delay = 0, blend = 1,
            data = compress(table.concat(lines), width * 4 + 1) }
        previous = rows
        return true
    end
    -- Write the animation. Viewers without APNG support show the first, complete frame.
    --@param path string Destination file.
    --@return integer Number of stored frames.
    --@effect Writes the file.
    --@error Raises for an empty recording or an unwritable target.
    function recorder.save(path)
        assert(#frames > 0, "no frames recorded")
        local out = { "\137PNG\r\n\26\n", chunk("IHDR", string.pack(">I4I4BBBBB", w, h, 8, 6, 0, 0, 0)),
            chunk("acTL", string.pack(">I4I4", #frames, 0)) }
        local sequence = 0
        for index, frame in ipairs(frames) do
            local delay = math.max(10, math.min(65535, frame.delay))
            out[#out + 1] = chunk("fcTL", string.pack(">I4I4I4I4I4I2I2BB", sequence, frame.w, frame.h, frame.x, frame.y,
                delay, 1000, 0, frame.blend))
            sequence = sequence + 1
            if index == 1 then out[#out + 1] = chunk("IDAT", frame.data)
            else
                out[#out + 1] = chunk("fdAT", string.pack(">I4", sequence) .. frame.data)
                sequence = sequence + 1
            end
        end
        out[#out + 1] = chunk("IEND", "")
        local output <close> = assert(io.open(path, "wb"))
        assert(output:write(table.concat(out)))
        return #frames
    end
    return recorder
end

return M
