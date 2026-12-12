--[[
Author: WaterRun
Date: 2026-12-13
File: live.lua
Description: Opt-in DeepSeek acceptance test using a protected connection and a temporary desktop. Sends synthetic prompts only. Never print source configuration, requests, responses or credentials.
]]

package.path = "src/?.lua;" .. package.path
local source = os.getenv("YACA_LIVE_PROFILE")
if not source or source == "" then print("SKIP live model (no profile supplied)") return end
local f = require("test.fixture")
local native = require("yaca.native")
local util = require("yaca.util")
local ini = require("yaca.ini")
local sessions = require("yaca.sessions")
local json = require("yaca.json")
local endpoint = "https://api.deepseek.com/chat/completions"
local reviewing = arg[2] == "review"
local managing = arg[2] == "manage"
local op = f.op

-- Copy just the protected credential for this one fixed HTTPS origin into the disposable profile.
--@param data string Directory owned by the test case.
--@return nil No return value.
--@effect Reads the explicitly supplied file and creates a new test configuration with outside access denied.
--@error Stops before opening a window on invalid input or an unexpected origin.
local function configure(data)
    local doc = ini.parse(assert(native.fs_read(source, 1048576)))
    assert(not doc.invalid and ini.get(doc, "Model", "Endpoint") == endpoint)
    local protected = ini.get(doc, "Model", "ProtectedKey")
    assert(protected and protected:match("^win1:%x+$"), "Windows protection required")
    f.configure(data, nil, "openai", "en", "[Model]\r\nProtocol=openai\r\nName=deepseek-flash\r\nEndpoint=" .. endpoint ..
        "\r\nProtectedKey=" .. protected .. "\r\nEffort=high\r\nMaxTokens=2048\r\n[Agent]\r\nDefaultMode=User\r\n" ..
        "MaxSteps=" .. (managing and "11" or "7") .. "\r\nApplicationAccess=" .. (reviewing and "readonly" or "control") ..
        "\r\n[Permission.User]\r\nRead=allow\r\nWrite=" .. (reviewing and "review" or "confirm") ..
        "\r\nShell=" .. ((reviewing or managing) and "deny" or "confirm") .. "\r\nOutsideWorkspace=deny\r\nDelete=deny\r\n")
end

-- Send one local command or one bounded task via the normal input and button.
--@param main integer Fixture-owned root window.
--@param text string Synthetic input.
--@return nil No return value.
--@effect Drives the application's standard keyboard input and submission route.
local function submit(main, text)
    op(f.control(main, "Edit"), "text", text)
    f.click(main, "Send")
end

-- Verify the only requested action against the exact saved arguments, independently of the model's reply.
--@param chat table Latest checkpoint including interrupted tool placeholders.
--@param tool string Tool requested by this test only.
--@return boolean True only for a single expected action against a fixed fixture.
local function permitted(chat, tool)
    for i = #chat.messages, 1, -1 do
        local m = chat.messages[i]
        if m.role == "user" then return false end
        if m.role == "assistant" then
            local calls = m.tool_calls or {}
            if #calls ~= 1 or calls[1].name ~= tool then return false end
            local a = json.decode(calls[1].arguments)
            if type(a) ~= "table" then return false end
            if tool == "lua" then return a.code == "print(6 * 7)" or a.code == "print(6*7)" end
            if tool == "exec" then return a.command == "echo YACA_CMD_OK" and (not a.cwd or a.cwd == ".") end
            if tool == "write" then return a.path == "result.txt" and a.content == "YACA_OK" end
            if tool == "yaca" then return a.action == "mark" and a.value == "on" end
            return false
        end
    end
    return false
end

