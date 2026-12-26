--[[
Author: WaterRun
Date: 2026-12-26
File: pe.lua
Description: The lua tool's pe module: reads Windows executables and DLLs without loading them. Reports machine, subsystem and required Windows version, imports (including delay-loaded DLLs), exports, version resource strings, sections, and whether the file is .NET or carries a signature. Reads only the parts it needs, so large files are fine.
]]

local native = require("yaca.native")

local M = {}

local MACHINES = { [0x14c] = "x86", [0x8664] = "x64", [0xaa64] = "arm64", [0x1c0] = "arm", [0x1c4] = "arm",
    [0x200] = "ia64" }
local SUBSYSTEMS = { [1] = "native", [2] = "gui", [3] = "console", [5] = "os2", [7] = "posix", [9] = "ce",
    [10] = "efi", [11] = "efi_boot", [12] = "efi_runtime", [13] = "efi_rom", [14] = "xbox", [16] = "boot" }
local LIMIT = 20000

-- Decode little-endian UTF-16 up to the first NUL.
--@param bytes string UTF-16LE data.
--@return string UTF-8 text; unpaired surrogates become U+FFFD.
local function utf16(bytes)
    local out, at = {}, 1
    while at + 1 <= #bytes do
        local unit = string.unpack("<I2", bytes, at)
        at = at + 2
        if unit == 0 then break end
        if unit >= 0xD800 and unit <= 0xDBFF and at + 1 <= #bytes then
            local low = string.unpack("<I2", bytes, at)
            if low >= 0xDC00 and low <= 0xDFFF then
                unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                at = at + 2
            else unit = 0xFFFD end
        elseif unit >= 0xD800 and unit <= 0xDFFF then unit = 0xFFFD end
        out[#out + 1] = utf8.char(unit)
    end
    return table.concat(out)
end
M.utf16 = utf16

-- Parse the version resource: fixed file information and the first string table.
--@param data string VS_VERSIONINFO bytes.
--@return table Strings by name plus file and product versions from the fixed information.
local function version_info(data)
    local info = {}
    -- Read one version block header.
    --@param at integer Block start (1-based).
    --@return integer|nil Block end (exclusive), nil when malformed.
    --@return integer Value length.
    --@return integer Block type (1 for text).
    --@return string Key.
    --@return integer Value start, aligned to four bytes.
    local function block(at)
        if at + 6 > #data + 1 then return nil end
        local length, value_length, kind = string.unpack("<I2I2I2", data, at)
        if length < 6 then return nil end
        local key_start, key_end = at + 6, at + 6
        while key_end + 1 <= #data and string.unpack("<I2", data, key_end) ~= 0 do key_end = key_end + 2 end
        local key = utf16(data:sub(key_start, key_end + 1))
        local value = key_end + 2
        value = value + (4 - (value - at) % 4) % 4
        return math.min(at + length, #data + 1), value_length, kind, key, value
    end
    local stop, value_length, _, key, value = block(1)
    if not stop or key ~= "VS_VERSION_INFO" then return info end
    if value_length >= 52 and string.unpack("<I4", data, value) == 0xFEEF04BD then
        local file_ms, file_ls, product_ms, product_ls = string.unpack("<I4I4I4I4", data, value + 8)
        info.file = string.format("%d.%d.%d.%d", file_ms >> 16, file_ms & 0xffff, file_ls >> 16, file_ls & 0xffff)
        info.product = string.format("%d.%d.%d.%d", product_ms >> 16, product_ms & 0xffff, product_ls >> 16, product_ls & 0xffff)
    end
    local child = value + value_length
    child = child + (4 - (child - 1) % 4) % 4
    while child < stop do
        local child_end, _, _, child_key, child_value = block(child)
        if not child_end then break end
        if child_key == "StringFileInfo" then
            local table_at = child_value
            local table_end, _, _, _, string_at = block(table_at)
            while table_end and string_at < table_end do
                local entry_end, entry_length, entry_kind, name, text_at = block(string_at)
                if not entry_end then break end
                if info[name] == nil then
                    local size = entry_kind == 1 and entry_length * 2 or entry_length
                    info[name] = utf16(data:sub(text_at, math.min(text_at + size - 1, entry_end - 1)))
                end
                string_at = entry_end + (4 - (entry_end - 1) % 4) % 4
            end
        end
        child = child_end + (4 - (child_end - 1) % 4) % 4
    end
    return info
end

-- Create the module bound to one workspace.
--@param resolve function Maps a relative or absolute path to an absolute path in the workspace.
--@return table Module with read.
function M.new(resolve)
    -- Describe a PE file.
    --@param path string Executable, DLL, driver or other PE file.
    --@return table|nil {machine, bits, dll, timestamp, subsystem, os_version, subsystem_version, image_version,
    -- entry, image_base, checksum, flags = {dynamic_base, nx_compat, large_address_aware}, clr, signed,
    -- sections, imports = {{dll, functions, delay}}, exports, export_name, version = {FileVersion, ..., file, product}}.
    --@return string|nil Message when the file cannot be read or is not a PE file.
    --@effect Opens and reads the file.
    local function read(path)
        local file, message = native.fs_open_read(resolve(path))
        if not file then return nil, tostring(path) .. ": " .. tostring(message) end
        -- Parse the open file; an error becomes the message returned to the caller.
        --@param none Uses the enclosing file handle.
        --@return table Description of the file.
        --@error Raises for a file that is not a PE image or is truncated.
        local ok, result = pcall(function()
            local size = file:seek("end")
            -- Read bytes at a file offset.
            --@param offset integer Zero-based offset.
            --@param count integer Number of bytes.
            --@return string Bytes, possibly fewer at the end of the file.
            local function at(offset, count)
                if offset < 0 or offset >= size then return "" end
                file:seek("set", offset)
                return file:read(count) or ""
            end
            local dos = at(0, 64)
            if #dos < 64 or dos:sub(1, 2) ~= "MZ" then error("not a PE file", 0) end
            local header = string.unpack("<I4", dos, 61)
            local coff = at(header, 24)
            if #coff < 24 or coff:sub(1, 4) ~= "PE\0\0" then error("not a PE file", 0) end
            local machine, count, stamp, _, _, optional_size, characteristics = string.unpack("<I2I2I4I4I4I2I2", coff, 5)
            local optional = at(header + 24, optional_size)
            if #optional < 2 then error("missing optional header", 0) end
            local magic = string.unpack("<I2", optional, 1)
            local wide = magic == 0x20b
            if magic ~= 0x10b and not wide then error("unknown optional header", 0) end
            local function_size = wide and 8 or 4
            local info = {
                machine = MACHINES[machine] or string.format("0x%04x", machine), bits = wide and 64 or 32,
                dll = characteristics & 0x2000 ~= 0, timestamp = stamp, sections = {}, imports = {}, exports = {},
            }
            local entry = string.unpack("<I4", optional, 17)
            local image_base = wide and string.unpack("<I8", optional, 25) or string.unpack("<I4", optional, 29)
            local os_major, os_minor, image_major, image_minor, sub_major, sub_minor = string.unpack("<I2I2I2I2I2I2", optional, 41)
            local checksum, subsystem, dll_flags = string.unpack("<I4I2I2", optional, 65)
            info.entry, info.image_base, info.checksum = entry, image_base, checksum
            info.os_version = os_major .. "." .. os_minor
            info.image_version = image_major .. "." .. image_minor
            info.subsystem_version = sub_major .. "." .. sub_minor
            info.subsystem = SUBSYSTEMS[subsystem] or tostring(subsystem)
            info.flags = { dynamic_base = dll_flags & 0x40 ~= 0, nx_compat = dll_flags & 0x100 ~= 0,
                large_address_aware = characteristics & 0x20 ~= 0 }
            local directory_count = string.unpack("<I4", optional, wide and 109 or 93)
            local directories = {}
            for index = 0, math.min(directory_count, 16) - 1 do
                local where = (wide and 113 or 97) + index * 8
                if where + 7 <= #optional then directories[index] = { string.unpack("<I4I4", optional, where) } end
            end
            local headers_size = string.unpack("<I4", optional, 61)
            local table_at = header + 24 + optional_size
            local raw = at(table_at, count * 40)
            for index = 0, count - 1 do
                if index * 40 + 40 > #raw then break end
                local name, virtual_size, address, raw_size, raw_offset = string.unpack("<c8I4I4I4I4", raw, index * 40 + 1)
                info.sections[#info.sections + 1] = { name = name:gsub("%z.*", ""), virtual_size = virtual_size,
                    virtual_address = address, raw_size = raw_size, raw_offset = raw_offset }
            end
            -- Map a relative virtual address to a file offset.
            --@param rva integer Relative virtual address.
            --@return integer|nil File offset, nil when no section holds it.
            local function offset(rva)
                if rva < headers_size then return rva end
                for _, section in ipairs(info.sections) do
                    local span = math.max(section.virtual_size, section.raw_size)
                    if rva >= section.virtual_address and rva < section.virtual_address + span then
                        local delta = rva - section.virtual_address
                        if delta >= section.raw_size then return nil end
                        return section.raw_offset + delta
                    end
                end
                return nil
            end
            -- Read bytes at a relative virtual address.
            --@param rva integer Relative virtual address.
            --@param count_bytes integer Number of bytes.
            --@return string Bytes, empty when the address is not in the file.
            local function at_rva(rva, count_bytes)
                local where = offset(rva)
                return where and at(where, count_bytes) or ""
            end
            -- Read a NUL-terminated ASCII string.
            --@param rva integer Relative virtual address.
            --@return string Text up to the NUL, at most 512 bytes.
            local function text_at(rva)
                return (at_rva(rva, 512):match("^[^%z]*"))
            end
            -- Collect the names of one import lookup table.
            --@param rva integer Address of the thunk array.
            --@param budget integer Remaining names allowed.
            --@return table Function names, or "#n" for imports by ordinal.
            local function thunks(rva, budget)
                local names, chunk, index = {}, at_rva(rva, 8192), 0
                while #names < budget do
                    if (index + 1) * function_size > #chunk then
                        chunk = at_rva(rva + index * function_size, 8192)
                        rva, index = rva + index * function_size, 0
                        if #chunk < function_size then break end
                    end
                    local value = string.unpack(wide and "<I8" or "<I4", chunk, index * function_size + 1)
                    if value == 0 then break end
                    local by_ordinal = wide and (value < 0) or (not wide and value & 0x80000000 ~= 0)
                    if by_ordinal then names[#names + 1] = "#" .. (value & 0xffff)
                    else names[#names + 1] = text_at((value & 0x7fffffff) + 2) end
                    index = index + 1
                end
                return names
            end
            local budget = LIMIT
            local imports = directories[1]
            if imports and imports[1] ~= 0 then
                local descriptors = at_rva(imports[1], math.min(imports[2] > 0 and imports[2] or 4096, 65536))
                for index = 0, #descriptors // 20 - 1 do
                    local lookup, _, _, name, first = string.unpack("<I4I4I4I4I4", descriptors, index * 20 + 1)
                    if name == 0 and first == 0 then break end
                    local functions = thunks(lookup ~= 0 and lookup or first, budget)
                    budget = budget - #functions
                    info.imports[#info.imports + 1] = { dll = text_at(name), functions = functions }
                end
            end
            local delayed = directories[13]
            if delayed and delayed[1] ~= 0 then
                local descriptors = at_rva(delayed[1], math.min(delayed[2] > 0 and delayed[2] or 4096, 65536))
                for index = 0, #descriptors // 32 - 1 do
                    local attributes, name, _, _, names = string.unpack("<I4I4I4I4I4", descriptors, index * 32 + 1)
                    if name == 0 then break end
                    local base = attributes & 1 == 0 and image_base or 0
                    local functions = thunks(names - base, budget)
                    budget = budget - #functions
                    info.imports[#info.imports + 1] = { dll = text_at(name - base), functions = functions, delay = true }
                end
            end
            local exports = directories[0]
            if exports and exports[1] ~= 0 then
                local block_data = at_rva(exports[1], 40)
                if #block_data == 40 then
                    local name, _, _, names_count, _, names_at = string.unpack("<I4I4I4I4I4I4", block_data, 13)
                    info.export_name = text_at(name)
                    local pointers = at_rva(names_at, math.min(names_count, LIMIT) * 4)
                    for index = 0, #pointers // 4 - 1 do
                        info.exports[#info.exports + 1] = text_at(string.unpack("<I4", pointers, index * 4 + 1))
                    end
                end
            end
            local clr, security = directories[14], directories[4]
            info.clr = clr ~= nil and clr[1] ~= 0
            info.signed = security ~= nil and security[1] ~= 0 and security[2] > 0
            local resources = directories[2]
            if resources and resources[1] ~= 0 then
                local base = resources[1]
                -- Find a resource directory entry by numeric id, or the first entry when id is nil.
                --@param rva integer Directory address.
                --@param id integer|nil Wanted id.
                --@return integer|nil Target offset relative to the resource section, with bit 31 marking a subdirectory.
                local function lookup(rva, id)
                    local head = at_rva(rva, 16)
                    if #head < 16 then return nil end
                    local named, numbered = string.unpack("<I2I2", head, 13)
                    local entries = at_rva(rva + 16, (named + numbered) * 8)
                    for index = 0, #entries // 8 - 1 do
                        local key, target = string.unpack("<I4I4", entries, index * 8 + 1)
                        if id == nil or (key & 0x80000000 == 0 and key == id) then return target end
                    end
                    return nil
                end
                local level = lookup(base, 16)
                if level and level & 0x80000000 ~= 0 then level = lookup(base + (level & 0x7fffffff), nil) end
                if level and level & 0x80000000 ~= 0 then level = lookup(base + (level & 0x7fffffff), nil) end
                if level and level & 0x80000000 == 0 then
                    local entry_data = at_rva(base + level, 16)
                    if #entry_data == 16 then
                        local data_rva, data_size = string.unpack("<I4I4", entry_data, 1)
                        info.version = version_info(at_rva(data_rva, math.min(data_size, 65536)))
                    end
                end
            end
            return info
        end)
        file:close()
        if not ok then return nil, tostring(path) .. ": " .. tostring(result) end
        return result
    end
    return { read = read }
end

return M
