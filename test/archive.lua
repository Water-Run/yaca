--[[
Author: WaterRun
Date: 2026-12-12
File: archive.lua
Description: Build tiny ZIPs entirely in memory, test the Win32 extraction page and verify name, integrity, cancellation and existing-destination checks in a private directory.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local archive = require("yaca.archive")

-- Construct an ordinary local header, central directory and end record for each test case.
--@param entries table Ordered rows of name, contents, optional compression and optional flags.
--@return string Complete single-volume ZIP.
local function fixture(entries)
    local local_parts, central, offset = {}, {}, 0
    for _, entry in ipairs(entries) do
        local name, raw, packed, flags = table.unpack(entry)
        local bytes = packed and native.deflate(raw):sub(3, -5) or raw
        local fields = string.pack("<I2I2I2I2I2I4I4I4I2I2", 20, flags or 2048, packed and 8 or 0, 0, 0,
            native.deflate(raw, true), #bytes, #raw, #name, 0)
        local block = "PK\3\4" .. fields .. name .. bytes
        local_parts[#local_parts + 1] = block
        central[#central + 1] = "PK\1\2\20\0" .. fields .. string.pack("<I2I2I2I4I4", 0, 0, 0, 0, offset) .. name
        offset = offset + #block
    end
    local directory = table.concat(central)
    return table.concat(local_parts) .. directory .. "PK\5\6" ..
        string.pack("<I2I2I2I2I4I4I2", 0, 0, #entries, #entries, #directory, offset, 0)
end

-- Verify the complete user action without executing extracted files.
--@param root string New private workspace.
--@param data string Private configuration directory.
--@return nil No return value.
--@effect Creates sample archives and new output directories within the fixture tree only.
--@error Rejects unexpected path acceptance, replacement, unchecked corruption or partial publication.
f.case("ZIP mixed methods, Chinese names and rollback", function(root, data)
    f.configure(data)
    for _, name in ipairs({ "../item", "a/../b", "C:/other", "file:stream", "/tmp", "a//b", "nul.txt",
        "COM2", "test. ", "\\\\machine\\file", ".", "..", "dir/./item" }) do
        assert(not archive.inspect(fixture({ { name, "bad" } })), name)
    end
    assert(not archive.inspect(fixture({ { "a", "" }, { "A", "" } })))
    assert(not archive.inspect(fixture({ { "a", "", false, 1 } })))
    assert(not archive.inspect("not a ZIP"))
    local filename = assert(native.text_ansi("目录/中文.txt", 936))
    local raw = fixture({ { "目录/", "" }, { filename, "GBK name", true, 0 }, { "plain.txt", "test" },
        { "sub/a/b/c.txt", "中文", true } })
    local sample = assert(archive.inspect(raw))
    assert(sample.entries[2].path == "目录\\中文.txt")
    local target = root .. "\\new"
    local invalid = assert(archive.inspect((raw:gsub("test", "rest", 1))))
    assert(not archive.extract(invalid, target) and not native.fs_stat(target))
    -- Stop after one member to test cleanup of an empty directory.
    --@param count integer Completed entries.
    --@return boolean False after the first directory.
    local function proceed(count) return count == 0 end
    assert(not archive.extract(sample, target, proceed) and not native.fs_stat(target))
    assert(archive.extract(sample, target))
    assert(not archive.extract(sample, target))
    assert(native.fs_read(target .. "\\sub\\a\\b\\c.txt") == "中文")
    for _, item in ipairs(native.fs_list(root)) do assert(not item.name:match("^yaca%-unzip%-")) end
    local path = root .. "\\example.zip"
    assert(native.fs_write(path, raw, true))
    f.start(root, path)
    local main = f.control(nil, nil, "Extract archive  -  yaca")
    local page = f.control(main, nil, "Extract archive")
    assert(f.op(f.control(page, "ListBox"), "count") == 4)
    f.click(page, "Extract")
    -- Wait for the actual destination to become visible after the final rename.
    --@param none Captures the synthetic archive's parent.
    --@return boolean True only after a completed, published extraction.
    f.until_ready(function() return native.fs_stat(root .. "\\example") ~= nil end, "published ZIP directory")
    f.control(page, "Static", "Extraction complete.")
    assert(native.fs_read(root .. "\\example\\目录\\中文.txt") == "GBK name")
    f.click(page, "Extract")
    f.control(page, "Static", "Destination exists. Choose a new name.")
    f.op(main, "close")
    f.exit(0)
end)