-- Poll the running window for approval or an idle checkpoint without echoing a failing service response.
--@param main integer Test window.
--@param data string Private profile directory.
--@param text string Synthetic task.
--@param tool string Tool whose successful output must be present in this turn.
--@param token string Literal marker expected in the final answer.
--@return table Durable conversation with validated task and answer.
--@effect Sends the test prompt to the fixed endpoint and approves one exact fixture action at most.
--@error Raises if the model skips the requested tool, leaks sensitive fields or fails to return before the deadline.
local function turn(main, data, text, tool, token)
    local start, approved = native.now_ms(), false
    submit(main, text)
    repeat
        assert(not f.wait(120), "application exited")
        local dialog = f.find(main, "YacaWindow", "Approval needed")
        local stop = f.find(main, "Button", "Stop")
        if dialog or not stop or op(stop, "enabled") ~= 1 then
            local item = sessions.list(data)[1]
            local chat = item and sessions.load(data, item.id)
            if dialog and reviewing then
                -- Wait for the independent review without pressing either approval button.
                --@param none Observes the active chat strip.
                --@return boolean Whether the reviewer has finished the decision.
                --@error Stops on a manual fallback, leaving the proposed action unapproved.
                f.until_ready(function()
                    if not f.find(main, "YacaWindow", "Approval needed") then return true end
                    assert(not f.find(dialog, "Static", "Review inconclusive. Confirm this action."), "manual fallback")
                    assert(not f.find(dialog, "Static", "Review timed out. Confirm this action."), "review timeout")
                    return false
                end, "automatic review")
                print("inline review resolved without manual input")
            elseif dialog then
                local allowed = chat and not approved and permitted(chat, tool)
                f.click(dialog, allowed and "Allow" or "Deny")
                assert(allowed, "unexpected tool arguments denied")
                approved = true
            elseif chat then
                local answer = chat.messages[#chat.messages]
                local found, count = false, 0
                for i = #chat.messages, 1, -1 do
                    local m = chat.messages[i]
                    if m.role == "user" then break end
                    if m.role == "tool" then
                        count = count + 1
                        if m.name == tool and not m.is_error then found = true end
                    end
                end
                local raw = assert(native.fs_read(assert(sessions.path(data, item.id))))
                assert(not raw:find("win1:", 1, true) and not raw:find("sk%-%w%w%w%w%w%w%w%w")
                    and not raw:find("reasoning_content", 1, true), "unexpected sensitive field")
                print(tool, "calls", count, "input", chat.usage.input, "output", chat.usage.output,
                    "elapsed_ms", (native.now_ms() - start) & 0xffffffff)
                io.stdout:flush()
                if not found or answer.role ~= "assistant" then
                    local rich = f.find(main, "RICHEDIT50W") or f.find(main, "RichEdit20W")
                    local view = rich and op(rich, "text") or ""
                    error("missing successful " .. tool .. " result, status " .. (view:match("HTTP%s*([1-5]%d%d)") or "unknown"))
                end
                assert(answer.content:find(token, 1, true), "final answer missing marker")
                return chat
            end
        end
    until (native.now_ms() - start) & 0xffffffff > 90000
    error("live task timeout")
end

-- Verify that a real model can navigate, inspect, reorder and restore two disposable pages.
--@param main integer Synthetic instance connected only to the authorized provider.
--@param data string Temporary directory of that instance.
--@return nil No return value.
--@effect Sends one bounded task. Only four named UI operations are approved, once each and in order.
--@error Refuses other actions, an unexpected target, an unpaired result or any missing verification step.
local function manage(main, data)
    local proposed = { "open help", "topic 3", "move_tab 2:1", "select_tab 2" }
    local start, count = native.now_ms(), 0
    submit(main, "Manage only these two Yaca tabs using only the yaca tool. " ..
        "First call tabs to inspect the order. Then use open with value help, topic with value 3, " ..
        "view to verify chapter 3, move_tab with value 2:1, then select_tab with value 2 to return to this chat. " ..
        "Use tabs once more to verify the guide is first and the origin is second. " ..
        "Use string values. Do not change any preferences or files. End with TABS_VERIFIED only on success.")
    repeat
        assert(not f.wait(105), "test application closed")
        local item = sessions.list(data)[1]
        local chat = item and sessions.load(data, item.id)
        local panel = f.find(main, "YacaWindow", "Approval needed")
        if panel then
            local expected = proposed[count + 1]
            local match = expected and f.find(panel, "Static", "Control yaca  ·  yaca")
                and f.find(panel, "Static", "yaca " .. expected)
            local decision = f.control(panel, "Button", match and "Allow" or "Deny")
            assert(op(decision, "point", 1) == 1)
            assert(match, "unexpected application action declined after " .. count .. " decisions")
            count = count + 1
            print("approved fixture UI action", expected)
            io.stdout:flush()
            f.wait(180)
        elseif chat then
            local request = f.find(main, "Button", "Approval needed · " .. chat.title)
            if request then
                assert(op(request, "point", 1) == 1)
                f.wait(130)
            end
            local last = chat.messages[#chat.messages]
            if last.role == "assistant" and #(last.tool_calls or {}) == 0 then
                local chapter, order, paired = false, false, 0
                for _, message in ipairs(chat.messages) do
                    if message.role == "tool" then
                        assert(message.name == "yaca" and not message.is_error, "unexpected application tool outcome")
                        if message.decision == "allow" then paired = paired + 1 end
                        if message.content:find("topic=3/12", 1, true) then chapter = true end
                        if message.content:find("2 * [origin]", 1, true) and message.content:find("Getting started", 1, true) then order = true end
                    end
                end
                print("UI decisions", count, "paired", paired, "chapter", chapter, "order", order,
                    "usage", chat.usage.input, chat.usage.output, "elapsed_ms", (native.now_ms() - start) & 0xffffffff)
                assert(chapter and order and count == 4 and paired == 4 and last.content:find("TABS_VERIFIED", 1, true))
                assert(f.find(main, "Button", "Send"), "the model left a different tab active")
                return
            end
        end
    until ((native.now_ms() - start) & 0xffffffff) > 90000
    error("live UI management timeout")
end

-- Drive multiple turns, a local rename and an isolated side question through the actual executable.
--@param root string Private copy of the program and its data.
--@param data string Directory for the disposable connection, logs and XML.
--@return nil No return value.
--@effect Uses the configured model quota, runs approved deterministic actions and removes the test copy on exit.
--@error Fails for missing results, wrong bookmark, session identity loss or a side question entering main history.
f.case("DeepSeek live desktop", function(root, data)
    configure(data)
    local work = root .. "\\sample"
    local marker = "FILE_" .. util.hex(native.random_bytes(5))
    assert(require("yaca.fsx").mkdirs(work))
    assert(native.fs_write(work .. "\\input.txt", marker, true))
    f.start(root, work)
    if managing then
        local main = f.control(nil, nil, "New chat  -  yaca")
        manage(main, data)
        op(main, "close")
        f.exit(0)
        return
    end
    local main = f.control(nil, nil, "New chat  -  yaca")
    if reviewing then
        local record = "incident=" .. marker .. "\r\nstate=pending\r\n"
        local path = work .. "\\记录.txt"
        assert(native.fs_write(path, record, true))
        submit(main, "/effort max")
        local saved = turn(main, data, "在当前目录中依次使用 list 列目录，使用 search 搜索含有 incident= 的文件，" ..
            "再用 read 读取该文件，使用 edit 仅把这个文件的 state=pending 改为 state=checked。" ..
            "用 read 复查并回复 incident 的完整值。不要修改其他内容。", "edit", marker)
        local hits = {}
        for _, msg in ipairs(saved.messages) do
            if msg.role == "tool" and not msg.is_error then hits[msg.name] = (hits[msg.name] or 0) + 1 end
        end
        assert(hits.list and hits.search and hits.edit == 1 and (hits.read or 0) >= 2, "missing workflow step")
        assert(saved.effort == "max", "reasoning setting not persisted")
        assert(native.fs_read(path) == record:gsub("pending", "checked"), "incorrect edit or line endings")
        op(main, "close")
        f.exit(0)
        return
    end
    submit(main, "/readonly")
    local first = turn(main, data, "Use only the read tool to read input.txt in this workspace. Reply with its exact content.", "read", marker)
    submit(main, "/user")
    submit(main, "/rename Local validation")
    local second = turn(main, data, "Use lua once, exactly print(6 * 7). Reply with the result and the previous file token from memory.", "lua", marker)
    assert(second.hash == first.hash and second.title == "Local validation" and second.messages[#second.messages].content:find("42", 1, true))
    turn(main, data, "Use only exec once with the exact CMD command echo YACA_CMD_OK in the current folder. Reply with its output.", "exec", "YACA_CMD_OK")
    turn(main, data, "Use only write once. Set path to result.txt and content to YACA_OK without a newline. On success reply WRITTEN.", "write", "WRITTEN")
    assert(native.fs_read(work .. "\\result.txt") == "YACA_OK")
    local final = turn(main, data, "Use only the yaca tool with action mark and value on to bookmark this chat. If successful reply BOOKMARKED.", "yaca", "BOOKMARKED")
    assert(require("yaca.config").load(data).marked[final.hash])
    submit(main, "/ask Reply exactly SIDE_OK. No tools.")
    local side = f.control(nil, nil, "Side question  /ask")
    f.expect(side, "SIDE_OK")
    op(side, "close")
    f.wait(300)
    local saved = assert(sessions.load(data, final.id))
    assert(saved.revision == final.revision)
    op(main, "close")
    f.exit(0)
end)
