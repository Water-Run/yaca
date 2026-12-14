--[[
Author: WaterRun
Date: 2026-12-14
File: relink.lua
Description: Prepare LuaInstaller export records that reuse the linked bootstrap and resource bytes while retaining the exact original material identities.
]]

local native = require("yaca.native")
local deflate = require("yaca.test").deflate

-- Locate the resource directory in the preliminary PE32 linked from the same resource object.
--@param pe string|nil Preliminary executable, if the packager provided one.
--@return string|nil The part of the resource section starting at its directory, or nil for other layouts.
--@return integer|nil RVA of the directory to undo i386 DIR32NB relocations.
local function resources(pe)
    if not pe or #pe < 64 or pe:sub(1, 2) ~= "MZ" then return end
    local nt = string.unpack("<I4", pe, 61) + 1
    if nt + 143 > #pe or pe:sub(nt, nt + 3) ~= "PE\0\0" then return end
    local count = string.unpack("<I2", pe, nt + 6)
    local optional = string.unpack("<I2", pe, nt + 20)
    if optional < 120 or string.unpack("<I2", pe, nt + 24) ~= 0x10b then return end
    local rva, size = string.unpack("<I4I4", pe, nt + 136)
    local first = nt + 24 + optional
    if first + count * 40 > #pe + 1 then return end
    for i = 0, count - 1 do
        local start, length, offset = string.unpack("<I4I4I4", pe, first + 40 * i + 12)
        if start == rva and size <= length and offset + size <= #pe then
            return pe:sub(offset + 1, offset + size), rva
        end
    end
end

-- Certify that every byte changed by the preliminary linker belongs to a known RVA relocation.
--@param source string Unlinked i386 resource object from windres.
--@param pe string|nil Preliminary PE32 held only during generation.
--@return integer|nil File offset of the reusable body, nil when retaining the entire object.
--@return integer|nil Length of the body that can be reconstructed at explicit export time.
local function object(source, pe)
    if #source < 60 or source:sub(1, 4) ~= "L\1\1\0" or source:sub(21, 28) ~= ".rsrc\0\0\0" then return end
    local length, offset, records = string.unpack("<I4I4I4", source, 37)
    local entries = string.unpack("<I2", source, 53)
    if offset ~= 60 or length < 4 or records ~= offset + length or records + entries * 10 > #source then return end
    local linked, rva = resources(pe)
    if not linked or #linked < length then return end
    local from = 0
    for index = 0, entries - 1 do
        local at, symbol, kind = string.unpack("<I4I4I2", source, records + index * 10 + 1)
        if kind ~= 7 or symbol ~= 0 or at < from or at + 4 > length then return end
        if source:sub(offset + from + 1, offset + at) ~= linked:sub(from + 1, at) then return end
        local raw = string.unpack("<I4", source, offset + at + 1)
        if raw + rva ~= string.unpack("<I4", linked, at + 1) then return end
        from = at + 4
    end
    if source:sub(offset + from + 1, offset + length) ~= linked:sub(from + 1, length) then return end
    return offset, length
end

-- Check the generator's line endings, indentation and punctuation before omitting its byte array.
--@param source string Original launcher translation unit.
--@return integer|nil Offset of the complete initializer body or nil to use ordinary compression.
--@return integer|nil Exact omitted text length including the newline before the closing brace.
--@return integer|nil Number of binary bootstrap bytes in the initializer.
local function launcher(source)
    local _, at = source:find("static const unsigned char luai_bootstrap[] = {\n", 1, true)
    if not at then return end
    local last = source:find("};\nstatic const size_t luai_bootstrap_size", at + 1, true)
    if not last then return end
    local count, cursor = 0, at + 1
    while cursor < last do
        local finish = source:find("\n", cursor, true)
        if not finish or finish >= last then return end
        local line = source:sub(cursor, finish - 1)
        local n = (#line - 3) // 6
        if n < 1 or n > 12 or (finish + 1 < last and n ~= 12) then return end
        if not line:match("^   " .. (" 0x[0-9A-F][0-9A-F],"):rep(n) .. "$") then return end
        count, cursor = count + n, finish + 1
    end
    if count > 0 then return at, last - at - 1, count end
end

-- Preserve original sizes and hashes, replacing only the arrays used by the compiled exporter.
--@param files table Ordered material records from the pinned LuaInstaller generator.
--@param write function Output stream for the generated payload header.
--@param pe string|nil Intermediate linked application used to prove resource reuse.
--@param report string Build-only manifest used to compare all recovered files.
--@return nil No return value.
--@effect Writes a checksum manifest, emits bounded restore descriptors and replaces file.content in place.
--@error Fails the build on an unwritable manifest or compression failure.
local function prepare(files, write, pe, report)
    local manifest <close> = assert(io.open(report, "wb"))
    write("#define YACA_PACKED_EXPORT 1\n")
    local rows = {}
    for i, file in ipairs(files) do
        local original = file.content
        local digest = native.sha256(original)
        local hex = {}
        for j = 1, #digest do hex[j] = ("%02x"):format(digest:byte(j)) end
        assert(manifest:write(table.concat(hex), "  ", file.path, "\n"))
        local offset, length, bytes
        if file.path == ".luai/build/launcher.c" then offset, length, bytes = launcher(original)
        elseif file.path == ".luai/build/application.o" then offset, length = object(original, pe) end
        local kind, input = 0, original
        if offset then
            input = original:sub(1, offset) .. original:sub(offset + length + 1)
            kind = bytes and 1 or 2
            if bytes then write(("static const unsigned char luai_bootstrap[%d];\n#define YACA_BOOT_COUNT %d\n"):format(bytes, bytes)) end
        end
        local packed = deflate(input)
        if #packed < #original then file.content = packed else kind, offset, length = 0, 0, 0 end
        rows[i] = ("{%d,%d,%d,%d,%uUL}"):format(#file.content, kind, offset or 0, length or 0, deflate(original, true))
        if kind ~= 0 then print("Shared export", file.path, #original, #file.content) end
    end
    write("static const unsigned long yaca_exports[][5] = {\n" .. table.concat(rows, ",\n") .. "};\n")
end

return prepare
