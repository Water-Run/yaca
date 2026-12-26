--[[
Author: WaterRun
Date: 2026-12-26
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

-- Change one value in many files the way the evaluation task does: other encodings and longer values stay intact.
--@param none Uses generated GBK and UTF-8 settings files in nested folders.
--@return nil No return value.
--@effect Writes and edits a small tree below the test folder, then leaves it to the scratch cleanup.
--@error Rejects a changed neighbor such as 192.168.1.100, a lost encoding, a missed file or a silent partial match.
test("one replacement across many files", function()
    local root = util.join(folder, "bulk")
    assert(fs.mkdirs(util.join(root, "deep")))
    -- Build one settings file.
    --@param address string Server address.
    --@param port string Port number.
    --@return string Content with a Chinese comment.
    local function content(address, port)
        return "; 门店\r\nAddress=" .. address .. "\r\nPort=" .. port .. "\r\nOld=8080x\r\n"
    end
    local files = { { "a.ini", "192.168.1.10", "GBK" }, { "b.ini", "192.168.1.100", "UTF-8" }, { "deep\\c.INI", "192.168.1.10", "UTF-16 LE" } }
    for _, item in ipairs(files) do
        assert(native.fs_write(util.join(root, item[1]), assert(codec.encode(content(item[2], "8080"), item[3]))))
    end
    assert(native.fs_write(util.join(root, "note.txt"), "192.168.1.10"))
    local args = assert(tools.arguments(tools.edit, '{"path":"bulk","glob":"*.ini","old":"192.168.1.10","new":"10.0.0.5","whole":true}'))
    assert(tools.edit.describe(context, args):find("bulk\\*.ini (whole words): 192.168.1.10 → 10.0.0.5\n", 1, true))
    assert(tools.edit.describe(context, { path = ".", glob = "*.ini", old = "a\nb", new = "" }):find("^edit %(replace all%) %*%.ini\n"))
    local text, failed = tools.edit.run(context, args)
    assert(not failed and text:find("2 replacements in 2 files", 1, true) and text:find("192.168.1.100 (1)", 1, true), text)
    text, failed = tools.edit.run(context, { path = "bulk", glob = "*.ini", old = "8080", new = "9090", whole = true })
    assert(not failed and text:find("3 replacements in 3 files", 1, true) and text:find("8080x (3)", 1, true), text)
    for index, item in ipairs(files) do
        local expected = content(index == 2 and item[2] or "10.0.0.5", "9090")
        assert(native.fs_read(util.join(root, item[1])) == codec.encode(expected, item[3]), item[1])
    end
    equal(native.fs_read(util.join(root, "note.txt")), "192.168.1.10")
    -- Without whole every occurrence changes, and the result names what else that touched.
    text, failed = tools.edit.run(context, { path = "bulk\\b.ini", old = "192.168.1.10", new = "10.0.0.5", all = true })
    assert(not failed and text:find("inside longer words", 1, true) and text:find("192.168.1.100 (1)", 1, true), text)
    text, failed = tools.edit.run(context, { path = "bulk\\a.ini", old = "909", new = "1", whole = true, all = true })
    assert(failed and text:find("only inside longer words", 1, true), text)
    for _, case in ipairs({ { path = "bulk", old = "a", new = "b" }, { path = "bulk\\a.ini", glob = "*.txt", old = "9090", new = "1" },
        { path = "missing", glob = "*.ini", old = "a", new = "b" }, { path = "bulk", glob = "*.ini", old = "not there", new = "b" },
        { path = "bulk", glob = "*.ini", old = "", new = "b" } }) do
        text, failed = tools.edit.run(context, case)
        assert(failed, text)
    end
    -- A model may repeat the pattern next to the one file it names.
    text, failed = tools.edit.run(context, { path = "bulk\\a.ini", glob = "*.INI", old = "Old=8080x", new = "Old=8081x", whole = true })
    assert(not failed and text:find("1 replacement", 1, true), text)
    assert(not tools.edit.run(context, { path = "bulk\\a.ini", old = "Old=8081x", new = "Old=8080x" }):find("Cannot", 1, true))
    -- A failed match shows the place that looks like it.
    text, failed = tools.edit.run(context, { path = "bulk\\a.ini", old = "Port = 9090\nOld=8080x", new = "" })
    assert(failed and not text:find("begins alike", 1, true), text)
    text, failed = tools.edit.run(context, { path = "bulk\\a.ini", old = "Port=9090\n  Old=8080x", new = "" })
    assert(failed and text:find("Line 3 begins alike", 1, true) and text:find("Old=8080x", 1, true), text)
    text, failed = tools.edit.run(context, { path = "bulk\\a.ini", old = "     3  Port=9090", new = "" })
    assert(failed and text:find("line numbers", 1, true), text)
    -- A match in several places names them, and whether one of them stands alone.
    assert(native.fs_write(util.join(root, "twice.ini"), "Port=80\r\n; 端口\r\nPort=8080\r\n"))
    text, failed = tools.edit.run(context, { path = "bulk\\twice.ini", old = "Port=80", new = "Port=90" })
    assert(failed and text:find("occurs 2 times", 1, true) and text:find("set whole to true", 1, true)
        and text:find("\n1  Port=80\n3  Port=8080", 1, true), text)
    text, failed = tools.edit.run(context, { path = "bulk\\twice.ini", old = "Port=80", new = "Port=90", whole = true })
    assert(not failed and native.fs_read(util.join(root, "twice.ini")) == "Port=90\r\n; 端口\r\nPort=8080\r\n", text)
    assert(native.fs_write(util.join(root, "many.txt"), ("甲乙丙 one two\n"):rep(2000)))
    text, failed = tools.edit.run(context, { path = "bulk\\many.txt", old = "one", new = "1" })
    assert(failed and text:find("1000 or more times", 1, true) and text:find("\n5  甲乙丙 one two\n...", 1, true)
        and not text:find("\n6  ", 1, true) and not text:find("whole", 1, true) and #text < 600, text)
    assert(native.fs_write(util.join(root, "wide.txt"), ("宽"):rep(300) .. "x" .. ("字"):rep(300) .. "x"))
    text, failed = tools.edit.run(context, { path = "bulk\\wide.txt", old = "x", new = "y" })
    assert(failed and utf8.len(text) and #text < 500, text)
end)

-- Keep one original of a configuration file or script, as the user's standing rule promises.
--@param none Uses disposable files, two of them in a folder that looks like a repository.
--@return nil No return value.
--@effect Creates .bak copies below the test folder.
--@error Rejects a missing, repeated or overwritten copy, a copy under version control or one nobody asked for.
test("previous versions of configuration files", function()
    local root = util.join(folder, "kept")
    assert(fs.mkdirs(util.join(root, "repo\\.git")))
    local own = { workspace = root, cancelled = running, prompt_rules = {}, kept = {} }
    local path = util.join(root, "app.ini")
    assert(native.fs_write(path, "a=1\r\nb=1\r\n"))
    assert(tools.edit.describe(own, { path = "app.ini", old = "a=1", new = "a=2" }):find("keeping app.ini.bak", 1, true))
    local text, failed = tools.edit.run(own, { path = "app.ini", old = "a=1", new = "a=2" })
    assert(not failed and text:find("Previous version: app.ini.bak", 1, true), text)
    text = tools.edit.run(own, { path = "app.ini", old = "b=1", new = "b=2" })
    assert(not text:find("Previous version", 1, true), text)
    equal(native.fs_read(path .. ".bak"), "a=1\r\nb=1\r\n")
    -- A later conversation must not overwrite the copy that is already there.
    own.kept = {}
    text = tools.write.run(own, { path = "app.ini", content = "c=3\n" })
    assert(text:find("Previous version: app.ini.2", 1, true), text)
    equal(native.fs_read(path .. ".bak"), "a=1\r\nb=1\r\n")
    -- No copy for an unchanged file, a new file, ordinary text, a repository or with the rule switched off.
    own.kept = {}
    -- One entry as Git writes it: length in the flags, name, terminator. The other files here are not tracked.
    local entry = string.rep("\0", 60) .. string.pack(">I2", #"sub/x.ini") .. "Sub/x.ini\0"
    assert(fs.mkdirs(util.join(root, "repo\\sub")))
    assert(native.fs_write(util.join(root, "repo\\.git\\index"), "DIRC" .. string.pack(">I4I4", 2, 1) .. entry))
    assert(native.fs_write(util.join(root, "repo\\sub\\x.ini"), "a=1"))
    assert(native.fs_write(util.join(root, "repo\\x.ini"), "a=1"))
    assert(native.fs_write(util.join(root, "note.txt"), "a=1"))
    assert(native.fs_write(util.join(root, "same.ini"), "a=1"))
    assert(native.fs_write(util.join(root, "off.ini"), "a=1"))
    tools.edit.run(own, { path = "repo\\sub\\x.ini", old = "1", new = "2" })
    text = tools.edit.run(own, { path = "repo\\x.ini", old = "1", new = "2" })
    assert(text:find("Previous version: x.ini.bak", 1, true), text)
    tools.edit.run(own, { path = "note.txt", old = "1", new = "2" })
    tools.write.run(own, { path = "same.ini", content = "a=1" })
    tools.write.run(own, { path = "fresh.ini", content = "a=1" })
    tools.edit.run(own, { path = "fresh.ini", old = "1", new = "2" })
    own.prompt_rules = { backup_first = false }
    tools.edit.run(own, { path = "off.ini", old = "1", new = "2" })
    for _, name in ipairs({ "repo\\sub\\x.ini", "note.txt", "same.ini", "fresh.ini", "off.ini" }) do
        assert(native.fs_stat(util.join(root, name)) and not native.fs_stat(util.join(root, name .. ".bak")), name)
    end
end)

-- Batch files are read in the ANSI code page and Windows PowerShell needs a signature, so UTF-8 text would be garbled.
--@param none Uses new and existing scripts.
--@return nil No return value.
--@effect Writes disposable scripts and a growing text file.
--@error Rejects a script its interpreter misreads, a changed existing encoding or a damaged append.
test("scripts and appended text get a usable encoding", function()
    local text, failed = tools.write.run(context, { path = "plain.ps1", content = "Write-Output '中文'\n" })
    assert(not failed and text:find("UTF-8 BOM", 1, true), text)
    equal(native.fs_read(util.join(folder, "plain.ps1")):sub(1, 3), "\239\187\191")
    local batch = codec.encode("@echo 中文\r\n", "ANSI")
    if batch then
        tools.write.run(context, { path = "say.cmd", content = "@echo 中文\r\n" })
        equal(native.fs_read(util.join(folder, "say.cmd")), batch)
        tools.write.run(context, { path = "forced.cmd", content = "@echo 中文\r\n", encoding = "UTF-8" })
        equal(native.fs_read(util.join(folder, "forced.cmd")), "@echo 中文\r\n")
    end
    -- A complete rewrite may choose another encoding. A wrong hint for an edit or an addition changes nothing.
    assert(native.fs_write(util.join(folder, "turn.lua"), "print('进度')\r\n"))
    text, failed = tools.write.run(context, { path = "turn.lua", content = "print('进度条')\n", encoding = "gbk" })
    assert(not failed and text:find("was UTF-8 before", 1, true), text)
    equal(native.fs_read(util.join(folder, "turn.lua")), codec.encode("print('进度条')\r\n", "GBK"))
    text, failed = tools.write.run(context, { path = "turn.lua", content = "print('进度')\n", encoding = "GBK" })
    assert(not failed and not text:find("before", 1, true), text)
    text, failed = tools.write.run(context, { path = "turn.lua", content = "print('进度')\n", encoding = "UTF-16LE" })
    assert(not failed and native.fs_read(util.join(folder, "turn.lua")):sub(1, 2) == "\255\254", text)
    text, failed = tools.write.run(context, { path = "turn.lua", content = "print('进度')\n", encoding = "UTF-8" })
    assert(not failed, text)
    equal(native.fs_read(util.join(folder, "turn.lua")), "print('进度')\r\n")
    for _, name in ipairs({ "GBK", "UTF-16LE", "Big5" }) do
        text, failed = tools.edit.run(context, { path = "turn.lua", old = "进度", new = "进度", encoding = name })
        assert(not failed, name .. ": " .. text)
        text, failed = tools.write.run(context, { path = "turn.lua", content = "", append = true, encoding = name })
        assert(not failed, name .. ": " .. text)
    end
    equal(native.fs_read(util.join(folder, "turn.lua")), "print('进度')\r\n")
    -- Plain search text matches under every reading, so it cannot prove the hint right.
    for _, name in ipairs({ "GBK", "ANSI", "Big5", "UTF-16LE" }) do
        assert(native.fs_write(util.join(folder, "mixed.lua"), "print('进度')\r\n"))
        text, failed = tools.edit.run(context, { path = "mixed.lua", old = "print", new = "--[[显示]] print", encoding = name })
        assert(not failed, name .. ": " .. text)
        equal(native.fs_read(util.join(folder, "mixed.lua")), "--[[显示]] print('进度')\r\n")
    end
    assert(native.fs_write(util.join(folder, "mixed.lua"), codec.encode("print('进度')\r\n", "GBK")))
    text, failed = tools.edit.run(context, { path = "mixed.lua", old = "print", new = "--[[显示]] print", encoding = "GBK" })
    assert(not failed, text)
    equal(native.fs_read(util.join(folder, "mixed.lua")), codec.encode("--[[显示]] print('进度')\r\n", "GBK"))
    -- In a folder with several encodings a hint that fits some files must not hide the others.
    for name, form in pairs({ ["a.txt"] = "UTF-8", ["b.txt"] = "GBK", ["c.txt"] = "UTF-8 BOM" }) do
        tools.write.run(context, { path = "forms\\" .. name, content = "端口=8080\r\n", encoding = form })
    end
    text, failed = tools.edit.run(context, { path = "forms", glob = "*.txt", old = "端口=8080", new = "端口=9090", encoding = "GBK" })
    assert(not failed and text:find("3 replacements in 3 files", 1, true), text)
    equal(native.fs_read(util.join(folder, "forms\\a.txt")), "端口=9090\r\n")
    equal(native.fs_read(util.join(folder, "forms\\b.txt")), codec.encode("端口=9090\r\n", "GBK"))
    equal(native.fs_read(util.join(folder, "forms\\c.txt")), "\239\187\191端口=9090\r\n")
    tools.write.run(context, { path = "ascii.cmd", content = "@echo off\r\n" })
    equal(native.fs_read(util.join(folder, "ascii.cmd")), "@echo off\r\n")
    assert(native.fs_write(util.join(folder, "long.md"), "一\r\n"))
    text, failed = tools.write.run(context, { path = "long.md", content = "二\n三\n", append = true })
    assert(not failed, text)
    equal(native.fs_read(util.join(folder, "long.md")), "一\r\n二\r\n三\r\n")
    tools.write.run(context, { path = "started.md", content = "first", append = true })
    equal(native.fs_read(util.join(folder, "started.md")), "first")
    text = tools.read.run(context, { path = "long.md" })
    assert(text:find("(UTF-8, CRLF)", 1, true), text)
end)

-- The encoding named above a page belongs to the file, not to the lines that happen to be shown.
--@param none Uses files with special characters before, after and across the blocks a page is read in.
--@return nil No return value.
--@effect Writes disposable files of up to 200 KB.
--@error Rejects a UTF-8 label for a file in an older code page, and the other way round.
test("read names the encoding of the file", function()
    local ansi = codec.label("ANSI")
    -- Write a file and check the label over one page of it.
    --@param bytes string File content.
    --@param offset integer First line shown.
    --@param wanted string Expected encoding.
    --@return nil No return value.
    --@effect Replaces the sample file.
    --@error Raises for another label.
    local function expect(bytes, offset, wanted)
        assert(native.fs_write(util.join(folder, "label.txt"), bytes))
        local text, failed = tools.read.run(context, { path = "label.txt", offset = offset, limit = 2 })
        assert(not failed and text:find("(" .. wanted .. ", LF)", 1, true), text)
    end
    local plain = ("print(1)\n"):rep(20)
    expect("-- \214\208\n" .. plain, 5, ansi)
    expect(plain .. "-- \214\208\n", 1, ansi)
    expect(plain .. "-- \214", 1, ansi)
    expect("-- 中\n" .. plain, 5, "UTF-8")
    expect(plain, 5, "UTF-8")
    -- Characters of three bytes meet the end of a block at each of their positions.
    for shift = 0, 2 do
        expect(("x"):rep(shift) .. ("中"):rep(60000) .. "\nlast\nline\n", 2, "UTF-8")
        expect(("x"):rep(shift) .. ("中"):rep(60000) .. "\nlast \214\208\nline\n", 3, ansi)
    end
    -- Text that another program has already damaged is reported, a long line cut for display is not.
    assert(native.fs_write(util.join(folder, "label.txt"), "name=\239\191\189\239\191\18902\nport=1\n"))
    assert(tools.read.run(context, { path = "label.txt" }):find("contains U+FFFD", 1, true))
    assert(native.fs_write(util.join(folder, "label.txt"), "x" .. ("中"):rep(3000) .. "\nport=1\n"))
    assert(not tools.read.run(context, { path = "label.txt" }):find("U+FFFD", 1, true))
end)
