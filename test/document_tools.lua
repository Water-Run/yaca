--[[
Author: WaterRun
Date: 2026-12-13
File: document_tools.lua
Description: Exercise the agent's own text operations on actual mixed-format Windows files. Check exact bytes after success and after refused conversions.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local util = require("yaca.util")
local codec = require("yaca.text")
local fs = require("yaca.fsx")
local tools = require("yaca.agent.tools")
local folder = util.join(scratch, "document-tools")
assert(fs.mkdirs(folder))

-- Supply the same noncancelled state used by the tool dispatcher.
--@param none No user data is involved.
--@return boolean Always false.
local function running() return false end
local context = { workspace = folder, cancelled = running }

-- Feed a surrogate pair and a CRLF split over consecutive 64 KiB reads in both UTF-16 orders.
--@param none Uses the temporary document root.
--@return nil No return value.
--@effect Writes two synthetic large logs and removes them after successful pagination.
--@error Rejects a lost code point, a false binary report or a duplicate or missing line.
test("paged UTF-16 agent reads", function()
    for _, format in ipairs({ "UTF-16 LE", "UTF-16 BE" }) do
        local path = util.join(folder, format .. ".log")
        local value = "first\r\n" .. string.rep("x", 32759) .. "😀\n" .. string.rep("y", 32765) .. "\r\n尾行"
        assert(native.fs_write(path, assert(codec.encode(value, format))))
        local lines, failed = tools.read.run(context, { path = path, offset = 2, limit = 2 })
        assert(not failed and lines:find("continue with offset 4", 1, true), lines:sub(1, 125))
        local last = tools.read.run(context, { path = path, offset = 4 })
        assert(last:find("     4  尾行", 1, true), last)
        assert(native.fs_remove(path))
    end
end)

-- Read, find and replace one Chinese phrase without changing the rest of the document.
--@param none Uses only test data in locally available code pages.
--@return nil No return value.
--@effect Writes disposable mixed-newline files and verifies their exact bytes after an edit.
--@error Rejects undetected failure, lost byte-order markers or replacement of an unrelated line ending.
test("agent text tools preserve Windows encodings", function()
    for _, format in ipairs({ "UTF-8", "UTF-8 BOM", "UTF-16 LE", "UTF-16 BE", "GBK", "Big5" }) do
        local name = "document-" .. format .. ".ini"
        local path = util.join(folder, name)
        local text = "中文=舊值\r\nmixed\nother\rlast\r\n"
        local content = codec.encode(text, format)
        if content then
            assert(native.fs_write(path, content))
            local read, failed = tools.read.run(context, { path = name, encoding = format })
            assert(not failed and read:find("中文=舊值", 1, true), format)
            local found = tools.search.run(context, { path = ".", glob = name, query = "舊值", encoding = format })
            assert(found:find(name .. ":1:", 1, true), format)
            local reply, problem = tools.edit.run(context, { path = name, old = "舊值", new = "新增", encoding = format })
            assert(not problem, reply)
            local changed = assert(codec.encode("中文=新增\r\nmixed\nother\rlast\r\n", format))
            assert(native.fs_read(path) == changed, format .. " changed unrelated bytes")
            reply, problem = tools.edit.run(context, { path = name, old = "mixed\nother", new = "same\nlines", encoding = format })
            assert(not problem, reply)
            local multi = assert(codec.encode("中文=新增\r\nsame\nlines\rlast\r\n", format))
            assert(native.fs_read(path) == multi, format .. " multiline replacement")
            assert(native.fs_remove(path))
        end
    end
end)

-- Refuse characters outside the selected code page and never commit partial mixed-encoding files.
--@param none Uses the installed GBK converter if present.
--@return nil No return value.
--@effect Leaves the fixture unchanged on encoding failure and removes only this file.
--@error Rejects lossy output, accepted binary input or dropped BOMs after a rewrite.
test("agent overwrite and conversion failure", function()
    local path = util.join(folder, "中文.txt")
    local original = codec.encode("中文=original\r\n", "GBK")
    if original then
        assert(native.fs_write(path, original))
        local _, failed = tools.edit.run(context, { path = path, encoding = "GBK", old = "original", new = "😀" })
        assert(failed and native.fs_read(path) == original, "an unrepresentable edit changed GBK bytes")
        _, failed = tools.write.run(context, { path = path, encoding = "GBK", content = "😀" })
        assert(failed and native.fs_read(path) == original)
    end
    for _, encoding in ipairs({ "UTF-16 LE", "UTF-16 BE", "UTF-8 BOM" }) do
        assert(native.fs_write(path, assert(codec.encode("first\r\ntext", encoding))))
        local result, failed = tools.write.run(context, { path = path, content = "更新\n后续" })
        assert(not failed, result)
        assert(native.fs_read(path) == codec.encode("更新\r\n后续", encoding), encoding)
    end
    assert(native.fs_write(path, "header\0binary"))
    local _, failed = tools.edit.run(context, { path = path, old = "header", new = "overwritten" })
    assert(failed and native.fs_read(path) == "header\0binary")
    assert(native.fs_remove(path))
end)

-- Exercise the converter's large-document path and a split surrogate at a conversion boundary.
--@param none Uses generated text, with no host-specific encoding assumptions.
--@return nil No return value.
--@error Fails on a split Unicode scalar, lost signature or malformed UTF-16 that was silently accepted.
test("large Unicode conversion boundary", function()
    local original = string.rep("x", 2097151) .. "😀" .. string.rep("a", 2097148) .. "😀" .. "尾"
    local bytes = assert(codec.encode(original, "UTF-16 LE"))
    assert(codec.decode(bytes) == original)
    assert(not codec.decode(bytes:sub(1, -2)))
    equal(codec.name("utf-16le"), "UTF-16 LE")
    equal(codec.name("big_5"), "Big5")
    local value, err = codec.name("unknown")
    assert(not value and err)
end)

-- Check whether search distinguishes an interrupted scan and skipped inputs from a complete negative answer.
--@param none Uses only disposable test data.
--@return nil No return value.
--@effect Writes a large log and removes it after the search.
--@error Rejects cancellation reported as success or a silent omission due to file size.
test("search completeness and cancellation", function()
    local path = util.join(folder, "large.txt")
    assert(native.fs_write(path, string.rep("x", 2097153)))
    local result, failed = tools.search.run(context, { query = "something else" })
    assert(not failed and result:find("skipped", 1, true), "silent partial search")
    local long = util.join(folder, "日志😀.txt")
    assert(native.fs_write(long, string.rep("起", 900) .. "TAIL_NEEDLE" .. string.rep("末", 100)))
    result, failed = tools.search.run(context, { query = "tail_needle", glob = "日??.TXT" })
    assert(not failed and utf8.len(result) and result:find("TAIL_NEEDLE", 1, true), "missing late Unicode hit")
    result, failed = tools.search.run(context, { mode = "name", query = "*?.txt" })
    assert(not failed and result:find("日志😀.txt", 1, true))
    assert(native.fs_remove(long))
    assert(not tools.arguments(tools.edit, '{"path":"a","old":"x","new":"y","encoding":"guess"}'))
    -- Interrupt before processing the first result.
    --@param none No state is retained.
    --@return boolean Always true.
    local function stopped() return true end
    result, failed = tools.search.run({ workspace = folder, cancelled = stopped }, { query = "*.txt", mode = "name" })
    assert(failed and result:lower():find("cancel", 1, true))
    assert(native.fs_remove(path))
end)
