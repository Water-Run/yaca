--[[
Author: WaterRun
Date: 2027-01-01
File: agent_loop.lua
Description: Drives the actual agent scheduler, permission checks and on-disk sessions against deterministic model decisions, including interrupted and redirected turns.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local loop = require("yaca.agent.loop")
local compact = require("yaca.agent.compact")
local tools = require("yaca.agent.tools")
local model = require("yaca.model")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local sched = require("yaca.sched")
local root = util.join(scratch, "agent")
local data = util.join(root, "data")
assert(fsx.mkdirs(util.join(data, "CONTEXT")))

-- Accept an unused UI event without recording it.
--@param ... any Ignored arguments of the UI callback.
--@return nil No return value.
local function ignore(...)
end

local slices = sched.slices

-- Read what the user said from a request, where the reminder of the working style follows it.
--@param message table Message of a request.
--@return string Text without the reminder.
--@error Raises when a message of the user has no reminder.
local function spoken(message)
    return assert(message.content:match("^(.-)\n\n%[yaca, not the user: working style "), message.content)
end
-- These turns run without a message loop, where a tool that gives way to the window would never go on.
--@param none No arguments.
--@return function Does nothing.
sched.slices = function() return ignore end

local serial = 0

-- Make an agent with real storage and visible approval, error, notice and busy events.
--@param session table|nil Existing session to resume; a new conversation when omitted.
--@return table Agent with recorded events on its ui field.
local function fixture(session)
    serial = serial + 1
    local ui = {
        approvals = {}, notices = {}, delays = {}, errors = {}, busy = {},
        on_text = ignore, on_reasoning = ignore, on_usage = ignore,
        on_assistant_end = ignore, on_tool = ignore, on_tool_result = ignore,
    }
    -- Save a pending approval without answering it synchronously.
    --@param request table Permission request and its key.
    --@return nil No return value.
    --@effect Records the request for a subsequent test action.
    ui.ask = function(request) table.insert(ui.approvals, request) end
    -- Record a notice key or message.
    --@param text string Notice supplied by the agent.
    --@return nil No return value.
    --@effect Extends the notice list.
    ui.on_notice = function(text) table.insert(ui.notices, text) end
    -- Record the wait before a failed request is repeated.
    --@param seconds integer|nil Delay, or nil when the attempt starts.
    --@return nil No return value.
    --@effect Extends the notice and delay lists.
    ui.on_retry = function(seconds)
        if seconds then
            table.insert(ui.notices, "retrying")
            table.insert(ui.delays, seconds)
        end
    end
    -- Record a fatal error.
    --@param text string Failure description or its key.
    --@param detail any Value for a localized message.
    --@return nil No return value.
    --@effect Extends the error list and keeps the last value.
    ui.on_error = function(text, detail)
        table.insert(ui.errors, text)
        ui.detail = detail
    end
    -- Record a transition into or out of the running state.
    --@param busy boolean New running state.
    --@return nil No return value.
    --@effect Extends the transition list.
    ui.on_busy = function(busy) table.insert(ui.busy, busy) end
    return loop.new({ data_dir = data, permission = "standard", context_window = 128000,
        max_steps = 8, timeout = 10, proxy = "", protocol = "openai",
        -- The program names the model like this. Each fixture has a connection of its own, which nobody has used yet.
        model = "fixture", endpoint = "https://fixture-" .. serial .. ".invalid/v1" }, session or sessions.new(root), ui)
end

-- Construct one assistant decision for the scripted model.
--@param ... table Ordered calls in this batch; none for a final answer.
--@return table Model reply with usage and tool calls.
local function reply(...)
    local calls = { ... }
    return { text = #calls > 0 and "" or "done", tool_calls = calls, usage = { input = 21, output = 3 } }
end

-- Create a call whose outcome can be linked to the originating batch.
--@param id string Call identifier.
--@param name string Tool name.
--@param arguments string JSON argument bytes.
--@return table Internal tool call.
local function call(id, name, arguments)
    return { id = id, name = name, arguments = arguments }
end

-- A function used without the name of its library leads to that library.
--@param none Uses the notes for scripts.
--@return nil No return value.
--@error Raises when the library is not named or a method or a function of another library is taken for one of its own.
test("functions without their library", function()
    local notes = tools.lua.check({ code = "s = rep(s, '''a''', 'c')" })
    assert(notes:find("[==[...]==]", 1, true), notes)
    notes = tools.reference("print(read('a.zip', 'b'))", "lua:1: attempt to call a nil value (global 'read')")
    assert(notes:find("read belongs to a library: ", 1, true) and notes:find("archive.read", 1, true) and notes:find("fs.read", 1, true), notes)
    assert(not notes:find("text.read", 1, true), notes)
    notes = tools.reference("exec('x')", "lua:1: attempt to call a nil value (global 'exec')")
    assert(not notes:find("sqlite.exec", 1, true), notes)
    notes = tools.reference("local t = fs.read('sales.csv') split(t)", "lua:1: attempt to index a nil value")
    assert(notes:find("[usage] csv: parse(", 1, true), notes)
    assert(not tools.reference("csv.parse(fs.read('sales.csv'))", "lua:1: x"):find("[usage] csv", 1, true))
    equal(tools.reference("nothing_like_it()", "lua:1: attempt to call a nil value (global 'nothing_like_it')"), "")
    -- Text of several lines in quotes, often written as in Python.
    notes = tools.lua.check({ code = "s = rep(s, '''a\nb''', 'c')" })
    assert(notes and notes:find("[==[...]==]", 1, true) and notes:find("edit tool with changes", 1, true), notes)
    -- A long string whose text ends with a bracket closes one character too early.
    for _, code in ipairs({ "local t = {\n{[[a[1]]], [[b]]},\n}", "local t = [=[a]]\nprint(t)" }) do
        notes = tools.lua.check({ code = code })
        assert(notes and notes:find("[==[...]==]", 1, true), notes)
    end
end)

-- Check the same schemas used by the live dispatcher before showing an approval.
--@param none No arguments.
--@return nil No return value.
--@error Raises when malformed arguments pass validation or legitimate falsy values are rejected.
test("tool schema validation", function()
    for _, case in ipairs({
        { tools.write, '{"path":"a"}' }, { tools.write, '{"path":"a","content":null}' },
        { tools.rename, '{"from":"","to":"outside"}' },
        { tools.edit, '{"path":"a","old":"b","new":"","all":"false"}' },
        { tools.exec, '{"command":"ver","timeout":2.5}' }, { tools.read, '{"path":"x","offset":"1"}' },
        { tools.search, '{"query":"a","mode":"wrong"}' }, { tools.list, '{"unknown":true}' },
        { tools.list, '[]' }, { tools.list, '{"path":"a\\u0000b"}' },
    }) do
        local args, err = tools.arguments(case[1], case[2])
        assert(not args and err, case[2])
    end
    equal(assert(tools.arguments(tools.write, '{"path":"a","content":""}')).content, "")
    equal(assert(tools.arguments(tools.edit, '{"path":"a","old":"b","new":"","all":false}')).all, false)
    equal(assert(tools.arguments(tools.list, '{"path":null}')).path, nil)
    -- A parameter that the tool does not have is dropped only when it says nothing.
    local args = assert(tools.arguments(tools.lua, '{"code":"return 1","command":"","path":null}'))
    assert(args.code == "return 1" and args.command == nil and args.path == nil)
    assert(not tools.arguments(tools.lua, '{"code":"return 1","command":"ver"}'))
    assert(not tools.arguments(tools.lua, '{"code":"return 1","command":false}'))
    -- The name another tool uses for the same thing is understood when nothing else is meant.
    equal(assert(tools.arguments(tools.lua, '{"command":"return 1"}')).code, "return 1")
    equal(assert(tools.arguments(tools.exec, '{"code":"ver","timeout":5}')).command, "ver")
    equal(assert(tools.arguments(tools.read, '{"file_path":"a.txt"}')).path, "a.txt")
    assert(not tools.arguments(tools.lua, '{"command":5}') and not tools.arguments(tools.lua, '{"text":"return 1"}'))
    -- Many programs append with a mode. The text can be long, so it is not asked for again. A contradiction is.
    local more = assert(tools.arguments(tools.write, '{"path":"a","content":"b","mode":"append"}'))
    assert(more.append == true and more.mode == nil)
    more = assert(tools.arguments(tools.write, '{"path":"a","content":"b","mode":"overwrite"}'))
    assert(more.append == nil and more.mode == nil)
    assert(not tools.arguments(tools.write, '{"path":"a","content":"b","mode":"append","append":false}'))
    local _, reason = tools.arguments(tools.write, '{"path":"a","content":"b","mode":"x"}')
    equal(reason, "Unknown argument: mode. write takes path, content, append, encoding.")
    _, reason = tools.arguments(tools.edit, '{"path":"a","old":"b","new":"c","regex":true}')
    assert(reason:find("^Unknown argument: regex%. edit takes ") and reason:find("whole = true", 1, true), reason)
    assert(tools.arguments(tools.edit, '{"path":"a","old":"b","new":"c","regex":false}').regex == nil)
    assert(tools.arguments(tools.search, '{"query":"a","mode":"name"}').mode == "name")
    local mixed = { tool_calls = { call("a", "lua", '{"command":"return 1"}'), call("b", "exec", '{"command":"ver"}'),
        call("c", "nothing", '{"command":"x"}'), call("d", "exec", '{"command":'), call("e", "write", '{"mode":"append"}') } }
    tools.settle(mixed)
    equal(mixed.tool_calls[5].arguments, '{"append":true}')
    equal(mixed.tool_calls[1].arguments, '{"code":"return 1"}')
    equal(mixed.tool_calls[2].arguments, '{"command":"ver"}')
    equal(mixed.tool_calls[4].arguments, '{"command":')
end)

local original = model.complete
local decisions, requests

-- Supply a stream outcome, optionally waiting for a deliberate scheduling race.
--@param settings table Selected model settings.
--@param system string System prompt.
--@param messages table Messages as seen on this request.
--@param definitions table Available tool definitions.
--@param hooks table Stream and cancellation callbacks.
--@return table|nil Synthetic model reply on success.
--@return string|nil HTTP error on a retryable request.
--@return integer|nil Minimum retry wait in seconds.
--@return string|nil Kind of the failure.
--@effect Consumes one scripted decision and records a copy of the request text.
--@error Raises when a scenario requests an unexpected decision.
model.complete = function(settings, system, messages, definitions, hooks)
    local last = messages[#messages]
    requests[#requests + 1] = { count = #messages, content = last.content, role = last.role,
        system = system, tools = #definitions, limit = settings.max_tokens }
    local decision = assert(table.remove(decisions, 1), "unexpected model request")
    if decision == "retry" then return nil, "HTTP 503", 0, "service" end
    if decision.fail then return nil, decision.fail, decision.delay, decision.kind end
    if decision.wait then sched.wait(decision.wait) end
    return decision
end

-- Save the first result before a second approval, cancel, then resume from disk without re-executing.
--@param none No arguments.
--@return nil No return value.
--@effect Uses real files in the scratch workspace and answers the first approval.
--@error Raises on a lost, mismatched, repeated or unapproved action.
test("agent checkpoint cancel and resume", function()
    local agent = fixture()
    local path = util.join(root, "proof.txt")
    decisions, requests = { reply(call("a", "write", '{"path":"proof.txt","content":"one"}'),
        call("b", "write", '{"path":"proof.txt","content":"two"}'),
        call("c", "read", '{"path":"proof.txt"}')), reply() }, {}
    assert(loop.submit(agent, "write once"))
    assert(agent.running and not loop.can_steer(agent))
    local first = agent.ui.approvals[1].key
    loop.answer(agent, first, "allow")
    loop.answer(agent, first, "allow")
    equal(#agent.ui.approvals, 2)
    local snapshot = assert(sessions.load(data, agent.session.id))
    equal(snapshot.last_input, 21)
    equal(#snapshot.messages, 5)
    assert(not snapshot.messages[3].is_error and snapshot.messages[4].is_error)
    assert(snapshot.messages[4].content:find("Interrupted"))
    loop.cancel(agent)
    assert(not agent.running and not agent.pending_question and loop.can_resume(agent))
    equal(agent.ui.notices[1], "stopped")
    equal(native.fs_read(path), "one")
    local reopened = fixture(assert(sessions.load(data, agent.session.id)))
    assert(reopened.session.messages[5].content:find("Skipped"))
    assert(loop.resume(reopened))
    equal(requests[2].count, 5)
    equal(requests[2].role, "tool")
    equal(#reopened.ui.approvals, 0)
    equal(#reopened.ui.errors, 0)
    equal(#reopened.session.messages, 6)
    equal(reopened.session.state, "done", "a live application query should see the same outcome as the catalog")
    assert(not loop.resume(reopened))
    equal(native.fs_read(path), "one")
end)

-- A malformed write, unknown tool or readonly refusal returns an error to the model without a prompt.
--@param none No arguments.
--@return nil No return value.
--@effect Saves a synthetic conversation and a protected file.
--@error Raises if the agent corrupts the file or omits any outcome.
test("agent refuses invalid tools", function()
    local agent = fixture()
    agent.settings.permission = "readonly"
    local path = util.join(root, "keep.txt")
    assert(native.fs_write(path, "keep"))
    decisions, requests = { reply(call("a", "write", '{"path":"keep.txt"}'), call("b", "unknown", "{}"),
        call("c", "write", '{"path":"keep.txt","content":"changed"}')), reply() }, {}
    assert(loop.submit(agent, "inspect"))
    equal(#agent.ui.approvals, 0)
    equal(#agent.ui.errors, 0)
    equal(#requests, 2)
    for index = 3, 5 do assert(agent.session.messages[index].is_error) end
    assert(agent.session.messages[3].content:find("content"))
    assert(agent.session.messages[5].content:find("read%-only"))
    equal(native.fs_read(path), "keep")
end)

-- Keep excessively nested provider arguments from blocking the pre-execution checkpoint.
--@param none Uses the real scheduler, a scripted invalid read and a subsequent valid answer.
--@return nil No returned values.
--@effect Saves, reloads and resaves a failed call and its paired diagnostic in the private profile.
--@error Rejects execution, a lost tool result, an unencodable call or a stuck session.
test("oversized argument depth remains a paired tool error", function()
    for _, args in ipairs({'{"path":{"a":{"b":{"c":{"d":"bad"}}}}}', '{"path":[[[["bad"]]]]}'}) do
        local agent = fixture()
        decisions, requests = { reply(call("nested", "read", args)), reply() }, {}
        assert(loop.submit(agent, "read"))
        assert(not agent.session.unsaved and not agent.running and #agent.ui.errors == 0)
        equal(#agent.ui.approvals, 0)
        equal(#requests, 2)
        assert(requests[2].content:find("Invalid arguments", 1, true))
        local saved = assert(sessions.load(data, agent.session.id))
        equal(#saved.messages, 4)
        assert(saved.messages[3].is_error and saved.messages[3].tool_call_id == "nested")
        equal(saved.messages[2].tool_calls[1].arguments, "")
        assert(sessions.save(data, saved))
        equal(assert(sessions.load(data, saved.id)).messages[4].content, "done")
    end
end)

-- Some compatible services number every call alike or deliver one call twice.
--@param none No arguments.
--@return nil No return value.
--@effect Lists the workspace twice in one scripted batch.
--@error Raises if a repeated call runs twice, a result loses its own id or signed blocks are renamed.
test("agent duplicate call ids", function()
    local agent = fixture()
    decisions, requests = { reply(call("d", "list", "{}"), call("d", "list", "{}"), call("d", "list", '{"depth":2}')), reply() }, {}
    assert(loop.submit(agent, "ambiguous"))
    equal(#agent.ui.errors, 0)
    local messages = assert(sessions.load(data, agent.session.id)).messages
    equal(#messages, 5)
    equal(#messages[2].tool_calls, 2)
    equal(messages[3].tool_call_id, "d")
    equal(messages[4].tool_call_id, "d_2")
    assert(not messages[3].is_error and not messages[4].is_error)
    -- Blocks returned to their service name the original ids, so such a batch is refused instead.
    agent = fixture()
    local signed = reply(call("d", "list", "{}"), call("d", "list", '{"depth":2}'))
    signed.continuation = { blocks = {} }
    decisions, requests = { signed }, {}
    assert(loop.submit(agent, "ambiguous"))
    assert(agent.ui.errors[1]:find("duplicate") and #agent.session.messages == 1)
end)

-- A step limit applies to a completed action even if other messages arrived during the request.
--@param none Uses a deterministic file listing and two unsent synthetic messages.
--@return nil No return value.
--@effect Commits a single completed tool result and continues it from disk after explicit resume.
--@error Rejects a lost pending message, automatic follow-up or duplicated call.
test("agent step limit keeps pending messages", function()
    local agent = fixture()
    agent.settings.max_steps = 1
    local task = reply(call("one", "list", "{}"))
    task.wait = "test-step-limit"
    decisions, requests = { task, reply() }, {}
    local returned
    -- Capture messages before the agent releases its pending lists.
    --@param guides table Unsent guidance in arrival order.
    --@param queue table Later tasks that must still await the user.
    --@return nil No return value.
    --@effect Stores the first available item from each list for this assertion.
    agent.ui.on_return = function(guides, queue)
        returned = { guides[1], queue[1] }
    end
    assert(loop.submit(agent, "check"))
    assert(loop.steer(agent, "guidance", "guide") and loop.steer(agent, "another task", "queue"))
    assert(sched.wake(task.wait))
    equal(#requests, 1)
    assert(returned[1] == "guidance" and returned[2] == "another task" and not agent.running)
    local saved = assert(sessions.load(data, agent.session.id))
    assert(saved.state == "paused" and saved.messages[3].role == "tool" and not saved.messages[3].is_error)
    local reopened = fixture(saved)
    assert(loop.resume(reopened) and #requests == 2)
    assert(requests[2].role == "tool" and #reopened.session.messages == 4)
end)

-- A turn that comes near its limit is asked to round the work off instead of stopping between two edits.
--@param none Uses distinct harmless searches.
--@return nil No return value.
--@effect Runs one turn to its limit and resumes it.
--@error Raises when the reminder is missing, repeated, sent in a short turn or saved with the conversation.
test("agent is told before the step limit", function()
    local agent = fixture()
    local limit = 4 * loop.LAST_STEPS
    agent.settings.max_steps = limit
    decisions, requests = {}, {}
    for step = 1, limit do decisions[step] = reply(call("s" .. step, "search", '{"query":"none ' .. step .. '"}')) end
    assert(loop.submit(agent, "long work"))
    equal(#requests, limit)
    for index, request in ipairs(requests) do
        local told = request.content:find(loop.LAST_STEPS .. " more replies fit into this turn", 1, true) ~= nil
        equal(told, index == limit - loop.LAST_STEPS + 1, "request " .. index)
    end
    equal(agent.session.state, "paused")
    for _, message in ipairs(assert(sessions.load(data, agent.session.id)).messages) do
        assert(not message.content:find("[yaca:", 1, true), "a reminder was saved")
    end
    decisions, requests = { reply(call("last", "list", "{}")), reply() }, {}
    assert(loop.resume(agent) and #requests == 2)
    assert(not requests[1].content:find("more replies fit", 1, true) and not requests[2].content:find("more replies fit", 1, true))
end)

-- A service that reads the whole conversation again for every step is named once, a fast or a caching one never.
--@param none Uses replies with reported usage and a shifted clock.
--@return nil No return value.
--@effect Runs five short conversations and restores the clock and the model.
--@error Raises when the explanation is missing, repeated or shown without a reason.
test("agent explains a service without a cache", function()
    local now, complete, shift, wait = native.now_ms, model.complete, 0, 0
    -- Read the shifted clock.
    --@param none No arguments.
    --@return integer Milliseconds.
    native.now_ms = function() return (now() + shift) & 0xffffffff end
    -- Let the scripted time pass before the first output.
    --@param settings table Selected model settings.
    --@param system string System prompt.
    --@param messages table Messages of this request.
    --@param definitions table Available tool definitions.
    --@param hooks table Stream callbacks.
    --@return table|nil Scripted reply.
    --@effect Advances the clock and reports one piece of text.
    model.complete = function(settings, system, messages, definitions, hooks)
        shift = shift + wait
        hooks.on_event({ type = "text", text = "x" })
        return complete(settings, system, messages, definitions, hooks)
    end
    -- Run one conversation of six steps and count the explanations.
    --@param cached integer|nil Reused tokens reported with every reply.
    --@param input integer Tokens of every request.
    --@param seconds integer Time until the first output.
    --@return integer Number of explanations.
    --@error Raises when the conversation does not end.
    local function explained(cached, input, seconds)
        local agent, count = fixture(), 0
        decisions, requests, wait = {}, {}, seconds * 1000
        for step = 1, 6 do
            decisions[step] = step < 6 and reply(call("r" .. step, "search", '{"query":"none ' .. step .. '"}')) or reply()
            decisions[step].usage = { input = input + step, output = 5, cached = cached }
        end
        assert(loop.submit(agent, "long work") and not agent.running)
        equal(#requests, 6)
        for _, text in ipairs(agent.ui.notices) do if text == "no_cache" then count = count + 1 end end
        return count
    end
    -- Try the cases while the clock is replaced.
    --@param none Uses the local helper.
    --@return nil No return value.
    --@effect Runs the conversations.
    --@error Propagates a failed check.
    local ok, why = pcall(function()
        equal(explained(0, 40000, 12), 1, "slow without a cache")
        equal(explained(30000, 40000, 12), 0, "slow with a cache")
        equal(explained(nil, 40000, 12), 0, "nothing reported")
        equal(explained(0, 40000, 1), 0, "fast service")
        equal(explained(0, 5000, 12), 0, "short conversation")
    end)
    native.now_ms, model.complete = now, complete
    assert(ok, why)
end)

-- Reasoning that goes along with a turn gives way before the conversation itself is summarized.
--@param none Uses replies with reasoning of a turn and a message that nearly fills the window.
--@return nil No return value.
--@effect Runs two conversations.
--@error Raises when a summary is requested although giving up reasoning is enough, or when all of it is lost.
test("agent gives up reasoning before a summary", function()
    -- Run a turn of five steps, each after the same amount of reasoning.
    --@param text integer Bytes of the message of the user.
    --@param thought integer Bytes of reasoning in each reply.
    --@return integer Bytes of reasoning left at the end.
    --@error Raises for a failed or summarized conversation.
    local function left(text, thought)
        local agent, bytes = fixture(), 0
        agent.settings.context_window = 60000
        decisions, requests = {}, {}
        for step = 1, 5 do
            decisions[step] = step < 5 and reply(call("t" .. step, "search", '{"query":"none ' .. step .. '"}')) or reply()
            decisions[step].continuation, decisions[step].continuation_key = ("t"):rep(thought), "turn:test"
        end
        assert(loop.submit(agent, ("work "):rep(text // 5)) and not agent.running)
        equal(#requests, 5)
        equal(#agent.ui.errors, 0, agent.ui.errors[1])
        for _, message in ipairs(agent.session.messages) do
            assert(not message.summary)
            bytes = bytes + #(message.continuation or "")
        end
        return bytes
    end
    equal(left(1000, 5000), 25000, "short reasoning")
    equal(left(1000, 14000), 28000, "a quarter of the window")
    equal(left(100000, 11000), 22000, "a window that is nearly full")
end)

-- Equivalent arguments count across separate assistant steps.
--@param none No arguments.
--@return nil No return value.
--@effect Replaces a scratch file twice, then denies the third write.
--@error Raises if repeat detection is bypassed or a denial runs the command.
test("agent repeated action", function()
    local agent = fixture()
    local args = '{"path":"repeat.txt","content":"a"}'
    decisions, requests = { reply(call("1", "write", args)), reply(call("2", "write", args)),
        reply(call("3", "write", '{"content":"a", "path":"repeat.txt"}')), reply() }, {}
    assert(loop.submit(agent, "repeat"))
    loop.answer(agent, agent.pending_question, "allow")
    loop.answer(agent, agent.pending_question, "allow")
    equal(agent.ui.approvals[3].reason, "repeated")
    loop.answer(agent, agent.pending_question, "deny")
    assert(agent.session.messages[7].is_error)
    equal(#agent.ui.errors, 0)
    equal(#requests, 4)
end)

-- Require confirmation at the end of the third alternating pair, even for two ordinary reads.
--@param none Uses the local fixture and six synthetic calls.
--@return nil No return value.
--@effect Saves five list results and a denial in an isolated conversation.
--@error Rejects early confirmation, silent repetition or a lost tool result.
test("agent alternating calls", function()
    local agent = fixture()
    local a, b = "{}", '{"path":"."}'
    decisions, requests = { reply(call("1", "list", a), call("2", "list", b)),
        reply(call("3", "list", a), call("4", "list", b)),
        reply(call("5", "list", a), call("6", "list", b)), reply() }, {}
    assert(loop.submit(agent, "alternating directory requests"))
    equal(#requests, 3)
    equal(#agent.ui.approvals, 1)
    equal(agent.ui.approvals[1].reason, "repeated")
    loop.answer(agent, agent.pending_question, "deny")
    assert(agent.session.messages[10].is_error and not agent.running)
end)

-- Reject an oversized protected tail before sending it and bound the requested output separately.
--@param none Uses an otherwise valid connection with synthetic capacity limits.
--@return nil No return value.
--@effect Saves the unsent task and checks the captured request for an independent small task.
--@error Raises if an overfull request is sent or the connection default is changed.
test("agent last request budget", function()
    local agent = fixture()
    agent.settings.context_window = 4096
    decisions, requests = {}, {}
    assert(loop.submit(agent, string.rep("over budget ", 1200)))
    equal(#requests, 0)
    assert(agent.failed and loop.can_resume(agent))
    agent = fixture()
    agent.settings.max_tokens = 128000
    decisions = { reply() }
    assert(loop.submit(agent, "short request"))
    assert(requests[1].limit > 0 and requests[1].limit < 128000)
    equal(agent.settings.max_tokens, 128000)
end)

-- Fit two file pages and a final answer inside a small model context.
--@param none Uses synthetic log files with unique first lines.
--@return nil No return value.
--@effect Commits two reads to an isolated conversation using the real file tools.
--@error Rejects missing file identity, clipped pagination metadata or an overfull next decision.
test("agent shares small context between reads", function()
    local agent = fixture()
    agent.settings.permission = "readonly"
    agent.settings.prompt_rules = { prefer_lua = true }
    agent.settings.context_window, agent.settings.max_tokens = 8192, 2048
    for _, name in ipairs({ "east.log", "west.log" }) do
        local lines = ("record " .. string.rep("x", 90) .. "\r\n"):rep(350)
        assert(native.fs_write(util.join(root, name), "source=" .. name .. "\r\n" .. lines))
    end
    decisions, requests = { reply(call("east", "read", '{"path":"east.log"}'),
        call("west", "read", '{"path":"west.log"}')), reply() }, {}
    assert(loop.submit(agent, "read both logs"))
    assert(#requests == 2 and #agent.ui.errors == 0 and requests[2].limit >= 1024)
    assert(not requests[1].system:find("Use the built-in lua tool actively", 1, true))
    for index, name in ipairs({ "east.log", "west.log" }) do
        local result = agent.session.messages[index + 2]
        assert(not result.is_error and result.content:find("File: " .. name, 1, true))
        assert(result.content:find("source=" .. name, 1, true) and result.content:find("continue with offset", 1, true))
    end
end)

-- Search a wide pair of logs without losing the next model request or truncating on-disk evidence.
--@param none Uses two generated logs and the actual bounded search implementation.
--@return nil No return value.
--@effect Writes two logs and a conversation in the disposable workspace.
--@error Rejects a missing decision, damaged UTF-8, lost tail, changed facts or missing omission marker.
test("large search batch preserves facts and leaves reply space", function()
    local agent = fixture()
    agent.settings.permission = "readonly"
    agent.settings.context_window, agent.settings.max_tokens = 8192, 2048
    for _, name in ipairs({ "one-search.log", "two-search.log" }) do
        local row = "status " .. string.rep("中", 27) .. "\r\n"
        assert(native.fs_write(util.join(root, name), row:rep(175) .. "status LAST_ROW\r\n"))
    end
    decisions, requests = { reply(call("a", "search", '{"glob":"one-search.log","query":"status"}'),
        call("b", "search", '{"glob":"two-search.log","query":"status"}')), reply() }, {}
    assert(loop.submit(agent, "compare matching rows"))
    assert(not agent.failed and #requests == 2 and requests[2].limit >= 500, "second decision did not fit")
    local last = requests[2].content
    assert(utf8.len(last) and last:find("bytes omitted", 1, true) and last:find("LAST_ROW", 1, true))
    local saved = assert(sessions.load(data, agent.session.id))
    for i = 3, 4 do
        local result = saved.messages[i]
        assert(result.name == "search" and #result.content > 16000 and not result.content:find("bytes omitted", 1, true))
    end
end)

-- Everything before an action that can change something is on disk first. Steps that only look at something wait for a
-- later save, but not for long.
--@param none Uses two listings, a write between two others and a disk that is full before a second write.
--@return nil No return value.
--@effect Writes two small files and a conversation in the disposable workspace.
--@error Fails on an action ahead of its record, a missing result, a needless save or an action after a failed one.
test("actions start from a saved conversation", function()
    local agent, save, write, complete, delay = fixture(), sessions.save, tools.write.run, model.complete, loop.SAVE_DELAY
    agent.settings.permission = "yolo"
    local saves, marks, found, full = 0, {}, nil, nil
    -- Count generations, or refuse one like a full disk.
    --@param ... any Arguments of the save.
    --@return boolean|nil True after publishing the generation.
    --@return string|nil Diagnostic.
    --@effect Advances the counter.
    sessions.save = function(...)
        saves = saves + 1
        if full == saves then return nil, "disk full" end
        return save(...)
    end
    -- Look at the file on disk before the real action.
    --@param context table Tool context.
    --@param args table Call arguments.
    --@return string Result text.
    --@return boolean|nil True when the call failed.
    --@effect Records the durable conversation.
    tools.write.run = function(context, args)
        found = assert(sessions.load(data, agent.session.id))
        return write(context, args)
    end
    -- Note how many generations exist at each request.
    --@param ... any Arguments of the request.
    --@return table|nil Scripted reply.
    --@effect Extends the list of marks.
    model.complete = function(...)
        marks[#marks + 1] = saves
        return complete(...)
    end
    local first, second = reply(call("a", "list", "{}"), call("b", "list", '{"depth":2}')),
        reply(call("c", "list", "{}"), call("d", "write", '{"path":"ordered.txt","content":"x"}'), call("e", "list", '{"depth":3}'))
    decisions, requests = { first, second, reply() }, {}
    -- Run the scenarios while the recording functions are installed.
    --@param none Uses the captured agent.
    --@return nil No return value.
    --@effect Runs two turns.
    --@error Propagates a failed check.
    local ok, why = pcall(function()
        assert(loop.submit(agent, "look, then write"))
        assert(not agent.running and #requests == 3 and #agent.ui.errors == 0, agent.ui.errors[1])
        equal(marks[1], 1)
        equal(marks[2] - marks[1], 0, "saves of a step that only reads")
        equal(marks[3] - marks[2], 3, "saves of a step with a write")
        equal(saves, 5, "saves of the turn")
        equal(#found.messages, 8)
        for index = 3, 6 do
            local message = agent.session.messages[index]
            equal(found.messages[index].content, message.content)
            assert(message.role == "assistant" or found.messages[index].content:find("proof.txt", 1, true), "listing is missing")
        end
        assert(found.messages[7].is_error and found.messages[7].content:find("Interrupted", 1, true))
        equal(native.fs_read(util.join(root, "ordered.txt")), "x")
        -- Without a recent save, reading steps are saved as well. A turn that ends at the step limit is complete on disk.
        loop.SAVE_DELAY, agent.settings.max_steps, marks, saves = 0, 2, {}, 0
        decisions, requests = { reply(call("a", "list", "{}")), reply(call("b", "list", '{"depth":2}')) }, {}
        assert(loop.submit(agent, "look again"))
        equal(saves, 3)
        loop.SAVE_DELAY, saves = 60000, 0
        decisions, requests = { reply(call("a", "list", "{}")), reply(call("b", "list", '{"depth":2}')) }, {}
        assert(loop.submit(agent, "and once more"))
        equal(saves, 2)
        equal(#assert(sessions.load(data, agent.session.id)).messages, #agent.session.messages)
        assert(not agent.behind and #agent.ui.errors == 0, agent.ui.errors[1])
        agent.settings.max_steps = 8
        -- The reply is on disk, the listing before the write cannot be saved.
        found, full = nil, saves + 3
        decisions, requests = { reply(call("f", "list", "{}"), call("g", "write", '{"path":"unsaved.txt","content":"x"}')) }, {}
        assert(loop.submit(agent, "write once more"))
    end)
    sessions.save, tools.write.run, model.complete, loop.SAVE_DELAY = save, write, complete, delay
    assert(ok, why)
    assert(not agent.running and not found and #requests == 1 and agent.ui.errors[1] == "chat_not_saved"
        and agent.ui.detail:find("disk full", 1, true))
    assert(not native.fs_stat(util.join(root, "unsaved.txt")), "write without a record")
end)

-- A question to the user can stay open for hours, so the step that led to it is saved before.
--@param none Reads a file outside the workspace in the standard mode.
--@return nil No return value.
--@effect Writes one file beside the workspace and a conversation.
--@error Fails when the pending call is missing on disk while the question is open.
test("a question follows a saved conversation", function()
    local agent = fixture()
    assert(native.fs_write(util.join(scratch, "beside.txt"), "beside"))
    decisions, requests = { reply(call("a", "list", "{}"), call("b", "read", '{"path":"../beside.txt"}')), reply() }, {}
    assert(loop.submit(agent, "read the file next door"))
    equal(#agent.ui.approvals, 1)
    local found = assert(sessions.load(data, agent.session.id))
    equal(#found.messages, 4)
    equal(found.messages[2].tool_calls[2].id, "b")
    equal(found.messages[3].content, agent.session.messages[3].content)
    loop.answer(agent, agent.ui.approvals[1].key, "allow")
    assert(not agent.running and #agent.ui.errors == 0 and agent.session.messages[4].content:find("beside", 1, true))
end)

-- Preserve the editor's ownership of text rejected before the first asynchronous wait.
--@param none Uses a saved conversation and an intentionally absent mirror root.
--@return nil No return value.
--@effect Persists a baseline generation and records any attempt to restore a duplicate draft.
--@error Fails on accepted input, duplicate restoration, changed timing or model dispatch.
test("agent immediate checkpoint failure keeps the original draft", function()
    local agent = fixture()
    agent.session.messages = { { role = "user", content = "original task" } }
    agent.session.state, agent.session.finished, agent.session.elapsed = "stopped", os.time(), 250
    assert(sessions.save(data, agent.session))
    agent.settings.data_dir = util.join(root, "absent-" .. util.hex(native.random_bytes(6)))
    agent.ui.yield_batch = true
    local count
    -- Report only the undelivered messages handed back by the scheduler.
    --@param guides table Unconsumed guidance and any deferred inserts.
    --@param queue table Pending follow-up requests.
    --@return nil No return value.
    --@effect Records the number of extra drafts.
    agent.ui.on_return = function(guides, queue) count = #guides + #queue end
    decisions, requests = {}, {}
    assert(not loop.submit(agent, "keep this draft"))
    assert(not agent.running and agent.save_failed and count == 0 and #requests == 0)
    assert(#agent.session.messages == 1 and agent.session.state == "stopped" and agent.session.finished)
    equal(agent.session.elapsed, 250)
end)

-- Another program that reads the conversation file for a while delays a task, but does not end it.
--@param none Uses a handle that does not share deletion, like the one of the command prompt.
--@return nil No return value.
--@effect Holds the saved XML open, lets several attempts fail and releases it.
--@error Raises when the task ends, a step repeats, the notice is missing or a lasting failure is retried.
test("agent waits for a held conversation file", function()
    local agent = fixture()
    decisions, requests = { reply(call("a", "list", "{}")), reply(call("b", "list", "{}")), reply() }, {}
    local complete, hold = model.complete, nil
    -- Take the file while the second reply is on its way.
    --@param ... any Arguments of the request.
    --@return table|nil Reply.
    --@return any Failure details.
    local function taken(...)
        if #requests == 1 then
            hold = assert(io.open(assert(sessions.path(data, agent.session.id)), "rb"))
        end
        return complete(...)
    end
    model.complete = taken
    assert(loop.submit(agent, "keep going"))
    model.complete = complete
    assert(hold and agent.retry and agent.running and #agent.ui.errors == 0, agent.ui.errors[1])
    agent.retry()
    assert(agent.retry and #agent.ui.errors == 0)
    hold:close()
    agent.retry()
    assert(not agent.retry and not agent.running and #agent.ui.errors == 0, agent.ui.errors[1])
    equal(select(2, table.concat(agent.ui.notices, " "):gsub("save_held", "")), 1)
    equal(#requests, 3)
    equal(#assert(sessions.load(data, agent.session.id)).messages, 6)
    -- A program that never lets go ends the task with its reason and without the word for a stop by the user.
    agent = fixture()
    decisions, requests = { reply(call("a", "list", "{}")), reply(call("b", "list", "{}")), reply() }, {}
    model.complete = taken
    assert(loop.submit(agent, "in vain"))
    model.complete = complete
    local waits = 0
    while agent.retry do waits = waits + 1 agent.retry() end
    hold:close()
    equal(waits, 6)
    equal(table.concat(agent.ui.errors, "|"), "chat_held")
    assert(not agent.running and agent.save_failed and agent.session.unsaved)
    assert(not table.concat(agent.ui.notices, " "):find("stopped", 1, true))
    assert(sessions.held("Context replace failed (Windows error 5): x") and sessions.held("replace failed (Windows error 32): x"))
    assert(sessions.held("Context replace failed (Windows error 32): " .. native.text_error(32)))
    assert(not sessions.held("Context replace failed (Windows error 5): x (the file is marked read-only)"))
    assert(not sessions.held("Context replace failed (Windows error 112): " .. native.text_error(112)) and not sessions.held(nil))
end)

-- A conversation that was open elsewhere while the list was read is not remembered as damaged.
--@param none Uses one saved conversation and a handle that shares nothing.
--@return nil No return value.
--@effect Lists the generated profile twice.
--@error Rejects a held file with the state of an intact one and an intact file that stays invalid.
test("list of a held conversation", function()
    local agent = fixture()
    decisions, requests = { reply() }, {}
    assert(loop.submit(agent, "hold the list"))
    local path = assert(sessions.path(data, agent.session.id))
    local driver = require("yaca.test")
    -- Look the conversation up in a new listing.
    --@param none Captures the id.
    --@return string State in the list.
    local function state()
        for _, item in ipairs(sessions.list(data)) do if item.id == agent.session.id then return item.state end end
        error("the conversation is not listed")
    end
    assert(native.fs_write(path, assert(native.fs_read(path))))
    driver.hold(path)
    local held = state()
    local _, reason, number = native.fs_open_read(path)
    driver.hold()
    equal(held, "unreadable")
    -- The C library says "Permission denied" here, which would point to the wrong remedy.
    assert(reason:find("Windows error 32)", 1, true) and number == 13, reason)
    _, reason, number = native.fs_open_read(path .. ".none")
    assert(reason:find("Windows error 2)", 1, true) and number == 2, reason)
    assert(state() ~= "unreadable", "still invalid after the file was closed")
end)

-- A file that another program holds cannot be compared with what was read before. It is not a changed file.
--@param none Uses a saved conversation, generated settings and a text file.
--@return nil No return value.
--@effect Holds each file during a rename, a removal, a change of settings and two kinds of saving.
--@error Raises when one of them speaks of a change, or does not work afterwards.
test("held files are not called changed", function()
    local agent = fixture()
    decisions, requests = { reply() }, {}
    assert(loop.submit(agent, "hold this one"))
    local driver, failure, t = require("yaca.test"), require("yaca.failure"), require("yaca.i18n").t
    local id, folder = agent.session.id, data .. "\\held"
    -- Try an operation while the file is held, then again.
    --@param path string File to hold.
    --@param action function Returns a true value, or nil and a reason.
    --@return nil No return value.
    --@error Raises on another reason and on a failure without the other program.
    local function refused(path, action)
        driver.hold(path)
        local ok, reason = action()
        driver.hold()
        assert(not ok and failure.cause(reason) == t("fail_locked"), tostring(reason))
        assert(action())
    end
    local item
    for _, row in ipairs(sessions.list(data)) do if row.id == id then item = row end end
    local path = assert(sessions.path(data, id))
    -- Bind the row of the list to the file, as the question before a removal does.
    --@param none Captures the row.
    --@return table|nil Selection.
    --@return string|nil Reason.
    refused(path, function() return sessions.prepare_delete(data, item) end)
    local selected = assert(sessions.prepare_delete(data, item))
    -- Rename the conversation of the row.
    --@param none Captures the selection.
    --@return boolean|nil True on success.
    --@return string|nil Reason.
    refused(path, function() return sessions.save(data, assert(agent.session), "Renamed while held", false, selected) end)
    assert(native.fs_mkdir(folder))
    local config, source = require("yaca.config"), require("yaca.ui.source")
    local settings = assert(config.load(folder))
    assert(config.change(settings, { recent_limit = 11 }))
    -- Change one setting.
    --@param none Uses the generated settings.
    --@return boolean|nil True on success.
    --@return string|nil Reason, with the path of the file.
    refused(settings.path, function()
        local ok, reason = config.change(settings, { recent_limit = 12 })
        assert(ok or reason:find(settings.path, 1, true), reason)
        return ok, reason
    end)
    equal(assert(config.load(folder)).recent_limit, 12)
    -- Replace the settings with edited text.
    --@param none Uses the generated settings.
    --@return boolean|nil True on success.
    --@return string|nil Reason.
    refused(settings.path, function() return config.replace(settings, settings.source, settings.source .. "; note\r\n") end)
    local note = folder .. "\\note.txt"
    assert(native.fs_write(note, "one\r\n"))
    local state = assert(source.decode(assert(native.fs_read(note))))
    state.path = note
    -- Save a text file from the editor.
    --@param none Uses the opened text.
    --@return table|nil New state.
    --@return string|nil Reason.
    refused(note, function() return source.write(state, note, "two\n") end)
end)

-- A conversation has a size limit. The user hears of it in time, and once it is reached, what to do.
--@param none Uses a lower mark for the warning and a message beyond the limit.
--@return nil No return value.
--@effect Saves two turns and rejects a third.
--@error Raises when the warning is missing or repeated, or the limit is reported as an unknown failure.
test("agent tells of a conversation near its size limit", function()
    local agent, mark = fixture(), loop.LARGE_FILE
    agent.session.checkpoint_cache = {}
    decisions, requests = { reply(call("a", "list", "{}")), reply(), reply() }, {}
    assert(loop.submit(agent, "small"))
    assert(not table.concat(agent.ui.notices, " "):find("chat_large", 1, true))
    loop.LARGE_FILE = 2000
    agent.session.checkpoint_cache = {}
    assert(loop.submit(agent, ("x"):rep(3000)))
    loop.LARGE_FILE = mark
    equal(select(2, table.concat(agent.ui.notices, " "):gsub("chat_large", "")), 1)
    equal(#agent.ui.errors, 0)
    assert(not loop.submit(agent, ("x"):rep(33 * 1024 * 1024)))
    equal(table.concat(agent.ui.errors, "|"), "chat_full")
    equal(#assert(sessions.load(data, agent.session.id)).messages, #agent.session.messages)
end)

-- A late tool-bearing reply must not run after the user redirected the request.
--@param none No arguments.
--@return nil No return value.
--@effect Suspends and wakes the model coroutine and saves the replacement instruction.
--@error Raises if stale calls execute or a second concurrent turn starts.
test("agent steering during model call", function()
    local agent = fixture()
    local stale = reply(call("old", "exec", '{"command":"ver"}'))
    stale.wait = "test-stale"
    decisions, requests = { stale, reply() }, {}
    assert(loop.submit(agent, "first"))
    assert(not loop.submit(agent, "concurrent"))
    assert(loop.steer(agent, "instead", "insert"))
    -- The turn saves the message, so accepting it never holds the window while a long chat is written.
    equal(#agent.session.messages, 1)
    assert(sched.wake(stale.wait))
    equal(assert(sessions.load(data, agent.session.id)).messages[2].content, "instead")
    equal(#requests, 2)
    equal(spoken(requests[2]), "instead")
    equal(#agent.ui.approvals, 0)
    equal(#agent.ui.busy, 2)
    equal(#agent.ui.errors, 0)
    equal(#agent.session.messages, 3)
end)

-- An instruction that cannot be saved stays in the editor, which must not receive a second copy.
--@param none No arguments.
--@return nil No return value.
--@effect Fails one save while a retry delay is being ended by the instruction.
--@error Raises if the instruction is reported as accepted, or returned as well as refused.
test("refused instruction is not duplicated", function()
    local agent = fixture()
    local stale = reply()
    stale.wait = "test-refused"
    decisions, requests = { stale, reply() }, {}
    local returned
    -- Collect what the turn gives back to the editor.
    --@param guides table Undelivered instructions.
    --@param queue table Undelivered tasks.
    --@return nil No return value.
    --@effect Stores the number of returned messages.
    agent.ui.on_return = function(guides, queue) returned = #guides + #queue end
    assert(loop.submit(agent, "first"))
    -- End the wait inside steer(), as a retry delay does.
    --@param none Uses the suspended request.
    --@return nil No return value.
    --@effect Resumes the turn, which then tries to save the instruction.
    agent.retry = function() sched.wake(stale.wait) end
    local save = sessions.save
    -- Refuse every write.
    --@param none Arguments are ignored.
    --@return nil Always fails.
    --@return string Synthetic failure.
    sessions.save = function() return nil, "disk full" end
    local ok, kept = pcall(loop.steer, agent, "instead", "insert")
    sessions.save = save
    assert(ok, kept)
    equal(kept, false)
    equal(returned, 0)
    assert(not agent.running and #agent.session.messages == 1 and #agent.ui.errors > 0)
end)

-- Steering during a running tool finishes that action and suppresses the rest of the batch.
--@param none No arguments.
--@return nil No return value.
--@effect Temporarily suspends the list implementation and checkpoints the redirected session.
--@error Raises if a later action runs or the model sees interleaved user and tool records.
test("agent steering at tool boundary", function()
    local agent = fixture()
    local saved = tools.list.run
    -- Emulate a long listing that has already begun.
    --@param context table Active tool context.
    --@param args table Validated list arguments.
    --@return string Completed listing.
    --@return boolean False for a successful listing.
    --@effect Suspends the coroutine until the test supplies a new direction.
    tools.list.run = function(context, args)
        sched.wait("test-list")
        return "listed", false
    end
    decisions, requests = { reply(call("a", "list", "{}"), call("b", "exec", '{"command":"ver"}')), reply() }, {}
    local started = loop.submit(agent, "list then run")
    tools.list.run = saved
    assert(started and loop.steer(agent, "skip the command", "insert"))
    assert(sched.wake("test-list"))
    local messages = assert(sessions.load(data, agent.session.id)).messages
    equal(messages[3].content, "listed")
    assert(messages[4].is_error and messages[4].content:find("Skipped"))
    equal(messages[5].content, "skip the command")
    equal(messages[5].delivery, "insert")
    equal(#agent.ui.approvals, 0)
    equal(#agent.ui.errors, 0)
end)

-- Accept a guide while a temporary failure is counting down, before the next POST.
--@param none Uses the synthetic completion queue and a private session.
--@return nil No return value.
--@effect Advances the retry timer and persists a single guide.
--@error Rejects an uncorrected retry or an additional follow-up request.
test("retry consumes accepted guidance", function()
    local agent = fixture()
    decisions, requests = { "retry", reply(), reply() }, {}
    assert(loop.submit(agent, "inspect") and agent.retry)
    assert(loop.steer(agent, "today only", "guide"))
    agent.retry()
    equal(spoken(requests[2]), "today only")
    equal(#requests, 2)
    local saved = assert(sessions.load(data, agent.session.id))
    equal(saved.messages[2].delivery, "guide")
    equal(#saved.messages, 3)
end)

-- Bound the number of HTTP retries independently of the tool-step limit.
--@param none No arguments.
--@return nil No return value.
--@effect Simulates two timer expirations without sleeping, then records a final service error.
--@error Raises for extra requests, a duplicate user message or a missing final error.
test("agent retry budget", function()
    local agent = fixture()
    agent.settings.max_steps = 1
    decisions, requests = { "retry", "retry", "retry", "retry", "retry", reply() }, {}
    assert(loop.submit(agent, "network"))
    for _, seconds in ipairs({ 1, 2, 4, 8 }) do
        assert(agent.retry)
        equal(agent.ui.delays[#agent.ui.delays], seconds)
        agent.retry()
    end
    equal(#requests, 5)
    equal(#agent.session.messages, 1)
    equal(agent.ui.errors[1], "HTTP 503")
    assert(loop.can_resume(agent) and not agent.retry and not agent.retry_due)
end)

-- A work folder on a server that is away for a while does not end the task.
--@param none Imitates a network folder that disappears during a tool.
--@return nil No return value.
--@effect Replaces two native functions for its duration and wakes each timer at once.
--@error Raises when the task ends while it could wait, does not stop at once or waits for a local folder.
test("agent waits for a network folder", function()
    local identity, remote, answers, list = native.fs_identity, native.fs_remote, native.fs_answers, tools.list.run
    local away, network, asked = false, true, 0
    -- Answer for the work folder like a server that comes and goes.
    --@param path string Folder.
    --@return string|nil Identity, nil while the server is away.
    --@return string|nil Diagnostic.
    --@effect Counts the questions.
    native.fs_identity = function(path)
        if path == root then asked = asked + 1 if away then return nil, "identify failed (Windows error 53)" end end
        return identity(path)
    end
    -- Declare the work folder to be on the network.
    --@param path string Any path.
    --@return boolean Whether this case is about a server.
    native.fs_remote = function(path) return network end
    -- Tell whether the server answers.
    --@param path string Any path.
    --@return boolean False while it is away.
    native.fs_answers = function(path) return not (path:find("^\\\\gone") and true) end
    -- Lose the server during the first call.
    --@param ... any Tool context and arguments.
    --@return string Listing.
    --@return boolean Always false.
    --@effect Takes the server away.
    tools.list.run = function(...) away = true return "listing", false end
    -- Run the cases while the functions are replaced.
    --@param none Uses the replaced functions.
    --@return nil No return value.
    --@error Raises at the first wrong outcome.
    local function cases()
        local agent = fixture()
        decisions, requests = { reply(call("a", "list", "{}")), reply() }, {}
        assert(loop.submit(agent, "work on the server"))
        for _ = 1, 12 do assert(agent.retry and #requests == 1) agent.retry() end
        away = false
        agent.retry()
        assert(not agent.running and #requests == 2 and #agent.ui.errors == 0 and agent.session.state == "done")
        equal(select(2, table.concat(agent.ui.notices, " "):gsub("folder_away", "")), 1)
        -- Stop ends the wait at once. An answer from the user is not lost, either.
        agent = fixture()
        decisions, requests = { reply(call("a", "list", "{}")), reply() }, {}
        assert(loop.submit(agent, "stop me") and agent.retry)
        loop.cancel(agent)
        assert(not agent.running and #requests == 1 and #agent.ui.errors == 0)
        equal(agent.session.state, "stopped")
        -- A local folder that is gone ends the task as before.
        agent, network, away = fixture(), false, false
        decisions, requests = { reply(call("a", "list", "{}")), reply() }, {}
        assert(loop.submit(agent, "stick") and not agent.running and #agent.ui.errors == 1)
        -- A chat that was opened while its folder was away can go on once it is back.
        away = true
        agent = fixture()
        assert(not agent.workspace_identity and not loop.available(agent))
        away = false
        decisions, requests = { reply() }, {}
        assert(loop.available(agent) and loop.submit(agent, "back again") and #requests == 1)
        -- A path on another server that is away is refused before anything waits for it.
        agent = fixture()
        decisions, requests = { reply(call("a", "read", '{"path":"\\\\\\\\gone\\\\logs\\\\a.log"}')), reply() }, {}
        assert(loop.submit(agent, "other server"))
        local result = agent.session.messages[3]
        assert(result.is_error and result.content:find("does not answer", 1, true), result.content)
    end
    local ok, why = xpcall(cases, debug.traceback)
    native.fs_identity, native.fs_remote, native.fs_answers, tools.list.run = identity, remote, answers, list
    assert(ok, why)
end)

-- A task that has already made progress waits out an outage of up to half an hour.
--@param none Uses scripted failures of several kinds between two successful replies.
--@return nil No return value.
--@effect Lists the workspace and wakes each retry timer at once.
--@error Raises when the task ends early, a tool repeats, a wrong address is retried for long or an unusable reply ends the task.
test("agent outlasts an interrupted connection", function()
    local agent = fixture()
    local lost = { fail = "receive: connection reset", delay = 0, kind = "network" }
    decisions, requests = { reply(call("a", "list", "{}")), lost, lost, "retry", lost, lost, lost, lost, reply() }, {}
    assert(loop.submit(agent, "long task"))
    local waits = 0
    while agent.retry do waits = waits + 1 agent.retry() end
    equal(waits, 7)
    equal(table.concat(agent.ui.delays, " "), "1 2 4 8 15 30 30")
    equal(#agent.ui.errors, 0)
    equal(#agent.session.messages, 4)
    equal(agent.session.state, "done")
    -- A computer that sleeps while it waits goes on where it was.
    agent = fixture()
    decisions, requests = { reply(call("a", "list", "{}")), lost, lost, lost, reply() }, {}
    local now, shift = native.now_ms, 0
    -- Give a time that jumps ahead during the sleep.
    --@param none No arguments.
    --@return integer Milliseconds.
    native.now_ms = function() return (now() + shift) & 0xffffffff end
    assert(loop.submit(agent, "overnight"))
    shift = 9 * 3600000
    while agent.retry do agent.retry() end
    native.now_ms = now
    equal(#agent.ui.errors, 0)
    equal(agent.session.state, "done")
    -- Going on in a saved conversation, or asking something new over the same connection, is as patient as a running task.
    -- The same holds when only the server in between answers.
    local gone = { fail = "HTTP 502", delay = 0, kind = "gateway" }
    local full = { fail = "HTTP 400: memory guard", delay = 0, kind = "memory" }
    local used = agent.settings.endpoint
    for _, case in ipairs({ { "saved", lost }, { "used", lost }, { "used", gone }, { "used", full } }) do
        agent = fixture()
        if case[1] == "used" then agent.settings.endpoint = used
        else
            agent.session.messages[1] = { role = "user", content = "q" }
            agent.session.messages[2] = { role = "assistant", content = "a", model = "fixture" }
        end
        decisions, requests = {}, {}
        for index = 1, 20 do decisions[index] = case[2] end
        decisions[21] = reply()
        assert(loop.submit(agent, "after the outage"))
        while agent.retry do agent.retry() end
        equal(#agent.ui.errors, 0, case[1])
        equal(#requests, 21, case[1])
        equal(table.concat(agent.ui.notices, " "):find("outage_memory", 1, true) ~= nil, case[2] == full)
    end
    -- The remark names what the attempts together show, not what the last of them happened to be.
    for _, case in ipairs({ { full, lost, "outage_memory" }, { lost, full, "outage_memory" }, { gone, lost, "outage_gateway" },
        { lost, gone, "outage_gateway" }, { lost, lost, "outage" } }) do
        agent = fixture()
        decisions, requests = { reply(call("a", "list", "{}")) }, {}
        for index = 1, 12 do decisions[index + 1] = case[index % 2 + 1] end
        decisions[14] = reply()
        assert(loop.submit(agent, "mixed failures"))
        while agent.retry do agent.retry() end
        equal(#agent.ui.errors, 0)
        equal(table.concat(agent.ui.notices, " "):match("outage[%w_]*"), case[3])
    end
    -- A network that stays away is tried for half an hour, with one remark. A service that refuses is not.
    agent = fixture()
    decisions, requests = { reply(call("a", "list", "{}")) }, {}
    for index = 1, 20 do decisions[index + 1] = lost end
    decisions[22] = reply()
    assert(loop.submit(agent, "long outage"))
    while agent.retry do agent.retry() end
    equal(#agent.ui.errors, 0)
    equal(agent.session.state, "done")
    equal(agent.ui.delays[20], 30)
    equal(select(2, table.concat(agent.ui.notices, " "):gsub("outage", "")), 1)
    agent = fixture()
    decisions, requests = { reply(call("a", "list", "{}")) }, {}
    for index = 1, 80 do decisions[index + 1] = lost end
    assert(loop.submit(agent, "no network at all"))
    while agent.retry do agent.retry() end
    equal(#requests, 1 + 1 + 7 + 60)
    equal(#agent.ui.errors, 1)
    -- Before the first reply the same failure more likely means a wrong address.
    agent = fixture()
    decisions, requests = { lost, lost, lost }, {}
    assert(loop.submit(agent, "wrong address"))
    while agent.retry do agent.retry() end
    equal(#requests, 3)
    equal(#agent.ui.errors, 1)
    -- An empty or malformed reply is asked for twice more. A service may ask for a longer pause.
    agent = fixture()
    local empty = { fail = "The model returned an empty reply.", delay = 0, kind = "reply" }
    decisions, requests = { empty, { fail = "HTTP 429", delay = 60, kind = "service" }, reply() }, {}
    assert(loop.submit(agent, "short"))
    while agent.retry do agent.retry() end
    equal(table.concat(agent.ui.delays, " "), "1 60")
    equal(#agent.ui.errors, 0)
    -- An error that nobody knows is tried twice more on a connection that has just worked, and not on a new one.
    local strange = { fail = "Worker 3 went away", delay = 0, kind = "strange" }
    for _, case in ipairs({ { { reply(call("a", "list", "{}")), strange, strange, reply() }, 0, 4 },
        { { reply(call("a", "list", "{}")), strange, strange, strange }, 1, 4 }, { { strange }, 1, 1 } }) do
        agent = fixture()
        decisions, requests = case[1], {}
        assert(loop.submit(agent, "strange"))
        while agent.retry do agent.retry() end
        equal(#agent.ui.errors, case[2])
        equal(#requests, case[3])
    end
end)

-- A silent request is repeated once when the connection looks dead, but keeps its place while another task may be served.
--@param none Uses conversations with known response times and a clock that is moved by hand.
--@return nil No return value.
--@effect Replaces the timer, the clock, the model call and the cancellation of a request while it runs.
--@error Raises on a missing, early or repeated reconnection.
test("agent reconnects a silent request", function()
    local http = require("yaca.http")
    local after, complete, cancel, now = sched.after, model.complete, http.cancel, native.now_ms
    local shift, checks = 0, {}
    -- Run a turn whose first request stays silent for a while.
    --@param times integer[] Known response times in milliseconds.
    --@param seconds integer Silence before the service answers, unless the program gives up first.
    --@param begun boolean|nil Whether the reply had started before the silence.
    --@param other table|nil Second agent with an open request on the same connection.
    --@return integer Requests that were sent.
    local function turn(times, seconds, begun, other)
        local agent = fixture()
        agent.settings.timeout = 300
        if other then
            agent.settings.endpoint = other.settings.endpoint
            -- Answer the task that made the other conversation a user of this connection.
            --@param none No arguments.
            --@return table Reply.
            model.complete = function() return reply() end
            assert(loop.submit(other, "earlier"))
            other.running, other.request = true, {}
        end
        for index, time in ipairs(times) do
            agent.session.messages[2 * index - 1] = { role = "user", content = "q" }
            agent.session.messages[2 * index] = { role = "assistant", content = "a", model = "fixture", metrics = { ttft = time } }
        end
        local calls, given_up, open = 0, false, true
        checks = {}
        -- End the held request as a cancelled one.
        --@param id integer Request.
        --@return nil No return value.
        --@effect Wakes the scripted model call.
        http.cancel = function(id)
            equal(id, 7)
            given_up = true
            sched.wake("silent")
        end
        -- Hold the first request and answer the next one.
        --@param ... any Arguments of the request.
        --@return table|nil Reply.
        --@return string|nil "cancelled" after the program has given up.
        model.complete = function(...)
            calls = calls + 1
            local hooks = select(5, ...)
            hooks.on_start(7)
            if calls == 1 then
                if begun then hooks.on_event({ type = "text", text = "half" }) end
                sched.wait("silent")
                open = false
                if given_up then return nil, "cancelled" end
            end
            return reply()
        end
        assert(loop.submit(agent, "next"))
        for _ = 1, seconds do
            if not open then break end
            shift = shift + 1000
            local due = checks
            checks = {}
            for _, item in ipairs(due) do
                if item.gone then goto next end
                if now() + shift >= item.at then item.run() else checks[#checks + 1] = item end
                ::next::
            end
        end
        if open then sched.wake("silent") end
        if agent.retry then agent.retry() end
        assert(not agent.running and #agent.ui.errors == 0, agent.ui.errors[1])
        if other then other.running, other.request = false, nil end
        return calls
    end
    -- Move the clock by hand.
    --@param none No arguments.
    --@return integer Milliseconds.
    native.now_ms = function() return (now() + shift) & 0xffffffff end
    -- Keep the timers of the watch and leave the short ones to the program.
    --@param ms integer Delay.
    --@param callback function Action.
    --@return function Cancels the timer.
    sched.after = function(ms, callback)
        if ms < 5000 then return after(ms, callback) end
        local item = { at = now() + shift + ms, run = callback }
        checks[#checks + 1] = item
        -- Forget the timer.
        --@param none Captures the timer.
        --@return nil No return value.
        return function() item.gone = true end
    end
    -- Check quick, slow, unknown, shared and interrupted requests.
    --@param none Uses the replaced functions.
    --@return nil No return value.
    local ok, err = xpcall(function()
        equal(turn({ 2000, 8000, 3000 }, 80), 1, "requests within the usual time")
        equal(turn({ 2000, 8000, 3000 }, 100), 2, "requests after an unusual silence")
        equal(turn({ 2000, 40000, 3000 }, 200), 1, "requests of a slow model")
        equal(turn({ 2000, 40000, 3000 }, 260), 2, "requests after the silence of a slow model")
        equal(turn({ 2000, 3000 }, 280), 1, "requests without known times")
        equal(turn({}, 100, true), 1, "requests during a short pause of a reply")
        equal(turn({}, 200, true), 2, "requests after a reply that stopped arriving")
        equal(turn({ 2000, 8000, 3000 }, 200, false, fixture()), 1, "requests behind another task")
    end, debug.traceback)
    sched.after, model.complete, http.cancel, native.now_ms = after, complete, cancel, now
    assert(ok, err)
end)

-- Continue a reply that was cut off by the output limit, without a message from the user.
--@param none Uses scripted partial replies.
--@return nil No return value.
--@effect Saves and reloads a conversation with several parts of one answer.
--@error Raises for a stopped task, an endless continuation or a part that the reopened conversation loses.
test("agent continues after the output limit", function()
    local agent = fixture()
    -- Construct one part of a long answer.
    --@param text string Visible text.
    --@return table Reply that reached the output limit.
    local function part(text)
        return { text = text, tool_calls = {}, stop_reason = "max_tokens", usage = { input = 5, output = 5 } }
    end
    local dropped = part("")
    dropped.dropped = true
    decisions, requests = { part("one"), dropped, reply(call("a", "list", "{}")), part("two"), reply() }, {}
    assert(loop.submit(agent, "write a long answer"))
    equal(#requests, 5)
    equal(#agent.ui.errors, 0)
    equal(agent.session.state, "done")
    equal(table.concat(agent.ui.notices, " "), "continuing continuing continuing")
    local saved = assert(sessions.load(data, agent.session.id))
    equal(#saved.messages, 7)
    assert(saved.messages[2].truncated and saved.messages[3].truncated and saved.messages[3].content ~= "")
    local history = require("yaca.agent.history")
    assert(history.follow_up(saved.messages, 2) == history.CONTINUE and not history.follow_up(saved.messages, 4))
    agent = fixture()
    decisions, requests = {}, {}
    for index = 1, loop.CONTINUATIONS + 1 do decisions[index] = part("again") end
    assert(loop.submit(agent, "never ends"))
    equal(#requests, loop.CONTINUATIONS + 1)
    equal(agent.session.state, "truncated")
    equal(agent.ui.notices[#agent.ui.notices], "max_tokens")
    assert(loop.can_resume(agent))
end)

-- Some models end their turn with a remark although the task is only half done. One request to go on repairs that.
--@param none Replaces the results of three tools and scripts the model.
--@return nil No return value.
--@effect Runs several short turns and restores the tools.
--@error Raises when an unfinished task ends, a finished one goes on or the request repeats.
test("agent goes on with an unfinished task", function()
    local history = require("yaca.agent.history")
    local exec, write, search = tools.exec.run, tools.write.run, tools.search.run
    -- Take the outcome from the arguments.
    --@param _ table Unused context.
    --@param args table Arguments whose command says ok or bad.
    --@return string Output.
    --@return boolean True for a failure.
    tools.exec.run = function(_, args) return "output", args.command == "bad" end
    -- Accept a change without a file.
    --@param none The context and the arguments are not needed.
    --@return string Confirmation.
    --@return boolean Always false.
    tools.write.run = function() return "Wrote it.", false end
    -- Accept a search without files.
    --@param none The context and the arguments are not needed.
    --@return string Match.
    --@return boolean Always false.
    tools.search.run = function() return "a.txt:1: x", false end
    local bad, good = call("a", "exec", '{"command":"bad"}'), call("b", "exec", '{"command":"ok"}')
    local change, look = call("c", "write", '{"path":"a.txt","content":"x"}'), call("d", "search", '{"query":"x"}')
    -- Play one turn.
    --@param text string First final reply of the model.
    --@param ... table Tool calls before it, one step each.
    --@return integer Requests made.
    --@return table Agent after the turn.
    --@error Propagates an unexpected request.
    local function play(text, ...)
        local agent = fixture()
        agent.settings.permission = "yolo"
        decisions, requests = {}, {}
        for _, item in ipairs({ ... }) do decisions[#decisions + 1] = reply(item) end
        local remark = reply()
        remark.text = text
        decisions[#decisions + 1], decisions[#decisions + 2] = remark, remark
        assert(loop.submit(agent, "repair it"))
        assert(#agent.ui.errors == 0 and not agent.running, agent.ui.errors[1])
        return #requests, agent
    end
    -- Play the cases one after another.
    --@param none Uses the captured calls and helpers.
    --@return nil No return value.
    --@effect Saves the conversations of the cases.
    --@error Raises on a failed check. The caller puts the real tools back first.
    local ok, why = pcall(function()
        -- The failed check was not repeated after the change.
        local count, agent = play("Fixed.", bad, change)
        equal(count, 4)
        equal(table.concat(agent.ui.notices, " "), "unfinished")
        equal(#agent.session.messages, 7)
        equal(history.follow_up(agent.session.messages, 6), history.UNFINISHED)
        equal(history.follow_up(agent.session.messages, 2), nil)
        assert(agent.session.finished and #assert(sessions.load(data, agent.session.id)).messages == 7)
        -- An announcement without the action, also after markup and in Chinese.
        equal(play("Now I check the file:"), 2)
        equal(play("**接下来检查配置：**\n", good), 3)
        equal(play('Next.\n<tool_call>\n{"name": "read"}\n</tool_call>\n'), 2)
        -- Everything here is finished, or at least reported.
        for _, calls in ipairs({ { bad, change, good }, { bad, change, look }, { bad }, { change }, { good, change }, { bad, look }, {} }) do
            count, agent = play("Port: 8080", table.unpack(calls))
            equal(count, #calls + 1)
            equal(#agent.ui.notices, 0)
        end
        -- Removing a temporary file is no check, and a refused command no failure.
        equal(play("Fixed.", bad, change, call("e", "delete", '{"path":"none.txt"}')), 5)
        agent = fixture()
        agent.settings.permission = "yolo"
        agent.session.messages = { { role = "user", content = "x" },
            { role = "assistant", content = "", tool_calls = { bad, change } },
            { role = "tool", tool_call_id = "a", name = "exec", content = "denied", is_error = true, decision = "deny" },
            { role = "tool", tool_call_id = "c", name = "write", content = "Wrote it." },
            { role = "assistant", content = "Fixed." } }
        assert(not history.unfinished(agent.session.messages))
        agent.session.messages[3].decision = "allow"
        assert(history.unfinished(agent.session.messages))
        -- Neither text nor a call: the model wrote its call while thinking. It is told so, a few times if needed.
        equal(history.follow_up({ { role = "assistant", content = " \n" } }, 1), history.EMPTY)
        agent = fixture()
        decisions, requests = { reply(look), reply(), reply() }, {}
        decisions[2].text = " \n"
        assert(loop.submit(agent, "repair it"))
        equal(#requests, 3)
        equal(agent.session.state or "done", "done")
        agent = fixture()
        decisions, requests = {}, {}
        for index = 1, loop.REMINDERS + 1 do decisions[index] = reply() decisions[index].text = "" end
        assert(loop.submit(agent, "repair it"))
        equal(#requests, loop.REMINDERS + 1)
        equal(agent.ui.notices[#agent.ui.notices], "empty_reply")
        equal(agent.session.state, "paused")
        assert(loop.can_resume(agent) and loop.can_resume(fixture(assert(sessions.load(data, agent.session.id)))))
        decisions, requests = { reply() }, {}
        assert(loop.resume(agent) and #requests == 1 and agent.session.state ~= "paused")
        -- After a real step the next remark counts anew, but a turn is not repaired without end.
        agent = fixture()
        decisions, requests = {}, {}
        for index = 1, 2 * loop.REMINDERS + 2 do
            decisions[index] = index % 2 == 0 and reply(call("s" .. index, "search", '{"query":"' .. index .. '"}')) or reply()
            if index % 2 == 1 then decisions[index].text = "Next step:" end
        end
        assert(loop.submit(agent, "repair it"))
        equal(#requests, 2 * loop.REMINDERS + 1)
        -- When the request to go on fails or is stopped, the task stays open, also after the program was started again.
        for _, case in ipairs({ { "error", { fail = "HTTP 400" } }, { "stopped", { wait = "goes-on" } } }) do
            agent = fixture()
            agent.settings.permission = "yolo"
            local remark = reply()
            remark.text = "Now I check the file:"
            decisions, requests = { remark, case[2] }, {}
            assert(loop.submit(agent, "repair it"))
            if case[1] == "stopped" then
                loop.cancel(agent)
                sched.wake("goes-on")
            end
            equal(#requests, 2)
            equal(agent.session.state, case[1])
            assert(not agent.running and agent.session.finished and loop.can_resume(agent))
            local reopened = fixture(assert(sessions.load(data, agent.session.id)))
            equal(reopened.session.state, case[1])
            decisions, requests = { reply() }, {}
            assert(loop.can_resume(reopened) and loop.resume(reopened))
            equal(#requests, 1)
            equal(reopened.session.state, "answered")
            equal(history.follow_up(reopened.session.messages, 2), history.UNFINISHED)
            assert(#reopened.session.messages == 3 and not loop.can_resume(reopened))
        end
    end)
    tools.exec.run, tools.write.run, tools.search.run = exec, write, search
    assert(ok, why)
end)

-- A service may have a smaller window than the connection setting says, or count tokens differently.
--@param none Uses a scripted refusal, a scripted summary and a synthetic long history.
--@return nil No return value.
--@effect Shortens the in-memory model view once and lowers the window for this conversation.
--@error Raises when the task stops at the refusal, asks twice, forgets the reported limit or applies it to another model.
test("agent recovers from a context overflow", function()
    local refusal = "HTTP 400: This model's maximum context length is 32768 tokens. However, your messages resulted in 40012 tokens."
    equal(model.overflow(refusal), 32768)
    equal(model.overflow("HTTP 400: prompt is too long: 210000 tokens > 200000 maximum"), 200000)
    equal(model.overflow("HTTP 413: input is too long for this context window"), 0)
    equal(model.overflow("HTTP 400: Unsupported parameter: temperature"), nil)
    equal(model.overflow("HTTP 503: context length service unavailable"), nil)
    local session = sessions.new(root)
    for index = 1, 6 do
        session.messages[index * 2 - 1] = { role = "user", content = "question " .. index }
        session.messages[index * 2] = { role = "assistant", content = string.rep("answer ", 900) }
    end
    local agent = fixture(session)
    decisions, requests = { { fail = refusal }, reply(), reply() }, {}
    assert(loop.submit(agent, "one more"))
    equal(#agent.ui.errors, 0)
    equal(#requests, 3)
    equal(agent.learned.window, 32768)
    assert(table.concat(agent.ui.notices, " "):find("window_reduced", 1, true))
    assert(requests[3].count < 13, "the retry sent the whole history again")
    -- The reported limit stays in force: a growing conversation is summarized before the service has to refuse it again.
    local long = { text = string.rep("answer ", 5400), tool_calls = {}, usage = { output = 9450 } }
    agent.ui.notices, decisions, requests = {}, { long, long, long, reply(), reply() }, {}
    for index = 1, 4 do assert(loop.submit(agent, "more " .. index), agent.ui.errors[1]) end
    local said = table.concat(agent.ui.notices, " ")
    assert(said:find("compacting_auto", 1, true) and not said:find("compacting_full", 1, true), "limit forgotten: " .. said)
    assert(#requests == 5 and #agent.ui.errors == 0, #requests .. " requests")
    -- It belongs to that model only. Another one uses the window of its own connection.
    agent.settings.model = "roomier"
    agent.ui.notices, decisions, requests = {}, { long, long, long, reply() }, {}
    for index = 1, 4 do assert(loop.submit(agent, "again " .. index), agent.ui.errors[1]) end
    assert(#requests == 4 and #agent.ui.errors == 0, #requests .. " requests: " .. table.concat(agent.ui.notices, " "))
    agent = fixture()
    decisions, requests = { { fail = refusal }, { fail = refusal } }, {}
    assert(loop.submit(agent, "short"))
    equal(#requests, 2)
    equal(#agent.ui.errors, 1)
    -- When yaca itself finds that a request does not fit, no service has refused anything. Another summary would fail like the first.
    local i18n = require("yaca.i18n")
    local language = i18n.language
    for _, choice in ipairs({ "en", "zh" }) do
        i18n.choose(choice, 0)
        local long = sessions.new(root)
        for index = 1, 6 do
            long.messages[index * 2 - 1] = { role = "user", content = "question " .. index }
            long.messages[index * 2] = { role = "assistant", content = string.rep("answer ", 5400) }
        end
        agent = fixture(long)
        agent.settings.context_window = 8192
        decisions, requests = {}, {}
        for index = 1, 9 do decisions[index] = { fail = "HTTP 400: no" } end
        assert(loop.submit(agent, "too long"))
        local count, notices = #requests, table.concat(agent.ui.notices, " ")
        i18n.choose(language, 0)
        assert(select(2, notices:gsub("compact_failed", "")) == 1 and not notices:find("compacting_full", 1, true), notices)
        assert(#agent.ui.errors == 1 and agent.ui.errors[1]:find("8192", 1, true) and count <= 2, count .. tostring(agent.ui.errors[1]))
    end
end)

-- Without a summary the oldest results shrink first, so a long task can still go on.
--@param none Uses a synthetic history larger than its window.
--@return nil No return value.
--@error Raises when the view does not fit, loses a message pair, or changes the newest step or the saved history.
test("agent sheds old results when no summary is available", function()
    local messages = { { role = "user", content = "task" } }
    for index = 1, 8 do
        messages[#messages + 1] = { role = "assistant", content = "", tool_calls = { call("c" .. index, "read", "{}") } }
        messages[#messages + 1] = { role = "tool", tool_call_id = "c" .. index, content = string.rep("line " .. index .. "\n", 700) }
    end
    local before = #messages[3].content
    local view, free = compact.request_view(messages, 9000)
    assert(free >= 512 and #view == #messages, free)
    assert(#view[3].content < 400 and view[3].content:find("shortened", 1, true) and view[3].tool_call_id == "c1")
    equal(view[#view].content, messages[#messages].content)
    equal(#messages[3].content, before)
    local same = compact.request_view(messages, 200000)
    equal(same, messages)
end)

-- The backoff timer must be interruptible and a cancelled retry must not send a request.
--@param none No arguments.
--@return nil No return value.
--@effect Arms and cancels native timers in two independent turns.
--@error Raises if Stop or a new instruction leaves a timer or duplicate request behind.
test("agent cancellable retry", function()
    local agent = fixture()
    decisions, requests = { "retry", "retry", reply() }, {}
    assert(loop.submit(agent, "retry"))
    assert(agent.retry and agent.ui.notices[1] == "retrying")
    loop.cancel(agent)
    assert(not agent.running and not agent.retry)
    equal(#requests, 1)
    assert(loop.resume(agent) and agent.retry)
    assert(loop.steer(agent, "new direction", "insert"))
    equal(#requests, 3)
    equal(spoken(requests[3]), "new direction")
    assert(not agent.running and not agent.retry)
    equal(#agent.ui.errors, 0)
end)

-- Summarize complete older tool batches of one long request without splitting the newest pair.
--@param none No arguments.
--@return nil No return value.
--@effect Runs a scripted summary operation and mutates the in-memory test history.
--@error Raises if the active request or newest tool group is lost or re-summarized.
test("agent long single turn compaction", function()
    local session = { usage = { input = 100, output = 12 }, messages = {
        { role = "user", content = "keep this request" },
        { role = "assistant", content = "", tool_calls = { call("old", "list", "{}") } },
        { role = "tool", tool_call_id = "old", is_error = true, content = string.rep("old", 5000) },
        { role = "assistant", content = "", tool_calls = { call("new", "list", "{}") } },
        { role = "tool", tool_call_id = "new", content = "newest" },
    } }
    local before = session.messages
    decisions, requests = { reply(), reply() }, {}
    assert(compact.needed(session, 4096, 0))
    -- Simulate a stop just as the first summary finishes.
    --@param none No arguments.
    --@return boolean Always true to discard the first result.
    local function cancelled() return true end
    assert(not compact.run(session, {}, 4096, { cancelled = cancelled }))
    equal(session.messages, before)
    equal(session.usage.input, 100)
    equal(session.usage.output, 12)
    assert(compact.run(session, {}, 4096, {}))
    equal(session.usage.input, 121)
    equal(session.usage.output, 15)
    assert(requests[2].content:find("TOOL FAILED: ", 1, true))
    equal(session.messages[3], before[1])
    equal(session.messages[4], before[4])
    equal(session.messages[5], before[5])
    assert(not requests[2].content:find("newest"))
    assert(not compact.needed(session, 4096, 5000))
end)

-- Retain the opening task across repeated summaries even when the model omits identifiers.
--@param none Uses a synthetic long UTF-8 first message and two summary replies.
--@return nil No return value.
--@effect Replaces the model view twice and round-trips it through Context XML.
--@error Rejects a missing identifier, invalid UTF-8, a repeated excerpt or an unbounded first message.
test("agent repeated summary keeps a bounded opening reference", function()
    local session = sessions.new(root)
    local original = "CASE_A17 " .. string.rep("中", 1500) .. " TAIL_82"
    session.messages = { { role = "user", content = original }, { role = "assistant", content = "ok" },
        { role = "user", content = "next" }, { role = "assistant", content = "done" } }
    decisions, requests = { reply(), reply() }, {}
    assert(compact.run(session, {}, 8192, {}))
    local xml = require("yaca.context")
    session.hash = "ABCDEF1234567890"
    session = xml.decode(xml.encode(session, "Task", 1, session.created))
    local last = { role = "user", content = "final" }
    table.insert(session.messages, last)
    table.insert(session.facts, last)
    assert(compact.run(session, {}, 8192, {}))
    local summary = session.messages[1].content
    local _, copies = summary:gsub("CASE_A17", "")
    assert(#summary < 700 and utf8.len(summary) and copies == 1 and summary:find("TAIL_82", 1, true))
    assert(session.facts[1].content == original and session.messages[3] == last)
end)

-- A live mode change blocks outstanding tool calls and changes the very next request.
--@param none No arguments.
--@return nil No return value.
--@effect Switches profiles inside a suspended mock model, then inspects the resulting saved reply.
--@error Raises on an out-of-mode approval, stale tool list or stale system prompt.
test("live profile boundary", function()
    local agent = fixture()
    local first = reply(call("denied", "write", '{"path":"forbidden.txt","content":"unexpected"}'))
    first.wait = "test-live-profile"
    decisions, requests = { first, reply() }, {}
    assert(loop.submit(agent, "inspect"))
    agent.settings.permission = "readonly"
    assert(sched.wake(first.wait))
    equal(#agent.ui.approvals, 0)
    assert(agent.session.messages[3].is_error)
    -- Installed PowerShell editions are always offered in the standard profile.
    local installed = 0
    for _ in pairs(tools.shells(true)) do installed = installed + 1 end
    equal(requests[1].tools, 11 + installed)
    equal(requests[2].tools, 5)
    assert(requests[1].system:find("Std:", 1, true) and requests[2].system:find("Readonly:", 1, true))
    assert(not native.fs_stat(util.join(root, "forbidden.txt")))
end)

-- Guidance joins the next model decision while a queued task waits until the current answer ends.
--@param none No arguments.
--@return nil No return value.
--@effect Suspends a simulated model, requests a file listing, submits both delivery types and reloads the resulting XML.
--@error Raises if guidance cancels the model or a queued instruction reaches the wrong request.
test("guide and queue", function()
    local agent = fixture()
    local active = reply(call("a", "list", "{}"))
    active.wait = "test-guide"
    decisions, requests = { active, reply(), reply() }, {}
    assert(loop.submit(agent, "first"))
    assert(loop.steer(agent, "third", "queue"))
    assert(loop.steer(agent, "second"))
    assert(not agent.steered and #requests == 1)
    assert(sched.wake(active.wait))
    equal(#requests, 3)
    equal(spoken(requests[2]), "second")
    equal(spoken(requests[3]), "third")
    local saved = assert(sessions.load(data, agent.session.id))
    equal(saved.messages[3].role, "tool")
    equal(saved.messages[4].content, "second")
    equal(saved.messages[4].delivery, "guide")
    equal(saved.messages[6].content, "third")
    equal(saved.messages[6].delivery, "queue")
    assert(not agent.running and #agent.ui.errors == 0)
end)

-- A file created or modified during user review is no longer the operation the user saw.
--@param none Uses the ordinary asynchronous decision and scratch files.
--@return nil No return value.
--@effect Changes the proposed target between the modal-free prompt and the answer.
--@error Rejects a stale write, a stale deletion or a dropped result.
test("changed target during approval", function()
    local path = util.join(root, "pending.txt")
    local agent = fixture()
    decisions, requests = { reply(call("a", "write", '{"path":"pending.txt","content":"proposed"}'),
        call("b", "delete", '{"path":"pending.txt"}')), reply() }, {}
    assert(loop.submit(agent, "review each operation"))
    assert(native.fs_write(path, "external", true))
    loop.answer(agent, agent.pending_question, "allow")
    equal(native.fs_read(path), "external")
    assert(native.fs_write(path, "external again"))
    loop.answer(agent, agent.pending_question, "allow")
    equal(native.fs_read(path), "external again")
    assert(not agent.running and #agent.ui.approvals == 2)
    for i = 3, 4 do
        local msg = agent.session.messages[i]
        assert(msg.is_error and msg.content:find("changed", 1, true))
    end
end)

-- A change of the mode decides an open question. An answer to the old question no longer counts.
--@param none Uses the ordinary asynchronous decision and scratch files.
--@return nil No return value.
--@effect Writes and refuses synthetic files under changing modes.
--@error Rejects a lost action, one that runs against the new mode or a question that stays open.
test("mode change during approval", function()
    local agent = fixture()
    decisions, requests = { reply(call("a", "write", '{"path":"mode-a.txt","content":"A"}'),
        call("b", "write", '{"path":"mode-b.txt","content":"B"}'), call("c", "write", '{"path":"mode-c.txt","content":"C"}')), reply() }, {}
    assert(loop.submit(agent, "write three files"))
    equal(#agent.ui.approvals, 1)
    agent.settings.permission = "yolo"
    loop.answer(agent, agent.pending_question, "again")
    assert(not agent.running and #agent.ui.approvals == 1)
    for _, name in ipairs({ "a", "b", "c" }) do equal(native.fs_read(util.join(root, "mode-" .. name .. ".txt")), name:upper()) end
    agent = fixture()
    decisions, requests = { reply(call("d", "write", '{"path":"mode-d.txt","content":"D"}')), reply() }, {}
    assert(loop.submit(agent, "write another file"))
    agent.settings.permission = "readonly"
    loop.answer(agent, agent.pending_question, "review_allow")
    assert(not agent.running and #agent.ui.approvals == 1)
    assert(agent.session.messages[3].is_error and not native.fs_stat(util.join(root, "mode-d.txt")))
end)

-- Agent file tools cannot accidentally include their own settings in a broad workspace operation.
--@param none Uses a synthetic installation nested under the fixture workspace.
--@return nil No return value.
--@effect Writes a generated marker and proposes only local fixture reads.
--@error Rejects disclosure through direct access or recursive search.
test("portable data is outside direct agent file operations", function()
    local agent = fixture()
    assert(native.fs_write(util.join(data, "internal.ini"), "FIXTURE_NOT_FOR_MODEL"))
    decisions, requests = { reply(call("a", "read", '{"path":"data/internal.ini"}'),
        call("b", "search", '{"path":".","glob":"*.ini","query":"FIXTURE_NOT_FOR_MODEL"}')), reply() }, {}
    assert(loop.submit(agent, "inspect workspace"))
    assert(agent.session.messages[3].is_error)
    for i = 3, 4 do
        local msg = agent.session.messages[i]
        assert(not msg.content:find("FIXTURE_NOT_FOR_MODEL", 1, true))
    end
end)

-- Fit real tool definitions, mandatory policy and a short task into a small connection.
--@param none Uses local files and the real request builder with a scripted model.
--@return nil No return value.
--@effect Writes private histories and removes each generated instruction file.
--@error Rejects a missing tool, silent clipping, stale Lua preference or lost policy.
test("small standard windows and explicit instruction omissions", function()
    for _, row in ipairs({ {4096,0}, {8192,8192}, {128000,34000} }) do
        local agent = fixture()
        agent.settings.context_window = row[1]
        agent.settings.control_mode = "control"
        agent.settings.prompt_rules = { prefer_lua = false }
        local file = util.join(root, "AGENTS.md")
        if row[2] > 0 then assert(native.fs_write(file, ("a"):rep(row[2]))) end
        decisions, requests = { reply(call("read1", "list", "{}")), reply() }, {}
        assert(loop.submit(agent, "Hi"))
        if row[2] > 0 then assert(native.fs_remove(file)) end
        equal(#requests, 2, agent.ui.errors[1])
        local system = requests[1].system
        assert(system:find("Std:") and system:find("Never delete", 1, true))
        assert(system:find("OutsideWorkspace=review") and not system:find("Prefer built-in Lua", 1, true))
        assert(requests[1].tools >= 10)
        if row[2] > 0 then
            assert(system:find("AGENTS.md",1,true) and system:find("truncated",1,true))
            equal(agent.ui.notices[1], "instructions_shortened")
        end
    end
end)

-- Verify that the startup masking rule is enforced before the second request and the XML checkpoint.
--@param none Uses a dummy credential, never the user's profile.
--@return nil No return value.
--@effect Writes and reads synthetic input and private history.
--@error Raises if any marker survives on the wire or disk, or ordinary lines are lost.
test("mask tool results before delivery and storage", function()
    local agent = fixture()
    agent.settings.startup = { prompt = { rules = { mask_secrets = true } } }
    local sample = 'password=DEMO_ONLY_1\r\n"api_key": "DEMO_ONLY_2",\r\nAuthorization: Bearer DEMO_ONLY_3\r\n'
        .. '-----BEGIN PRIVATE KEY-----\r\nDEMO_ONLY_4\r\n-----END PRIVATE KEY-----\r\nordinary=value'
    assert(native.fs_write(util.join(root, "example.ini"), sample))
    decisions, requests = { reply(call("safe", "read", '{"path":"example.ini"}')), reply() }, {}
    assert(loop.submit(agent, "inspect"))
    local xml = assert(native.fs_read(assert(sessions.path(data, agent.session.id))))
    for _, value in ipairs({requests[2].content, xml}) do
        assert(not value:find("DEMO_ONLY",1,true) and value:find("ordinary=value",1,true))
        assert(value:find("[redacted]",1,true))
    end
    equal(native.fs_read(util.join(root, "example.ini")), sample)
end)

-- Check the last request independently of prior successes, even after reopening a saved generation.
--@param none Uses a successful lookup, a plain answer and a blocked operation.
--@return nil No return value.
--@effect Commits each generation and checks its latest persisted outcome.
--@error Rejects treating an unsupported answer as a verified operation or automatically repeating it.
test("separate text answers from successful tool use", function()
    local agent = fixture()
    agent.settings.permission = "readonly"
    decisions, requests = {reply(call("list1", "list", "{}")),reply(),reply(),
        reply(call("failed1","read",'{"path":"not-here.xyz"}')),reply()}, {}
    assert(loop.submit(agent, "List files"))
    equal(agent.session.state, "done")
    for _, task in ipairs({"Read fact.txt and report the exact value", "Check not-here.xyz"}) do
        assert(loop.submit(agent, task))
        equal(agent.session.state, "answered")
        equal(assert(sessions.load(data,agent.session.id)).state, "answered")
        assert(not loop.can_resume(agent))
    end
    equal(#requests, 5)
end)

model.complete, sched.slices = original, slices
