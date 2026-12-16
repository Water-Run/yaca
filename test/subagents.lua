--[[
Author: WaterRun
Date: 2026-12-16
File: subagents.lua
Description: Drive a real parent, concurrent model streams, child approvals, permission revocation, stopping and archived records in a private loopback fixture.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local config = require("yaca.config")
local json = require("yaca.json")
local sessions = require("yaca.sessions")
local f = require("test.fixture")
local op = f.op
local protocol = arg[2] or "openai"

-- Look up an advertised tool in either protocol.
--@param body table Decoded model request.
--@param name string Tool name.
--@return boolean Whether the requested tool was advertised.
local function offers(body, name)
    for _, spec in ipairs(body.tools or {}) do
        if (spec["function"] or spec).name == name then return true end
    end
    return false
end

-- Send a single main or child tool decision to the active private socket.
--@param peer integer Local server slot.
--@param name string Tool identifier.
--@param args table Validated synthetic parameters.
--@return nil No return value.
--@effect Delivers one complete streamed decision.
local function action(peer, name, args)
    f.answer(peer, f.stream(protocol, nil, { { name, args, "synthetic-" .. name } }))
end

-- Launch an independent chat with a reviewable write, then disable delegation and check history.
--@param root string Disposable program folder.
--@param data string Private settings root.
--@return nil No return value.
--@effect Publishes a single harmless marker in the test-owned directory, uses loopback and reopens saved XML.
--@error Raises for unexpected concurrency, authority, side effects, child tabs or recovery behavior.
local function children(root, data)
    f.configure(data, f.wire.listen(), protocol, nil, "[Subagents]\r\nEnabled=1\r\n")
    f.start(root, root)
    local main = f.control()
    local editor = f.control(main, "Edit")
    op(editor, "text", "Parent test")
    f.click(main, "Send")
    local first, parent = f.request()
    assert(offers(parent, "delegate"))
    action(first, "delegate", { tasks = json.array({
        { title = "Reader", task = "Inspect only", mode = "readonly" },
        { title = "Writer", task = "Write marker", mode = "yolo" } }) })
    local read, write
    for i = 1, 2 do
        local peer, body = f.request()
        assert(not offers(body, "delegate") and not offers(body, "yaca"))
        local sent = json.encode(body.messages)
        if sent:find("Inspect only", 1, true) then
            read = peer
            assert(not offers(body, "write"))
        else
            write = peer
            assert(sent:find("Write marker", 1, true) and offers(body, "write"))
        end
    end
    assert(read and write and read ~= write)
    local panel = f.control(main, nil, "Multi-agent panel")
    local list = f.control(panel, "ListBox")
    assert(op(list, "count") == 3)
    -- Collapse the agent switcher while both requests remain active.
    op(main, "menu", 1034)
    f.wait(180)
    assert(not f.find(main, "YacaWindow", "Multi-agent panel"))
    action(write, "write", { path = "child-proof.txt", content = "PERMITTED" })
    local review, check = f.request()
    assert(not check.tools and json.encode(check.messages):find("Write marker", 1, true))
    assert(not native.fs_stat(root .. "\\child-proof.txt"))
    f.answer(review, f.stream(protocol, "ASK"))
    local approval = f.control(main, nil, "Approval needed")
    f.click(approval, "Allow")
    local next_write = f.request()
    assert(native.fs_read(root .. "\\child-proof.txt") == "PERMITTED")
    f.answer(next_write, f.stream(protocol, "writer finished"))
    f.answer(read, f.stream(protocol, "reader finished"))
    local last, combined = f.request()
    local sent = json.encode(combined.messages)
    assert(sent:find("reader finished", 1, true) and sent:find("writer finished", 1, true))
    f.answer(last, f.stream(protocol, "PARENT_FINISHED"))
    f.finished(main, "PARENT_FINISHED")
    local rows = sessions.list(data)
    assert(#rows == 1)
    local record = assert(sessions.load(data, rows[1].id))
    assert(#record.workers == 2 and record.workers[2].steps == 1 and record.workers[2].state == "done")
    local options = f.menu(main, 1216, "Subagents")
    f.click(options, "Enable subagents")
    f.control(options, "Button", "Restart application")
    f.wait(300)
    assert(not config.load(data).subagents)
    op(main, "menu", 1008)
    f.control(main, "Button", "Multi-agent panel")
    op(main, "menu", 1005)
    f.exit(0)
    f.wire.finish()
    f.start(root, "--reopen", root, record.title)
    main = f.control()
    f.expect(main, "PARENT_FINISHED")
    assert(not f.find(main, "Button", "Multi-agent panel"))
    f.click(f.menu(main, 1216, "Subagents"), "Multi-agent panel")
    panel = f.control(main, nil, "Multi-agent panel")
    assert(op(f.control(panel, "ListBox"), "count") == 3)
    assert(not f.wire.request(200))
    op(main, "menu", 1005)
    f.exit(0)
end

-- Withdraw pending child permissions and stop all requests when the owning chat is stopped.
--@param root string Disposable workspace.
--@param data string Settings and temporary Context mirror.
--@return nil No return value.
--@effect Starts two controlled batches, denies a stale write and interrupts a later child.
--@error Rejects a stale permission grant, leaked capability or orphan request.
local function revoke(root, data)
    f.configure(data, f.wire.listen(), protocol, nil, "[Subagents]\r\nEnabled=1\r\n")
    f.start(root, root)
    local main = f.control()
    local input = f.control(main, "Edit")
    op(input, "text", "review test")
    f.click(main, "Send")
    action(f.request(), "delegate", { tasks = json.array({ { task = "await approval" } }) })
    action(f.request(), "write", { path = "denied.txt", content = "DENIED" })
    local review = f.request()
    f.answer(review, f.stream(protocol, "ASK"))
    f.control(main, nil, "Approval needed")
    op(main, "menu", 1203)
    f.wait(240)
    if f.find(main, "YacaWindow", "Multi-agent panel") then op(main, "menu", 1034) end
    local next_child, restricted = f.request()
    assert(not offers(restricted, "write") and not native.fs_stat(root .. "\\denied.txt"))
    f.answer(next_child, f.stream(protocol, "denied"))
    local parent = f.request()
    f.answer(parent, f.stream(protocol, "RESTRICTED_OK"))
    f.finished(main, "RESTRICTED_OK")
    op(input, "text", "second task")
    f.click(main, "Send")
    action(f.request(), "delegate", { tasks = json.array({ { task = "wait one" }, { task = "wait two" } }) })
    f.request()
    f.request()
    f.click(main, "Stop")
    f.finished(main, "Stopped.")
    local saved = assert(sessions.load(data, sessions.list(data)[1].id))
    assert(saved.workers[2].state == "stopped" and saved.workers[3].state == "stopped")
    assert(not native.fs_stat(root .. "\\denied.txt"))
    op(main, "menu", 1005)
    f.exit(0)
end

-- Run the configured ceiling and stop only the selected worker while four siblings remain active.
--@param root string Disposable program and workspace directory.
--@param data string Private settings root.
--@return nil No return value.
--@effect Drives five concurrent loopback requests with explicit-only initiative and a fixed read-only mode.
--@error Rejects implicit use, excessive permissions, a lost sibling or an incorrectly cancelled parent.
local function ceiling(root, data)
    f.configure(data, f.wire.listen(), protocol, nil,
        "[Subagents]\r\nEnabled=1\r\nLimit=5\r\nPolicy=fixed\r\nMode=Readonly\r\nInitiative=1\r\n")
    f.start(root, root)
    local main = f.control()
    local input = f.control(main, "Edit")
    op(input, "text", "What are subagents?")
    f.click(main, "Send")
    local first, plain = f.request()
    assert(not offers(plain, "delegate"))
    f.answer(first, f.stream(protocol, "NO_DELEGATION"))
    f.finished(main, "NO_DELEGATION")
    op(input, "text", "Use five subagents to inspect separate files")
    f.click(main, "Send")
    local second, primary = f.request()
    assert(offers(primary, "delegate"))
    local tasks, peers = json.array(), {}
    for i = 1, 5 do tasks[i] = { task = "JOB_" .. i, mode = "yolo" } end
    action(second, "delegate", { tasks = tasks })
    for i = 1, 5 do
        local peer, child = f.request()
        assert(not offers(child, "write") and not offers(child, "exec") and not offers(child, "delegate"))
        local id = assert(tonumber(json.encode(child.messages):match("JOB_(%d)")))
        peers[id] = peer
    end
    local panel = f.control(main, nil, "Multi-agent panel")
    local list = f.control(panel, "ListBox")
    assert(op(list, "count") == 6)
    op(list, "row", 5)
    f.wait(180)
    local selected = f.control(main, nil, "Subagent chat")
    assert(f.expect(selected, "JOB_2"))
    f.click(selected, "Stop")
    f.click(selected, "Primary agent")
    for i = 1, 5 do
        if i ~= 2 then f.answer(peers[i], f.stream(protocol, "RESULT_" .. i)) end
    end
    local follow, combined = f.request()
    local sent = json.encode(combined.messages)
    assert(sent:find("stopped", 1, true))
    for i = 1, 5 do
        if i ~= 2 then assert(sent:find("RESULT_" .. i, 1, true)) end
    end
    op(main, "menu", 1034)
    f.answer(follow, f.stream(protocol, "SURVIVED"))
    f.finished(main, "SURVIVED")
    local saved = assert(sessions.load(data, sessions.list(data)[1].id))
    assert(#saved.workers == 5 and saved.workers[2].state == "stopped")
    op(main, "menu", 1005)
    f.exit(0)
end

-- Check the local trust boundary, both commands, a queued task and the main model's actual input.
--@param root string Private program and workspace.
--@param data string Disposable settings and conversation directory.
--@return nil No return value.
--@effect Drives real controls and synthetic streams, then restarts the program from the same XML.
--@error Rejects extra launches, missing parent evidence, silent mode changes or lost history.
local function manual(root, data)
    f.configure(data, f.wire.listen(), protocol, nil,
        "[Subagents]\r\nEnabled=1\r\nPolicy=fixed\r\nMode=Readonly\r\nLimit=1\r\n")
    f.start(root, root)
    local main = f.control()
    local input = f.control(main, "Edit")
    local options = f.menu(main, 1216, "Subagents")
    local use = f.control(options, "msctls_trackbar32")
    assert(op(use, "ticks") == 5 and op(use, "position") == 2, "default initiative")
    for value, name in ipairs({ "Manual dispatch only", "Only on explicit request", "Default", "More often", "Very often" }) do
        op(use, "slider", value - 1)
        f.control(options, "Static", name .. "    " .. value .. " / 5")
    end
    op(use, "double")
    f.control(options, "Static", "Default    3 / 5")
    op(use, "key", 37)
    f.control(options, "Static", "Only on explicit request    2 / 5")
    op(use, "key", 36)
    f.control(options, "Static", "Manual dispatch only    1 / 5")
    -- Wait for durable publication before leaving the settings tab.
    --@param none Captures the temporary data path.
    --@return boolean True once the first option has been saved as the new zero value.
    local function applied() return config.load(data, true).sub_use == 0 end
    f.until_ready(applied, "manual-only initiative")
    op(main, "menu", 1008)
    f.wait(150)
    op(input, "text", "/sub")
    f.click(main, "Send")
    assert(op(input, "text") == "/sub" and not f.wire.request(180), "empty task submitted")
    op(input, "text", "Use two subagents to investigate.")
    f.click(main, "Send")
    local peer, ordinary = f.request()
    assert(not offers(ordinary, "delegate"), "model received delegate in manual-only mode")
    action(peer, "delegate", { tasks = json.array({ { task = "MODEL_ATTEMPT" } }) })
    local denied, response = f.request()
    assert(json.encode(response.messages):find("Delegation is not available", 1, true))
    f.answer(denied, f.stream(protocol, "AUTOMATIC_BLOCKED"))
    f.finished(main, "AUTOMATIC_BLOCKED")
    local first = assert(sessions.load(data, sessions.list(data)[1].id))
    assert(#(first.workers or {}) == 0)
    op(input, "text", "/sub Check FIRST_TARGET")
    f.click(main, "Send")
    local child, task = f.request()
    local sent = json.encode(task.messages)
    assert(sent:find("Check FIRST_TARGET", 1, true) and not sent:find("/sub", 1, true))
    assert(not sent:find("AUTOMATIC_BLOCKED", 1, true) and not offers(task, "delegate") and not offers(task, "write"))
    local panel = f.control(main, nil, "Multi-agent panel")
    assert(op(f.control(panel, "ListBox"), "count") == 2)
    op(main, "menu", 1034)
    op(input, "text", "/subagent Check SECOND_TARGET")
    f.click(main, "Send")
    assert(not f.wire.request(180) and op(input, "text") == "", "manual queue preempted current task")
    f.answer(child, f.stream(protocol, "FIRST_REPORT"))
    local parent, evidence = f.request()
    sent = json.encode(evidence.messages)
    assert(not evidence.tools and sent:find("/sub Check FIRST_TARGET", 1, true))
    assert(sent:find("FIRST_REPORT", 1, true) and not sent:find("SECOND_TARGET", 1, true))
    f.answer(parent, f.stream(protocol, "FIRST_ACK"))
    local next_child, second = f.request()
    sent = json.encode(second.messages)
    assert(sent:find("Check SECOND_TARGET", 1, true) and not sent:find("FIRST_REPORT", 1, true))
    f.answer(next_child, f.stream(protocol, "SECOND_REPORT"))
    local last, combined = f.request()
    sent = json.encode(combined.messages)
    assert(sent:find("FIRST_ACK", 1, true) and sent:find("SECOND_REPORT", 1, true))
    assert(sent:find("/subagent Check SECOND_TARGET", 1, true) and not combined.tools)
    f.answer(last, f.stream(protocol, "SECOND_ACK"))
    local transcript = f.finished(main, "SECOND_ACK")
    assert(transcript:find("FIRST_REPORT", 1, true) and transcript:find("SECOND_REPORT", 1, true))
    local rows = sessions.list(data)
    local chat = assert(sessions.load(data, rows[1].id))
    assert(#rows == 1 and #chat.workers == 2 and chat.workers[1].mode == "readonly")
    local raw = assert(native.fs_read(sessions.path(data, chat.id)))
    local _, assignments = raw:gsub('<Call origin="user">', "")
    assert(assignments == 2 and not raw:find("manual_", 1, true))
    assert(chat.workers[2].task == "Check SECOND_TARGET" and chat.workers[2].state == "done")
    op(main, "menu", 1005)
    f.exit(0)
    f.wire.finish()
    f.start(root, "--reopen", root, chat.title)
    main = f.control()
    f.expect(main, "SECOND_ACK")
    assert(not f.wire.request(240), "manual task replayed after restart")
    op(main, "menu", 1005)
    f.exit(0)
end

-- Stop at an unfinished local assignment and verify that recovery only reports the interruption.
--@param root string Disposable workspace and installation.
--@param data string Private profile whose XML is reused across both launches.
--@return nil No return value.
--@effect Interrupts the owned process during a child request, then resumes through the real editor.
--@error Rejects automatic replay, missing interruption metadata or a lost queued command on failure.
local function recovery(root, data)
    f.configure(data, f.wire.listen(), protocol, nil, "[Subagents]\r\nEnabled=1\r\n")
    f.start(root, root)
    local main = f.control()
    local input = f.control(main, "Edit")
    op(input, "text", "/sub Interrupt this task")
    f.click(main, "Send")
    local _, child = f.request()
    assert(not offers(child, "delegate") and not offers(child, "yaca") and offers(child, "write"))
    f.wire.finish()
    local chat = assert(sessions.load(data, sessions.list(data)[1].id))
    assert(#chat.workers == 1 and chat.workers[1].state == "interrupted")
    assert(#chat.messages == 3 and chat.messages[3].is_error and chat.messages[3].name == "delegate")
    f.configure(data, f.wire.listen(), protocol, nil, "[Subagents]\r\nEnabled=1\r\n")
    f.start(root, "--reopen", root, chat.title)
    main = f.control()
    local resume = f.control(main, "Button", "Resume task")
    assert(not f.wire.request(180))
    assert(op(resume, "point", 1) == 1)
    local report, body = f.request()
    assert(not body.tools and json.encode(body.messages):find("Interrupted before a result", 1, true))
    f.answer(report, f.stream(protocol, "INTERRUPTION_CONFIRMED"))
    f.finished(main, "INTERRUPTION_CONFIRMED")
    input = f.control(main, "Edit")
    op(input, "text", "normal follow up")
    f.click(main, "Send")
    local peer, ordinary = f.request()
    assert(offers(ordinary, "delegate"), "report restriction carried over to the next task")
    op(input, "text", "/sub restore draft")
    f.click(main, "Send")
    f.answer(peer, '{"error":{"message":"fixture"}}', 401)
    f.finished(main, "HTTP 401")
    assert(op(input, "text") == "/sub restore draft" and not f.wire.request(240))
    op(input, "text", "")
    op(main, "menu", 1005)
    f.exit(0)
end

-- Check an absent switch, pending opt-in and restart with the same private profile.
--@param root string Fresh installation.
--@param data string Private application data.
--@return nil No return value.
--@effect Drives two test processes and one ordinary loopback request. No provider is contacted.
--@error Rejects a lost draft, implicit opt-in, leaked delegation capability or stale launch switch.
local function disabled(root, data)
    f.configure(data, f.wire.listen(), protocol)
    assert(config.load(data).subagents == false, "missing switch must be off")
    f.start(root, root)
    local main = f.control()
    assert(not f.find(main, "Button", "Multi-agent panel"), "unexpected subagent button at first launch")
    local input = f.control(main, "Edit")
    for _, draft in ipairs({ "/sub keep this draft", "/subagent keep this draft" }) do
        op(input, "text", draft)
        f.click(main, "Send")
        assert(not f.wire.request(300) and op(input, "text") == draft, "disabled dispatch " .. draft)
    end
    assert(#sessions.list(data) == 0)
    op(input, "text", "Please use two subagents.")
    f.click(main, "Send")
    local peer, request = f.request()
    assert(not offers(request, "delegate"), "delegation exposed while disabled")
    f.answer(peer, f.stream(protocol, "MAIN_ONLY"))
    f.finished(main, "MAIN_ONLY")
    local page = f.menu(main, 1216, "Subagents")
    local toggle = f.control(page, "Button", "Enable subagents")
    assert(op(toggle, "checked") == 0)
    f.click(page, "Enable subagents")
    f.control(page, "Button", "Restart application")
    assert(config.load(data).subagents == true)
    f.menu(main, 1008)
    assert(not f.find(main, "Button", "Multi-agent panel"), "applied before restart")
    op(main, "menu", 1005)
    f.exit(0)
    f.wire.finish()
    f.start(root, root)
    main = f.control()
    f.control(main, "Button", "Multi-agent panel")
    op(main, "menu", 1005)
    f.exit(0)
end

f.case(protocol .. " manual dispatch and parent history", manual)
f.case(protocol .. " manual interruption and draft recovery", recovery)
f.case(protocol .. " disabled manual dispatch", disabled)
f.case(protocol .. " child batch", children)
f.case(protocol .. " live permission and stop", revoke)
f.case(protocol .. " five children and individual stop", ceiling)
