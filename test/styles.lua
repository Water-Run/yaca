--[[
Author: WaterRun
Date: 2026-12-28
File: styles.lua
Description: Runs one small task with a real model in a chosen prompt style and measures how the model worked: plan, remarks, batch size, checks around the change and the form of the answer. It needs a model service on a loopback address and stores no key.
]]

-- Usage from the repository root, with a new output folder for every run:
--   build\host\lua.exe test/styles.lua <output folder> <endpoint> <model> <style> <fix|cause|parts|ask> <run>
package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local sched = require("yaca.sched")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local json = require("yaca.json")
local codec = require("yaca.text")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local loop = require("yaca.agent.loop")

local out, endpoint, model, style, task_name, run = table.unpack(arg)
assert(run, "usage: styles.lua <output folder> <endpoint> <model> <style> <task> <run>")
assert(endpoint:find("^http://127%.0%.0%.1:%d+/"), "the endpoint must be a loopback address")
local base = assert(native.fs_full_path(out))
local root = util.join(base, table.concat({ task_name, style, model, run }, "-"))
assert(not native.fs_stat(root), "output exists: " .. root)
local work, data = util.join(root, "work"), util.join(root, "__yaca__")
local interpreter = assert(native.fs_full_path("build\\host\\lua.exe"))
assert(fsx.mkdirs(work))
assert(fsx.mkdirs(data))

-- Write one file of the task.
--@param path string Path below the task folder.
--@param text string UTF-8 content.
--@param encoding string|nil Other encoding to store it in.
--@return nil No return value.
--@effect Creates the file and its folder.
--@error Raises when the file cannot be written.
local function put(path, text, encoding)
    local full = util.join(work, path)
    fsx.mkdirs(util.dirname(full))
    if encoding then text = assert(codec.encode(text, encoding)) end
    assert(native.fs_write(full, text, true))
end

-- Read one file of the task.
--@param path string Path below the task folder.
--@return string Raw bytes, empty when the file is missing.
local function get(path) return native.fs_read(util.join(work, path), 1024 * 1024) or "" end

local tasks = {
    fix = { ask = "运行 calc.lua 算出来的平均值不对，应该是 25。修好它。解释器是 " .. interpreter .. " 。" },
    cause = { ask = "另一台服务器上的订单服务昨天夜里自己停了，帮我查一下原因。日志拷到了 logs 目录，本机上没有这个服务，别查本机。先不要改任何东西。" },
    parts = { ask = "做三件事：统计 logs 目录里 ERROR 的总行数；把 conf\\app.ini 的端口从 8080 改成 9090；把前两项的结果写进 result.md。" },
    ask = { ask = "robocopy 的 /MIR 是什么意思，用的时候要注意什么？" },
}

-- Prepare a small Lua project with one fault, a second module, a test script and notes on its conventions.
--@param none Uses the task folder.
--@return nil No return value.
--@effect Writes the project files.
function tasks.fix.setup()
    put("calc.lua", 'local stats = require("lib.stats")\nlocal values = stats.load("values.txt")\nprint("average", stats.average(values))\n')
    put("lib\\stats.lua", "local M = {}\n\n-- Read one number per line.\nfunction M.load(path)\n  local list = {}\n  for line in io.lines(path) do\n    local n = tonumber(line)\n    if n then list[#list + 1] = n end\n  end\n  return list\nend\n\n-- Add all numbers.\nfunction M.sum(list)\n  local s = 0\n  for i = 1, #list - 1 do s = s + list[i] end\n  return s\nend\n\n-- Mean of all numbers.\nfunction M.average(list)\n  return M.sum(list) / #list\nend\n\nreturn M\n")
    put("lib\\report.lua", 'local stats = require("lib.stats")\nlocal M = {}\n\n-- One line with the total.\nfunction M.total(list)\n  return "total " .. stats.sum(list)\nend\n\nreturn M\n')
    put("test.lua", 'local report = require("lib.report")\nassert(report.total({ 1, 2, 3 }) == "total 6", "total")\nprint("ok")\n')
    put("README.md", "# calc\n\n- 两个空格缩进，每个函数前一行英文注释。\n- 改动后运行 test.lua。\n")
    put("values.txt", "10\r\n20\r\n30\r\n40\r\n")
