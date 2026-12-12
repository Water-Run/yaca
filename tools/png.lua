--[[
Author: WaterRun
Date: 2026-12-12
File: png.lua
Description: Encode lossless true-color PNG images using only the development Lua host's statically linked zlib binding.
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

-- Save a complete RGB or RGBA image using byte-aligned, zero-filtered rows.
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
    local header = string.pack(">I4I4BBBBB", w, h, 8, alpha and 6 or 2, 0, 0, 0)
    local output <close> = assert(io.open(path, "wb"))
    assert(output:write("\137PNG\r\n\26\n", chunk("IHDR", header), chunk("IDAT", driver.deflate(rows)), chunk("IEND", "")))
end

return M
