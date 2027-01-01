--[[
Author: WaterRun
Date: 2027-01-01
File: tool_process.lua
Description: Exercise regular expression search, command validation, bounded process output, metadata of edited files and the independent review request on a real event loop, in a disposable directory without network access.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local sched = require("yaca.sched")
local tools = require("yaca.agent.tools")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local codec = require("yaca.text")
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

-- A log of any size can be searched. Both ways of reading a file find the same lines in every encoding.
--@param none Uses generated files in the test folder.
--@return nil No return value.
--@effect Creates files in several encodings and two above the size limit of a folder search, and changes the size of the
-- pieces for a moment.
--@error Raises on a match lost or counted twice at a piece boundary, a wrong line number or a silent omission.
test("search of large files", function()
    local place = util.join(folder, "pieces")
    assert(fsx.mkdirs(place))
    local here = { workspace = place, cancelled = running, set_canceller = ignore }
    local rows = {}
    for index = 1, 400 do
        rows[index] = index % 7 == 0 and "" or index % 11 == 0 and ("长行" .. index .. " "):rep(40) .. "目标 needle"
            or index % 5 == 0 and "第 " .. index .. " 行 NEEDLE 目标" or "line " .. index
    end
    -- Search one file with pieces of a given size.
    --@param size integer Bytes in a piece.
    --@param args table Search arguments.
    --@return string Result.
    --@return boolean True when the call failed.
    --@effect Replaces the piece size during the call.
    local function search(size, args)
        local usual = fsx.PIECE
        fsx.PIECE = size
        local ok, text, failed = pcall(tools.search.run, here, args)
        fsx.PIECE = usual
        assert(ok, text)
        return text, failed
    end
    -- Compare both ways of reading, then look at the limits.
    --@param none Uses the captured rows.
    --@return nil No return value.
    --@effect Writes the generated files.
    --@error Raises on a difference or a missing note.
    drive(function()
        for _, format in ipairs({ "UTF-8", "UTF-8 BOM", "UTF-16 LE", "UTF-16 BE", "GBK" }) do
            for ending, separator in pairs({ LF = "\n", CRLF = "\r\n", CR = "\r", mixed = false }) do
                local parts = {}
                for index, value in ipairs(rows) do
                    parts[index] = value .. (separator or ({ "\n", "\r\n", "\r" })[index % 3 + 1])
                end
                assert(native.fs_write(util.join(place, "a.log"), assert(codec.encode(table.concat(parts), format))))
                for _, query in ipairs({ { "needle" }, { "目标" }, { "(?i)needle$", true }, { "^第 \\d+0 行", true } }) do
                    local args = { path = "a.log", query = query[1], regex = query[2], encoding = format == "GBK" and format or nil }
                    local whole = search(1 << 24, args)
                    assert(whole:find("a.log:%d+: "), format .. ending .. whole)
                    for _, size in ipairs({ 37, 256, 5000 }) do
                        equal(search(size, args), whole, table.concat({ format, ending, query[1], size }, " "))
                    end
                end
            end
        end
        -- Two programs write to one log, each in its own encoding.
        local legacy = native.text_ansi("第二行 目标")
        if legacy and native.text_decode(legacy, "ansi") == "第二行 目标" then
            assert(native.fs_write(util.join(place, "a.log"), "第一行 目标\r\n" .. legacy .. "\r\nneedle\r\n"))
            equal(search(1 << 18, { path = "a.log", query = "目标" }), "a.log:1: 第一行 目标\na.log:2: 第二行 目标")
        end
        -- The first and the last matches of a long log, with their line numbers.
        local lines = {}
        for index = 1, 1000 do lines[index] = "needle " .. index end
        assert(native.fs_write(util.join(place, "a.log"), table.concat(lines, "\r\n") .. "\r\n"))
        local text = search(4096, { path = "a.log", query = "needle" })
        assert(text:find("a.log:150: needle 150\n[700 more matches are left out here. The last 150 follow.]\na.log:851: needle 851\n", 1, true)
            and text:find("a.log:1000: needle 1000\n[1000 matching lines]", 1, true), text)
        text = search(4096, { path = ".", query = "needle" })
        assert(text:find("a.log:300: needle 300\n[stopped after 300 matches; narrow the search]", 1, true), text)
        assert(native.fs_write(util.join(place, "a.log"), table.concat(lines, "\n", 1, 151)))
        text = search(4096, { path = "a.log", query = "needle" })
        assert(text:find("a.log:150: needle 150\na.log:151: needle 151\n[151 matching lines]", 1, true), text)
        -- Below a folder a large text is named, a large binary file is only counted.
        assert(native.fs_write(util.join(place, "big.log"), ("x"):rep(tools.SEARCH_BYTES) .. "\nneedle at the end"))
        assert(native.fs_write(util.join(place, "big.bin"), ("\0x"):rep(tools.SEARCH_BYTES)))
        text = search(4096, { query = "needle at" })
        assert(text:find("No matches.\n[partial search: skipped because of their size: big.log (2.0 MB). Give such a file", 1, true)
            and text:find("skipped 1 binary or unreadable files", 1, true), text)
        text = search(1 << 18, { path = "big.log", query = "needle at" })
        equal(text, "big.log:2: needle at the end")
        local failed
        text, failed = search(1 << 18, { path = "big.bin", query = "needle at" })
        assert(failed and text:find("looks like a binary file", 1, true), text)
        assert(native.fs_remove(util.join(place, "big.log")) and native.fs_remove(util.join(place, "big.bin")))
    end)
end)

-- A search looks for the bytes of its text first and converts only the lines that have them. The result must be the same as
-- after reading every line, whatever the encodings, the line ends and the size of the pieces are.
--@param none Uses generated files with a fixed seed.
--@return nil No return value.
--@effect Writes a small log many times, replaces the piece size for each search and counts the bytes that are converted.
--@error Raises on a lost, additional or misnumbered line and when a file without a match is converted.
test("search looks for bytes first", function()
    local place = util.join(folder, "bytes")
    assert(fsx.mkdirs(place))
    local here = { workspace = place, cancelled = running, set_canceller = ignore }
    local words = { "ERROR", "error", "Warn", "磁盘", "断电", "服务", "x", "端口 80", "80", "-", "ERRO", "é", " ",
        "長門" }
    local queries = { { "error" }, { "磁盘" }, { "盘断" }, { "x-ERROR" }, { "é" }, { "80" }, { "务ERRO" }, { "absent" },
        -- In the simplified Chinese code page the second bytes of these two are the letters L and T.
        { "長" }, { "x門" }, { "門|長x", true }, { "(?i)x長門", true },
        { "ERROR|磁盘", true }, { "(?i)error|warn", true }, { "(?i)é|断", true }, { "^ERROR", true }, { "磁盘$", true },
        { "断电.*80", true }, { "服务?x", true }, { "ERR*O", true }, { "(?<!x)error", true }, { "^$", true },
        { "error||80", true }, { "\\d\\d", true }, { "(?i)^warn+|务|ab.ent", true } }
    math.randomseed(20261226)
    -- Write one log and compare the searches with a reading of its lines.
    --@param none Uses the captured words and queries.
    --@return nil No return value.
    --@effect Replaces the log and, for the time of a search, the piece size.
    --@error Raises on any difference.
    local function compare()
        local bytes, lines, ends = {}, {}, { "\n", "\r\n", "\r" }
        for index = 1, 60 do
            local parts = {}
            for at = 1, math.random(0, 6) do parts[at] = words[math.random(#words)] end
            local line = table.concat(parts)
            local legacy = math.random(2) == 1 and native.text_ansi(line)
            if legacy and native.text_decode(legacy, "ansi") ~= line then legacy = nil end
            bytes[index] = (legacy or line) .. (index == 60 and "" or ends[math.random(3)])
        end
        local whole = table.concat(bytes)
        assert(native.fs_write(util.join(place, "a.log"), whole))
        whole = whole:gsub("\r\n?", "\n")
        for line in (whole:sub(-1) == "\n" and whole or whole .. "\n"):gmatch("([^\n]*)\n") do
            lines[#lines + 1] = utf8.len(line) and line or native.text_decode(line, "ansi")
        end
        for _, query in ipairs(queries) do
            local pattern, rows = query[2] and native.script_regex(query[1], "v"), {}
            for number, line in ipairs(lines) do
                local found = pattern and pattern:scan(line, 1, 1000) or not pattern and line:lower():find(query[1]:lower(), 1, true)
                if found then rows[#rows + 1] = "a.log:" .. number .. ": " .. util.trim(line) end
            end
            local usual, expected = fsx.PIECE, #rows > 0 and table.concat(rows, "\n") or "No matches."
            if #rows > 5 then expected = expected .. "\n[" .. #rows .. " matching lines]" end
            local describe, system = native.sys_info, native.sys_info()
            -- A search for Chinese text must read all lines on a system with one of two other code pages, here in the last run.
            system.acp = 950
            for index, size in ipairs({ 23, 300, usual, 90 }) do
                fsx.PIECE = size
                if index == 4 then
                    -- Pretend to run on another system.
                    --@param none No arguments.
                    --@return table System information with the replaced code page.
                    native.sys_info = function() return system end
                end
                local ok, text = pcall(tools.search.run, here, { path = "a.log", query = query[1], regex = query[2] })
                fsx.PIECE, native.sys_info = usual, describe
                assert(ok, text)
                equal(text, expected, query[1] .. " in pieces of " .. size)
            end
        end
    end
    -- Compare many logs, then look at the amount of work.
    --@param none Uses the captured folder.
    --@return nil No return value.
    --@effect Counts the bytes that are converted during two searches.
    --@error Raises on a difference or on needless work.
    drive(function()
        for _ = 1, 25 do compare() end
        local legacy = native.text_ansi("普通的一行\r\n")
        if not legacy or native.text_decode(legacy, "ansi") ~= "普通的一行\r\n" then return end
        assert(native.fs_write(util.join(place, "a.log"), legacy:rep(40000) .. native.text_ansi("昨晚断电")))
        local decode, converted = native.text_decode, 0
        -- Count the input of every conversion.
        --@param text string Bytes to convert.
        --@param page any Code page.
        --@return string Converted text.
        native.text_decode = function(text, page)
            converted = converted + #text
            return decode(text, page)
        end
        -- Search for literal text and for one of two words.
        --@param none Uses the captured folder.
        --@return string Result of the first search.
        --@return string Result of the second search.
        --@error Propagates a failure of the tool.
        local ok, text, absent = pcall(function()
            return tools.search.run(here, { path = "a.log", query = "断电" }), (tools.search.run(here, { path = "a.log", query = "ERROR|停电", regex = true }))
        end)
        native.text_decode = decode
        assert(ok, text)
        equal(text, "a.log:40001: 昨晚断电")
        equal(absent, "No matches.")
        assert(converted < 1000, converted .. " bytes were converted")
        -- An encoding in the call holds for a file that fits it as a whole. Single lines of UTF-8 often look like GBK.
        --@param content string|nil File content.
        --@param format string Encoding given in the call.
        --@param query string Text to look for, once literally and once as a regular expression.
        --@param expected string Result of both searches.
        --@return nil No return value.
        --@effect Replaces the log.
        --@error Raises on a missing or garbled line.
        local function hinted(content, format, query, expected)
            assert(native.fs_write(util.join(place, "a.log"), assert(content)))
            for _, regex in ipairs({ query, query .. "|absent", "[" .. query:sub(1, utf8.offset(query, 2) - 1) .. "]" .. query:sub(utf8.offset(query, 2)) }) do
                equal(tools.search.run(here, { path = "a.log", query = regex, regex = regex ~= query, encoding = format }), expected, regex .. " in " .. format)
            end
        end
        hinted("断电\r\n断电了\r\n服务", "GBK", "断电", "a.log:1: 断电\na.log:2: 断电了")
        hinted(codec.encode("error 通\r\n通\r\n", "GBK"), "GBK", "error", "a.log:1: error 通")
        hinted(codec.encode("服務\r\n斷電 error\r\n", "Big5"), "Big5", "斷電", "a.log:2: 斷電 error")
        hinted(codec.encode("服務\r\n斷電 error\r\n", "Big5"), "Big5", "error", "a.log:2: 斷電 error")
        -- A piece of a log in several encodings is converted line by line, whatever the length and the end of a line.
        local mixed = { "普通", native.text_ansi("断电") .. "\r", "服务\r\n", native.text_ansi(("磁盘"):rep(700)), "\n\n", "plain\n",
            native.text_ansi("断"):sub(1, 1), "\n", native.text_ansi("末行") }
        local broken = native.text_decode(mixed[7], "ansi")
        equal(native.text_lines(mixed[1] .. "\n" .. table.concat(mixed, "", 2)),
            "普通\n断电\r服务\r\n" .. ("磁盘"):rep(700) .. "\n\nplain\n" .. broken .. "\n末行")
        equal(native.text_lines("普通\r\nplain"), "普通\r\nplain")
        equal(native.text_lines(""), "")
        -- A line of UTF-8 stays readable when a program has cut it within a character. A line with less evidence, and
        -- words of the code page beside UTF-8, are converted as before.
        local sentence, mark = "处理器要求：支持 SSE3", "\239\191\189"
        for _, case in ipairs({ { sentence:sub(3), mark .. sentence:sub(4) }, { sentence:sub(2, 17), mark .. sentence:sub(4, 15) .. mark },
            { "x " .. sentence:sub(1, 20) .. " y", "x " .. sentence:sub(1, 18) .. mark .. " y" },
            { "<b>" .. sentence:sub(1, 5), "<b>" .. sentence:sub(1, 3) .. mark }, { sentence:sub(1, 4) },
            { sentence:sub(2, 14), mark .. sentence:sub(4, 12) .. mark }, { native.text_ansi(sentence):sub(1, 9) },
            { native.text_ansi(sentence), sentence }, { "完成 " .. native.text_ansi("文件") } }) do
            local line = case[1]
            equal(native.text_lines("a\n" .. line .. "\nb"), "a\n" .. (case[2] or native.text_decode(line, "ansi")) .. "\nb")
            if case[2] then equal(codec.console(line .. "\n"), case[2] .. "\n") end
        end
        -- Of many matches the last ones are converted at the end, long lines before.
        local lines = {}
        for index = 1, 400 do lines[index] = "n=" .. index .. (index % 7 == 0 and (" 断电"):rep(500) or " 断电") end
        assert(native.fs_write(util.join(place, "a.log"), native.text_ansi(table.concat(lines, "\r\n"))))
        text = tools.search.run(here, { path = "a.log", query = "N=" })
        assert(utf8.len(text) and text:find("\na.log:150: n=150 断电\n[100 more matches are left out here. The last 150 follow.]\na.log:251: n=251 断电\n", 1, true)
            and text:find("\na.log:400: n=400 断电\n[400 matching lines]", 1, true) and text:find("\na.log:399: n=399 断电 断电[断电 ]+ …\n"), text:sub(-900))
        -- Whether the encoding in the call fits is a matter of the piece a line comes from, not of the last piece.
        for index = 1, 400 do lines[index] = "n=" .. index .. " 斷電" end
        assert(native.fs_write(util.join(place, "a.log"), codec.encode(table.concat(lines, "\r\n") .. "\r\n", "Big5") .. ("了\r\n"):rep(200)))
        local usual = fsx.PIECE
        fsx.PIECE = 300
        text = tools.search.run(here, { path = "a.log", query = "N=", encoding = "Big5" })
        fsx.PIECE = usual
        assert(text:find("\na.log:150: n=150 斷電\n", 1, true) and text:find("\na.log:251: n=251 斷電\n", 1, true), text:sub(-300))
    end)
end)

-- Results are listed the way a folder is: files by name, then what lies in its subfolders.
--@param none Uses a small tree in the test folder.
--@return nil No return value.
--@effect Creates seven files.
--@error Raises when matches come in another order.
test("search results in name order", function()
    local tree = util.join(folder, "order")
    for _, name in ipairs({ "b.txt", "a.txt", "C.txt", "sub\\z.txt", "sub\\y.txt", "early\\x.txt", "early\\deep\\w.txt" }) do
        assert(fsx.mkdirs(util.dirname(util.join(tree, name))))
        assert(native.fs_write(util.join(tree, name), "needle\n"))
    end
    -- Search the tree by content and by name.
    --@param none Uses the captured tree.
    --@return nil No return value.
    --@error Raises on a wrong order.
    drive(function()
        local place = { workspace = tree, cancelled = running, set_canceller = ignore }
        local text = tools.search.run(place, { query = "needle" })
        equal(text:gsub(":1: needle", ""), "a.txt\nb.txt\nC.txt\nearly\\x.txt\nearly\\deep\\w.txt\nsub\\y.txt\nsub\\z.txt\n"
            .. "[7 matching lines in 7 files: a.txt 1, b.txt 1, C.txt 1, early\\x.txt 1, early\\deep\\w.txt 1, sub\\y.txt 1, sub\\z.txt 1]")
        text = tools.search.run(place, { query = "*.txt", mode = "name" })
        equal(text:gsub("    7 B", ""), "a.txt\nb.txt\nC.txt\nearly\\x.txt\nearly\\deep\\w.txt\nsub\\y.txt\nsub\\z.txt")
    end)
end)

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
    -- It passes over lines without a match in one go. Each of them is a text of its own, and a long or costly one is returned.
    local lines, pattern = "aa\nab\n\n" .. ("c"):rep(600) .. "\nd", native.script_regex("b$|^$|^a+(?!a)$", "v")
    for from, expected in pairs({ [1] = "1 0", [4] = "4 0", [7] = "7 0", [8] = "8 0", [609] = "610 1", [610] = "610 0" }) do
        equal(table.concat({ pattern:skip(lines, from) }, " "), expected, "line at " .. from)
    end
    equal(table.concat({ native.script_regex("b\\s|(?<=\\s)a|d", "v"):skip(lines) }, " "), "8 3")
    -- A long text takes several slices of time.
    local long, at, passed = ("a\n"):rep(40000), 1, 0
    while at <= #long do
        local start, count = native.script_regex("d", "v"):skip(long, at, 1)
        assert(start == at + 2 * count and count > 0, "no progress at " .. at)
        at, passed = start, passed + count
    end
    equal(passed, 40000)
    equal(table.concat({ native.script_regex("(a+)+$", "v"):skip("b\n" .. ("a"):rep(60) .. "b\nc") }, " "), "3 1")
    assert(not pcall(pattern.skip, pattern, lines, 611) and not pcall(pattern.skip, native.script_regex("a"), lines))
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
    local limit, whole = tools.SEARCH_FILE_MS, tools.SEARCH_ALL_MS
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
    --@effect Extends the time limit for a slow computer, then shortens it for the last line.
    --@error Raises on an unfinished search, a missing notice or a blocked loop.
    local ok, why = pcall(drive, function()
        tools.SEARCH_FILE_MS = 60000
        equal(search(40000, "a+b"), "No matches.")
        -- Looking for a possible start must not read the rest of the line again at every step.
        equal(search(15000000, "error|fail"), "No matches.")
        tools.SEARCH_FILE_MS = 600
        local text = search(1900000, "a+b")
        assert(text:find("ended it at line 1; use a simpler expression", 1, true), text)
        -- Skipping what comes first is not to be tried at every position of the line, and the excerpt shows the match.
        equal(search(1900000, ".*error"), "No matches.")
        equal(search(1900000, "(?i)^.*?ERROR"), "No matches.")
        equal(search(1900000, ".+error"), "No matches.")
        text = search(30000, ".*!b")
        assert(text:find("^line%.js:1: .*a!b") and #text < 4000, text:sub(1, 300))
        -- Below a folder with many such files the search ends as well.
        local many = util.join(place, "many")
        assert(fsx.mkdirs(many))
        for index = 1, 40 do assert(native.fs_write(util.join(many, index .. ".js"), ("a"):rep(300000) .. "!b")) end
        tools.SEARCH_FILE_MS = 100
        local began = native.now_ms()
        text = tools.search.run(here, { path = "many", query = "a+b", regex = true })
        local took = native.now_ms() - began
        assert(took < 6000 and text:find("gave up on 3 files after 0 s each: many\\", 1, true)
            and text:find("stopped there, after 3 files. The rest was not looked at. Change the expression.", 1, true), took .. " ms: " .. text)
        tools.SEARCH_ALL_MS = -1
        text = tools.search.run(here, { path = "many", query = "b" })
        assert(text:find("after 0 files. The rest was not looked at. Search one folder below", 1, true), text)
    end)
    tools.SEARCH_FILE_MS, tools.SEARCH_ALL_MS = limit, whole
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
        -- A command that waits for a window says how to go on without it, one that printed something does not.
        text, failed = tools.exec.run(context, { command = "ping -n 5 127.0.0.1 >nul", timeout = 1 })
        assert(failed and text:find('start "" "program.exe"', 1, true), text)
        text, failed = tools.exec.run(context, { command = "echo begun & ping -n 5 127.0.0.1 >nul", timeout = 1 })
        assert(failed and not text:find("program.exe", 1, true), text)
        -- A process started by the command may keep the pipe open after the command ended.
        tick = native.now_ms()
        text = tools.exec.run(context, { command = "start /b ping -n 4 127.0.0.1 >nul & echo parent done", timeout = 30 })
        assert(text:find("parent done", 1, true) and native.now_ms() - tick < 2500, text)
    end)
end)

-- The codes of some common Chinese characters are also valid UTF-8, for example a whole line with no other character.
--@param none Uses files in the code page of the computer. Runs only where that is a double-byte page for Chinese.
--@return nil No return value.
--@effect Creates small files and starts one command.
--@error Raises when such words are shown in another script, are not found, or UTF-8 is taken for the code page.
test("words that are valid in two encodings", function()
    local place = util.join(folder, "double")
    assert(fsx.mkdirs(place))
    local here = { workspace = place, cancelled = running, set_canceller = ignore }
    for _, text in ipairs({ "Jos\u{E9}", "25\u{B0}C \u{B1}1", "\u{41F}\u{440}\u{438}\u{432}\u{435}\u{442}", "\u{3B1}\u{3C1}\u{3C7}\u{3AE}", "" }) do
        assert(not native.text_double(text, "ansi"), text)
        equal(codec.decode(text), text)
        equal(codec.console(text), text)
    end
    local words = native.text_ansi("目录 约 161 MB")
    if not words or native.text_decode(words, "ansi") ~= "目录 约 161 MB" then return end
    assert(utf8.len(words), "the sample is not ambiguous")
    equal(codec.decode(words), "目录 约 161 MB")
    equal(require("yaca.archive").name(native.text_ansi("目录/约.txt"), 0), "目录\\约.txt")
    for _, case in ipairs({ { "alone.txt", words .. "\r\n" }, { "among.txt", native.text_ansi("进程列表\r\n") .. words .. "\r\n" } }) do
        assert(native.fs_write(util.join(place, case[1]), case[2]))
        local text = tools.read.run(here, { path = case[1] })
        assert(text:find("目录 约 161 MB", 1, true) and not text:find("UTF-8", 1, true), text)
        for _, query in ipairs({ "目录", "约", "161" }) do
            text = tools.search.run(here, { path = case[1], query = query })
            assert(text:find("目录 约 161 MB", 1, true), case[1] .. " " .. query .. ": " .. text)
        end
        text = tools.search.run(here, { path = case[1], query = "约\\s+1\\d+", regex = true })
        assert(text:find("目录 约 161 MB", 1, true), text)
    end
    -- One line in the code page belongs to a file of UTF-8 only if another script does not say so.
    assert(native.fs_write(util.join(place, "both.txt"), "第一行\n\u{C4}\u{BF}\n"))
    assert(tools.read.run(here, { path = "both.txt" }):find("\u{C4}\u{BF}", 1, true))
    -- The output of a command follows the same rule.
    --@param none Uses the captured folder.
    --@return nil No return value.
    --@effect Prints a file.
    --@error Raises for output in the wrong script.
    drive(function()
        local text = tools.exec.run(here, { command = "type alone.txt" })
        assert(text:find("目录 约 161 MB", 1, true), text)
    end)
end)

-- A command in a network folder runs there. cmd.exe by itself goes to the Windows folder and runs it in that place.
--@param none Reaches the test folder through the administrative share of its drive, where this account may use that.
--@return nil No return value.
--@effect Runs short commands and a batch file. Defines a drive letter until the test program ends.
--@error Rejects a command that ran elsewhere and a drive letter without an explanation.
test("commands in a network folder", function()
    local place = util.join(folder, "share & 100% (1)")
    assert(fsx.mkdirs(place))
    local far = "\\\\127.0.0.1\\" .. place:sub(1, 1) .. "$" .. place:sub(3)
    if not native.fs_stat(far) then print("commands in a network folder: this account cannot use \\\\127.0.0.1\\C$") return end
    local there = { workspace = far, cancelled = running, set_canceller = ignore, shells = tools.shells(true) }
    assert(native.fs_write(util.join(place, "go.bat"), "@echo ran>ran.txt\r\n@cd\r\n@exit /b 3\r\n"))
    -- Run the commands on the message loop.
    --@param none Uses the captured folders.
    --@return nil No return value.
    --@effect Starts processes.
    --@error Raises at the first wrong place.
    drive(function()
        local text, failed = tools.exec.run(there, { command = "echo x>made.txt & go.bat" })
        local letter = text:match("%[(%u:) stands for \\\\127%.0%.0%.1\\%a%$ in this command")
        assert(letter and failed and text:find(letter .. place:sub(3), 1, true) and text:find("exit code 3", 1, true), text)
        assert(native.fs_stat(util.join(place, "made.txt")) and native.fs_remove(util.join(place, "ran.txt")))
        -- The same letter serves the next command, which needs no second explanation unless it shows the letter.
        equal((tools.exec.run(there, { command = "echo done" })), "done\n\n[exit code 0]")
        if there.shells.powershell then
            text = tools.powershell.run(there, { command = ".\\go.bat" })
            assert(text:find(letter .. place:sub(3), 1, true) and native.fs_stat(util.join(place, "ran.txt")), text)
        end
        text, failed = tools.exec.run(there, { command = "echo x", cwd = far .. "\\missing" })
        assert(failed and text:find("Cannot start the command", 1, true), text)
    end)
end)

-- PowerShell takes a bracket in the name of its working directory for a pattern and starts in its own folder instead. No
-- program at all starts in a folder whose path is longer than Windows allows for that.
--@param none Uses folders with such names.
--@return nil No return value.
--@effect Runs short commands. Defines drive letters until the test program ends.
--@error Rejects a command that ran elsewhere, a letter without need and one without an explanation.
test("commands in folders with difficult names", function()
    local brackets = util.join(folder, "[old] list\\part [1]\\sub")
    local left = util.join(folder, "[left] over")
    local long = util.join(folder, ("long name "):rep(12) .. "x\\" .. ("deep name "):rep(14) .. "x")
    assert(fsx.mkdirs(brackets) and fsx.mkdirs(left) and fsx.mkdirs(long) and #long > 270)
    local there = { workspace = brackets, cancelled = running, set_canceller = ignore, shells = tools.shells(true) }
    -- Run the commands on the message loop.
    --@param none Uses the captured folders.
    --@return nil No return value.
    --@effect Starts processes.
    --@error Raises at the first wrong place.
    drive(function()
        local text, failed = tools.exec.run(there, { command = "echo 1>made.txt & cd" })
        assert(not failed and text:find(brackets, 1, true) and not text:find("stands for", 1, true), text)
        if there.shells.powershell then
            for number, command in ipairs({ "%s", "%s; exit 7" }) do
                text, failed = tools.powershell.run(there, { command = command:format("(Get-Location).Path; Set-Content made.txt " .. number) })
                assert(text:find("^%u:\\sub%s") and failed == (number == 2) and text:find(failed and "exit code 7" or "exit code 0", 1, true), text)
                assert(text:find(": stands for " .. util.dirname(brackets) .. " in this command, because PowerShell", 1, true), text)
                assert(native.fs_read(util.join(brackets, "made.txt"), 100):find("^" .. number), text)
            end
            text = tools.exec.run(there, { command = 'powershell -NoProfile -Command "Set-Content made.txt 3"' })
            assert(native.fs_read(util.join(brackets, "made.txt"), 100):find("^3"), text)
            -- A yaca that was ended by force leaves its letter behind. The next one uses it again.
            if os.execute('subst Z: "' .. left .. '" >nul 2>nul') then
                there.workspace = left
                text = tools.powershell.run(there, { command = "(Get-Location).Path" })
                os.execute("subst Z: /d >nul 2>nul")
                assert(text:find("^Z:\\%s"), text)
            end
        end
        there.workspace = long
        text, failed = tools.exec.run(there, { command = "echo 1>made.txt & cd" })
        assert(not failed and native.fs_stat(util.join(long, "made.txt")) and text:find("so long a path", 1, true), text)
    end)
end)

-- Only a program that runs with raised rights beside the ordinary programs of its user has to look for network drives.
--@param none Uses the rights of the test program.
--@return nil No return value.
--@effect Defines the letters of such drives until the test program ends.
--@error Rejects letters without raised rights and letters that lead to no share.
test("network drives of an administrator", function()
    local added = native.proc_network_drives()
    assert(math.type(added) == "integer" and added >= 0 and (added == 0 or native.sys_admin()), tostring(added))
    local remote = 0
    for code = 65, 90 do if native.fs_remote(string.char(code) .. ":\\") then remote = remote + 1 end end
    assert(remote >= added, remote .. " of " .. added)
end)

-- A server that is gone holds up the window for a few seconds at most, not for the minute that Windows waits.
--@param none Asks for a share at an address that is reserved for documentation.
--@return nil No return value.
--@effect Turns the guard on for its duration.
--@error Rejects a long wait, a second wait, a refused local path and a wrong explanation of a missing file.
test("network folder without a server", function()
    local gone = "\\\\192.0.2." .. native.random_bytes(1):byte() .. "\\data"
    native.fs_guard_network(true)
    local start = native.now_ms()
    local entry, reason = native.fs_stat(gone .. "\\web")
    local first = util.elapsed_ms(start, native.now_ms())
    local identity, list, answers = native.fs_identity(gone), native.fs_list(gone .. "\\web"), native.fs_answers(gone)
    local all = util.elapsed_ms(start, native.now_ms())
    local here, listed = native.fs_stat(folder), native.fs_list(folder)
    local text = fsx.missing(gone .. "\\web")
    local made, why = fsx.mkdirs(gone .. "\\web\\new")
    native.fs_guard_network(false)
    assert(not made and why:find("error 53", 1, true), why)
    assert(not entry and not identity and not list and not answers and first < 6000 and all < first + 500, first .. " " .. all .. " " .. tostring(reason))
    assert(here and listed and text:find("Cannot open", 1, true), text)
    assert(native.fs_remote(gone) and not native.fs_remote(folder) and not native.fs_remote("\\\\.\\pipe\\x"))
    equal(fsx.missing(util.join(folder, "nothing.txt")), "File not found: " .. util.join(folder, "nothing.txt"))
    assert(fsx.missing(util.join(folder, "a|b")):find("Cannot open", 1, true))
end)

-- Commands see the system the user sees, and their output reaches the model without terminal codes.
--@param none Runs short commands on this computer.
--@return nil No return value.
--@effect Starts two short processes in the test folder.
--@error Rejects a 32-bit shell on 64-bit Windows, escape sequences, or progress lines kept or dropped silently.
test("native shell and plain output", function()
    equal(codec.plain("\27[31;1mError\27[0m: \27]0;title\7done\27(B\r\nnext"), "Error: done\nnext")
    equal(codec.plain("\27]8;;http://x\27\\link\27]8;;\27\\"), "link")
    equal(codec.plain("1%\r2%\r3%\r4%\r5%\r100% done\r\nok"), "[5 earlier states of this line omitted]\n100% done\nok")
    equal(codec.plain("old\rnew\r\n"), "old\rnew\n")
    equal(codec.plain("1\r2\r3\r4\r5\rlast one  \r \r\nok\n\r\r\r\r\r\r"), "[6 earlier states of this line omitted]\nlast one\nok\n\r\r\r\r\r\r")
    -- One long line beside a redrawn or a Chinese one: compressed JSON after a progress display, for example.
    local long, begun = ("{\"a\":1},"):rep(20000), native.now_ms()
    equal(codec.plain("1\r2\r3\n" .. long .. "\n"), "1\r2\r3\n" .. long .. "\n")
    assert(codec.console("\178\226\202\212\n" .. long .. "\n"):find(long, 1, true))
    assert(native.now_ms() - begun < 2000, "decoding took " .. native.now_ms() - begun .. " ms")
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
        -- PowerShell code inside a cmd.exe command: name the tool that needs no second quoting.
        local hint = "[There is a tool named powershell."
        local wrapped = 'powershell.exe -NoProfile -Command "1+1"'
        assert(not tools.exec.run(context, { command = wrapped }):find(hint, 1, true), "hint for a missing tool")
        context.shells = { powershell = "powershell" }
        text = tools.exec.run(context, { command = wrapped })
        assert(text:find("]\n" .. hint, 1, true), text)
        assert(not tools.exec.run(context, { command = "echo powershell -Command" }):find(hint, 1, true))
        -- The variable is filled in before the line starts. The proposed form shows the real value.
        local early = "[cmd.exe fills in %errorlevel% before"
        text = tools.exec.run(context, { command = "cmd /c exit 7 & echo code=%errorlevel%" })
        assert(text:find("code=0", 1, true) and text:find(early, 1, true), text)
        text = tools.exec.run(context, { command = "cmd /c exit 7 & call echo code=%^errorlevel%" })
        assert(text:find("code=7", 1, true) and not text:find(early, 1, true), text)
        assert(not tools.exec.run(context, { command = "echo %errorlevel%" }):find(early, 1, true))
        text = tools.exec.run(context, { command = "set YR_X=5 & echo [%YR_X%]" })
        assert(text:find("cmd.exe fills in %yr_x% before", 1, true), text)
        text = tools.exec.run(context, { command = "set YR_X=5& call echo [%^YR_X%]" })
        assert(text:find("[5]", 1, true) and not text:find("fills in", 1, true), text)
        -- What dir says of a closed folder is the same as for an absent name. An empty folder gets no remark.
        local shut = util.join(context.workspace, "shut")
        assert(native.fs_mkdir(shut))
        local caution = "does not prove that a folder is empty"
        text = tools.exec.run(context, { command = "dir /a shut" })
        assert(not text:find(caution, 1, true), text)
        text = tools.exec.run(context, { command = "dir /a shut\\absent" })
        assert(text:find(caution, 1, true), text)
        text = tools.exec.run(context, { command = "dir /a shut\\*.absent" })
        assert(not text:find(caution, 1, true), text)
        -- Failures whose own message is missing or misleads.
        assert(native.fs_write(util.join(context.workspace, "notes.txt"), "Error 1\r\n"))
        for command, remark in pairs({ ["for %%f in (*.txt) do echo %%f"] = "In a command line it is %f.",
            ["findstr error notes.txt"] = "findstr ends with 1 when nothing matches. It distinguishes",
            ["findstr /i absent notes.txt"] = "findstr ends with 1 when nothing matches.]",
            ["type sub/notes.txt"] = "type takes what follows a / for an option.", ["cmd /c exit 9009"] = "9009 means" }) do
            text = tools.exec.run(context, { command = command })
            assert(text:find(remark, 1, true), command .. ": " .. text)
        end
        for _, command in ipairs({ "findstr Error notes.txt", "for %f in (*.txt) do echo %f", "type notes.txt", "dir /b notes.txt", "cmd /c exit 1" }) do
            text = tools.exec.run(context, { command = command })
            assert(not text:find("\n%[[^e]"), command .. ": " .. text)
        end
        -- findstr itself loses words outside ASCII, unless one of two options is given.
        local lost = "[findstr loses matches"
        for _, words in ipairs({ '/C:"\u{9519}\u{8BEF}" /C:"error" none.log', '/n /C:"error" /C:"\u{9519}\u{8BEF}" none.log',
            '"\u{9519}\u{8BEF} \u{8B66}\u{544A}" none.log', '/s /l "a.b \u{8B66}\u{544A}" none.log', '/offline "\u{9519} \u{8B66}" none.log' }) do
            text = tools.exec.run(context, { command = "findstr " .. words })
            assert(text:find(lost, 1, true), words .. ": " .. text)
        end
        for _, words in ipairs({ '/C:"\u{9519}\u{8BEF}" none.log', '/i /C:"\u{9519}\u{8BEF}" /C:"error" none.log',
            '/C:"\u{9519}\u{8BEF}" /C:"error" /R none.log', '/nir "\u{9519} \u{8B66}" none.log', '"\u{9519}.* \u{8B66}" none.log',
            '"error fail" \u{65E5}\u{5FD7}.log', '/C:"error" /C:"fail" \u{65E5}\u{5FD7}.log' }) do
            text = tools.exec.run(context, { command = "findstr " .. words })
            assert(not text:find(lost, 1, true), words .. ": " .. text)
        end
        -- The console that nobody sees is wide, because PowerShell 1.0 and 2.0 break every line at its width.
        text = tools.exec.run(context, { command = "mode con" })
        assert(text:find("%f[%d]200%f[%D]"), text)
        -- curl and its like ignore the proxy of Windows. The result says so only when one is set and the connection failed.
        local reg, setting = native.script_reg, nil
        -- Answer for the Internet settings only.
        --@param path string Registry key.
        --@param name string Value name.
        --@return any Made-up setting, or the real value.
        local function made_up(path, name)
            if not path:find("Internet Settings", 1, true) then return reg(path, name) end
            return name == "ProxyEnable" and (setting and 1 or 0) or name == "ProxyServer" and setting or nil
        end
        -- Run a failing command with each setting.
        --@param none Uses the enclosing context.
        --@return nil No return value.
        --@error Raises for a missing or an unfounded hint.
        local function proxies()
            local failed = "echo curl: (6) Could not resolve host: github.com& exit /b 6"
            for _, case in ipairs({ { "10.0.0.9:3128", "HTTPS_PROXY=http://10.0.0.9:3128\"&" }, { "http=10.0.0.8:80;https=10.0.0.9:81", "http://10.0.0.9:81\"&" },
                { nil }, { "socks=10.0.0.9:1080" }, { "10.0.0.9:3128", nil, "echo Failed to connect to github.com" },
                { "10.0.0.9:3128", nil, 'set "HTTPS_PROXY=x"& ' .. failed }, { "10.0.0.9:3128", nil, "echo no such file& exit /b 1" } }) do
                setting = case[1]
                text = tools.exec.run(context, { command = case[3] or failed })
                if case[2] then assert(text:find("[Windows is set to use the proxy ", 1, true) and text:find(case[2], 1, true), text)
                else assert(not text:find("Windows is set to use", 1, true), text) end
            end
        end
        native.script_reg = made_up
        local fine, problem = pcall(proxies)
        native.script_reg = reg
        assert(fine, problem)
        -- A pause takes the first character of the input, so an answer that was meant for the next question is lost.
        assert(native.fs_write(util.join(folder, "ask.bat"), "@echo off\r\npause\r\nset ANSWER=\r\nset /p ANSWER=Sure?\r\necho [%ANSWER%]\r\npause\r\n"))
        local shared = "[pause takes one character"
        text = tools.exec.run(context, { command = "echo Y| ask.bat" })
        assert(text:find("[]", 1, true) and text:find(shared, 1, true), text)
        text = tools.exec.run(context, { command = "echo .Y| ask.bat" })
        assert(text:find("[Y]", 1, true) and not text:find(shared, 1, true), text)
        text = tools.exec.run(context, { command = "(echo X&echo Y)>answers.txt & ask.bat <answers.txt" })
        assert(text:find("[]", 1, true) and text:find(shared, 1, true), text)
        for _, command in ipairs({ "ask.bat", "ask.bat < nul", "ask.bat <NUL & echo ok" }) do
            assert(not tools.exec.run(context, { command = command }):find(shared, 1, true), command)
        end
        -- A program that crashes comes back at once. Windows would otherwise wait for somebody to close its window.
        local began = native.now_ms()
        text = tools.exec.run(context, { command = '"' .. native.fs_exe_path() .. "\" -e \"require('yaca.test').crash()\"", timeout = 30 })
        assert(text:find("0xC0000005", 1, true) and text:find("access violation", 1, true), text)
        assert(native.now_ms() - began < 15000, "the crash was held up")
        equal(tools.exit_status(3), "[exit code 3]")
        assert(tools.exit_status(-1073741515):find("a DLL is missing", 1, true))
        local broken = tools.exit_status(-1073741510)
        assert(broken:find("0xC000013A", 1, true) and broken:find("Ctrl+C", 1, true) and not broken:find("Windows shows", 1, true), broken)
        context.shells = tools.shells(true)
        if context.shells.powershell then
            local line = ("word "):rep(36) .. "end"
            equal(tools.powershell.run(context, { command = "'" .. line .. "'" }), line .. "\n\n[exit code 0]")
            -- Text on its way to another program keeps its characters, and code that must come first stays first.
            local sign = native.text_decode("\180\237\206\243", "oem")
            if sign ~= "\u{9519}\u{8BEF}" then sign = native.text_decode("\130", "oem") end
            text = tools.powershell.run(context, { command = "'" .. sign .. " 12', 'b 34' | findstr 12" })
            equal(text, sign .. " 12\n\n[exit code 0]")
            -- PowerShell 1.0 knows no parameters outside a script file.
            local old = (require("yaca.agent.tools").powershell_version() or "1"):match("^1%f[%D]")
            for _, begin in ipairs(old and {} or { "", "# Note\n", "[CmdletBinding()] " }) do
                text = tools.powershell.run(context, { command = begin .. "param($a = 'x 12') $a | findstr 12" })
                equal(text, "x 12\n\n[exit code 0]")
            end
            -- Some versions report success for code they could not read. The oldest does not even name the kind of error.
            local failed
            text, failed = tools.powershell.run(context, { command = "'left' && 'right'" })
            assert((failed or old) and text:find("&&", 1, true), text)
        end
        context.shells = nil
    end)
end)

-- PowerShell spreads a table over the whole console. The blanks go, the columns stay below each other.
--@param none No arguments.
--@return nil No return value.
--@error Raises when text is lost, when columns no longer line up or when other text changes.
test("powershell tables without padding", function()
    equal(tools.unpadded("尝试对“FileSystem”提供程序执行 InitializeDefaultDrives 操作失败。\nZ:\\web\n"), "Z:\\web\n")
    equal(tools.unpadded("a\nInitializeDefaultDrives\n"), "a\nInitializeDefaultDrives\n")
    -- Build a line from cells at fixed columns, where a wide character takes two.
    --@param ... any Pairs of a column and the text that begins there.
    --@return string Line.
    local function line(...)
        local cells, text, used = { ... }, "", 0
        for index = 1, #cells, 2 do
            text = text .. (" "):rep(cells[index] - 1 - used) .. cells[index + 1]
            used = cells[index] - 1 + require("yaca.agent.scriptlib.fmt").width(cells[index + 1])
        end
        return text
    end
    local wide = table.concat({ "Services:", "",
        line(1, "Name", 68, "DisplayName", 135, "Id"), line(1, "----", 68, "-----------", 135, "--"),
        line(1, "Dhcp", 68, "DHCP Client", 134, "712") .. (" "):rep(60),
        line(1, "打印", 68, "后台打印程序", 133, "2748"), line(1, "Winmgmt", 134, "980"), "",
        "a      b", "-- done      --", "x      y" }, "\n")
    local narrow = table.concat({ "Services:", "",
        line(1, "Name", 10, "DisplayName", 26, "Id"), line(1, "----", 10, "-----------", 26, "--"),
        line(1, "Dhcp", 10, "DHCP Client", 25, "712"),
        line(1, "打印", 10, "后台打印程序", 24, "2748"), line(1, "Winmgmt", 25, "980"), "",
        "a      b", "-- done      --", "x      y" }, "\n")
    equal(tools.unpadded(wide), narrow)
    -- Neither a list nor a table without a wide gap changes, and lines of a file keep up to three blanks.
    for _, text in ipairs({ "Name      : a\nValue     : b\n", "A  B\n-  -\n1  2", "x   \ny   \n", "----\na      b", "", "\n- -" }) do
        equal(tools.unpadded(text), text)
    end
    -- A long table takes no noticeable time.
    local rows = { line(1, "Name", 101, "Path"), line(1, "----", 101, "----") }
    for index = 3, 2000 do rows[index] = line(1, "服务" .. index, 101, "C:\\数据\\" .. index) end
    local began = native.now_ms()
    local out = tools.unpadded(table.concat(rows, "\n"))
    assert(out:find("\n服务2000  C:\\数据\\2000$"), out:sub(-80))
    assert(native.now_ms() - began < 2000, native.now_ms() - began)
    context.shells = tools.shells(true)
    if not context.shells.powershell then return end
    -- Show some processes as a table.
    --@param none Uses the PowerShell of this computer.
    --@return nil No return value.
    --@effect Starts one command.
    --@error Raises when the padding is still there.
    drive(function()
        local text = tools.powershell.run(context, { command = "Get-Process | Sort-Object Id | Select-Object -First 5 Id, ProcessName, HandleCount" })
        assert(text:find("ProcessName", 1, true) and not text:find((" "):rep(30), 1, true), text)
    end)
    context.shells = nil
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
    equal(tools.lua.run(context, { code = "print(require('fs') == fs, pcall(require, 'io.x'))" }):match("^true\tfalse") ~= nil, true)
    text, failed = tools.lua.run(context, { code = 'for _, f in ipairs(fs.list(".")) do print(f.title:match("x")) end' })
    assert(failed and text:find("[usage] fs:", 1, true) and text:find("not of strings", 1, true), text)
    local tick = native.now_ms()
    text, failed = tools.lua.run(context, { code = 'sleep(0.4) print("rested") print(pcall(sleep, "1"))' })
    local waited = (native.now_ms() - tick) & 0xffffffff
    assert(not failed and text:find("rested\nfalse", 1, true) and waited >= 380 and waited < 2000, text .. waited)
    text, failed = tools.lua.run(context, { code = 'require("csv").read("a")' })
    assert(failed and text:find("[usage] csv:", 1, true) and not text:find("[usage] fs:", 1, true), text)
end)

-- Editing a configuration file must not publish it to other accounts or drop what Windows stores beside it.
--@param none Uses one file with a restricted access list, two attributes and a named stream.
--@return nil No return value.
--@effect Changes only the disposable file with icacls and attrib.
--@error Rejects inherited permissions, lost attributes or a lost stream after either file tool.
test("edited file keeps permissions, attributes and streams", function()
    -- FAT has neither permissions nor streams.
    if native.fs_drive_info(folder:sub(1, 3)).format ~= "NTFS" then return end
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
        equal(verdict, "allow")
        equal(options.effort, "low")
        assert(options.max_tokens >= 2048 and limits.max_bytes >= 512 * 1024)
        -- A verdict cut off while the model was thinking is asked for again. It is no fault of the service, and after
        -- three such replies the user decides.
        for cuts, expected in pairs({ [0] = "deny", [1] = "deny", [2] = "deny", [3] = "manual" }) do
            local asked = 0
            -- Cut the first replies off, once without any text and once in the middle of a sentence.
            --@param none Counts the requests.
            --@return table|nil Verdict or the beginning of one.
            --@return string|nil Error of a reply without text.
            --@return nil No wait.
            --@return string|nil Kind of that error.
            model.complete = function()
                asked = asked + 1
                if asked > cuts then return { text = "DENY", tool_calls = {}, stop_reason = "end", usage = {} } end
                if asked == 2 then return { text = "ALLOW", tool_calls = {}, stop_reason = "max_tokens", usage = {} } end
                return nil, "The output limit was reached before any answer.", nil, "limit"
            end
            review.start(agent, request, report)
            sched.wait("review-test")
            equal(verdict, expected, cuts)
            equal(asked, math.min(cuts + 1, 3))
        end
    end)
    model.complete = original
    assert(ok, why)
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
