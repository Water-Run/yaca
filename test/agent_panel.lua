--[[
Author: WaterRun
Date: 2026-12-16
File: agent_panel.lua
Description: Verify child-targeted input, history restoration, approvals and individual cancellation with a private desktop and loopback-only provider.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local sessions = require("yaca.sessions")
local json = require("yaca.json")
local native = require("yaca.native")
local protocol = arg[2] or "openai"

-- Verify the claimed write ceiling and absence of privileged host operations.
--@param request table Decoded request from the synthetic provider.
--@param writable boolean Whether the child may be offered a write operation.
--@return nil No return value.
--@error Rejects leaked delegation, application control or inappropriate write access.
local function check_tools(request, writable)
    local names = {}
    for _, tool in ipairs(request.tools or {}) do names[(tool["function"] or tool).name] = true end
    assert(names.read and not names.delegate and not names.yaca)
    assert((names.write == true) == writable)
end

-- Read a submitted request from the selected agent without accepting a fallback model.
--@param marker string Expected user instruction or result.
--@return integer Private peer identifier.
--@return table Decoded wire request.
--@error Raises if the provider was not called or if the wrong conversation was used.
local function request(marker)
    local peer, body = f.request()
    assert(json.encode(body.messages):find(marker, 1, true), marker)
    return peer, body
end

-- Exercise one continuing child through live guidance, an overlapping parent report and an XML reload.
--@param root string Disposable installation directory.
--@param data string Synthetic private settings and workspace.
--@return nil No return value.
--@effect Sends loopback messages, switches agents, archives the child and reopens the original conversation.
--@error Rejects a wrong recipient, lost draft, privilege increase, extra conversation or unsolicited network action.
local function continuation(root, data)
    f.configure(data, f.wire.listen(), protocol, nil, "[Subagents]\r\nEnabled=1\r\nInitiative=0\r\n")
    f.start(root, root)
    local main = f.control()
    local primary = f.control(main, "Edit")
    op(primary, "text", "MAIN_UNSENT")
    local panel = f.menu(main, 1034, "Multi-agent panel")
    local list = f.control(panel, "ListBox")
    assert(op(list, "count") == 1)
    f.click(panel, "New subagent")
    local page = f.control(main, nil, "Subagent chat")
    local input = f.control(page, "Edit")
    op(f.control(page, "ComboBox"), "choose", 2)
    f.control(page, "Button", "Access  Readonly")
    op(input, "text", "THREAD_ONE")
    f.click(page, "Assign")
    local peer, body = request("THREAD_ONE")
    check_tools(body, false)
    assert(not json.encode(body):find("MAIN_UNSENT", 1, true))
    op(input, "text", "GUIDE_VISIBLE")
    f.click(page, "Guide")
    assert(not f.wire.request(100), "guidance interrupted the running model")
    f.answer(peer, f.stream(protocol, "FIRST_CHILD"))
    local next_child, messages = request("GUIDE_VISIBLE")
    check_tools(messages, false)
    assert(json.encode(messages.messages):find("FIRST_CHILD", 1, true))
    f.answer(next_child, f.stream(protocol, "**CHILD_RESULT**"))
    local parent, report = request("CHILD_RESULT")
    assert(not report.tools and json.encode(report.messages):find("GUIDE_VISIBLE", 1, true))
    local rendered = f.expect(page, "CHILD_RESULT")
    assert(rendered:find("GUIDE_VISIBLE", 1, true) and not rendered:find("**CHILD_RESULT**", 1, true))
    local rich = f.rich(page)
    op(rich, "scrollbar", 6)
    f.wait(90)
    op(rich, "hover")
    f.click(page, "Info")
    local info = f.control(nil, nil, "Conversation details")
    local title = f.expect(info, "Subagent 1")
    assert(title:find("THREAD_ONE", 1, true) and not title:find("Temporary chat", 1, true))
    f.click(info, "Close")
    op(input, "text", "NEXT_STEP")
    f.click(page, "Follow up")
    assert(not f.wire.request(160), "follow-up preempted the report")
    f.answer(parent, f.stream(protocol, "PARENT_ACK"))
    local follow, continued = request("NEXT_STEP")
    check_tools(continued, false)
    local sent = json.encode(continued.messages)
    assert(sent:find("THREAD_ONE", 1, true) and sent:find("CHILD_RESULT", 1, true))
    assert(not sent:find("PARENT_ACK", 1, true) and not sent:find("MAIN_UNSENT", 1, true))
    f.answer(follow, f.stream(protocol, "CHILD_AGAIN"))
    local final, result = request("CHILD_AGAIN")
    assert(not result.tools and json.encode(result.messages):find("PARENT_ACK", 1, true))
    f.answer(final, f.stream(protocol, "PARENT_DONE"))
    op(input, "text", "CHILD_UNSENT")
    f.click(page, "Primary agent")
    f.finished(main, "PARENT_DONE")
    assert(op(primary, "text") == "MAIN_UNSENT")
    op(primary, "text", "")
    -- Keyboard browsing must not submit or change the message recipient until Enter.
    op(list, "key", 40)
    f.wait(140)
    assert(op(list, "selection") == 2 and not f.find(main, "YacaWindow", "Subagent chat"))
    op(list, "key", 13)
    page = f.control(main, nil, "Subagent chat")
    assert(op(input, "text") == "CHILD_UNSENT")
    f.menu(main, 1001)
    local other = f.control(main, "Edit")
    assert(other ~= input and op(other, "text") == "")
    f.menu(main, 1034, "Multi-agent panel")
    assert(op(f.control(f.control(main, nil, "Multi-agent panel"), "ListBox"), "count") == 1)
    f.menu(main, 1008)
    page = f.control(main, nil, "Subagent chat")
    assert(op(input, "text") == "CHILD_UNSENT")
    f.click(page, "Primary agent")
    op(list, "row", 2)
    page = f.control(main, nil, "Subagent chat")
    assert(op(input, "text") == "CHILD_UNSENT")
    op(input, "text", "")
    op(main, "menu", 1034)
    f.wait(150)
    assert(not f.find(main, "YacaWindow", "Multi-agent panel") and f.find(main, "YacaWindow", "Subagent chat"))
    f.menu(main, 1034, "Multi-agent panel")
    op(list, "key", 46)
    -- The primary destination stays visible after removing the selected child.
    --@param none Captures the private switcher.
    --@return boolean True once the close and save have completed.
    f.until_ready(function() return op(list, "count") == 1 end, "archived agent")
    local records = sessions.list(data)
    assert(#records == 1)
    local session = assert(sessions.load(data, records[1].id))
    local row = session.workers[1]
    assert(#session.workers == 1 and row.closed and row.cap == "readonly" and row.answer == "CHILD_AGAIN")
    assert(#row.dialogue == 4 and not row.draft and not row.ticket)
    op(main, "menu", 1005)
    f.exit(0)
    f.wire.finish()
    f.configure(data, f.wire.listen(), protocol, nil, "[Subagents]\r\nEnabled=1\r\n")
    f.start(root, "--reopen", root, session.title)
    main = f.control()
    panel = f.menu(main, 1034, "Multi-agent panel")
    f.click(panel, "History")
    list = f.control(panel, "ListBox")
    assert(op(list, "count") == 1)
    op(list, "row", 1)
    page = f.control(main, nil, "Subagent chat")
    assert(f.expect(page, "CHILD_AGAIN"):find("THREAD_ONE", 1, true))
    assert(not f.wire.request(180), "opening history invoked the provider")
    op(f.control(page, "Edit"), "text", "AFTER_REOPEN")
    f.click(page, "Follow up")
    local again, restored = request("AFTER_REOPEN")
    check_tools(restored, false)
    assert(json.encode(restored.messages):find("CHILD_AGAIN", 1, true))
    f.answer(again, f.stream(protocol, "AFTER_RELOAD_RESULT"))
    local main_peer = request("AFTER_RELOAD_RESULT")
    f.answer(main_peer, f.stream(protocol, "END"))
    f.click(page, "Primary agent")
    f.finished(main, "END")
    op(main, "menu", 1005)
    f.exit(0)
end

-- Close one sibling by its own on-screen glyph without selecting it or granting the pending write.
--@param root string Private installation.
--@param data string Test-only settings folder.
--@return nil No return value.
--@effect Runs two synthetic workers, shows and cancels a real approval, exercises both confirmation choices.
--@error Rejects a misrouted stop, an unauthorized marker, or dismissal of the foreground draft.
local function close_one(root, data)
    f.configure(data, f.wire.listen(), protocol, nil, "[Subagents]\r\nEnabled=1\r\n")
    f.start(root, root)
    local main = f.control()
    op(f.control(main, "Edit"), "text", "Two tasks")
    f.click(main, "Send")
    local peer = f.request()
    local tasks = json.array({ { task = "SIBLING_ONE", mode = "readonly" }, { task = "SIBLING_TWO" } })
    f.answer(peer, f.stream(protocol, nil, { { "delegate", { tasks = tasks }, "batch" } }))
    local keep, stop
    for _ = 1, 2 do
        local key, body = f.request()
        if json.encode(body.messages):find("SIBLING_ONE", 1, true) then keep = key else stop = key end
    end
    assert(keep and stop)
    local panel = f.control(main, nil, "Multi-agent panel")
    local list = f.control(panel, "ListBox")
    op(list, "row", 3)
    local page = f.control(main, nil, "Subagent chat")
    f.expect(page, "SIBLING_ONE")
    op(f.control(page, "Edit"), "text", "KEEP_THIS_DRAFT")
    local marker = root .. "\\not-permitted.txt"
    f.answer(stop, f.stream(protocol, nil, { { "write", { path = "not-permitted.txt", content = "NO" }, "sibling" } }))
    local review = f.request()
    f.answer(review, f.stream(protocol, "ASK"))
    local approval = f.control(main, nil, "Approval needed")
    assert(not f.find(main, "YacaWindow", "Subagent chat"))
    local width = op(list, "width")
    local scale = op(main, "dpi")
    for _, decision in ipairs({ 7, 6 }) do
        assert(op(list, "point", 1, width - 20 * scale // 96, 79 * scale // 96) == 1)
        local warning = f.control(nil, "#32770", "Stop and close subagent")
        op(warning, "menu", decision)
        f.wait(230)
        if decision == 7 then
            assert(f.find(main, "YacaWindow", "Approval needed") == approval and op(list, "count") == 3)
        end
    end
    page = f.control(main, nil, "Subagent chat")
    assert(op(f.control(page, "Edit"), "text") == "KEEP_THIS_DRAFT")
    op(f.control(page, "Edit"), "text", "")
    assert(op(list, "count") == 2 and not native.fs_stat(marker))
    f.answer(keep, f.stream(protocol, "SIBLING_COMPLETED"))
    local parent, summary = request("SIBLING_COMPLETED")
    assert(json.encode(summary.messages):find("stopped", 1, true))
    f.answer(parent, f.stream(protocol, "BOTH_SETTLED"))
    f.click(page, "Primary agent")
    f.finished(main, "BOTH_SETTLED")
    local session = assert(sessions.load(data, sessions.list(data)[1].id))
    assert(session.workers[1].state == "done" and not session.workers[1].closed)
    assert(session.workers[2].state == "stopped" and session.workers[2].closed)
    assert(not native.fs_stat(marker))
    op(main, "menu", 1005)
    f.exit(0)
end

-- Restrict a child with a pending model response and verify its next tool, menu and persisted permissions.
--@param root string Disposable program directory.
--@param data string Isolated settings folder.
--@return nil No return value.
--@effect Supplies an obsolete tool call, refuses an attempted expansion, and checks the XML record.
--@error Rejects a changed target, a write under a new restriction or a stale authorization.
local function restrict(root, data)
    f.configure(data, f.wire.listen(), protocol, nil, "[Subagents]\r\nEnabled=1\r\n")
    f.start(root, root)
    local main = f.control()
    op(f.control(main, "Edit"), "text", "/sub LIVE_RESTRICTION")
    f.click(main, "Send")
    local first, allowed = request("LIVE_RESTRICTION")
    check_tools(allowed, true)
    local panel = f.control(main, nil, "Multi-agent panel")
    op(f.control(panel, "ListBox"), "row", 2)
    local page = f.control(main, nil, "Subagent chat")
    local limit = f.control(page, "ComboBox")
    op(limit, "choose", 2)
    f.control(page, "Button", "Access  Readonly")
    op(limit, "choose", 1)
    op(f.control(nil, "#32770", "Subagent permissions"), "menu", 7)
    -- Cancelling expansion must restore the real selected limit on screen.
    --@param none Captures the subagent's limit chooser.
    --@return boolean True once the UI confirms the existing restriction.
    f.until_ready(function() return op(limit, "index") == 2 end, "readonly ceiling after declined change")
    local action = { "write", { path = "unexpected.txt", content = "must not run" }, "stale_write" }
    f.answer(first, f.stream(protocol, nil, { action }))
    local answer, denied = request("Not allowed")
    check_tools(denied, false)
    assert(not native.fs_stat(root .. "\\unexpected.txt"))
    f.answer(answer, f.stream(protocol, "RESTRICTED_CHILD"))
    local parent = request("RESTRICTED_CHILD")
    f.answer(parent, f.stream(protocol, "RESTRICTED_PARENT"))
    f.expect(page, "RESTRICTED_CHILD")
    op(f.rich(page), "hover")
    f.click(page, "Info")
    local info = f.control(nil, nil, "Conversation details")
    assert(f.expect(info, "local-chat"):find("LIVE_RESTRICTION", 1, true))
    f.click(info, "Close")
    f.click(page, "Primary agent")
    f.finished(main, "RESTRICTED_PARENT")
    local saved = assert(sessions.load(data, sessions.list(data)[1].id))
    assert(saved.workers[1].mode == "readonly" and saved.workers[1].cap == "readonly")
    assert(not native.fs_stat(root .. "\\unexpected.txt"))
    op(main, "menu", 1005)
    f.exit(0)
end

f.case(protocol .. " child continuation, guidance and recovery", continuation)
f.case(protocol .. " confirm close during sibling approval", close_one)
f.case(protocol .. " live child access ceiling", restrict)

-- Choose an immutable reviewer in the actual central editor and verify both tool schemas and XML.
--@param root string Fixture installation, also the work directory.
--@param data string Private settings directory.
--@return nil No return value.
--@effect Exercises the four roles with one locally requested, isolated model exchange.
--@error Rejects a hidden choice, wrong parent handoff, stale permission display or unrecoverable role.
f.case(protocol .. " specialist editor", function(root, data)
    f.configure(data, f.wire.listen(), protocol, nil, "[Subagents]\r\nEnabled=1\r\nInitiative=0\r\nPolicy=inherit\r\n")
    f.start(root, root)
    local main = f.control()
    local panel = f.menu(main, 1034, "Multi-agent panel")
    f.click(panel, "New subagent")
    local page = f.control(main, nil, "Subagent chat")
    local input = f.control(page, "Edit")
    op(input, "text", "REVIEW_FIXTURE")
    for _, role in ipairs({ "Explore", "General", "Implement", "Review" }) do
        local choice = f.control(page, "Button", role)
        assert(op(choice, "point", 1) == 1, role)
        local bound = (role == "Review" or role == "Explore") and "Readonly" or "Std"
        f.control(page, "Button", "Access  " .. bound)
        assert(op(input, "text") == "REVIEW_FIXTURE", "lost role draft")
    end
    f.click(page, "Assign")
    local client, body = request("REVIEW_FIXTURE")
    check_tools(body, false)
    assert(json.encode(body):find("child agent #1 (review)", 1, true))
    assert(not f.find(page, "Button", "Implement"))
    f.answer(client, f.stream(protocol, "REVIEW_EVIDENCE"))
    local parent, receipt = request("REVIEW_EVIDENCE")
    assert(not receipt.tools and json.encode(receipt.messages):find("--role=review", 1, true))
    f.answer(parent, f.stream(protocol, "REVIEW_RECEIVED"))
    f.click(page, "Primary agent")
    f.finished(main, "REVIEW_RECEIVED")
    local row = assert(sessions.load(data, sessions.list(data)[1].id)).workers[1]
    assert(row.role == "review" and row.mode == "readonly" and row.answer == "REVIEW_EVIDENCE")
    op(main, "menu", 1005)
    f.exit(0)
end)
