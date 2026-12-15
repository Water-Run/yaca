--[[
Author: WaterRun
Date: 2026-12-16
File: teams.lua
Description: Drive the real child loops with deterministic model replies, overlapping file targets, forged resumes, competing approvals and bounded reports.
]]

local test, equal, fixture, root, data = ...
local native = require("yaca.native")
local model = require("yaca.model")
local team = require("yaca.agent.team")
local delegate = require("yaca.agent.delegate")
local sched = require("yaca.sched")
local loop = require("yaca.agent.loop")
local compact = require("yaca.agent.compact")
local tools = require("yaca.agent.tools")
local config = require("yaca.config")
local json = require("yaca.json")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local responses, seen
local prior = model.complete

-- Return a deterministic final answer or one native call with a unique id for this turn.
--@param name string Plain answer, or the tool name when arguments are present.
--@param args table|nil Arguments of the single requested call.
--@return table A protocol-neutral response with fixed token usage.
local function answer(name, args)
    local calls = args and { { id = util.hex(native.random_bytes(8)), name = name, arguments = json.encode(args) } } or {}
    return { text = args and "" or name, tool_calls = calls, usage = { input = 11, output = 4 } }
end

-- Create a response requesting several independent tasks at once.
--@param ... table Task specifications, in intended submission order.
--@return table One model batch.
local function batch(...)
    return answer("delegate", { tasks = json.array({ ... }) })
end

