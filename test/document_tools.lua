--[[
Author: WaterRun
Date: 2027-01-01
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

-- Older Windows converts text by looser rules, so that the program must hold to its own on all of them.
---@param none Uses fixed characters at the limits of every length.
---@return nil No return value.
---@error Raises when a valid character changes or damaged text is accepted.
test("text conversion is the same on every Windows", function()
    for _, code in ipairs({ 0x1, 0x7F, 0x80, 0x7FF, 0x800, 0x4E2D, 0xD7FF, 0xE000, 0xFFFD, 0xFFFF, 0x10000, 0x1F600, 0x10FFFF }) do
        local char = utf8.char(code)
        local wide = code < 0x10000 and string.pack("<I2", code)
            or string.pack("<I2I2", 0xD7C0 + (code >> 10), 0xDC00 | code & 0x3FF)
        equal(native.text_utf16(char, true, false), wide)
        equal(native.text_utf16(wide, false, false), char)
    end
    for _, bytes in ipairs({ "\x80", "\xC0\x80", "\xC1\xBF", "\xE0\x9F\xBF", "\xED\xA0\x80", "\xF0\x8F\xBF\xBF", "\xF4\x90\x80\x80",
        "\xF5\x80\x80\x80", "\xE4\xB8", "a\xFFb" }) do
        assert(not pcall(native.text_utf16, bytes, true, false), "accepted " .. bytes:byte(1))
    end
end)

-- A wildcard as other programs know it must choose the files, not silently none.
--@param none Uses a folder of its own.
--@return nil No return value.
--@effect Creates and changes small files.
--@error Raises when a usual wildcard finds nothing, chooses too much, or an empty choice looks like a missing text.
test("wildcards of search and edit", function()
    local root = util.join(folder, "wildcards")
    local place = { workspace = root }
    for _, name in ipairs({ "shop01.ini", "shop12.INI", "shopx.ini", "conf\\a.cfg", "conf\\deep\\b.ini", "[备份] old.ini", "a, b.ini" }) do
        local path = util.join(root, name)
        assert(fs.mkdirs(util.dirname(path)) and native.fs_write(path, "Server=1\r\n"))
    end
    -- List the files that a call names, without their folders.
    --@param arguments table Arguments of search.
    --@return string Names in order of the alphabet.
    local function names(arguments)
        local text = tools.search.run(place, arguments)
        local found = {}
        for line in text:gmatch("[^\n]+") do
            local name = line:match("^(.-):%d+: ") or line:match("^(.-)    ")
            if name then found[#found + 1] = util.basename(name):lower() end
        end
        table.sort(found)
        return table.concat(found, " | ")
    end
    for wildcard, expected in pairs({
        ["shop[0-9][0-9].ini"] = "shop01.ini | shop12.ini", ["*.{cfg,txt}"] = "a.cfg", ["*.cfg;shopx*"] = "a.cfg | shopx.ini",
        ["*.cfg, shopx*"] = "a.cfg | shopx.ini", ["**/b.*"] = "b.ini", ["conf/*"] = "a.cfg", ["conf\\**\\*.ini"] = "b.ini",
        ["[备份]*"] = "[备份] old.ini", ["a, b*"] = "a, b.ini", [util.join(root, "conf\\*")] = "a.cfg", ["shop[!0-9].ini"] = "shopx.ini",
    }) do
        equal(names({ query = "Server", glob = wildcard }), expected, wildcard .. " in content")
        equal(names({ query = wildcard, mode = "name" }), expected, wildcard .. " as a name")
    end
    equal(names({ query = "HOP0", mode = "name" }), "shop01.ini", "part of a name")
    local text = tools.search.run(place, { query = "Server", glob = "*.log" })
    assert(text:find("no file below . has a name that fits glob *.log", 1, true), text)
    assert(tools.search.run(place, { query = "nowhere", glob = "*.ini" }):find("^No matches%."))
    local edited, failed = tools.edit.run(place, { path = ".", glob = "shop[0-9][0-9].ini", old = "Server=1", new = "Server=2" })
    assert(not failed and edited:find("2 replacements in 2 files", 1, true), edited)
    edited, failed = tools.edit.run(place, { path = ".", glob = "*.log", old = "Server=1", new = "Server=2" })
    assert(failed and edited:find("No file below . has a name that fits glob *.log. Nothing was changed.", 1, true), edited)
    edited, failed = tools.edit.run(place, { path = ".", glob = "a, b*", old = "Server=1", new = "Server=3" })
    assert(not failed and edited:find("1 replacement in 1 file", 1, true), edited)
end)

-- Paths and queries written in another common way must lead to the file, or to an answer that says what was wrong.
--@param none Uses a folder of its own.
--@return nil No return value.
--@effect Creates small files.
--@error Raises when such a call finds nothing without a word about the reason.
test("other ways to write a path or a query", function()
    local root = util.join(folder, "ways to write")
    local place = { workspace = root }
    assert(fs.mkdirs(util.join(root, "logs")) and fs.mkdirs(util.join(root, "%TEMP%")))
    assert(native.fs_write(util.join(root, "logs\\day 1.log"), "line one\r\nERROR 错误 3\r\n"))
    assert(native.fs_write(util.join(root, "%TEMP%\\own.txt"), "own"))
    assert(native.fs_write(util.join(root, "a.ini"), "[S]\r\nKey = 1\r\n"))
    -- Run a tool with arguments as a model sends them.
    --@param name string Tool.
    --@param arguments table Arguments.
    --@return string Result or the refusal.
    --@return boolean True on failure.
    local function call(name, arguments)
        local args, problem = tools.arguments(tools[name], require("yaca.json").encode(arguments))
        if not args then return problem, true end
        return tools[name].run(place, args)
    end
    local file = util.join(root, "logs\\day 1.log")
    for _, path in ipairs({ '"logs/day 1.log"', "file:///" .. file:gsub("\\", "/"):gsub(" ", "%%20") }) do
        local text, failed = call("read", { path = path })
        assert(not failed and text:find("ERROR", 1, true), path .. ": " .. text)
    end
    assert(call("read", { path = "%TEMP%/own.txt" }):find("own", 1, true), "a folder of that very name")
    local windows = native.env_get("SystemRoot")
    for _, path in ipairs({ "%SystemRoot%\\none here.txt", "$env:SystemRoot\\none here.txt" }) do
        local text = call("read", { path = path })
        assert(text:lower():find(windows:lower() .. "\\none here.txt", 1, true), path .. ": " .. text)
    end
    assert(call("read", { path = "%NO_SUCH_NAME%\\x" }):find("%NO_SUCH_NAME%", 1, true))
    -- A wildcard in the path.
    local text, failed = call("search", { path = "logs/*.log", query = "error" })
    assert(not failed and text:find("day 1.log:2: ERROR", 1, true), text)
    text, failed = call("search", { path = "**/*.ini", query = "key" })
    assert(not failed and text:find("a.ini:2: Key = 1", 1, true), text)
    text, failed = call("edit", { path = "logs/*.log", old = "one", new = "two" })
    assert(failed and text:find("Give the folder as path and *.log as glob", 1, true), text)
    text, failed = call("delete", { path = "logs/*.log" })
    assert(failed and text:find("cannot contain * or ?", 1, true) and fs.stat(file), text)
    -- An expression without the word that it is one, and the case of the letters.
    for _, query in ipairs({ "error.*3", "error|warn", "^error", "\\d+$" }) do
        text = call("search", { query = query, path = "logs" })
        assert(text:find("^%[Nothing contains this text as it stands%. Read as a regular expression") and text:find(":2: ERROR", 1, true), query .. ": " .. text)
    end
    text = call("search", { query = "Error", regex = true })
    assert(text:find("^%[Nothing matches in this case of the letters") and text:find(":2: ERROR", 1, true), text)
    equal((call("search", { query = "(?i)nowhere|neither", regex = true })), "No matches.")
    equal((call("search", { query = "D:\\data\\sub" })), "No matches.")
    assert(call("search", { query = "a.+z" }):find("^No matches%.\n%[Read as a regular expression it matches nothing either%.%]$"))
    -- A text that differs in blanks only.
    text, failed = call("edit", { path = "a.ini", old = "key=1", new = "Key=2" })
    assert(failed and text:find("Line 2 is like its first line apart from blanks or the case of letters. The file has:\nKey = 1", 1, true), text)
end)

-- Files left behind with a name that Windows changes or takes for a device can be listed, so they must be usable too.
--@param none Uses a folder of its own.
--@return nil No return value.
--@effect Creates and removes such files and a link between two folders.
--@error Raises when such a file cannot be read or removed, a new one is made, or the data behind a link is touched.
test("names that Windows takes for others", function()
    local root = util.join(folder, "odd names")
    local place = { workspace = root }
    assert(fs.mkdirs(util.join(root, "old")) and fs.mkdirs(util.join(root, "kept")))
    assert(native.fs_write(util.join(root, "kept\\data.txt"), "in use"))
    local long = "\\\\?\\" .. native.fs_full_path(root) .. "\\old\\"
    local names = { "aux.txt", "COM1", "报表.", "report " }
    for _, name in ipairs(names) do assert(native.fs_write(long .. name, "left " .. name), name) end
    assert(native.fs_write(util.join(root, "old\\report"), "without the blank"))
    local listed = tools.list.run(place, { path = "old" })
    for _, name in ipairs(names) do
        assert(listed:find("\n" .. name, 1, true), listed)
        equal(native.fs_read(util.join(root, "old\\" .. name)), "left " .. name, name)
        local text, failed = tools.edit.run(place, { path = "old\\" .. name, old = "left", new = "found" })
        assert(not failed, text)
        equal(native.fs_read(long .. name), "found " .. name, name)
    end
    equal(native.fs_read(util.join(root, "old\\report")), "without the blank")
    assert(not tools.rename.run(place, { from = "old\\aux.txt", to = "old\\plain.txt" }):find("Cannot", 1, true))
    -- A new file gets the name that Windows makes of it.
    assert(native.fs_write(util.join(root, "old\\new."), "x") and native.fs_stat(long .. "new") and not native.fs_stat(long .. "new."))
    for _, name in ipairs({ "COM1", "报表.", "report " }) do
        local text, failed = tools.delete.run(place, { path = "old\\" .. name })
        assert(not failed and not native.fs_stat(long .. name), name .. ": " .. text)
    end
    assert(native.fs_stat(util.join(root, "old\\report")), "the wrong one of two files is gone")
    -- The command in the hint removes everything, whatever its name, and leaves the data behind a link alone.
    assert(native.fs_write(long .. "nul", "x") and native.fs_write(long .. "blank ", "x"))
    os.execute('mklink /J "' .. util.join(root, "old\\link") .. '" "' .. util.join(root, "kept") .. '" >nul 2>&1')
    local text, failed = tools.delete.run(place, { path = "old" })
    local command = assert(failed and text:match('rd /s /q "\\\\%?\\[^"]+"'), text)
    os.execute(command)
    assert(not native.fs_stat(util.join(root, "old")), "the folder is still there")
    equal(native.fs_read(util.join(root, "kept\\data.txt")), "in use")
end)

-- Emptying a folder must not reach the data behind a link in it.
--@param none Uses a folder of its own.
--@return nil No return value.
--@effect Creates two folders and a link between them, and runs commands that empty one of them.
--@error Raises when the other folder loses its file, a harmless command is refused or a link is not shown.
test("folders are emptied without following links", function()
    local root = util.join(folder, "links [1]")
    local old, kept = util.join(root, "old"), util.join(root, "in use")
    local place = { workspace = root, cancelled = running, shells = { powershell = "powershell", cmd = "cmd" }, lua_libraries = true }
    -- Give a tool call nothing to cancel.
    --@param none Receives the function that would stop it.
    --@return nil No return value.
    function place.set_canceller() end
    -- Put everything back.
    --@param none Uses the enclosing folders.
    --@return nil No return value.
    --@effect Creates the folders, a file in each and the link.
    local function restore()
        assert(fs.mkdirs(util.join(old, "sub")) and fs.mkdirs(kept) and fs.mkdirs(util.join(root, "empty")))
        assert(native.fs_write(util.join(kept, "data.txt"), "in use") and native.fs_write(util.join(old, "sub\\old.txt"), "old"))
        if not fs.stat(util.join(old, "sub\\link")) then os.execute('mklink /J "' .. old .. '\\sub\\link" "' .. kept .. '" >nul') end
        equal(fs.link(util.join(old, "sub\\link")), native.fs_full_path(kept))
    end
    restore()
    equal(native.fs_link(old), nil)
    equal(native.fs_link(util.join(kept, "data.txt")), nil)
    local listed = tools.list.run(place, { path = "old", depth = 3 })
    assert(listed:find("link\\    %d+%-%d+%-%d+ %d+:%d+    link to .+\\in use\n") and not listed:find("data.txt", 1, true), listed)
    local text, failed = tools.delete.run(place, { path = "old\\sub" })
    assert(failed and text:find("link\\ (a link)", 1, true), text)
    text, failed = tools.delete.run(place, { path = "old\\sub\\link\\data.txt" })
    assert(failed and text:find("old\\sub\\link is a link to", 1, true) and native.fs_stat(util.join(kept, "data.txt")), text)
    -- A script that walks through everything does not notice the link.
    text, failed = tools.lua.run(place, { code = [[
        local function clear(folder)
            for _, entry in ipairs(fs.list(folder)) do
                if entry.dir then clear(entry.path) end
                os.remove(entry.path)
            end
        end
        clear("old") print(#fs.list("old"))]] })
    assert(not failed and text:find("^0\n%[os%.remove: old[/\\]sub[/\\]link[/\\]data%.txt was left alone: old\\sub\\link is a link to"), text)
    equal(native.fs_read(util.join(kept, "data.txt")), "in use")
    restore()
    for name, content in pairs({ ["clean.bat"] = "@echo off\r\nset \"TARGET=%~dp0old\"\r\nrobocopy \"%~dp0empty\" \"%TARGET%\" /MIR >nul\r\n",
        ["clean.ps1"] = "$t = Join-Path $PSScriptRoot 'old'\r\nrobocopy empty $t /MIR\r\n", ["copy.bat"] = "robocopy %1 %2 /MIR\r\n",
        ["clean.vbs"] = "CreateObject(\"Scripting.FileSystemObject\").DeleteFolder \"old\", True\r\n", ["list.txt"] = "old\r\n" }) do
        assert(native.fs_write(util.join(root, name), content))
    end
    local version = tools.powershell_version
    -- Stand for an older PowerShell.
    --@param none No arguments.
    --@return string Version number.
    function tools.powershell_version() return "3.0" end
    local sched = require("yaca.sched")
    native.events_set_handler(sched.dispatch)
    -- Give each command to the tool, which must refuse it.
    --@param none Uses the enclosing folders.
    --@return nil No return value.
    --@error Raises with the first command that would run.
    local ok, problem = pcall(function()
        local set = "$target = '" .. old .. "'\n$empty = '" .. root .. "\\empty'\n"
        for _, item in ipairs({ { "exec", "robocopy empty old /MIR /R:0" }, { "exec", 'robocopy "' .. root .. '\\empty" "' .. old .. '" /e /purge' },
            { "exec", "powershell -NoProfile -Command \"Remove-Item -Recurse -Force '" .. old .. "\\*'\"" }, { "powershell", "Remove-Item old -Recurse -Force" },
            { "powershell", "$d = 'old'; Get-ChildItem $d -Recurse | Remove-Item -Force" }, { "powershell", "rm -r *", "old" },
            { "powershell", "Remove-Item old\\sub\\link -Recurse" },
            -- The folder stands in a variable, or the command goes to it first.
            { "powershell", set .. "robocopy $empty $target /MIR /R:1 /W:1 /NFL /NDL /NP\nWrite-Output $LASTEXITCODE" },
            { "powershell", set .. "robocopy \"$empty\" \"${target}\" /MIR" }, { "powershell", set .. "& robocopy.exe $empty (Join-Path $target 'sub') /PURGE" },
            { "powershell", "$b = '" .. root .. "'; robocopy empty ($b + '\\old') /MIR" }, { "powershell", "robocopy empty ([IO.Path]::Combine('" .. root .. "', 'old')) /MIR" },
            { "powershell", "$t = Join-Path -Path '" .. root .. "' -ChildPath 'old'; robocopy empty $t /MIR" },
            { "powershell", "$t = (Resolve-Path 'old').Path; Get-ChildItem $t -Recurse -Force | ForEach-Object { $_.Delete() }" },
            { "powershell", "$t = '" .. root .. "' + '\\old'\nrobocopy empty $t /MIR" },
            { "exec", 'set "T=' .. old .. '"& cmd /v:on /c robocopy empty "!T!" /MIR' }, { "exec", "cd old && robocopy ..\\empty . /MIR" },
            { "exec", 'cd /d "' .. root .. '\\empty" & robocopy . ..\\old /MIR' }, { "powershell", "Set-Location old; robocopy ..\\empty sub /MIR" },
            -- Other programs that walk into the link.
            { "exec", 'forfiles /p old /s /c "cmd /c if @isdir==FALSE del /q @path"' }, { "exec", 'for /r old %f in (*) do @del /q "%f"' },
            { "exec", "python -c \"import shutil; shutil.rmtree('old')\"" }, { "exec", "cd old & for /r %f in (*) do @del /q \"%f\"" },
            -- Scripts are looked through as well.
            { "exec", "clean.bat" }, { "exec", "call clean.bat && echo done" }, { "exec", "powershell -File clean.ps1" }, { "exec", "cscript //nologo clean.vbs" } }) do
            place.shell = item[1] == "powershell" and "powershell.exe" or nil
            local ran, answer, refused = pcall(tools.exec.run, place, { command = item[2], cwd = item[3] })
            text, failed = tostring(answer), ran and refused
            assert(failed and text:find("^Not run: .-old\\sub\\link is a link to .-in use, and "), item[2] .. ": " .. text)
        end
        -- A folder that is known only when the command runs.
        for _, item in ipairs({ { "powershell", "Get-Content list.txt | ForEach-Object { robocopy empty $_ /MIR }" }, { "exec", "for /f %d in (list.txt) do robocopy empty %d /MIR" },
            { "powershell", "param($p) Get-ChildItem $p -Recurse | Remove-Item -Force" } }) do
            place.shell = item[1] == "powershell" and "powershell.exe" or nil
            local ran, answer, refused = pcall(tools.exec.run, place, { command = item[2] })
            text, failed = tostring(answer), ran and refused
            assert(failed and text:find("does not stand in the command, and .-old\\sub\\link is a link to .-in use, where"), item[2] .. ": " .. text)
        end
        -- So are commands that a script of the lua tool starts.
        text = tools.lua.run(place, { code = "print(os.execute('robocopy empty old /MIR')) print(io.popen('robocopy empty old /MIR'))" })
        assert(text:find("nil\tNot run: .-in use.-\nnil\tNot run: "), text)
    end)
    tools.powershell_version = version
    place.shell = nil
    assert(ok, problem)
    -- Without a link, or with one that stays inside, such commands are not held up. Outside a task they fail to start here.
    assert(fs.mkdirs(util.join(root, "plain\\a")) and fs.mkdirs(util.join(root, "plain\\b")))
    os.execute('mklink /J "' .. root .. '\\plain\\a\\link" "' .. root .. '\\plain\\b" >nul')
    os.execute('mklink /J "' .. root .. '\\entry" "' .. root .. '\\plain" >nul')
    for _, command in ipairs({ "robocopy empty plain /MIR", "robocopy old empty /MIR", "robocopy empty old /E", "rd /s /q old", "del /s /q old",
        "set T=plain& robocopy empty %T% /MIR", "cd plain & forfiles /s /c \"cmd /c del @path\"", "copy.bat", "echo robocopy /MIR",
        "cd entry & for /r %f in (*) do @del /q \"%f\"", "cd entry & forfiles /p . /s /c \"cmd /c del @path\"" }) do
        local ran, answer = pcall(tools.exec.run, place, { command = command })
        assert(not ran and tostring(answer):find("outside a coroutine", 1, true), command .. ": " .. tostring(answer))
    end
    equal(native.fs_read(util.join(kept, "data.txt")), "in use")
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
    -- A file that is marked read-only is named as such, with a way to go on.
    local locked = util.join(context.workspace, "bulk\\a.ini")
    os.execute('attrib +r "' .. locked .. '"')
    for _, glob in ipairs({ "*.ini", false }) do
        text, failed = tools.edit.run(context, { path = glob and "bulk" or "bulk\\a.ini", glob = glob or nil, old = "9090", new = "9191", whole = true, all = true })
        assert(failed and text:find("marked read-only)", 1, true) and text:find("attrib -r", 1, true), text)
    end
    -- The mark is shown before anything fails, and not for a folder, where it means something else.
    os.execute('attrib +r "' .. util.join(context.workspace, "bulk") .. '"')
    text = tools.list.run(context, { depth = 2 })
    assert(text:find("a%.ini    [^\n]*    read%-only\n") and select(2, text:gsub("read%-only", "")) == 1, text)
    assert(tools.read.run(context, { path = "bulk\\a.ini" }):find("^File: [^\n]*, read%-only%)\n"))
    os.execute('attrib -r "' .. util.join(context.workspace, "bulk") .. '"')
    os.execute('attrib -r "' .. locked .. '"')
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

-- Fit a request that lost or gained a level of indentation, and show where a longer one stops agreeing with the file.
--@param none Uses a disposable source file with CRLF line ends.
--@return nil No return value.
--@effect Replaces blocks of generated files.
--@error Rejects a change of another place, an ambiguous one, lost line ends and a hint at the wrong line.
test("edits with another indentation", function()
    local path = util.join(folder, "a.cs")
    local source = "class A\r\n{\r\n    void Run()\r\n    {\r\n        Start();\r\n\r\n        Stop();\r\n    }\r\n}\r\n"
    -- Edit a fresh copy of the source.
    --@param old string Text to replace.
    --@param new string Replacement.
    --@param all boolean|nil Replace every occurrence.
    --@return string Message of the tool.
    --@return boolean True when the call failed.
    --@return string Content afterwards.
    local function edit(old, new, all)
        assert(native.fs_write(path, source))
        local text, failed = tools.edit.run(context, { path = "a.cs", old = old, new = new, all = all })
        return text, failed, native.fs_read(path)
    end
    local text, failed, now = edit("void Run()\n{\n    Start();\n\n    Stop();\n}", "void Run()\n{\n    Start();\n\n    if (ok)\n        Stop();\n}")
    assert(not failed and text:find("4 spaces more than old", 1, true), text)
    equal(now, (source:gsub("        Stop", "        if (ok)\r\n            Stop")))
    text, failed, now = edit("            Start();\n\n            Stop();\n", "            Stop();\n")
    assert(not failed and text:find("4 spaces fewer than old", 1, true), text)
    equal(now, (source:gsub("        Start%(%);\r\n\r\n", "")))
    text, failed, now = edit("          Stop();", "          Halt();")
    assert(not failed and text:find("2 spaces fewer", 1, true), text)
    equal(now, (source:gsub("Stop", "Halt")))
    -- Another difference, a replacement that cannot be moved, a request for all places and tabs stay errors.
    for _, case in ipairs({ { "  Start();\n  stop();", "x" }, { "            Start();\n\n            Stop();", "  Stop();" },
        { "          Stop();", "          Halt();", true }, { "\tStart();\n\n\tStop();", "\tStop();" },
        { "void Run()\n  {\n    Start();", "x" }, { "  }\n}\n}", "x" } }) do
        text, failed, now = edit(case[1], case[2], case[3])
        assert(failed and now == source, text)
    end
    -- Two places that fit leave the choice to the model.
    source = "    if a\r\n        go()\r\n    end\r\nend\r\n  if a\r\n      go()\r\n  end\r\n"
    text, failed, now = edit("if a\n    go()\nend", "x")
    assert(failed and now == source, text)
    -- The beginning of a long request agrees. The model needs the line that does not, at the place that fits best.
    source = "int f()\n{\n    return 0;\n}\nint f()\n{\n    a();\n    b();\n    c(1);\n    d();\n}\n"
    text, failed, now = edit("int f()\n{\n    a();\n    b();\n    c(2);\n    d();\n}", "x")
    assert(failed and now == source and text:find("Line 5 begins alike, but line 9 differs. There old has:\n    c(2);\nThe file has from that line:\n    c(1);\n    d();", 1, true), text)
    text, failed = edit("    d();\n}\nend of old", "x")
    assert(failed and text:find("but line 12 differs", 1, true) and text:find("(end of the file)", 1, true), text)
    -- A request written from memory is wrong from its first line on. The line it means is shown, and nothing where none is alike.
    source = "static int pass;\nstatic readonly object gate = new object();\nstatic readonly Emulator emu = new Emulator(100, 30, 4000);\n// 屏幕\n"
    text, failed, now = edit("static object gate2;\nstatic Emulator emu = new Emulator(80, 300, 3000);", "x")
    assert(failed and now == source and text:find("Line 3 is the most similar to line 2 of old. The file has:\nstatic readonly Emulator emu = new Emulator(100", 1, true), text)
    text, failed = edit("return total / count;", "x")
    assert(failed and text:find("copy the text exactly.$"), text)
end)

-- Windows PowerShell reads UTF-8 without a signature as ANSI text. Writing that back destroys the file.
--@param none Uses files in several encodings below the test folder.
--@return nil No return value.
--@effect Creates files and replaces the code page of the system for the duration of the test.
--@error Rejects a garbling command that may run and a harmless one that may not.
test("commands that garble a file", function()
    local recoding = require("yaca.agent.recoding")
    local root = util.join(folder, "recoding")
    assert(fs.mkdirs(util.join(root, "src")))
    local text = "// \231\187\157\229\175\185 \232\189\172\230\141\162\nint a;\n"
    assert(native.fs_write(util.join(root, "src\\a.cs"), text))
    assert(native.fs_write(util.join(root, "src\\signed.cs"), "\239\187\191" .. text))
    assert(native.fs_write(util.join(root, "src\\plain.txt"), "int a;\n"))
    local info, page = native.sys_info, 936
    -- Report the code page under test.
    --@param none No arguments.
    --@return table Description of the system.
    native.sys_info = function()
        local copy = {}
        for key, value in pairs(info()) do copy[key] = value end
        copy.acp = page
        return copy
    end
    -- Compare the outcome for every form of a command.
    --@param none Uses the replaced code page.
    --@return nil No return value.
    --@error Raises on the first wrong decision.
    local ok, problem = pcall(function()
        local shell = "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"
        for _, row in ipairs({
            { true, "powershell -NoProfile -Command \"(Get-Content src\\a.cs) -replace 'int a', 'int b' | Set-Content -Encoding UTF8 src\\a.cs\"" },
            { true, "(gc src/a.cs) -replace 'a', 'b' | sc src/a.cs", shell },
            { true, "$f = 'src\\a.cs'; $t = Get-Content $f; $t | Out-File $f -Encoding utf8", shell },
            { true, "Get-ChildItem src\\*.cs | ForEach-Object { (Get-Content $_.FullName) -replace 'a','b' | Set-Content $_.FullName }", shell },
            { true, "cd src; (Get-Content a.cs) | Set-Content a.cs", shell },
            { false, "(Get-Content src\\a.cs -Encoding UTF8) -replace 'a', 'b' | Set-Content -Encoding UTF8 src\\a.cs", shell },
            { false, "(Get-Content src\\signed.cs) | Set-Content -Encoding UTF8 src\\signed.cs", shell },
            { false, "(Get-Content src\\plain.txt) | Set-Content src\\a.cs", shell },
            { false, "Get-Content src\\a.cs | Select-String int", shell },
            { false, "(Get-Content src\\a.cs) | Set-Content src\\a.cs", "C:\\Program Files\\PowerShell\\7\\pwsh.exe" },
            { false, "type src\\a.cs > copy.cs" },
        }) do
            local reason = recoding.refusal(row[2], root, row[3])
            equal(reason ~= nil, row[1], row[2])
            assert(not reason or reason:find("a.cs is UTF-8 without a signature", 1, true), reason)
        end
        page = 65001
        equal(recoding.refusal("(gc src\\a.cs) | sc src\\a.cs", root, shell), nil)
    end)
    native.sys_info = info
    assert(ok, problem)
end)

-- Remind a model that writes on and on without a build, once per amount. test/tool_process.lua runs the commands that end it.
--@param none Uses disposable sources.
--@return nil No return value.
--@effect Creates files below the test folder.
--@error Rejects a missing or repeated reminder and one for a document.
test("source code that was never tried", function()
    local root = util.join(folder, "untried")
    assert(fs.mkdirs(root))
    local own = { workspace = root, cancelled = running, untried = {} }
    local half = ("int x;\n"):rep(tools.UNTRIED // 14 + 1)
    -- Write one part and tell whether the reminder came with it.
    --@param name string File below the test folder.
    --@return boolean True with the reminder.
    local function reminded(name)
        local text, failed = tools.write.run(own, { path = name, content = half, append = true })
        assert(not failed, text)
        return text:find("since a command last ran", 1, true) ~= nil
    end
    for index, expected in ipairs({ false, true, false, true }) do equal(reminded("a.cs"), expected, index) end
    assert(not reminded("notes.txt") and not reminded("notes.txt") and not reminded("notes.txt"))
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
    -- A file that cannot be changed gets no copy. Once it can, the copy is made after all.
    local locked = util.join(root, "locked.ini")
    assert(native.fs_write(locked, "a=1"))
    os.execute('attrib +r "' .. locked .. '"')
    text, failed = tools.edit.run(own, { path = "locked.ini", old = "1", new = "2" })
    assert(failed and not text:find("Previous version", 1, true) and not native.fs_stat(locked .. ".bak"), text)
    os.execute('attrib -r "' .. locked .. '"')
    text = tools.edit.run(own, { path = "locked.ini", old = "1", new = "2" })
    assert(text:find("Previous version: locked.ini.bak", 1, true) and native.fs_read(locked .. ".bak") == "a=1", text)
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
    -- Models end their lines with LF only, with which cmd.exe loses its place in such a file.
    local word = codec.encode("中文", codec.batch()) and "中文" or native.text_decode("\160", "oem")
    tools.write.run(context, { path = "short.BAT", content = "@echo " .. word .. "\n@echo ok\n" })
    equal(native.fs_read(util.join(folder, "short.BAT")), codec.encode("@echo " .. word .. "\r\n@echo ok\r\n", codec.batch()))
    tools.write.run(context, { path = "short.BAT", content = "@echo end\n", append = true })
    equal(native.fs_read(util.join(folder, "short.BAT")), codec.encode("@echo " .. word .. "\r\n@echo ok\r\n@echo end\r\n", codec.batch()))
    -- A web server writes its log in UTC, which nothing but the first line tells.
    local head = "#Software: Microsoft Internet Information Services 7.0\r\n#Fields: date time sc-status\r\n2026-12-28 06:12:24 500\r\n"
    tools.write.run(context, { path = "u_ex.log", content = head })
    assert(tools.read.run(context, { path = "u_ex.log" }):find("are UTC", 1, true))
    assert(not tools.read.run(context, { path = "u_ex.log", offset = 2 }):find("are UTC", 1, true))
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
    -- What a script has to do with such bytes is said once in a task, and not at all without the tool.
    for _, case in ipairs({ { false, false, 0 }, { true, false, 0 }, { true, true, 2 } }) do
        local own, count = { workspace = folder, cancelled = running, lua_enabled = case[1] }, 0
        assert(native.fs_write(util.join(folder, "label.txt"), case[2] and "\214\208\n" or case[1] and "中\n" or "\214\208\n"))
        for index = 1, 2 do
            local shown = tools.read.run(own, { path = "label.txt" }):find("text.decode(fs.read(path))", 1, true)
            if shown then count = count + index + 1 end
        end
        equal(count, case[3])
    end
    expect("-- \214\208\n" .. plain, 5, ansi)
    expect(plain .. "-- \214\208\n", 1, ansi)
    expect(plain .. "-- \214", 1, ansi)
    expect("-- 中\n" .. plain, 5, "UTF-8")
    expect(plain, 5, "UTF-8")
    -- An ASCII beginning of a longer file promises nothing. A large file also gets the way to look through it at once.
    expect(plain:rep(500) .. "-- \214\208\n", 1, "ASCII so far, the rest may differ")
    expect(plain:rep(500) .. "-- \214\208\n", 9999, ansi)
    assert(not tools.read.run(context, { path = "label.txt", limit = 2 }):find("call search", 1, true))
    local size = tools.LARGE
    tools.LARGE = 65536
    assert(tools.read.run(context, { path = "label.txt", limit = 2 }):find("call search with this path", 1, true))
    assert(not tools.read.run(context, { path = "label.txt", offset = 3, limit = 2 }):find("call search", 1, true))
    tools.LARGE = size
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

-- Outside China, Japan and Korea cmd.exe and old programs write another code page than Windows programs. Load the modules as
-- on such computers and check what they make of files from both kinds of programs.
--@param none Uses the code page tables that every Windows brings along.
--@return nil No return value.
--@effect Writes small sample files. The loaded modules of this process are put back.
--@error Rejects a sample taken for the other code page, lost bytes or a batch file that cmd.exe would misread.
test("text of old programs on computers with two code pages", function()
    local names = { "yaca.native", "yaca.text", "yaca.fsx", "yaca.agent.documents" }
    -- Load the modules anew on top of a system layer with other code pages.
    --@param acp integer Code page of Windows programs.
    --@param oemcp integer Code page of cmd.exe.
    --@return table Text module.
    --@return table File module.
    --@return table Module that publishes documents.
    --@effect Restores the loaded modules.
    local function computer(acp, oemcp)
        local kept, layer = {}, {}
        for _, name in ipairs(names) do kept[name] = package.loaded[name] end
        -- Tell which page a number or name stands for.
        --@param page integer|string|nil As given to the system layer.
        --@return integer Code page.
        local function real(page) return page == "ansi" and acp or page == 0 and acp or (page == nil or page == "oem") and oemcp or page end
        -- Describe the computer.
        --@param none No arguments.
        --@return table Description of the computer.
        function layer.sys_info()
            local info = native.sys_info()
            info.acp, info.oemcp = acp, oemcp
            return info
        end
        -- Decode with the replaced pages.
        --@param bytes string Encoded bytes.
        --@param page integer|string|nil Code page.
        --@return string UTF-8 text.
        function layer.text_decode(bytes, page) return native.text_decode(bytes, real(page)) end
        -- Encode with the replaced pages.
        --@param text string UTF-8 text.
        --@param page integer|nil Code page.
        --@return string|nil Encoded bytes.
        function layer.text_ansi(text, page) return native.text_ansi(text, real(page or 0)) end
        -- Tell double-byte text from UTF-8.
        --@param none The pages of these computers have one byte for each character.
        --@return boolean Always false.
        function layer.text_double() return false end
        -- Decode whole lines.
        --@param bytes string Whole lines.
        --@return string UTF-8 text.
        function layer.text_lines(bytes)
            -- Convert a line that is not in UTF-8.
            --@param line string One line.
            --@return string|nil The same in UTF-8, nil to keep it.
            return (bytes:gsub("[^\r\n]+", function(line) return not utf8.len(line) and native.text_decode(line, acp) or nil end))
        end
        for _, name in ipairs(names) do package.loaded[name] = nil end
        -- Everything else comes from the real system layer.
        --@metatable layer
        --@field __index table The real system layer.
        package.loaded["yaca.native"] = setmetatable(layer, { __index = native })
        -- Load the modules in this order.
        --@param none No arguments.
        --@return table Text module.
        --@return table File module.
        --@return table Module that publishes documents.
        local ok, text, files, documents = pcall(function() return require("yaca.text"), require("yaca.fsx"), require("yaca.agent.documents") end)
        for _, name in ipairs(names) do package.loaded[name] = kept[name] end
        assert(ok, text)
        return text, files, documents
    end
    local path = util.join(folder, "pages.txt")
    for _, case in ipairs({
        { 1252, 850, "Größe der Datei: 12 KB\r\nÄnderung prüfen, dann schließen\r\n", "Le fichier a été copié – l’accès est refusé\r\n" },
        { 1252, 437, "El sistema no encontró el archivo. Año, línea, código\r\n", "Müller “sagte”: Straße, Übergröße … £5\r\n" },
        { 1252, 850, "Répertoire de C:\\Données\r\nVolume dans le lecteur\r\n", "São Paulo, ação, você, não\r\n" },
        { 1252, 850, "Il file è già presente. Perché più tardi? Città\r\n", "Systemeinstellung „Freigaben“ …\r\nfoto’s – OpenType®-lettertype\r\n" },
        { 1252, 850, "Não foi possível localizar a configuração\r\n", "“Hello” it’s 20 °C – loading… © 2026\r\n" },
        { 1250, 852, "Datoteka nije pronađena, pokušajte ponovo. Žao nam je, greška čitanja\r\n", "Fişierul „nou” nu există – închideţi…\r\n" },
        { 1250, 852, "Zażółć gęślą jaźń\r\nPlik został skopiowany\r\n", "ZAKŁAD PRACY, WARSZAWA „ŁÓDŹ”\r\nKOŠICE, Příliš žluťoučký kůň\r\n" },
        { 1251, 866, "Том в устройстве C не имеет метки.\r\n═══════════════╦═════════════\r\nСерийный номер\r\n", "ОТЧЕТ «2026» — ИТОГ\r\nОшибка соединения с сервером\r\n" },
        { 1253, 737, "Ο τόμος στη μονάδα C δεν έχει ετικέτα\r\n", "Σφάλμα σύνδεσης με τον διακομιστή\r\n" },
        { 1254, 857, "Dosya bulunamadı, sürücü hazır değil\r\n", "İşlem başarısız oldu, bağlantı yok\r\n" },
    }) do
        local text, files, documents = computer(case[1], case[2])
        equal(text.batch(), "OEM")
        equal(text.name("oem"), "OEM")
        local chinese = "2026-12-30 08:00:01 错误：数据库连接失败，请检查网络。\r\n第2次重试 OK\r\n"
        for index, name in ipairs({ "OEM", "ANSI", (case[1] == 1250 or case[1] == 1252 or case[1] == 1254) and "GBK" or nil }) do
            local sample = case[index + 2] or chinese
            local bytes = assert(native.text_ansi(sample, index == 1 and case[2] or index == 2 and case[1] or 936))
            local where = case[1] .. " " .. name
            equal(text.legacy(bytes), name, where)
            local value, format = text.decode(bytes)
            equal(value, sample, where)
            equal(format, name, where)
            assert(native.fs_write(path, bytes))
            equal((files.read_text(path)), util.lf(sample), where)
            equal((files.read_text(path, #bytes - 2)), (util.lf(sample):gsub("\n$", "")), where)
            local seen = {}
            -- Go on to the end of the file.
            --@param none No arguments.
            --@return boolean Always true.
            local function on() return true end
            -- Collect a line.
            --@param _ integer Line number.
            --@param line string Text of the line.
            --@return boolean Always true.
            local function take(_, line) seen[#seen + 1] = line return true end
            local _, _, kind = files.read_lines(path, #bytes, 1, take, on)
            equal(table.concat(seen, "\n") .. "\n", util.lf(sample), where)
            equal(kind, name, where)
            -- Collect a piece of whole lines.
            --@param piece string Bytes.
            --@param _ integer Number of the first line.
            --@param convert function Decoder for these lines.
            --@return nil No return value.
            local function whole(piece, _, convert) seen[#seen + 1] = convert(piece) end
            seen = {}
            assert(files.read_pieces(path, #bytes, whole, on))
            equal(table.concat(seen), sample, where)
            -- Lines in UTF-8 around it stay as they are and do not mislead.
            assert(native.fs_write(path, "完成 中文 äöü\n" .. bytes))
            seen = {}
            files.read_lines(path, #bytes + #"完成 中文 äöü\n", 1, take, on)
            equal(table.concat(seen, "\n") .. "\n", "完成 中文 äöü\n" .. util.lf(sample), where)
            seen = {}
            assert(files.read_pieces(path, #bytes + #"完成 中文 äöü\n", whole, on))
            equal(table.concat(seen), "完成 中文 äöü\n" .. sample, where)
            assert(native.fs_write(path, bytes))
            -- An edit keeps the encoding.
            local size, _, kept = documents.publish(path, { old = sample:match("^%S+"), new = "x" })
            assert(size, where)
            equal(kept, name, where)
        end
        -- The output of a command is in the page of cmd.exe, except for that of a Chinese program. Tables remain tables.
        local mine, other = case[3]:match("^[^\r]+"), "é ü п ω"
        local shown = text.console(other .. "\n" .. native.text_ansi(mine, case[2]) .. "\n" .. native.text_ansi("├───┬──┤\n│   └───", case[2]) .. "\n")
        equal(shown, other .. "\n" .. mine .. "\n├───┬──┤\n│   └───\n")
        if text.legacy(native.text_ansi(chinese, 936)) == "GBK" then
            equal(text.console(mine .. "\n" .. native.text_ansi(chinese, 936)), mine .. "\n" .. chinese)
        end
        local batch = util.join(folder, "pages-" .. case[1] .. ".bat")
        local _, _, format = documents.publish(batch, { content = "@echo " .. case[3]:match("^[^\r]+") .. "\n" })
        equal(format, "OEM")
        equal(native.fs_read(batch), native.text_ansi("@echo " .. case[3]:match("^[^\r]+") .. "\r\n", case[2]))
        assert(native.fs_remove(batch))
    end
    -- Where both pages are the same, nothing changes.
    local text, _, documents = computer(936, 936)
    equal(text.batch(), "ANSI")
    equal(text.name("OEM"), "ANSI")
    equal(text.legacy("a\130b"), "ANSI")
    equal(documents.suited("a.bat"), "ANSI")
end)
