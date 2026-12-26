--[[
Author: WaterRun
Date: 2026-12-26
File: tool_process.lua
Description: Exercise regular expression search, command validation, bounded process output, metadata of edited files and the independent review request on a real event loop, in a disposable directory without network access.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local sched = require("yaca.sched")
local tools = require("yaca.agent.tools")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local model = require("yaca.model")
local folder = util.join(scratch, "process")
assert(fsx.mkdirs(folder))

-- Report that no test cancels its tool.
--@param none No arguments.
--@return boolean Always false.
local function running() return false end

-- Accept a cancellation hook that these tests never use.
--@param stop function|nil Hook installed by a tool.
--@return nil No return value.
local function ignore(stop) end

local context = { workspace = folder, cancelled = running, set_canceller = ignore }

-- Run a scheduled body on a message loop, as the application does.
--@param body function Test steps that may wait for processes and timers.
--@return nil No return value.
--@effect Installs the event dispatcher and processes messages until the body ends.
--@error Raises the body's failure after leaving the loop.
local function drive(body)
    local failure
    -- Leave the loop after the last step.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Posts the quit message.
    local function run()
        body()
        native.ui_quit(0)
    end
    -- Remember a failure and leave the loop.
    --@param message string Diagnostic with a traceback.
    --@return nil No return value.
    --@effect Posts the quit message.
    local function failed(message)
        failure = message
        native.ui_quit(1)
    end
    native.ui_init()
    native.events_set_handler(sched.dispatch)
    sched.spawn(run, failed)
    native.ui_run()
    if failure then error(failure, 0) end
end

-- Find what a troubleshooting session looks for: alternatives, repeated groups, one file and exact line numbers.
--@param none Uses three small logs.
--@return nil No return value.
--@effect Creates and removes its own folder content.
--@error Rejects a missed match, a wrong line number or an expression that fails without an explanation.
test("regular expression and single file search", function()
    local place = util.join(folder, "logs")
    assert(fsx.mkdirs(place))
    assert(native.fs_write(util.join(place, "a.log"), "host 10.0.0.1 ok\r\nService FAILED\r\n错误：磁盘 7\r\n"))
    assert(native.fs_write(util.join(place, "many.txt"), ("x\r\n"):rep(5000) .. "needle A\r\nb\r\nneedle B"))
    local place_context = { workspace = place, cancelled = running, set_canceller = ignore }
    -- Search the folder and require one exact report.
    --@param args table Search arguments.
    --@param expected string Complete result.
    --@return nil No return value.
    --@error Raises for any other result.
    local function found(args, expected)
        local text, failed = tools.search.run(place_context, args)
        assert(not failed, text)
        equal(text, expected)
    end
    found({ query = "\\d+\\.\\d+\\.\\d+\\.\\d+", regex = true }, "a.log:1: host 10.0.0.1 ok")
    found({ query = "(?i)failed|refused", regex = true }, "a.log:2: Service FAILED")
    found({ query = "磁盘 \\d$", regex = true, path = "a.log" }, "a.log:3: 错误：磁盘 7")
    found({ query = "NEEDLE", path = "many.txt" }, "many.txt:5001: needle A\nmany.txt:5003: needle B")
    found({ query = "^needle .$", path = "many.txt", regex = true }, "many.txt:5001: needle A\nmany.txt:5003: needle B")
    found({ query = "^m.*\\.txt$", mode = "name", regex = true }, "many.txt    14.7 KB")
    for _, args in ipairs({ { query = "foo(", regex = true }, { query = "two\nlines" }, { query = "a", path = "missing" } }) do
        local text, failed = tools.search.run(place_context, args)
        assert(failed and #text > 20, text)
    end
end)

-- Scripts count and rewrite whole logs with the regex module. The cost of each match must not depend on the text after it.
--@param none Uses generated text of up to 540 KB.
--@return nil No return value.
--@effect None beyond memory use.
--@error Rejects repeated checks of the whole text and wrong matches around invalid bytes.
test("regular expression library handles long text", function()
    -- Count the matches of an expression from left to right.
    --@param text string Subject.
    --@param expression string Pattern that never matches empty text.
    --@return integer Number of matches.
    --@error Raises when a match exceeds its limits.
    local function count(text, expression)
        local pattern, found, at = native.script_regex(expression), 0, 1
        while true do
            local first, last = pattern:exec(text, at)
            if not first then return found end
            found, at = found + 1, last + 1
        end
    end
    local log = ("2026-12-25 10:11:12 INFO worker[1234] done in 17 ms\r\n"):rep(10000)
    local tick = native.now_ms()
    equal(count(log, "\\d+"), 80000)
    assert(native.now_ms() - tick < 3000, "counting numbers took " .. native.now_ms() - tick .. " ms")
    equal(count(("\r\na"):rep(400), "\\sa"), 0)
    equal(count(("\r\na"):rep(400), "\\na"), 400)
    equal(count(("中"):rep(700) .. "文", "[^中]"), 1)
    equal(count(("中"):rep(700) .. "\255a", "[^中]"), 1)
    -- The search tool splits a line into steps. An expression bound to the start of a search must not match at each of them.
    equal(native.script_regex("\\Ga", "v"):scan(("b"):rep(700) .. "a"), nil)
end)

-- A minified file is one very long line. Neither its length nor a costly expression may stop the window.
--@param none Uses generated lines of 40 thousand to 15 million letters and once a shortened time limit.
--@return nil No return value.
--@effect Runs timers beside each search and restores the limit.
--@error Rejects an unfinished simple search, a silent omission or a long gap between timer events.
test("costly expression keeps the event loop running", function()
    local place = util.join(folder, "long")
    assert(fsx.mkdirs(place))
    local file = util.join(place, "line.js")
    local here = { workspace = place, cancelled = running, set_canceller = ignore }
    local limit = tools.SEARCH_FILE_MS
    -- Search one generated line while timers run beside it.
    --@param length integer Number of letters before the last two characters.
    --@param query string Regular expression.
    --@return string Search result.
    --@effect Replaces the generated file.
    --@error Raises when the message loop waited too long.
    local function search(length, query)
        assert(native.fs_write(file, ("a"):rep(length) .. "!b"))
        local last, worst, alive = native.now_ms(), 0, true
        -- Measure the longest time without a timer event.
        --@param none Uses the captured ticks.
        --@return nil No return value.
        --@effect Rearms itself while the search runs.
        local function beat()
            worst = math.max(worst, native.now_ms() - last)
            last = native.now_ms()
            if alive then sched.after(1, beat) end
        end
        beat()
        local text = tools.search.run(here, { path = "line.js", query = query, regex = true })
        alive = false
        worst = math.max(worst, native.now_ms() - last)
        assert(worst < 1500, query .. ": the window waited " .. worst .. " ms")
        return text
    end
    -- Search lines that must be finished, then one that must be given up.
    --@param none Uses the test folder.
    --@return nil No return value.
    --@effect Shortens the time limit for the last line.
    --@error Raises on an unfinished search, a missing notice or a blocked loop.
    local ok, why = pcall(drive, function()
        equal(search(40000, "a+b"), "No matches.")
        -- Looking for a possible start must not read the rest of the line again at every step.
        equal(search(15000000, "error|fail"), "No matches.")
        tools.SEARCH_FILE_MS = 600
        local text = search(1900000, "a+b")
        assert(text:find("gave up on 1 files", 1, true), text)
    end)
    tools.SEARCH_FILE_MS = limit
    assert(ok, why)
end)

-- cmd.exe runs the first line and reports success for the rest. Say so before anything runs.
--@param none Validates arguments without starting a process.
--@return nil No return value.
--@error Rejects a silently shortened command or a refused single line.
test("multi-line shell command is refused", function()
    for _, command in ipairs({ "echo one\\necho two", "echo one\\r\\necho two", "echo one ^\\ntwo" }) do
        local args, why = tools.arguments(tools.exec, '{"command":"' .. command .. '"}')
        assert(not args and why:find("first line", 1, true), command)
    end
    equal(assert(tools.arguments(tools.exec, '{"command":"\\r\\necho one\\r\\n"}')).command, "echo one")
end)

-- The useful part of a long build log is its end.
--@param none Prints generated files with the shell.
--@return nil No return value.
--@effect Starts short local processes in the test folder.
--@error Rejects a lost ending, damaged UTF-8 or output that takes seconds to pass through the pipe.
test("long and mixed process output", function()
    local row = "中文日志输出一行内容 0123456789 abcdefghij\r\n"
    assert(native.fs_write(util.join(folder, "long.txt"), "起始行\r\n" .. row:rep(6 * 1024 * 1024 // #row) .. "REAL-LAST-LINE\r\n"))
    assert(native.fs_write(util.join(folder, "mixed.txt"), "纯文本行\n\255bad\n末行\n"))
    -- Print both files, then leave a grandchild behind.
    --@param none Uses the generated files.
    --@return nil No return value.
    --@effect Starts three short commands.
    --@error Raises on the first damaged or late result.
    drive(function()
        local tick = native.now_ms()
        local text, failed = tools.exec.run(context, { command = "type long.txt" })
        assert(not failed, text:sub(1, 200))
        assert(native.now_ms() - tick < 5000, "6 MB took " .. native.now_ms() - tick .. " ms")
        assert(utf8.len(text) and text:find("起始行", 1, true), "lost beginning")
        assert(text:find("REAL-LAST-LINE", 1, true), "lost end")
        assert(text:find("omitted", 1, true), "silent omission")
        assert(not text:find("\239\191\189", 1, true), "damaged character at the cut")
        text = tools.exec.run(context, { command = "type mixed.txt" })
        assert(text:find("纯文本行", 1, true) and text:find("末行", 1, true), text)
        -- A process started by the command may keep the pipe open after the command ended.
        tick = native.now_ms()
        text = tools.exec.run(context, { command = "start /b ping -n 4 127.0.0.1 >nul & echo parent done", timeout = 30 })
        assert(text:find("parent done", 1, true) and native.now_ms() - tick < 2500, text)
    end)
end)

-- Commands see the system the user sees, and their output reaches the model without terminal codes.
--@param none Runs short commands on this computer.
--@return nil No return value.
--@effect Starts two short processes in the test folder.
--@error Rejects a 32-bit shell on 64-bit Windows, escape sequences, or progress lines kept or dropped silently.
test("native shell and plain output", function()
    local codec = require("yaca.text")
    equal(codec.plain("\27[31;1mError\27[0m: \27]0;title\7done\27(B\r\nnext"), "Error: done\nnext")
    equal(codec.plain("\27]8;;http://x\27\\link\27]8;;\27\\"), "link")
    equal(codec.plain("1%\r2%\r3%\r4%\r5%\r100% done\r\nok"), "[5 earlier states of this line omitted]\n100% done\nok")
    equal(codec.plain("old\rnew\r\n"), "old\rnew\n")
    local path = (native.env_get("SystemRoot") or "C:\\Windows") .. "\\System32\\cmd.exe"
    local wide = native.sys_info().wow64 and native.sys_info().major >= 6
    assert((tools.system_path(path) ~= path) == wide)
    equal(tools.system_path("C:\\Program Files\\PowerShell\\7\\pwsh.exe"), "C:\\Program Files\\PowerShell\\7\\pwsh.exe")
    -- Ask the shell itself.
    --@param none Uses the selected command interpreter.
    --@return nil No return value.
    --@effect Starts two commands.
    --@error Raises on the wrong architecture or remaining terminal codes.
    drive(function()
        local text = tools.exec.run(context, { command = "echo %PROCESSOR_ARCHITECTURE%" })
        assert((text:find("x86", 1, true) == nil) == wide, text)
        assert(native.fs_write(util.join(folder, "colors.txt"), "\27[32mgreen\27[0m\r\n"))
        text = tools.exec.run(context, { command = "type colors.txt" })
        assert(text:find("green", 1, true) == 1 and not text:find("\27", 1, true), text)
    end)
end)

-- The model learns how a bundled module works on request, or from the failure of its script.
--@param none Runs scripts inside this process.
--@return nil No return value.
--@error Rejects a module without a note, a note for a missing module or a failure without the note.
test("script module notes", function()
    local manual = require("yaca.agent.scriptlib.manual")
    local names = require("yaca.agent.scriptlib").names()
    local known = { fs = true }
    for _, name in ipairs(names) do known[name] = true assert(manual[name], "no note for " .. name) end
    for name in pairs(manual) do assert(known[name], "note for a missing module: " .. name) end
    local text, failed = tools.lua.run(context, { code = 'help("csv") help()' })
    assert(not failed and text:find("csv: parse", 1, true) and text:find("sqlite", 1, true), text)
    text, failed = tools.lua.run(context, { code = 'for _, f in ipairs(fs.list(".")) do print(f:match("x")) end' })
    assert(failed and text:find("[usage] fs:", 1, true) and text:find("not of strings", 1, true), text)
    text, failed = tools.lua.run(context, { code = 'require("csv").read("a")' })
    assert(failed and text:find("[usage] csv:", 1, true) and not text:find("[usage] fs:", 1, true), text)
end)

-- Editing a configuration file must not publish it to other accounts or drop what Windows stores beside it.
--@param none Uses one file with a restricted access list, two attributes and a named stream.
--@return nil No return value.
--@effect Changes only the disposable file with icacls and attrib.
--@error Rejects inherited permissions, lost attributes or a lost stream after either file tool.
test("edited file keeps permissions, attributes and streams", function()
    local path = util.join(folder, "secret.ini")
    -- Compare the metadata printed by Windows before and after each tool.
    --@param none Uses the disposable file.
    --@return nil No return value.
    --@effect Recreates and rewrites the file.
    --@error Raises on any difference.
    drive(function()
        for _, tool in ipairs({ "edit", "write" }) do
            native.fs_remove(path)
            assert(native.fs_write(path, "a=1\r\nb=2\r\n"))
            tools.exec.run(context, { command = 'echo kept>secret.ini:note & icacls secret.ini /inheritance:r /grant:r "%USERNAME%":F'
                .. ' & attrib +h +s secret.ini' })
            local before = tools.exec.run(context, { command = "icacls secret.ini & attrib secret.ini" })
            assert(not before:find("(I)", 1, true), before)
            local args = tool == "edit" and { path = "secret.ini", old = "a=1", new = "a=9" }
                or { path = "secret.ini", content = "a=9\r\nb=2\r\n" }
            local text, failed = tools[tool].run(context, args)
            assert(not failed, text)
            equal(native.fs_read(path), "a=9\r\nb=2\r\n")
            equal(tools.exec.run(context, { command = "icacls secret.ini & attrib secret.ini" }), before, tool)
            text = tools.exec.run(context, { command = "more < secret.ini:note" })
            assert(text:find("kept", 1, true), tool .. " dropped the named stream: " .. text)
        end
        tools.exec.run(context, { command = "attrib -h -s secret.ini" })
    end)
    assert(native.fs_remove(path))
end)

-- A one-word verdict still costs reasoning tokens on services that cannot switch thinking off.
--@param none Replaces the model call for one review.
--@return nil No return value.
--@effect Runs one review with a synthetic verdict.
--@error Rejects a limit that thinking alone would use up or an unsupported level.
test("independent review leaves room to reason", function()
    local review, catalog = require("yaca.agent.review"), require("yaca.providers.catalog")
    local original, options, limits, verdict = model.complete, nil, nil, nil
    -- Record the review request and allow the action.
    --@param settings table Request options.
    --@param system string Review policy.
    --@param messages table Review input.
    --@param definitions table Always empty.
    --@param hooks table Callbacks and byte limit.
    --@return table Synthetic complete verdict.
    --@effect Stores the options for inspection.
    model.complete = function(settings, system, messages, definitions, hooks)
        options, limits = settings, hooks
        return { text = "ALLOW", tool_calls = {}, stop_reason = "end", usage = {} }
    end
    local settings = catalog.defaults(3)
    settings.api_key, settings.proxy, settings.timeout, settings.review_seconds = "fixture", "", 10, 20
    local agent = { settings = settings, pending_question = "review", session = { messages = { { role = "user", content = "list files" } } } }
    local request = { key = "review", workspace = folder, tool = "exec", reason = "shell", paths = {}, arguments = "{}" }
    -- Keep the final verdict and ignore the countdown.
    --@param state string Phase or verdict.
    --@return nil No return value.
    --@effect Resumes the waiting test.
    local function report(state)
        if state ~= "checking" then
            verdict = state
            sched.wake("review-test")
        end
    end
    -- Start the review and wait for its verdict.
    --@param none Uses the captured request.
    --@return nil No return value.
    --@effect Runs the countdown timer.
    local ok, why = pcall(drive, function()
        review.start(agent, request, report)
        sched.wait("review-test")
    end)
    model.complete = original
    assert(ok, why)
    equal(verdict, "allow")
    equal(options.effort, "low")
    assert(options.max_tokens >= 2048 and limits.max_bytes >= 512 * 1024)
end)

-- The C library reads names in the ANSI code page. Scripts write UTF-8, and tool results show it.
--@param none Runs scripts in this process.
--@return nil No return value.
--@effect Creates and removes files whose names need Unicode, and starts one short command.
--@error Rejects a name that is misread, a wrong mode, changed error reports or a file left open.
test("scripts open files with any name", function()
    local text, failed = tools.lua.run({ workspace = folder }, { code = [[
        local name = "站点 Ω.txt"
        local f = assert(io.open(name, "wb"))
        assert(io.type(f) == "file" and f:write("一\r\n二\n三"))
        f:close()
        print(fs.stat(name).size, fs.read(name) == "一\r\n二\n三")
        local list = {}
        for line in io.lines(name) do list[#list + 1] = line end
        print(table.concat(list, "|"))
        for number, rest in io.lines(name, 3, "a") do print(number, #rest) break end
        f = assert(io.open(name, "a+"))
        f:write("!")
        f:seek("set")
        print(#f:read("a"))
        f:close()
        print(io.open("没有.txt"))
        print(pcall(io.lines, "没有.txt"))
        print(pcall(io.open, name, "x"))
        print(pcall(io.open, name, "rb+x"))
        assert(os.rename(name, "改名 Ω.txt"))
        print(fs.stat(name) == nil, os.remove("改名 Ω.txt"), fs.stat("改名 Ω.txt") == nil)
        print(os.remove("没有.txt"))
        print(os.getenv("NO_SUCH_VALUE"), utf8.len(os.getenv("PATH")) ~= nil)
        local p = io.popen("echo ready")
        print(p:read("l"), p:close())
        print(io.output() == io.stdout, io.input() == io.stdin)]] })
    assert(not failed, text)
    local lines = util.lines(text)
    equal(lines[1], "12\ttrue")
    equal(lines[2], "一|二|三")
    equal(lines[3], "一\t8")
    equal(lines[4], "12")
    assert(lines[5]:find("^nil\t没有.txt: .+\t2$"), lines[5])
    assert(lines[6]:find("^false\t.*没有.txt: "), lines[6])
    assert(lines[7]:find("^false\t.*invalid mode") and lines[8]:find("^false\t.*invalid mode"), text)
    equal(lines[9], "true\ttrue\ttrue")
    assert(lines[10]:find("^nil\t没有.txt: "), lines[10])
    equal(lines[11], "nil\ttrue")
    assert(lines[12]:find("^ready"), lines[12])
    equal(lines[13], "true\ttrue")
    -- A command keeps its Chinese text wherever the code page has it.
    if require("yaca.text").encode("中文", "ANSI") then
        text = tools.lua.run({ workspace = folder }, { code = [[
            local path = '"' .. workspace .. '\\命令中文"'
            io.popen("md " .. path):close()
            print(fs.stat("命令中文").dir, os.execute("rd " .. path))]] })
        assert(text:find("true\ttrue", 1, true), text)
    end
end)