-- Capture exactly the request boundaries seen by either transport.
--@param options table Current model options.
--@param system string Built system prompt.
--@param messages table Message view of this agent.
--@param definitions table Tools permitted on this request.
--@param hooks table Unused transport events.
--@return table|nil Next reply, nil for a deliberate tool-free failure.
--@return string|nil Synthetic failure description.
--@effect Records a snapshot of the model input and consumes one response.
--@error Rejects any unexpected request.
model.complete = function(options, system, messages, definitions, hooks)
    local schema = {}
    for _, tool in ipairs(definitions) do schema[tool.name] = tool end
    seen[#seen + 1] = { system = system, tools = schema, messages = json.encode(messages) }
    local next_reply = table.remove(responses, 1)
    if next_reply == false then return nil, "HTTP 503: PRIVATE_DIAGNOSTIC" end
    assert(next_reply, "unexpected child or repeated parent call")
    if next_reply.wait then sched.wait(next_reply.wait) end
    return next_reply
end

-- Start an isolated, synthetic primary agent with a deliberately pending change of prompt style.
--@param style string Style active at startup.
--@param saved table|nil Previous conversation for an explicit continuation.
--@return table Agent with a dedicated workspace and no external model connection.
--@effect Resets the per-test request and response captures.
local function parent(style, saved)
    responses, seen = {}, {}
    local a = fixture(saved)
    a.settings.subagents, a.settings.sub_use, a.settings.sub_limit = true, 2, 3
    a.settings.permission = "user"
    a.settings.user_rules = { Read = "allow", Write = "confirm", Delete = "deny", Shell = "deny", OutsideWorkspace = "deny" }
    a.settings.prompt_style = style == "Pi" and "DSH" or "Pi"
    a.settings.startup = { subagents = true, prompt = { style = style, user = "TEAM_USER_RULE", rules = { brief = true } } }
    return a
end

-- Check each startup style across the planner, specialist, and manual report boundaries.
--@param none Uses one role-constrained, single-child batch per style.
--@return nil No return value.
--@effect Saves synthetic conversations to the disposable test folder.
--@error Rejects stale instructions, leaked parent history, active tools on a manual handoff or authority escalation.
test("all five collaboration styles and reporting contracts", function()
    local leads, children, summaries = {}, {}, {}
    for _, style in ipairs(config.styles) do
        local a = parent(style)
        a.settings.sub_policy, a.settings.sub_mode = "fixed", "yolo"
        responses = { batch({ task = "CHECK", role = "review", mode = "yolo" }), answer("ONE"), answer("ACK"),
            answer("TWO"), answer("MANUAL_ACK") }
        assert(loop.submit(a, "PRIVATE_PARENT"))
        assert(not a.running and #seen == 3 and not a.failed, table.concat(a.ui.errors))
        local child = a.session.workers[1]
        equal(child.mode, "readonly")
        assert(seen[1].tools.delegate and seen[2].tools.read and not seen[2].tools.write)
        assert(not seen[2].tools.delegate and not seen[2].tools.yaca)
        assert(not seen[2].messages:find("PRIVATE_PARENT") and seen[2].system:find("TEAM_USER_RULE"))
        assert(seen[2].system:find(style .. " approach", 1, true))
        assert(seen[2].system:find("child agent #1 (review)", 1, true))
        assert(loop.assign(a, "/sub second", "second", nil, "explore"))
        equal(#seen, 5)
        assert(not next(seen[5].tools) and seen[5].messages:find("TWO"))
        assert(seen[4].system:find("child agent #2 (explore)", 1, true))
        local lead = seen[1].tools.delegate.description
        local role = seen[2].system:match("child agent #1(.*)$")
        local summary = seen[5].system:match("The user dispatched(.*)$")
        assert(not leads[lead] and not children[role] and not summaries[summary], style)
        leads[lead], children[role], summaries[summary] = true, true, true
        equal(delegate.active(), 0)
    end
end)

-- A continuation after restart must reuse the original identity without leaking its sibling or any grant.
--@param none Uses two child records in the same conversation.
--@return nil No return value.
--@effect Persists a batch, reloads XML and attempts invalid and valid follow-up assignments.
--@error Rejects partial batch creation, duplicate child history, an invalid target or a changed role.
test("atomic resume routing and child accounting across restart", function()
    local a = parent("DSH")
    responses = { batch({ task = "first", role = "explore" }, { task = "second", role = "implement" }),
        answer("FIRST_ONLY"), answer("SECOND_ONLY"), answer("ack") }
    assert(loop.submit(a, "dispatch"))
    local b = parent("DSH", assert(sessions.load(data, a.session.id)))
    local one, two = table.unpack(b.session.workers)
    equal(one.role, "explore")
    equal(two.usage.input, 11)
    two.closed = true
    responses = { batch({ task = "unwanted" }, { task = "closed", resume = 2 }), answer("none"),
        batch({ task = "missing", resume = 7 }), answer("none"),
        batch({ task = "next", resume = 1 }), answer("CONTINUED"), answer("ack") }
    for _, input in ipairs({ "closed", "missing", "again" }) do assert(loop.submit(b, input)) end
    equal(#seen, 7)
    equal(#b.session.workers, 2)
    assert(seen[6].messages:find("FIRST_ONLY") and not seen[6].messages:find("SECOND_ONLY"))
    assert(not seen[6].tools.write and not seen[6].tools.delegate)
    equal(one.answer, "CONTINUED")
    local report = assert(json.decode(b.session.messages[#b.session.messages - 1].content)).agent_reports[1]
    assert(report.id == 1 and report.previous == "FIRST_ONLY" and report.answer == "CONTINUED")
    equal(one.usage.input, 22)
    equal(one.usage.output, 8)
    equal(two.answer, "SECOND_ONLY")
    local saved = assert(sessions.load(data, a.session.id))
    assert(saved.workers[2].closed and saved.workers[1].usage.output == 8)
    equal(#delegate.thread(saved.workers[1]), 4)
    equal(delegate.active(), 0)
end)

-- Simulate two authorized workers editing the same file using different path spellings.
--@param none Uses only direct write tools inside the disposable workspace.
--@return nil No return value.
--@effect Creates one synthetic marker, then attempts a sibling overwrite.
--@error Rejects overwritten content, loss of individual failure evidence or disclosure of private diagnostics.
test("sibling write claims and partial failures", function()
    local a = parent("CodeX")
    a.settings.user_rules.Write = "allow"
    responses = { batch({ task = "one", role = "implement" }, { task = "two" }, { task = "three" }),
        answer("write", { path = "shared.txt", content = "FIRST" }), answer("written"),
        answer("write", { path = ".\\SHARED.txt", content = "LOST" }), answer("blocked"), false, answer("ack") }
    assert(loop.submit(a, "independent files"))
    equal(native.fs_read(util.join(root, "shared.txt")), "FIRST")
    assert(seen[5].messages:find("Overlapping edit blocked", 1, true))
    local result = a.session.messages[3]
    assert(result.is_error and not result.content:find("PRIVATE_DIAGNOSTIC"))
    local reports = assert(json.decode(result.content)).agent_reports
    equal(reports[2].failed_steps, 1)
    equal(reports[3].reason, "HTTP 503")
    equal(reports[3].state, "error")
    equal(a.session.workers[3].failure, "503")
    equal(delegate.active(), 0)
end)

-- A queued sibling must be stoppable while the first child still owns a decision.
--@param none Uses synthetic write calls that must never be performed.
--@return nil No return value.
--@effect Cancels a queued worker, then tightens the parent's permissions during approval.
--@error Rejects a slot leak, an approval sent to a different child or any file mutation.
test("cancel blocked child without consuming another approval", function()
    local a = parent("Pi")
    responses = { batch({ task = "hold" }, { task = "cancel" }),
        answer("write", { path = "blocked1", content = "no" }),
        answer("write", { path = "blocked2", content = "no" }), answer("denied"), answer("parent") }
    assert(loop.submit(a, "wait"))
    local first, second = table.unpack(a.session.workers)
    assert(a.pending_question and a.children[second].waiting_action)
    local key = a.pending_question
    assert(delegate.stop(a, second))
    equal(second.state, "stopped")
    assert(a.pending_question == key and a.reviewer == a.children[first])
    equal(delegate.active(), 1)
    a.settings.permission = "readonly"
    delegate.revise(a)
    loop.answer(a, key, "allow")
    assert(not a.running and not a.pending_question)
    equal(delegate.active(), 0)
    assert(not native.fs_stat(util.join(root, "blocked1")) and not native.fs_stat(util.join(root, "blocked2")))
end)

-- Keep the first and last facts of every child when the parent has little context remaining.
--@param none Uses five oversized multilingual reports, with control bytes that expand in JSON.
--@return nil No return value.
--@error Rejects a damaged JSON handoff or a missing middle worker.
test("fair handoff budget and identity coverage", function()
    local reports = {}
    for i = 1, 5 do
        reports[i] = { id = i, role = "general", mode = "readonly", steps = i, state = "done",
            answer = "HEAD" .. i .. string.rep("段\n", 4000) .. "TAIL" .. i }
    end
    local full = team.pack(reports, 28000)
    local short = team.fit(full, 2200)
    assert(#short <= 2200 and utf8.len(short))
    local view = compact.request_view({ { role = "tool", name = "delegate", content = full } }, 1600)
    for _, raw in ipairs({ full, short, view[1].content }) do
        local list = assert(json.decode(raw)).agent_reports
        for i = 1, 5 do
            assert(list[i].answer:find("HEAD" .. i) and list[i].answer:find("TAIL" .. i))
        end
    end
    local tiny = team.fit(full, 128)
    for i = 1, 5 do assert(tiny:find("#" .. i, 1, true)) end
end)

-- Reject fabricated role names, role changes on resume and quoted requests in explicit-only mode.
--@param none No external state.
--@return nil No return value.
--@error Rejects accepted malformed fields or an undetected opt-out.
test("role schema and explicit dispatch intent", function()
    for _, args in ipairs({ { task = "task", role = "owner" }, { task = "task", resume = 0 },
        { task = "task", resume = "1" }, { task = "task", resume = 2, mode = "yolo" },
        { task = "task", resume = 1, role = "general" } }) do
        assert(not tools.arguments(tools.delegate, json.encode({ tasks = json.array({ args }) })))
    end
    assert(not delegate.valid({ { task = "same", resume = 1 }, { task = "other", resume = 1 } }, 3))
    local a = parent("Pi")
    a.session.workers = { { number = 1 }, { number = 2, closed = true } }
    local task, role = delegate.assignment(a, "--role=review 检查变更")
    assert(task == "检查变更" and role == "review")
    assert(select(4, delegate.assignment(a, "--role=unknown work")) == "workers_bad_role")
    assert(select(3, delegate.assignment(a, "--resume=1 check")) == a.session.workers[1])
    assert(select(4, delegate.assignment(a, "--resume=2 check")) == "workers_missing")
    assert(select(4, delegate.assignment(a, "--resume=0 check")) == "workers_bad_number")
    assert(select(4, delegate.assignment(a, "--resume=99 check")) == "workers_bad_number")
    for _, refusal in ipairs({ "禁用子代理", "本次不要调用子代理", "子代理先关闭，改为手动", "No delegation." }) do
        assert(not delegate.requested({ { role = "user", content = refusal } }, true), refusal)
    end
    for _, text in ipairs({ "Explain how to use a subagent", "说明子代理的作用", "Show " .. string.char(96) .. "use a subagent" .. string.char(96) }) do
        assert(not delegate.requested({ { role = "user", content = text } }), text)
    end
end)

-- Read a real XML checkpoint while the rest of the batch is still waiting for a model.
--@param none Uses a private conversation and one explicitly suspended model response.
--@return nil No return value.
--@effect Saves partial and final checkpoints, then releases the waiting coroutine.
--@error Rejects a lost completed child, a fabricated second result, double accounting or a replay.
test("completed child survives a sibling interruption", function()
    local a = parent("OpenCode")
    local late = answer("LATE")
    late.wait = "child-late"
    responses = { batch({ task = "now" }, { task = "later" }), answer("DURABLE"), late, answer("summary") }
    assert(loop.submit(a, "check both"))
    local snapshot = assert(sessions.load(data, a.session.id))
    assert(a.running and sched.wake("child-late"))
    equal(snapshot.workers[1].answer, "DURABLE")
    equal(snapshot.workers[1].state, "done")
    equal(snapshot.workers[2].state, "interrupted")
    local slot = snapshot.messages[3]
    local reports = assert(json.decode(slot.content)).agent_reports
    assert(slot.is_error and reports[1].answer == "DURABLE" and reports[2].state == "interrupted")
    assert(not slot.content:find("LATE"))
    assert(not a.running and not a.session.messages[3].is_error)
    equal(a.session.usage.input, 44)
    equal(delegate.active(), 0)
end)

-- Preserve the manual handoff boundary even when guidance arrives before the report.
--@param none Uses an explicitly suspended worker and a hostile report decision.
--@return nil No return value.
--@effect Sends guidance and tries to write only to a synthetic fixture path.
--@error Rejects authority gained via guidance, a late write or stale reporting state.
test("manual report stays tool free after steering", function()
    local a = parent("CodeX")
    local waiting = answer("RETURNED")
    waiting.wait = "child-guide"
    a.settings.user_rules.Write = "allow"
    responses = { waiting, answer("write", { path = "manual-forbidden.txt", content = "no" }) }
    assert(loop.assign(a, "/sub run", "run"))
    assert(loop.steer(a, "Report concisely", "guide"))
    assert(sched.wake("child-guide"))
    assert(not a.running and a.failed and not next(seen[2].tools))
    assert(not native.fs_stat(util.join(root, "manual-forbidden.txt")))
    responses = { answer("normal") }
    assert(loop.submit(a, "new request"))
    assert(seen[3].tools.delegate and not a.failed)
end)

-- Fail the group publication after preparing a continuation and a second, fresh task.
--@param none Uses an in-memory failure stub and a completed local worker.
--@return nil No return value.
--@effect Attempts to publish two synthetic assignments but contacts no endpoint.
--@error Rejects leaked slots, a lost draft, mutated history or a child started before publication.
test("failed group publication rolls back continuations and slots", function()
    local a = parent("Pi")
    local row = { number = 1, title = "prior", task = "check", steps = 1, role = "review",
        mode = "readonly", requested = "readonly", answer = "OLD", state = "done", trace = "+ read",
        dialogue = {}, draft = "KEEP", at = 123, finished = 456 }
    a.session.workers = { row }
    -- Reject the checkpoint before any model work may begin.
    --@param agent table Issuing primary agent.
    --@return boolean Always false to emulate an unavailable portable volume.
    --@effect Simulates a concurrent draft edit while the checkpoint is outstanding.
    a.publish = function(agent)
        row.draft = "NEW DRAFT"
        return false
    end
    local _, failed = delegate.run(a, { tasks = { { task = "continue", resume = 1 }, { task = "fresh" } } }, loop)
    assert(failed and a.save_failed and not a.children and not a.canceller)
    assert(#a.session.workers == 1 and row == a.session.workers[1])
    assert(row.draft == "NEW DRAFT" and row.answer == "OLD" and row.finished == 456 and #row.dialogue == 0)
    assert(row.state == "done" and #seen == 0 and delegate.active() == 0)
end)

-- Compare actual tool authority with every combination of preset, policy, specialist and cap.
--@param none Iterates all five capability axes and several non-comparable User matrices.
--@return nil No return value.
--@error Rejects a widened effective rule, a misleading displayed mode or writable review work.
test("subagent permission intersections across every role", function()
    local permission = require("yaca.agent.permission")
    local rank = { allow = 1, review = 2, confirm = 3, deny = 4 }
    for _, profile in ipairs(permission.order) do
        for _, custom in ipairs({
            { Read = "confirm", Write = "allow", Delete = "deny", Shell = "review", OutsideWorkspace = "confirm" },
            { Read = "allow", Write = "deny", Delete = "review", Shell = "confirm", OutsideWorkspace = "deny" },
        }) do
            for _, policy in ipairs({ "auto", "fixed", "inherit" }) do
                for _, requested in ipairs(permission.order) do
                    for _, cap in ipairs({ false, "standard", "readonly", "user" }) do
                        for _, role in ipairs(team.roles) do
                            local parent_settings = { permission = profile, user_rules = custom, sub_policy = policy,
                                sub_mode = "yolo" }
                            local mode, rules = delegate.effective(parent_settings, { requested = requested, cap = cap, role = role })
                            local exposed = permission.matrix(mode, rules)
                            local target = policy == "fixed" and "yolo" or policy == "auto" and requested or profile
                            for _, axis in ipairs(permission.axes) do
                                local expected = math.max(rank[permission.matrix(profile, custom)[axis]],
                                    rank[permission.matrix(target, custom)[axis]],
                                    cap and rank[permission.matrix(cap, custom)[axis]] or 1,
                                    team.readonly(role) and rank[permission.matrix("readonly")[axis]] or 1)
                                equal(rank[rules[axis]], expected, axis)
                                equal(exposed[axis], rules[axis], "advertised " .. axis)
                            end
                        end
                    end
                end
            end
        end
    end
end)

-- Saturate one shared pool, then observe live schema capacity and a forged second-tab batch.
--@param none Uses independent scheduler wait keys for two child model streams.
--@return nil No return value.
--@effect Starts two parent conversations and releases their synthetic replies in reverse order.
--@error Rejects overbooking, a leaked worker, stale schema capacity or reordered evidence.
test("shared child slots across primary chats", function()
    local a, b = parent("Pi"), parent("OpenCode")
    a.settings.sub_limit, b.settings.sub_limit = 2, 2
    local first, second = answer("FIRST"), answer("SECOND")
    first.wait, second.wait = "busy-one", "busy-two"
    responses = { batch({ task = "one" }, { task = "two" }), first, second,
        batch({ task = "forged" }), answer("refused"),
        batch({ task = "extra" }, { task = "extra2" }), answer("over limit"), answer("merged") }
    assert(loop.submit(a, "parallel"))
    equal(delegate.active(), 2)
    assert(loop.submit(b, "saturated"))
    assert(not seen[4].tools.delegate and not b.session.workers)
    assert(sched.wake(second.wait))
    equal(delegate.active(), 1)
    assert(loop.submit(b, "one spare"))
    equal(seen[6].tools.delegate.parameters.properties.tasks.maxItems, 1)
    assert(not b.session.workers and not b.running)
    assert(sched.wake(first.wait))
    equal(delegate.active(), 0)
    local ordered = assert(json.decode(a.session.messages[3].content)).agent_reports
    assert(ordered[1].answer == "FIRST" and ordered[2].answer == "SECOND")
end)

-- A progress sentence accompanying a tool request must not become a successful answer by accident.
--@param none Uses a local read followed by an empty child decision and an explicit follow-up.
--@return nil No return value.
--@effect Produces a failed child result and resumes the same record after the parent has acknowledged it.
--@error Rejects a false success, lost partial result or an unconditional replay after failure.
test("empty final child reply cannot certify earlier progress", function()
    local a = parent("Codewhale")
    local checking = answer("list", { path = "." })
    checking.text = "I will check."
    responses = { batch({ task = "inspect" }), checking, answer("  "), answer("ack"),
        batch({ task = "check effects", resume = 1 }), answer("recovered"), answer("ack") }
    assert(loop.submit(a, "inspect"))
    local receipt = assert(json.decode(a.session.messages[3].content)).agent_reports[1]
    equal(receipt.state, "error")
    equal(receipt.partial, checking.text)
    assert(not receipt.answer and a.session.messages[3].is_error)
    assert(loop.submit(a, "continue"))
    assert(seen[6].system:find("preceding attempt did not complete", 1, true))
    equal(a.session.workers[1].answer, "recovered")
end)

model.complete = prior
