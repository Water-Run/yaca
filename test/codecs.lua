--[[
Author: WaterRun
Date: 2026-12-26
File: codecs.lua
Description: Exercise actual upstream libarchive fixtures against the static reader and Yaca's path and publication rules in a private scratch directory.
]]

package.path = "src/?.lua;" .. package.path
local archive = require("yaca.archive")
local native = require("yaca.native")
local f = require("test.fixture")
local util = require("yaca.util")
local base = "build/src/" .. dofile("tools/deps.lua").libarchive.directory .. "/libarchive/test/"

-- Decode a trusted test archive from the pinned distribution without writing the encoded input.
--@param name string Upstream fixture filename including the format extension.
--@return string Binary archive bytes.
--@effect Reads only a named test file.
--@error Raises if the build has not unpacked the corresponding source.
local function sample(name)
    local chunks = {}
    local bytes = assert(native.fs_read(base .. name .. ".uu"))
    for line in util.lf(bytes):gmatch("[^\n]+") do
        if line:match("^begin ") then goto continue end
        if line == "end" then break end
        local length = (line:byte() - 32) & 63
        local row = {}
        for i = 2, #line - 3, 4 do
            local a, b, c, d = line:byte(i, i + 3)
            local word = ((a - 32) & 63) << 18 | ((b - 32) & 63) << 12 | ((c - 32) & 63) << 6 | ((d - 32) & 63)
            row[#row + 1] = string.pack(">I3", word)
        end
        chunks[#chunks + 1] = table.concat(row):sub(1, length)
        ::continue::
    end
    return table.concat(chunks)
end

-- Check both the listing and the actual data stream of the known-good fixture.
--@param root string Fresh test folder, removed by the fixture controller.
--@param data string Unused private Yaca data path.
--@return nil No return value.
--@effect Publishes test files below the fixture only, without executing them.
--@error Raises if an advertised format cannot actually be processed.
f.case("Static archive readers", function(root, data)
    for i, name in ipairs({ "test_read_format_rar5_compressed.rar", "test_read_format_rar5_stored.rar",
        "test_read_format_cab_1.cab", "test_read_format_rar_subblock.rar", "test_read_format_rar_multi_lzss_blocks.rar" }) do
        local raw = sample(name)
        local parsed, err = archive.inspect(raw)
        assert(parsed and #parsed.entries > 0, name .. " " .. tostring(err))
        local target = root .. "\\test" .. i
        assert(archive.extract(parsed, target))
        for _, item in ipairs(parsed.entries) do
            local stat = assert(native.fs_stat(util.join(target, item.path)))
            assert(item.directory or stat.size == item.size)
        end
        print(name, #parsed.entries, parsed.total)
    end
    local rejected, issue = archive.inspect(sample("test_read_format_rar_compress_normal.rar"))
    assert(not rejected and issue == "zip_path", "RAR containing a symbolic link must be refused")
    local header = string.pack("c100c8c8c8c12c12c8c1c100c6c2c247", "note.txt", "0000644", "0000000", "0000000",
        "00000000003", "00000000000", "        ", "0", "", "ustar", "00", "")
    local sum = 0
    for i = 1, #header do sum = sum + header:byte(i) end
    local tar = header:sub(1, 148) .. string.format("%06o\0 ", sum) .. header:sub(157) .. "abc" .. string.rep("\0", 1533)
    local gzip = "\31\139\8\0\0\0\0\0\0\255" .. native.deflate(tar):sub(3, -5) ..
        string.pack("<I4I4", native.deflate(tar, true), #tar)
    for i, contents in ipairs({ tar, gzip }) do
        local dir = root .. "\\tar" .. i
        local index = assert(archive.inspect(contents))
        assert(archive.extract(index, dir))
        assert(native.fs_read(dir .. "\\note.txt") == "abc")
    end
end)
