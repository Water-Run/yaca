--[[
Author: WaterRun
Date: 2026-12-14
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
    f.configure(data, f.wire.listen(), protocol)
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
    local panel = f.control(main, nil, "Subagents")
    local list = f.control(panel, "ListBox")
    assert(op(list, "count") == 2)
    -- Collapse the secondary RichEdit while both requests remain active.
    op(main, "menu", 1034)
    f.wait(180)
    assert(not f.find(main, "YacaWindow", "Subagents"))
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
    f.control(main, "Button", "Subagents")
    op(main, "menu", 1005)
    f.exit(0)
    f.wire.finish()
    f.start(root, "--reopen", root, record.title)
    main = f.control()
    f.expect(main, "PARENT_FINISHED")
    assert(not f.find(main, "Button", "Subagents"))
    f.click(f.menu(main, 1216, "Subagents"), "View subagents")
    panel = f.control(main, nil, "Subagents")
    assert(op(f.control(panel, "ListBox"), "count") == 2)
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
    f.configure(data, f.wire.listen(), protocol)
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
    if f.find(main, "YacaWindow", "Subagents") then op(main, "menu", 1034) end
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
        "[Subagents]\r\nLimit=5\r\nPolicy=fixed\r\nMode=Readonly\r\nInitiative=1\r\n")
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
    local panel = f.control(main, nil, "Subagents")
    local list = f.control(panel, "ListBox")
    assert(op(list, "count") == 5)
    op(list, "row", 2)
    f.wait(180)
    f.click(panel, "Stop selected")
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

f.case(protocol .. " child batch", children)
f.case(protocol .. " live permission and stop", revoke)
f.case(protocol .. " five children and individual stop", ceiling)