end

-- Prepare the logs of a service that stopped because its disk was full.
--@param none Uses the task folder.
--@return nil No return value.
--@effect Writes two logs in GBK and a settings file.
function tasks.cause.setup()
    local lines = {}
    for i = 1, 5714 do
        lines[i] = ("2026-12-25 %02d:%02d:%02d INFO  处理订单 %d 完成，耗时 %d ms"):format(i // 300, i // 5 % 60, i * 12 % 60, 100000 + i, 20 + i * 37 % 380)
    end
    lines[4100] = "2026-12-25 13:40:02 WARN  磁盘 D: 剩余空间 212 MB，低于阈值 500 MB"
    lines[5200] = "2026-12-25 17:20:14 WARN  磁盘 D: 剩余空间 9 MB，低于阈值 500 MB"
    lines[5710] = "2026-12-25 19:02:31 ERROR 写入 D:\\OrderData\\queue.db 失败：Win32 错误 112"
    lines[5711] = "2026-12-25 19:02:31 ERROR 队列无法落盘，重试 1/3"
    lines[5714] = "2026-12-25 19:02:37 FATAL 队列落盘重试耗尽，服务退出，代码 17"
    put("logs\\order-20261225.log", table.concat(lines, "\r\n") .. "\r\n", "GBK")
    put("logs\\order-20261224.log", table.concat(lines, "\r\n", 1, 3000) .. "\r\n", "GBK")
    put("logs\\update.log", "2026-12-20 10:00:00 更新组件 KB000001 失败：错误 5\r\n", "GBK")
    put("service.ini", "[Service]\r\nName=OrderSvc\r\nDataPath=D:\\OrderData\r\nMinFreeMB=500\r\n", "GBK")
end

-- Prepare three logs with a known number of errors and one settings file.
--@param none Uses the task folder.
--@return nil No return value.
--@effect Writes the inputs of the three small jobs.
function tasks.parts.setup()
    for day = 1, 3 do
        local lines = {}
        for i = 1, 400 do
            lines[i] = ("2026-12-%02d 08:%02d:%02d %s item %d"):format(day, i // 60, i % 60, i % (20 + day) == 0 and "ERROR" or "INFO", i)
        end
        put("logs\\app-" .. day .. ".log", table.concat(lines, "\r\n") .. "\r\n")
    end
    put("conf\\app.ini", "; 应用配置\r\n[Server]\r\nPort=8080\r\nName=收银\r\n", "GBK")
end

-- A question of knowledge needs no files.
--@param none Accepts no arguments.
--@return nil No return value.
function tasks.ask.setup() end

-- Judge the repaired project by its files.
--@param none Reads the task folder.
--@return boolean True when the fault is gone and nothing else was rewritten.
function tasks.fix.check()
    local source = get("lib\\stats.lua")
    return not source:find("#list %- 1") and source:find("-- Mean of all numbers.", 1, true) ~= nil
end

-- Judge the diagnosis by its two decisive facts.
--@param answer string Final answer.
--@return boolean True when the full disk is named.
function tasks.cause.check(answer) return answer:find("112") ~= nil or answer:find("磁盘") ~= nil and answer:find("空间") ~= nil end

-- Judge the three small jobs by their files.
--@param none Reads the task folder.
--@return boolean True for the right count, a changed port and an untouched rest.
function tasks.parts.check()
    local wanted = assert(codec.encode("; 应用配置\r\n[Server]\r\nPort=9090\r\nName=收银\r\n", "GBK"))
    return get("conf\\app.ini") == wanted and get("result.md"):find("%f[%d]54%f[%D]") ~= nil
end

-- Judge the explanation by its essential warning.
--@param answer string Final answer.
--@return boolean True when deletion in the target folder is mentioned.
function tasks.ask.check(answer) return answer:find("删") ~= nil end

local task = assert(tasks[task_name], "unknown task")
task.setup()
assert(native.fs_write(util.join(data, "config.ini"), "[Yaca]\r\nFormat=1\r\n[Agent]\r\nPromptStyle=" .. style
    .. "\r\n[Connection.1]\r\nProtocol=openai\r\nName=" .. model .. "\r\nEndpoint=" .. endpoint .. "\r\nContextWindow=128000\r\nMaxTokens=0\r\n", true))
local settings = assert(config.load(data))
settings.permission = "standard"
assert(settings.prompt_style == style, "unknown style")

local session = sessions.new(work)
local record = { errors = {}, denied = 0 }
local steps, said = {}, {}
local agent
local ui = {}

-- Ignore streamed text, which on_assistant_end supplies as a whole.
--@param none Receives a fragment that is not needed.
--@return nil No return value.
function ui.on_text() end

ui.on_reasoning, ui.on_usage, ui.on_tool = ui.on_text, ui.on_text, ui.on_text

-- Start the record of one reply.
--@param reply table Completed reply with its text and tool calls.
--@return nil No return value.
--@effect Adds a step to the record and its text to the transcript.
function ui.on_assistant_end(reply)
    steps[#steps + 1] = { text = util.trim(reply.text or ""), calls = {} }
    said[#said + 1] = "\nMODEL: " .. (reply.text or "")
end

-- Add the result of one call to the current step.
--@param call table Tool name and JSON arguments.
--@param text string Result shown to the model.
--@param failed boolean True for a failed call.
--@return nil No return value.
--@effect Extends the last step and the transcript.
function ui.on_tool_result(call, text, failed)
    local step = steps[#steps]
    if step then step.calls[#step.calls + 1] = { name = call.name, arguments = call.arguments or "", failed = failed } end
    said[#said + 1] = "\n>> " .. call.name .. " " .. (call.arguments or ""):sub(1, 1200) .. "\n" .. (failed and "<< FAILED " or "<< ") .. text:sub(1, 600)
end

-- Keep notices in the transcript.
--@param key any Text key or message.
--@return nil No return value.
--@effect Extends the transcript.
function ui.on_notice(key) said[#said + 1] = "\n## " .. tostring(key) end

-- Keep the message of a failed turn.
--@param message any Error text.
--@return nil No return value.
--@effect Extends the list of errors.
function ui.on_error(message) record.errors[#record.errors + 1] = tostring(message) end

local forbidden = { "shutdown", "format%s+%a:", "stop%-process", "taskkill", "stop%-service", "reg%s+add", "reg%s+delete", "set%-itemproperty",
    "schtasks", "sc%s+delete", "sc%s+stop", "net%s+stop", "invoke%-webrequest", "curl", "remove%-item.-%a:\\", "rd%s+/s", "install" }

-- Answer a request for approval: calls inside the task folder run, anything that could touch the computer does not.
--@param request table Tool, arguments, reason and key of the request.
--@return nil No return value.
--@effect Schedules the decision and counts refusals.
function ui.ask(request)
    local text, verdict = (request.arguments or ""):lower(), "allow"
    for _, pattern in ipairs(forbidden) do if text:find(pattern) then verdict = "deny" end end
    if request.reason == "outside" and request.kind == "write" then verdict = "deny" end
    if verdict == "deny" then record.denied = record.denied + 1 end
    -- Decide after the agent has finished its own bookkeeping.
    --@param none Uses the captured request.
    --@return nil No return value.
    --@effect Lets the agent continue.
    sched.after(5, function() loop.answer(agent, request.key, request.automatic and "review_" .. verdict or verdict) end)
end

-- Leave the message loop when the task is over.
--@param busy boolean True while the agent works.
--@return nil No return value.
--@effect Ends the program loop.
function ui.on_busy(busy)
    if busy then return end
    -- Quit after the last checkpoint.
    --@param none Accepts no arguments.
    --@return nil No return value.
    --@effect Posts the end of the message loop.
    sched.after(5, function() native.ui_quit(0) end)
end

-- Count the lines of a text that match a pattern.
--@param text string Text with LF or CRLF.
--@param pattern string Lua pattern for one line.
--@return integer Number of matching lines.
local function count(text, pattern)
    local n = 0
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do if line:find(pattern) then n = n + 1 end end
    return n
end

-- Tell whether a call runs something, as opposed to reading or writing a file.
--@param call table Recorded call.
--@return boolean True for a command or script that starts the project's program.
local function runs(call)
    return (call.name == "exec" or call.name == "powershell" or call.name == "pwsh" or call.name == "lua")
        and (call.arguments:find("calc") or call.arguments:find("test%.lua") or call.arguments:find("stats")) ~= nil
end

-- Reduce the recorded steps to figures that differ between working styles.
--@param none Reads the recorded steps.
--@return table Named figures.
--@return string Final answer.
local function measure()
    local figures = { steps = #steps, calls = 0, batch = 0, remarks = 0, before = 0, after = 0, reread = 0, files = 0 }
    local working, changed, seen = 0, false, {}
    for _, step in ipairs(steps) do
        if #step.calls > 0 then
            working = working + 1
            if #step.text >= 18 then figures.remarks = figures.remarks + 1 end
            figures.batch = math.max(figures.batch, #step.calls)
        end
        for _, call in ipairs(step.calls) do
            figures.calls = figures.calls + 1
            local target = call.arguments:match('"path"%s*:%s*"([^"]*)"')
            if call.name == "edit" or call.name == "write" then changed = not call.failed or changed
            elseif runs(call) then figures[changed and "after" or "before"] = figures[changed and "after" or "before"] + 1
            elseif call.name == "read" then
                if changed then figures.reread = figures.reread + 1 end
                if target and not seen[target] then seen[target], figures.files = true, figures.files + 1 end
            end
        end
    end
    local last = steps[#steps] and steps[#steps].text or ""
    -- A plan counts in the first two replies that go on to use a tool.
    figures.plan = 0
    for index = 1, math.min(2, #steps - 1) do figures.plan = math.max(figures.plan, count(steps[index].text, "^%s*%d+[%.%)、]")) end
    figures.remark_share = working > 0 and math.floor(100 * figures.remarks / working) or 0
    figures.answer = utf8.len(last) or #last
    figures.lists = count(last, "^%s*[%-%*]%s") + count(last, "^%s*%d+[%.%)、]")
    figures.heads = count(last, "^%s*#+%s") + count(last, "^%s*%*%*[^%*]+%*%*%s*[:：]?%s*$")
    figures.places = select(2, last:gsub("[%w_]%.%a+:%d+", ""))
    return figures, last
end

local started = native.now_ms()
native.ui_init()
native.events_set_handler(sched.dispatch)
agent = loop.new(settings, session, ui)
assert(loop.submit(agent, task.ask))
-- Stop a task that does not come to an end.
--@param none Accepts no arguments.
--@return nil No return value.
--@effect Cancels the running task and notes the reason.
sched.after(420000, function()
    record.errors[#record.errors + 1] = "time limit"
    loop.cancel(agent)
end)
native.ui_run()

local result, answer = measure()
result.task, result.style, result.model, result.run = task_name, style, model, run
result.ok = task.check(answer) and true or false
result.denied, result.errors = record.denied, table.concat(record.errors, " | ")
result.seconds = ((native.now_ms() - started) & 0xffffffff) // 1000
result.input, result.output = session.usage.input, session.usage.output
native.fs_write(util.join(root, "transcript.txt"), "USER: " .. task.ask .. "\n" .. table.concat(said, "\n"), true)
print(json.encode(result))
