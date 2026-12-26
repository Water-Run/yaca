--[[
Author: WaterRun
Date: 2026-12-26
File: selftest.lua
Description: Built-in checks used to verify a build on a target machine without a person at the screen: renders the windows into BMP files, performs an HTTPS request, and exercises the tools against a scratch folder. Each writes a plain-text report.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local sched = require("yaca.sched")
local http = require("yaca.http")
local kit = require("yaca.ui.kit")
local window = require("yaca.ui.window")
local approval = require("yaca.ui.approval")
local t = require("yaca.i18n").t
local tools = require("yaca.agent.tools")
local prompt = require("yaca.agent.prompt")

local M = {}

local SAMPLE = [[## 磁盘使用情况
当前目录里有两个文件夹占用空间较多：
- `build`：6.2 GB，主要是编译生成的文件。
- `logs`：3.1 GB，包含按日期保存的运行日志。

可以先按大小查看日志，再决定要保留哪些文件。

```bat
dir logs /o-s
```
> No files were changed.]]

-- Finish a self-test after attempting to save its report.
--@param path string Report path.
--@param lines table Ordered report lines.
--@param code integer Exit code for the tested operation.
--@return nil No return value.
--@effect Writes the report and quits the message loop with code 1 if writing failed.
local function finish_report(path, lines, code)
    local written = native.fs_write(path, table.concat(lines, "\r\n") .. "\r\n")
    native.ui_quit(written and code or 1)
end

-- Wait for a number of milliseconds inside a scheduled coroutine.
--@param milliseconds integer Delay.
--@return nil No return value.
--@effect Yields until a native timer fires.
local function pause(milliseconds)
    local key = "selftest-pause:" .. native.now_ms()
    -- Wake the paused self-test coroutine.
    --@param none No arguments.
    --@return nil No return value.
    sched.after(milliseconds, function()
        sched.wake(key)
    end)
    sched.wait(key)
end

-- Ignore a dialog result during the self-test.
--@param ... any Dialog callback arguments (unused).
--@return nil No return value.
local function ignore(...)
end

-- Render the main window and dialogs into BMP files.
--@param app_module table yaca.app module.
--@param directory string Output folder for images and report.txt.
--@return integer Zero when all captures and a nonempty transcript were recorded, otherwise one.
--@effect Creates windows, writes files and runs the message loop.
function M.ui(app_module, directory)
    directory = util.canonical(native.fs_full_path(directory))
    require("yaca.fsx").mkdirs(directory)
    local report = { "yaca " .. app_module.VERSION .. " ui self-test" }
    report[#report + 1] = native.lua_release
    local app = app_module.start({ "--selftest" })
    if not app then return 1 end
    local view = app.tabs.active.chat.window
    local info = native.ui_init()
    report[#report + 1] = string.format("dpi=%d ui_font=%s mono_font=%s rich=%s font_px=%d",
        info.dpi, info.ui_font, info.mono_font, info.rich_class, info.font_px)
    report[#report + 1] = "system=" .. prompt.system_line()
    -- Capture one window or fail the scheduled script with the image name and OS error.
    --@param handle integer Native window handle id.
    --@param filename string BMP file name within the self-test directory.
    --@return nil No return value.
    --@effect Records the BMP and explicitly identifies any RichEdit print pass added to a blank capture.
    --@error Raises when capture or writing fails.
    local function capture(handle, filename)
        local ok, result = native.ui_capture(handle, util.join(directory, filename))
        if not ok then error(filename .. ": " .. tostring(result)) end
        local method = result > 0 and (" (RichEdit EM_FORMATRANGE passes: " .. result .. ")") or ""
        report[#report + 1] = filename .. " ok" .. method
    end
    -- Test the application-painted progress line even on hosts without cross-process desktop capture.
    --@param panel table Active synthetic approval and progress callback.
    --@param seconds integer Whole seconds remaining of this fifteen-second sample.
    --@return integer Number of foreground pixels in the second row.
    --@effect Renders and rereads the native 24-bit bottom-up BMP of this child only.
    --@error Fails for an unreadable frame, a blank indicator or the wrong fractional length.
    local function measure(panel, seconds)
        local filename = "review-" .. seconds .. ".bmp"
        panel.progress("checking", seconds, seconds * 1000 // 15)
        capture(panel.id, filename)
        local image = assert(native.fs_read(util.join(directory, filename)))
        local w, h = string.unpack("<I4I4", image, 19)
        local row = 55 + (h - 2) * ((w * 3 + 3) & ~3)
        local ink, active = image:sub(row + 9, row + 11), 0
        for x = 1, w - 2 do
            local pixel = row + x * 3
            if image:sub(pixel, pixel + 2) == ink then active = active + 1 end
        end
        assert(math.abs(active - w * seconds / 15) < 5, "bad approval meter " .. active .. " of " .. w)
        return active
    end
    -- Fill the transcript, capture each window, then quit.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Writes captures of the main view, dialogs and side question with one report.
    --@error Raises if capture fails or the transcript has no characters.
    local function script()
        local issues, seen = {}, {}
        -- Collect controls whose caption, wrapped label or position does not fit at the current size.
        --@param where string Page and window size being checked.
        --@return nil No return value.
        --@effect Adds each new defect to the report list.
        local function audit(where)
            for _, item in ipairs(native.ui_audit(app.root)) do
                local key = where:match("^[^@]*") .. "|" .. item.kind .. "|" .. item.text
                if not seen[key] then
                    seen[key] = true
                    issues[#issues + 1] = where .. ": " .. item.kind .. " '" .. item.text .. "' in " .. item.owner
                end
            end
        end
        pause(1400)
        capture(view.window, "welcome.bmp")
        audit("welcome")
        window.truncate(view, 0)
        local now = os.time()
        window.set_context(view, { title = "检查磁盘空间", workspace = app.tabs.active.chat.session.workspace,
            messages = { { role = "user", at = now - 7 } }, created = now - 7, finished = now, elapsed = 7000,
            state = "done", metrics = { ttft = 840, generation = 6100, output = 300 } }, false, true)
        view.welcome = false
        local tabs = require("yaca.ui.tabs")
        local menu = window.MENU
        tabs.caption(app.tabs.active, "检查磁盘空间", "chat")
        window.user_message(view, "请检查当前目录，看看哪些文件夹占用的空间最多。")
        window.begin_reply(view)
        window.stream_delta(view, "reasoning", "先列出工作目录，再查看日志文件夹的大小。")
        window.stream_delta(view, "text", "先看一下目录结构。")
        local calls = {
            { id = "call_1", name = "list", arguments = '{"path":"."}' },
            { id = "call_2", name = "exec", arguments = '{"command":"dir logs /s /-c"}' },
            { id = "call_3", name = "read", arguments = '{"path":"logs/missing.log"}' },
            { id = "call_4", name = "delete", arguments = '{"path":"logs/2026-11.log"}' },
        }
        window.end_reply(view, "先看一下目录结构。", { at = now - 6, tool_calls = calls })
        local results = {
            { "build\\    6.2 GB\nlogs\\     3.1 GB", false, nil, 240 },
            { " Directory of C:\\Users\\Admin\\logs\n2026-11.log   1,204,331,008\n2026-12.log   1,938,112,512\n"
                .. "               2 File(s)  3,142,443,520 bytes\n[exit code 0]", false, "allow", 1830 },
            { "File not found: logs/missing.log", true, nil, 12 },
            { "The user denied this action. Do not retry it; ask or choose another way.", true, "deny", nil },
        }
        for i, call in ipairs(calls) do
            local row = results[i]
            window.tool_line(view, call, row[3] == "deny" and "denied" or "running", row[3])
            window.tool_result(view, call, row[1], row[2], row[3], { at = now - 5, elapsed = row[4] })
        end
        window.begin_reply(view)
        window.stream_delta(view, "text", SAMPLE)
        window.end_reply(view, SAMPLE)
        window.set_status(view, t("ready"), "gpt-test", t("tokens", "1.2k", "300"), false)
        pause(1200)
        capture(view.window, "main.bmp")
        audit("main")
        -- Visit one shell document using the same action as the user.
        --@param command integer Shell menu id.
        --@param filename string Output bitmap.
        --@return nil No return value.
        --@effect Opens and captures an embedded page, then closes it.
        --@error Raises on missing pages, guide chapters, unreadable article text or missing image resources.
        local function page(command, filename)
            app.menu(command)
            pause(320)
            assert(not app.tabs.active.chat and app.tabs.active.body, "expected an embedded document")
            if command == menu.help then
                if not app.tabs.active.illustrated then capture(app.root, "guide-error.bmp") end
                assert(app.tabs.active.illustrated, "missing guide picture")
                local check = kit.create("button", app.tabs.active.body)
                native.ui_show(check, false)
                for _, base in ipairs({ 400, 500 }) do
                    local books = require("yaca.ui.help").books(native.ui_manual(base == 400), base == 400 and "zh" or "en")
                    local chapters = books[1]
                    local count = 0
                    for _, chapter in ipairs(chapters) do count = count + #chapter.figures end
                    assert(#chapters == 13 and #books[2] == #require("yaca.ui.handbook").ORDER and count == 20,
                        "incomplete embedded manual")
                    for _, group in ipairs(books) do
                        for _, item in ipairs(group) do
                            local parts, problem = require("yaca.ui.markdown").render(item.body, true, nil, true)
                            assert(not problem and #parts > 0, item.title)
                        end
                    end
                    report[#report + 1] = "guide chapters " .. #chapters .. " + " .. #books[2]
                    for i = 1, count do
                        assert(native.ui_picture(check, base + i), "missing illustration " .. (base + i))
                    end
                end
                report[#report + 1] = "both guides: all 40 pictures decoded"
            end
            capture(app.root, filename)
            audit(filename)
            app.menu(menu.close_tab)
        end
        page(menu.options, "options.bmp")
        page(menu.modes, "modes.bmp")
        page(menu.priorities, "priorities.bmp")
        page(menu.shells, "shells.bmp")
        page(menu.about, "about.bmp")
        page(menu.connections, "connections.bmp")
        local panel = assert(approval.show(view, {
            kind = "exec", reason = "exec", tool = "exec", workspace = "C:\\Users\\Admin",
            description = "dir logs /o-s\n\n(in C:\\Users\\Admin)",
        }, ignore, ignore))
        local early = measure(panel, 12)
        local later = measure(panel, 9)
        assert(later < early)
        report[#report + 1] = "review line pixels " .. early .. " -> " .. later
        pause(900)
        capture(view.window, "approval.bmp")
        panel.close()
        page(menu.open, "history.bmp")
        page(menu.help, "guide.bmp")
        page(menu.shortcuts, "shortcuts.bmp")
        page(menu.storage, "storage.bmp")
        page(menu.marked, "marked.bmp")
        page(menu.workspace, "workspace.bmp")
        page(menu.add_workspace, "add-workspace.bmp")
        page(menu.appearance, "appearance.bmp")
        page(menu.updates, "updates.bmp")
        page(menu.permissions, "permissions.bmp")
        page(menu.prompts, "prompts.bmp")
        page(menu.editor, "viewer.bmp")
        page(menu.sounds, "sounds.bmp")
        page(menu.lua, "lua.bmp")
        page(menu.credits, "credits.bmp")
        page(menu.notices, "notices.bmp")
        -- Repeat the settings pages on the small screens such hardware commonly had.
        for _, size in ipairs({ { 1024, 768 }, { 800, 600 } }) do
            native.ui_move(app.root, 0, 0, size[1], size[2], true)
            pause(250)
            for _, key in ipairs({ "options", "connections", "modes", "prompts", "appearance", "sounds", "priorities",
                "shells", "lua", "storage", "editor", "help", "workspace", "about" }) do
                app.menu(menu[key])
                pause(260)
                audit(key .. "@" .. size[1] .. "x" .. size[2])
                app.menu(menu.close_tab)
            end
        end
        report[#report + 1] = "layout issues " .. #issues
        for _, line in ipairs(issues) do report[#report + 1] = "layout " .. line end
        local sample = SAMPLE .. "\n\n**Bold** · *italic* · ~~done~~ · ==review==\n\n"
            .. "| Tool | Result |\n|:---|---:|\n| read | OK |\n\n"
            .. "```log\n08:30:00 INFO Connected\n08:30:01 WARN Slow\n08:30:03 ERROR Failed\n08:30:04 PASS Retried\n```"
        local doc = tabs.add(app.tabs, "demo", "diagnostics.md", "folder")
        tabs.select(doc)
        local _, close = require("yaca.ui.reader").show(doc, "diagnostics.md", sample)
        pause(450)
        capture(app.root, "markdown.bmp")
        close()
        local question = require("yaca.ui.question")
        local chat = app.tabs.active.chat
        question.open(chat, "")
        pause(300)
        capture(chat.question.dialog, "btw.bmp")
        question.close(chat)
        local length = native.ui_rich_length(view.transcript)
        report[#report + 1] = "transcript_chars=" .. length
        assert(length > 0, "empty transcript")
        assert(#issues == 0, #issues .. " layout issues; see the layout lines above")
        report[#report + 1] = "result=PASS"
        finish_report(util.join(directory, "report.txt"), report, 0)
    end
    -- Record a failure in the report and quit with an error code.
    --@param message string Error with traceback.
    --@return nil No return value.
    local function failed(message)
        report[#report + 1] = "result=FAIL " .. message
        finish_report(util.join(directory, "report.txt"), report, 1)
    end
    sched.spawn(script, failed)
    return native.ui_run()
end

-- Fetch a URL over the built-in HTTPS client and report the outcome.
--@param url string Address to fetch.
--@param report_path string Report file path.
--@param proxy string|nil Optional HTTP proxy.
--@return integer Zero when an HTTP response arrived and its report was saved, otherwise one.
--@effect Opens a network connection and writes the report.
function M.net(url, report_path, proxy)
    native.ui_init()
    -- Route native events to the scheduler.
    --@param event table Native event.
    --@return nil No return value.
    native.events_set_handler(function(event)
        sched.dispatch(event)
    end)
    -- Perform the request and quit the loop.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Fetches the test URL, writes its HTTP result and quits the loop.
    local function script()
        local started = native.now_ms()
        local response, err = http.request({ url = url, method = "GET", timeout_ms = 30000, proxy = http.parse_proxy(proxy) })
        local elapsed = (native.now_ms() - started) & 0xffffffff
        local lines = { "yaca net self-test", "url=" .. url, "elapsed_ms=" .. elapsed }
        if response then
            lines[#lines + 1] = "status=" .. response.status
            lines[#lines + 1] = "body_bytes=" .. #response.body
            lines[#lines + 1] = "body_head=" .. util.truncate(response.body:gsub("%s+", " "), 200)
        else
            lines[#lines + 1] = "error=" .. tostring(err)
        end
        finish_report(report_path, lines, response and 0 or 1)
    end
    -- Record an unexpected failure.
    --@param message string Error with traceback.
    --@return nil No return value.
    local function failed(message)
        finish_report(report_path, { "yaca net self-test", "error=" .. message }, 1)
    end
    sched.spawn(script, failed)
    return native.ui_run()
end

-- Run one complete agent turn against a model endpoint, approving every request automatically.
--@param endpoint string Model endpoint URL (usually a local test server).
--@param protocol string "openai" or "anthropic".
--@param directory string Scratch workspace and data folder.
--@param report_path string Report file path.
--@return integer Exit code: 0 when the turn finished with tool use and a final answer.
--@effect Sends requests to the endpoint, runs approved tools in the scratch folder and writes the report.
--@error Setup errors propagate to the entry point before the agent loop starts.
function M.agent(endpoint, protocol, directory, report_path)
    local loop = require("yaca.agent.loop")
    local sessions = require("yaca.sessions")
    native.ui_init()
    -- Route native events to the scheduler.
    --@param event table Native event.
    --@return nil No return value.
    native.events_set_handler(function(event)
        sched.dispatch(event)
    end)
    directory = util.canonical(native.fs_full_path(directory))
    require("yaca.fsx").mkdirs(util.join(directory, "data\\CONTEXT"))
    local settings = {
        protocol = protocol, endpoint = endpoint, model = "mock", api_key = "test", max_tokens = 0,
        context_window = 128000, permission = "standard", max_steps = 8, proxy = "", timeout = 30,
        data_dir = util.join(directory, "data"), language = "en",
    }
    local lines = { "yaca agent self-test", "protocol=" .. protocol }
    local counts = { text = 0, tools = 0, asks = 0, errors = 0 }
    local agent
    -- Append one line to the report.
    --@param line string Report line.
    --@return nil No return value.
    local function log(line)
        lines[#lines + 1] = line
    end
    local ui = {
        -- Count streamed text.
        --@param text string Delta.
        --@return nil No return value.
        on_text = function(text) counts.text = counts.text + #text end,
        -- Ignore reasoning text.
        --@param text string Delta.
        --@return nil No return value.
        on_reasoning = function(text) end,
        -- Record the final reply.
        --@param reply table Final reply.
        --@return nil No return value.
        on_assistant_end = function(reply) log("reply stop=" .. reply.stop_reason .. " text=" .. util.truncate(reply.text, 80)) end,
        -- Record a tool call in the report.
        --@param call table Tool call.
        --@param description string Human description.
        --@param state string Call state.
        --@return nil No return value.
        on_tool = function(call, description, state)
            log("tool " .. call.name .. " " .. state)
        end,
        -- Record a tool result.
        --@param call table Tool call.
        --@param text string Result text.
        --@param failed boolean True when the call failed.
        --@return nil No return value.
        on_tool_result = function(call, text, failed)
            if failed then counts.errors = counts.errors + 1
            else counts.tools = counts.tools + 1 end
            log("result " .. call.name .. (failed and " FAILED " or " ok ") .. util.truncate(text:gsub("%s+", " "), 80))
        end,
        -- Record a notice.
        --@param text string Notice.
        --@return nil No return value.
        on_notice = function(text) log("notice " .. text) end,
        -- Record that a failed request is repeated.
        --@param seconds integer|nil Wait before the attempt, or nil when it starts.
        --@param attempt integer Number of the attempt.
        --@return nil No return value.
        on_retry = function(seconds, attempt) if seconds then log("notice retrying " .. attempt) end end,
        -- Record an error.
        --@param text string Error message.
        --@return nil No return value.
        on_error = function(text)
            counts.errors = counts.errors + 1
            log("error " .. tostring(text))
        end,
        -- Finish the self-test when the turn ends.
        --@param busy boolean True while the turn runs.
        --@return nil No return value.
        on_busy = function(busy)
            if busy then return end
            local messages = agent.session.messages
            local last = messages[#messages]
            local pass = counts.errors == 0 and counts.tools >= 2 and counts.asks >= 1 and counts.text > 0
                and last and last.role == "assistant" and #(last.tool_calls or {}) == 0 and last.content ~= ""
            log(string.format("messages=%d text_bytes=%d tools=%d approvals=%d", #agent.session.messages, counts.text, counts.tools, counts.asks))
            log(pass and "result=PASS" or "result=FAIL")
            finish_report(report_path, lines, pass and 0 or 1)
        end,
        -- Record usage updates.
        --@param session table Session.
        --@return nil No return value.
        on_usage = function(session) end,
        -- Approve every request on the next loop iteration.
        --@param request table Approval request.
        --@return nil No return value.
        ask = function(request)
            counts.asks = counts.asks + 1
            log("ask " .. request.kind .. " " .. request.reason)
            -- Deliver the approval after the turn has started waiting.
            --@param none No arguments.
            --@return nil No return value.
            sched.after(10, function()
                loop.answer(agent, request.key, "allow")
            end)
        end,
    }
    agent = loop.new(settings, sessions.new(directory), ui)
    loop.submit(agent, "List the folder and run a command.")
    return native.ui_run()
end

-- Exercise every tool against a scratch folder and report each result.
--@param directory string Scratch folder (created; files inside are overwritten).
--@param report_path string Report file path.
--@return integer Exit code: 0 when every check passed.
--@effect Writes files, starts cmd.exe and writes the report.
function M.core(directory, report_path)
    native.ui_init()
    -- Route native events to the scheduler.
    --@param event table Native event.
    --@return nil No return value.
    native.events_set_handler(function(event)
        sched.dispatch(event)
    end)
    directory = util.canonical(native.fs_full_path(directory))
    require("yaca.fsx").mkdirs(directory)
    local lines, failures = { "yaca core self-test", "system=" .. prompt.system_line() }, 0
    local context = {
        workspace = directory,
        -- Report that the self-test is never cancelled.
        --@param none No arguments.
        --@return boolean Always false.
        cancelled = function()
            return false
        end,
        -- Ignore process cancel registration.
        --@param fn function|nil Stop function (unused).
        --@return nil No return value.
        set_canceller = function(fn)
        end,
    }
    -- Run one tool and check its output.
    --@param name string Tool name.
    --@param args table Tool arguments.
    --@param expect string Plain text that must appear in the result.
    --@param should_fail boolean|nil True when the tool is expected to report a failure.
    --@return nil No return value.
    --@effect Runs the named tool in the scratch workspace and records its result.
    local function check(name, args, expect, should_fail)
        local ok, text, failed = pcall(tools[name].run, context, args)
        local pass = ok and (not failed) == (not should_fail) and tostring(text):find(expect, 1, true) ~= nil
        if not pass then failures = failures + 1 end
        lines[#lines + 1] = string.format("%s %s: %s", pass and "PASS" or "FAIL", name, util.truncate(tostring(text):gsub("%s+", " "), 160))
    end
    -- Run every check and quit the loop.
    --@param none No arguments.
    --@return nil No return value.
    local function script()
        check("write", { path = "测试\\hello.txt", content = "line one\nline two 中文\n" }, "Wrote")
        check("read", { path = "测试\\hello.txt" }, "line two 中文")
        check("edit", { path = "测试\\hello.txt", old = "line one", new = "line 1" }, "Edited")
        check("search", { query = "LINE 1" }, "hello.txt:1")
        check("search", { query = "*.txt", mode = "name" }, "hello.txt")
        check("list", { depth = 2 }, "hello.txt")
        check("rename", { from = "测试\\hello.txt", to = "测试\\renamed.txt" }, "Renamed")
        check("exec", { command = "ver & echo 中文输出 & cd" }, "exit code 0")
        check("exec", { command = "type 测试\\renamed.txt" }, "line 1")
        check("exec", { command = "ping -n 30 127.0.0.1", timeout = 2 }, "time limit", true)
        check("lua", { code = "assert(fs.read('测试/renamed.txt'):find('line 1', 1, true)) "
            .. "local s = 0 for i = 1, 100 do s = s + i end return s" }, "5050")
        check("delete", { path = "测试\\renamed.txt" }, "Deleted")
        lines[#lines + 1] = failures == 0 and "result=PASS" or ("result=FAIL " .. failures)
        finish_report(report_path, lines, failures == 0 and 0 or 1)
    end
    -- Record an unexpected failure.
    --@param message string Error with traceback.
    --@return nil No return value.
    local function failed(message)
        lines[#lines + 1] = "result=FAIL " .. message
        finish_report(report_path, lines, 1)
    end
    sched.spawn(script, failed)
    return native.ui_run()
end

return M
