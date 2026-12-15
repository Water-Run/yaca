--[[
Author: WaterRun
Date: 2026-12-16
File: team_recovery.lua
Description: Interrupt a real two-child conversation after one durable reply. Verify model-facing recovery, stable roles and isolated continuation on both loopback protocols.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local sessions = require("yaca.sessions")
local json = require("yaca.json")
local f = require("test.fixture")
local protocol = arg[2] or "openai"
local op = f.op

-- Inspect an advertised tool for either supported model format.
--@param request table Decoded local HTTP request.
--@param name string Tool name.
--@return table|nil Advertised schema or nil if unavailable.
local function find(request, name)
    for _, entry in ipairs(request.tools or {}) do
        local def = entry["function"] or entry
        if def.name == name then return def end
    end
end

-- Set a fresh endpoint after restart. Both workspace and portable data stay in the fixture.
--@param data string Disposable application profile.
--@return nil No return value.
--@effect Starts a test listener and replaces only the test preferences.
local function configure(data)
    f.configure(data, f.wire.listen(), protocol, nil,
        "[Agent]\r\nPromptStyle=DSH\r\nDefaultMode=User\r\nApplicationAccess=off\r\n" ..
        "[Permission.User]\r\nRead=allow\r\nWrite=confirm\r\nShell=deny\r\nDelete=deny\r\nOutsideWorkspace=deny\r\n" ..
        "[Subagents]\r\nEnabled=1\r\nLimit=3\r\nPolicy=inherit\r\nInitiative=1\r\n")
end

-- Launch an isolated parent, answer one child and leave its sibling's connection pending.
--@param root string Disposable executable and workspace directory.
--@param data string Adjacent test data.
--@return nil No return value.
--@effect Uses only local loopback sockets. Ends the test child once, restarts and closes it normally.
--@error Rejects cross-agent leakage, authority changes, lost checkpoints, replay or duplicate workers.
f.case(protocol .. " partial group restart", function(root, data)
    configure(data)
    f.start(root, root)
    local main = f.control()
    op(f.control(main, "Edit"), "text", "Use two subagents for PRIVATE_MAIN")
    f.click(main, "Send")
    local peer, parent = f.request()
    local spec = assert(find(parent, "delegate"))
    assert(spec.description:find("evidence sources", 1, true))
    local jobs = json.array({ { task = "JOB_1", role = "review", mode = "yolo" },
        { task = "JOB_2", role = "implement" } })
    f.answer(peer, f.stream(protocol, nil, { { "delegate", { tasks = jobs }, "first" } }))
    local clients = {}
    for i = 1, 2 do
        local client, request = f.request()
        local text = json.encode(request.messages)
        local number = assert(tonumber(text:match("JOB_(%d)")))
        assert(not text:find("PRIVATE_MAIN") and not find(request, "delegate") and not find(request, "yaca"))
        assert((find(request, "write") ~= nil) == (number == 2))
        assert(json.encode(request):find("child agent #" .. number, 1, true))
        clients[number] = client
    end
    assert(clients[1] and clients[2])
    f.answer(clients[1], f.stream(protocol, nil, { { "write", { path = "forbidden.txt", content = "bad" }, "bad" } }))
    local again, refused = f.request()
    assert(json.encode(refused.messages):find("Not allowed", 1, true))
    assert(not native.fs_stat(root .. "\\forbidden.txt"))
    f.answer(again, f.stream(protocol, "FIRST_PROOF"))
    -- Wait for a checkpoint on disk, rather than relying on the order of screen repaints.
    --@param none Reads only this fixture's current conversation.
    --@return table|nil Completed first record and pending second record.
    local function saved()
        local index = sessions.list(data)[1]
        local chat = index and sessions.load(data, index.id)
        if chat and chat.workers and chat.workers[1].state == "done" then return chat end
    end
    local snapshot = f.until_ready(saved, "first result durable")
    assert(snapshot.workers[2].state == "interrupted" and snapshot.messages[3].is_error)
    f.wire.finish()
    configure(data)
    f.start(root, "--reopen", root, snapshot.title)
    main = f.control()
    assert(not f.wire.request(200), "restoring a batch launched a request")
    f.click(main, "Resume task")
    local resume, view = f.request()
    local facts = json.encode(view.messages)
    assert(facts:find("FIRST_PROOF", 1, true) and facts:find("interrupted", 1, true))
    assert(find(view, "delegate"))
    f.answer(resume, f.stream(protocol, nil, { { "delegate", { tasks = json.array({
        { task = "FOLLOW_UP", resume = 1 } }) }, "resume" } }))
    local child, follow = f.request()
    local history = json.encode(follow.messages)
    assert(history:find("FIRST_PROOF") and history:find("FOLLOW_UP") and not history:find("JOB_2"))
    assert(not find(follow, "write") and not find(follow, "delegate"))
    f.answer(child, f.stream(protocol, "VERIFIED"))
    local handoff, report = f.request()
    assert(json.encode(report.messages):find("VERIFIED"))
    f.answer(handoff, f.stream(protocol, "PARENT_RECOVERED"))
    f.finished(main, "PARENT_RECOVERED")
    local chat = assert(sessions.load(data, snapshot.id))
    assert(#chat.workers == 2 and chat.workers[1].role == "review")
    assert(chat.workers[1].answer == "VERIFIED" and chat.workers[2].state == "interrupted")
    assert(not native.fs_stat(root .. "\\forbidden.txt"))
    local input = f.control(main, "Edit")
    local invalid = "/sub --resume=99 BAD_TARGET"
    op(input, "text", invalid)
    f.click(main, "Send")
    assert(not f.wire.request(200) and op(input, "text") == invalid, "invalid number consumed a request")
    op(input, "text", "/subagent --resume=1 DIRECT_FOLLOW")
    f.click(main, "Send")
    local direct, continued = f.request()
    local body = json.encode(continued.messages)
    assert(body:find("DIRECT_FOLLOW") and body:find("VERIFIED") and not body:find("BAD_TARGET"))
    assert(not find(continued, "write") and not find(continued, "delegate"))
    f.answer(direct, f.stream(protocol, "DIRECT_ANSWER"))
    local final, evidence = f.request()
    assert(not evidence.tools and json.encode(evidence.messages):find("DIRECT_ANSWER"))
    f.answer(final, f.stream(protocol, "DIRECT_ACK"))
    f.finished(main, "DIRECT_ACK")
    local retained = assert(sessions.load(data, snapshot.id))
    assert(#retained.workers == 2 and retained.workers[1].answer == "DIRECT_ANSWER")
    op(main, "close")
    f.exit(0)
end)
