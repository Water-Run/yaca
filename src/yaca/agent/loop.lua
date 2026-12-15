--[[
Author: WaterRun
Date: 2026-12-15
File: loop.lua
Description: The agent loop. One user message starts a turn in a coroutine: call the model, stream its reply, check permission for each tool call, run the tool, feed results back and repeat until the model answers without tools, the step limit is reached or the user stops it.
]]

local native = require("yaca.native")
local json = require("yaca.json")
local util = require("yaca.util")
local sched = require("yaca.sched")
local model = require("yaca.model")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local history = require("yaca.agent.history")
local prompt = require("yaca.agent.prompt")
local tools = require("yaca.agent.tools")
local ssh = require("yaca.agent.ssh")
local remote = require("yaca.remote")
local permission = require("yaca.agent.permission")
local control = require("yaca.agent.control")
local compact = require("yaca.agent.compact")
local delegate = require("yaca.agent.delegate")
local team = require("yaca.agent.team")

local M = {}

-- Create an agent bound to settings, a session and user interface callbacks.
--@param settings table Loaded settings.
--@param session table Conversation record.
--@param ui table Callbacks: optional on_submitted(text, delivery, pictures, item), on_first(ms, sample), on_text(delta), on_reasoning(delta), on_assistant_end(reply), on_tool(call, description, state, decision), on_tool_result(call, text, failed, decision, record), on_notice(text, ...), on_error(text), on_busy(busy), on_usage(session), ask(request).
--@return table Agent state.
function M.new(settings, session, ui)
    return {
        settings = settings,
        session = session,
        ui = ui,
        guides = {}, queue = {}, inserts = {},
        running = false,
        cancelled = false,
        http_id = nil,
        canceller = nil,
        question = 0,
    }
end

-- Build the tool context handed to tool implementations.
--@param agent table Agent state.
--@return table Context with workspace, cancelled() and set_canceller(fn).
local function tool_context(agent)
    return {
        workspace = util.canonical(agent.session.workspace),
        data_dir = agent.settings.data_dir and util.canonical(agent.settings.data_dir),
        isolated_lua = true,
        -- Launch independent child decisions inside this turn only.
        --@param args table Validated task batch.
        --@param slot table Reserved primary tool result for incremental recovery.
        --@return string Ordered child outcomes.
        --@return boolean True if any child did not finish.
        --@effect Waits for the owned group and forwards cancellation.
        delegate = function(args, slot) return delegate.run(agent, args, M, false, nil, slot) end,
        control = agent.ui.control,
        rdp_view = not agent.parent and agent.ui.rdp_view or nil,
        ssh = agent.settings.remotes,
        -- Tell a long-running tool that the user pressed Stop.
        --@param none No arguments.
        --@return boolean True after cancel.
        cancelled = function()
            return agent.cancelled or agent.steered
        end,
        -- Register how to stop the tool's current child process.
        --@param fn function|nil Stop function, or nil when the process ended.
        --@return nil No return value.
        --@effect Replaces the current stop callback on the agent.
        set_canceller = function(fn)
            agent.canceller = fn
        end,
    }
end

-- Ask the user to approve a tool call and wait for the answer.
--@param agent table Agent state.
--@param request table Approval request with tool, kind, description, reason and workspace.
--@return string Single-action allow or deny, optionally prefixed with review_ for an independent verdict.
--@effect Shows the approval prompt through the UI and yields until answered.
local function ask(agent, request)
    agent.question = agent.question + 1
    request.key = "permission:" .. tostring(agent) .. ":" .. agent.question
    agent.pending_question = request.key
    if agent.parent then delegate.ask(agent, request) else agent.ui.ask(request) end
    local answer = sched.wait(request.key)
    if agent.parent then delegate.answered(agent) end
    agent.pending_question = nil
    return answer or "deny"
end

-- Check only metadata until a proposed direct file operation has been authorized.
--@param paths table Resolved file or directory names for this single action.
--@return function Probe returning false if a destination was created, removed, replaced or updated.
--@effect Reads file attributes without opening the document or exposing its contents.
local function watch_targets(paths)
    local observed = {}
    for i, path in ipairs(paths) do observed[i] = native.fs_stat(path) or false end
    -- Compare the current metadata with the proposal, including the full Windows write timestamp.
    --@param none Uses the original path order, including both names of a move.
    --@return boolean True if every metadata record still matches.
    --@effect Reads only the target attributes after the decision.
    return function()
        for i, path in ipairs(paths) do
            local before, now = observed[i], native.fs_stat(path)
            if not before ~= not now then return false end
            if before and (before.size ~= now.size or before.dir ~= now.dir or before.reparse ~= now.reparse
                or before.stamp ~= now.stamp) then return false end
        end
        return true
    end
end

-- Execute one tool call, asking for approval when the policy requires it.
--@param agent table Agent state.
--@param call table Tool call with id, name and arguments (JSON text).
--@param context table Tool context.
--@param result table Pending tool result to annotate with the historical decision for this action.
--@return string Result text for the model.
--@return boolean True when the call failed or was refused.
--@effect Records a completed review for display only and runs permitted tools, which may change files or start processes.
local function run_call(agent, call, context, result)
    if agent.parent then
        delegate.sync(agent)
        if call.name == "delegate" or call.name == "yaca" then return "A child cannot delegate or control the application.", true end
    end
    local manual = call == context.manual_call
    if call.name == "delegate" and not manual and (not agent.settings.offer_children
        or not delegate.offer(agent.settings, agent.session.messages)) then
        return "Delegation is not available for this turn.", true
    end
    local tool = tools.get(call.name)
    if not tool then return "Unknown tool: " .. tostring(call.name), true end
    if (call.name == "pwsh" or call.name == "powershell") and not context.shells[call.name] then
        return "Shell unavailable or disabled.", true
    end
    local args, err = tools.arguments(tool, call.arguments)
    if not args then return "Invalid arguments: " .. err, true end
    local kind = tool.kind
    if call.name == "yaca" then
        kind = control.capability(agent.settings, args.action, args.value)
        if not kind or not context.control then return "Application control unavailable or denied.", true end
    end
    if call.name == "lua" and agent.settings.lua_enabled == false then return "Lua tool disabled.", true end
    local desktop
    if call.name == "rdp" then
        if args.action == "view" and not context.rdp_view then return "Interactive RDP preview unavailable.", true end
        desktop = remote.desktop(context.ssh, args.target)
        if not desktop or context.ssh ~= agent.settings.remotes or not native.ui_rdp() then
            return "Remote Desktop alias unavailable.", true
        end
    end
    if call.name == "ssh" and (not ssh.target(context.ssh, args.target)
        or context.ssh ~= agent.settings.remotes) then
        return "SSH target unavailable.", true
    end
    local ok_paths, paths = pcall(tool.paths, context, args)
    if not ok_paths then return "Invalid arguments: " .. tostring(paths), true end
    if context.data_dir and (kind == "read" or kind == "write") then
        for _, path in ipairs(paths) do
            if util.is_within(path, context.data_dir) or
                (kind == "write" and util.is_within(context.data_dir, path)) then
                return "Yaca's private data folder is reserved for the application. Use the yaca tool for public settings.", true
            end
        end
    end
    local unchanged = kind == "write" and #paths > 0 and watch_targets(paths)
    local description = tool.describe(context, args)
    local decision, reason = permission.decide(agent.settings.permission, kind, paths, context.workspace, agent.settings.user_rules, call.name)
    if kind == "write" and decision ~= "deny" then
        local owner = delegate.claim(agent, paths, false)
        if owner then
            agent.ui.on_tool(call, description, "denied")
            return ("Overlapping edit blocked. Agent #%d already targeted this path in the batch. Report the conflict to the parent."):format(owner), true
        end
    end
    -- A per-desktop user grant covers one view in Std. Opening a connection, custom permission
    -- rules, explicit denials and the repeat guard keep their ordinary checks.
    if desktop and args.action == "view" and desktop.auto_view == true and not agent.parent
        and agent.settings.permission == "standard" and decision == "review" then decision = "allow" end
    if desktop and decision ~= "deny" and (desktop.prompt or "") ~= "" then
        context.introduced = context.introduced or {}
        if not context.introduced[desktop] then
            context.introduced[desktop] = true
            return "RDP has not started. Read the user's instructions for " .. desktop.alias ..
                " and request the same alias again only if appropriate.\n" .. desktop.prompt, false
        end
    end
    if call.name == "ssh" and decision ~= "deny" then
        local instructions = ssh.instructions(context, args.target)
        if instructions then return instructions, false end
    end
    -- Count equivalent calls across steps. Repeated actions require review even in an unattended mode.
    local signature = native.sha256(tool.name .. "\n" .. json.encode(args))
    local recent = context.recent or {}
    context.recent = recent
    table.insert(recent, 1, signature)
    recent[7] = nil
    local repeated = recent[1] == recent[2] and recent[1] == recent[3]
    local alternating = recent[1] == recent[3] and recent[1] == recent[5]
        and recent[2] == recent[4] and recent[2] == recent[6]
    if (repeated or alternating) and decision ~= "deny" then
        decision, reason = "ask", "repeated"
    end
    if decision == "deny" then
        agent.ui.on_tool(call, description, "denied")
        return "Not allowed: " .. permission.REASONS[reason] .. ".", true
    end
    if decision == "ask" or decision == "review" then
        local mode, rules = agent.settings.permission, agent.settings.user_rules
        local request = { tool = tool.name, kind = kind, description = description,
            desktop_view = desktop and args.action == "view" or nil,
            desktop_auto = desktop and args.action == "view" and desktop.auto_view or nil,
            reason = reason, workspace = context.workspace, automatic = decision == "review",
            arguments = call.arguments, paths = paths, application = tool.name == "yaca" and args or nil }
        local answer = ask(agent, request)
        if agent.cancelled or agent.steered then return "Stopped by the user before the action ran.", true end
        if answer ~= "allow" and answer ~= "review_allow" then
            result.decision = answer == "review_deny" and answer or "deny"
            agent.ui.on_tool(call, description, "denied", result.decision)
            if answer == "review_deny" then return "Independent review denied this operation. Do not retry or route around the refusal.", true end
            return "The user denied this action. Do not retry it; ask or choose another way.", true
        end
        if agent.parent then delegate.sync(agent) end
        local current, why = permission.decide(agent.settings.permission, kind, paths,
            context.workspace, agent.settings.user_rules, call.name)
        if current == "deny" or mode ~= agent.settings.permission or rules ~= agent.settings.user_rules
            or (unchanged and not unchanged())
            or (answer == "review_allow" and (decision ~= "review" or current ~= decision or reason ~= why)) then
            agent.ui.on_tool(call, description, "denied")
            return "Permissions or target changed during review. The action was not run.", true
        end
        if request.validate and not request.validate() then
            agent.ui.on_tool(call, description, "denied")
            return "Application target changed during approval. The action was not run. Inspect the current page and positions again.", true
        end
        result.decision = answer
    end
    if (call.name == "ssh" or desktop) and context.ssh ~= agent.settings.remotes then
        return "Remote connection changed before dispatch.", true
    end
    if call.name == "lua" and agent.settings.lua_enabled == false then return "Lua tool disabled.", true end
    if kind == "write" then delegate.claim(agent, paths, true) end
    agent.ui.on_tool(call, description, "running", result.decision)
    if manual then return delegate.run(agent, args, M, true, context.ticket) end
    if call.name == "delegate" then return tool.run(context, args, result) end
    return tool.run(context, args)
end

-- Publish a complete generation before the next action.
--@param agent table Agent state.
--@return boolean True when it is safe to proceed.
--@effect Waits for scheduled UI checkpoints. Reports failures before allowing another tool.
local function save(agent)
    if agent.parent then return delegate.checkpoint(agent, save) end
    if agent.turn_tick then
        agent.session.elapsed = (native.now_ms() - agent.turn_tick) & 0xffffffff
    end
    local started = native.now_ms()
    agent.saving = true
    local called, ok, err = pcall(sessions.save, agent.settings.data_dir, agent.session, nil,
        agent.ui.yield_batch and agent.running)
    agent.saving = false
    agent.last_save_ms = (native.now_ms() - started) & 0xffffffff
    if not called then ok, err = nil, ok end
    if not ok then
        agent.save_failed = true
        if agent.running then agent.cancelled = true end
        agent.ui.on_error("Could not save the conversation: " .. tostring(err))
    end
    return not not ok
end

-- Execute a validated batch in order, updating its on-disk outcomes before the next action.
--@param agent table Agent owning the runnable turn.
--@param context table Workspace and cancellation hooks.
--@param calls table Ordered model tool calls.
--@param results table Matching result records already attached to the session.
--@return nil No return value.
--@effect Runs tools, updates results, saves each outcome and reports it to the UI.
local function dispatch(agent, context, calls, results)
    local reads, remaining = 0
    for _, call in ipairs(calls) do
        if call.name == "read" then reads = reads + 1 end
    end
    if reads > 0 then
        -- The newest batch must fit even after compaction. Hold back up to half the
        -- free space for the next reply, then divide the rest among pending reads.
        local free = math.max(0, agent.settings.context_window - context.overhead - compact.estimate(agent.session.messages))
        local output = agent.settings.max_tokens or 0
        remaining = 3 * (free - math.min(free // 2, output > 0 and output or 2048))
    end
    for index, call in ipairs(calls) do
        -- Let queued Stop and mode changes reach the executor between synchronous file operations.
        if index > 1 and not agent.cancelled and not agent.steered and agent.ui.yield_batch then sched.tick() end
        local result = results[index]
        if agent.cancelled or agent.steered or not delegate.enter(agent, "action") then
            for i = index, #calls do results[i].content = "Skipped before execution because the user interrupted the turn." end
            break
        end
        if agent.parent and (agent.parent.cancelled or agent.parent.steered) then agent.cancelled = true end
        if agent.cancelled or agent.steered then
            result.content = "Skipped before execution because the user interrupted the turn."
        else
            local tick = native.now_ms()
            result.at = os.time()
            if call.name == "read" then
                context.read_bytes = remaining // reads
                reads = reads - 1
            end
            local ok, text, failed = pcall(run_call, agent, call, context, result)
            result.elapsed = (native.now_ms() - tick) & 0xffffffff
            if not ok then text, failed = "Tool error: " .. tostring(text), true end
            result.content = util.clip_middle(util.valid_utf8(text), tools.RESULT_LIMIT)
            if reads > 0 then remaining = math.max(0, remaining - #result.content) end
            result.is_error = failed or nil
            local saved = save(agent)
            delegate.leave(agent, "action")
            if not saved then return end
            agent.ui.on_tool_result(call, result.content, failed, result.decision, result)
        end
        if agent.group and agent.group.action.owner == agent then delegate.leave(agent, "action") end
    end
    if agent.cancelled or agent.steered then save(agent) end
end

-- Wait for a transient HTTP failure to clear, allowing Stop to wake the same coroutine.
--@param agent table Agent running the model call.
--@param seconds integer Delay in seconds.
--@return nil No return value.
--@effect Arms and releases a native timer and temporarily installs a cancellation hook.
local function backoff(agent, seconds)
    local key = "retry:" .. tostring(agent)
    -- Release this wait once, either on cancellation or when the timer expires.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Resumes the waiting turn synchronously.
    local function wake()
        sched.wake(key)
    end
    local stop_timer = sched.after(seconds * 1000, wake)
    agent.retry, agent.retry_due = wake, (native.now_ms() + seconds * 1000) & 0xffffffff
    sched.wait(key)
    agent.retry, agent.retry_due = nil, nil
    stop_timer()
end

-- Rebuild the model contract when the user changed modes during a previous request or tool.
--@param agent table Agent with live permission settings.
--@param context table Workspace, discovered shells and current request snapshot.
--@return nil No return value.
--@effect Refreshes advertised tools and prompt for the next request, including retries.
local function contract(agent, context)
    if agent.parent then delegate.sync(agent) end
    local settings = agent.settings
    local messages = agent.session.messages
    local reporting = delegate.reporting(messages)
    local available = delegate.available(settings)
    settings.offer_children = available > 0 and delegate.offer(settings, agent.session.messages)
    -- The approach, standing rules and extra instructions are fixed for the run, which keeps the
    -- prompt identical between requests and lets the service reuse its cache. Changes need a restart.
    local frozen = settings.startup and settings.startup.prompt or {}
    local style, standing = team.style(settings), frozen.rules or settings.prompt_rules
    local extra = frozen.user or settings.user_prompt
    local parent_user = agent.parent and agent.parent.settings.permission == "user" or false
    if context.reporting == reporting and context.offer == settings.offer_children
        and context.available == available and context.parent_user == parent_user
        and context.sub_use == settings.sub_use and context.sub_limit == settings.sub_limit
        and context.sub_policy == settings.sub_policy and context.mode == settings.permission and context.user_rules == settings.user_rules
        and context.control_mode == settings.control_mode and context.control_modes == settings.control_modes and context.sshd_model == settings.sshd_model
        and context.ssh == settings.remotes and context.shell_order == settings.shell_order
        and context.lua_enabled == settings.lua_enabled and context.lua_budget == settings.lua_budget
        and context.lua_libraries == settings.lua_libraries
        and context.lua_timeout == settings.lua_timeout and context.prompt_style == style
        and context.prompt_rules == standing and context.user_prompt == extra then return end
    context.offer, context.sub_use, context.sub_limit, context.sub_policy = settings.offer_children, settings.sub_use, settings.sub_limit, settings.sub_policy
    context.reporting, context.user_rules, context.user_prompt = reporting, settings.user_rules, extra
    context.available, context.parent_user = available, parent_user
    context.prompt_rules = standing
    context.ssh, context.shell_order = settings.remotes, settings.shell_order
    context.lua_enabled, context.lua_budget, context.lua_timeout = settings.lua_enabled, settings.lua_budget, settings.lua_timeout
    context.lua_libraries = settings.lua_libraries
    context.prompt_style = style
    context.control_mode, context.control_modes = settings.control_mode, settings.control_modes
    context.sshd_model = settings.sshd_model
    context.mode = settings.permission
    local rules = permission.matrix(context.mode, settings.user_rules)
    context.shells = tools.shells(rules.Shell ~= "deny")
    context.definitions = reporting and {} or tools.definitions(context.mode, settings.user_rules, context.shells, context.ssh, settings)
    context.system = prompt.build({ workspace = context.workspace, data_dir = settings.data_dir,
        permission = context.mode, user_rules = settings.user_rules, user_prompt = extra,
        prompt_style = style, prompt_rules = standing, lua_budget = settings.lua_budget, lua_timeout = settings.lua_timeout,
        lua_libraries = settings.lua_libraries,
        definitions = context.definitions })
    if agent.parent then
        if parent_user and context.mode ~= "user" and extra and extra ~= "" then
            context.system = context.system .. "\nParent user instructions (within current permissions):\n" .. extra
        end
        context.system = context.system .. "\n" .. team.child(agent)
    elseif reporting then
        context.system = context.system .. "\n" .. team.report(settings)
    end
    context.overhead = math.floor((#context.system + #json.encode(json.array(context.definitions))) / 3)
end

-- Request the next reply, retrying only explicitly retryable HTTP responses, at most twice.
--@param agent table Agent with the current session and UI callbacks.
--@param settings table Protocol settings for this turn.
--@param context table Request contract and live tool context.
--@param hooks table Model callbacks for streaming and cancellation.
--@return table|nil Completed reply or nil on failure or cancellation.
--@return string|nil Failure reason if no reply was obtained.
--@effect Sends model requests and may suspend the coroutine for a cancellable delay.
local function complete(agent, settings, context, hooks)
    for attempt = 1, 3 do
        if hooks.cancelled() then return nil, "cancelled" end
        contract(agent, context)
        local messages, free = compact.request_view(agent.session.messages, agent.settings.context_window - context.overhead)
        if free < 1 then return nil, "The estimated request exceeds the context window. Compact the conversation or start a new one." end
        local options = compact.fit(settings, free)
        local sample = { tick = native.now_ms() }
        agent.request = sample
        local reply, err, delay = model.complete(options, context.system, messages, context.definitions, hooks)
        agent.request = nil
        sample.done = true
        if reply then
            local duration = (native.now_ms() - sample.tick) & 0xffffffff
            -- Generation runs from the first output to the end of the stream, so a reply delivered
            -- in one burst still has a measurable span.
            local span = sample.first and duration - sample.first
            reply.at = sample.at or os.time()
            reply.model = settings.name
            reply.metrics = { ttft = sample.first, duration = duration, generation = span and span > 0 and span or nil,
                estimate = sample.estimate and math.floor(sample.estimate + 0.5) or nil,
                output = reply.usage and reply.usage.output or nil, input = reply.usage and reply.usage.input or nil,
                cached = reply.usage and reply.usage.cached or nil }
        end
        agent.http_id = nil
        if hooks.cancelled() then return nil, "cancelled" end
        if reply or not delay or attempt == 3 then return reply, err end
        local seconds = delegate.retry_wait(agent, math.max(delay, attempt * attempt), native.now_ms())
        agent.ui.on_notice("retrying", seconds, attempt)
        backoff(agent, seconds)
    end
end

-- Attach the same message to the full history and the active model view.
--@param agent table Current agent.
--@param text string|table User text, an image envelope or an explicit local assignment.
--@param delivery string|nil Mode selected for instructions entered during a running turn.
--@return boolean True if the instruction was committed.
--@effect Commits the user entry and any local assignment together. Rolls both back on failure.
local function append_user(agent, text, delivery)
    local session = agent.session
    local pictures, task, ticket, role
    if type(text) == "table" then
        if text.target then ticket = text end
        text, pictures, task, role = text.content, text.images, text.assignment, text.worker_role
    end
    local previous, previous_state = session.title, session.state
    local count, facts = #session.messages, session.facts and #session.facts
    session.state = nil
    local item = { role = "user", content = text, delivery = delivery, images = pictures, at = os.time() }
    session.messages[#session.messages + 1] = item
    local manual
    if task then
        -- Only the original in-memory call object authorizes local dispatch. Reloading XML,
        -- typing a quoted command or returning a matching model call id grants no authority.
        local call = { name = "delegate", manual = true, id = util.hex(native.random_bytes(12)),
            arguments = json.encode({ tasks = json.array({ { task = task, mode = "inherit", role = role } }) }) }
        local reply = { text = "", at = item.at, tool_calls = { call } }
        manual = { reply = reply, results = assert(history.append(session.messages, reply)), ticket = ticket }
    end
    if session.facts then
        for i = count + 1, #session.messages do session.facts[#session.facts + 1] = session.messages[i] end
    end
    if session.title == "" then
        local name = sessions.stem(task or text)
        local cut = utf8.offset(name, 65)
        session.title = cut and name:sub(1, cut - 1) or name
    end
    if save(agent) then
        agent.manual = manual
        if agent.ui.on_submitted then agent.ui.on_submitted(text, delivery, pictures, item) end
        return true
    end
    session.title, session.state = previous, previous_state
    for i = #session.messages, count + 1, -1 do session.messages[i] = nil end
    if session.facts then
        for i = #session.facts, facts + 1, -1 do session.facts[i] = nil end
    end
    return false
end

-- Consume outstanding guidance in arrival order before asking the model for another decision.
--@param agent table Running agent.
--@return boolean True if all guidance was durably appended.
--@effect Removes pending instructions only after a successful save.
local function guide(agent)
    while #agent.guides > 0 do
        if agent.cancelled or agent.steered then return false end
        if not append_user(agent, agent.guides[1], "guide") then return false end
        table.remove(agent.guides, 1)
    end
    return true
end

-- Run one turn, advancing the step budget only for completed model decisions.
--@param agent table Agent state.
--@param hooks table Streaming and cancellation callbacks.
--@return nil No return value.
--@effect Calls the model, checks approval, runs tools and checkpoints the session.
local function turn(agent, hooks)
    local session, settings = agent.session, agent.settings
    local context = tool_context(agent)
    local model_settings = config.model(settings)
    local manual = agent.manual
    agent.manual = nil
    agent.handoff = manual and manual.ticket
    if manual and not hooks.cancelled() then
        local calls = manual.reply.tool_calls
        context.manual_call, context.ticket = calls[1], manual.ticket
        agent.ui.on_assistant_end(manual.reply)
        dispatch(agent, context, calls, manual.results)
        if manual.ticket and manual.ticket.target.ticket == manual.ticket then
            delegate.restore(manual.ticket.target, manual.ticket.assignment)
            manual.ticket.target.ticket = nil
            if agent.ui.children then agent.ui.children() end
        end
        context.manual_call, context.ticket, agent.handoff = nil, nil, nil
        if hooks.cancelled() then return end
    end
    local compact_failed = false
    for step = 1, settings.max_steps do
        if hooks.cancelled() or not guide(agent) or hooks.cancelled() then return end
        contract(agent, context)
        local trigger = compact.trigger(settings)
        if not compact_failed and compact.needed(session, settings.context_window, context.overhead, trigger) then
            agent.ui.on_notice("compacting_auto", math.floor(trigger * 100 + 0.5))
            local ok, err = compact.run(session, model_settings, settings.context_window, hooks, trigger)
            agent.http_id = nil
            if hooks.cancelled() then return end
            if ok then
                if not save(agent) then return end
                agent.ui.on_usage(session)
                agent.ui.on_notice("compacted_sizes", compact.amount(err.before), compact.amount(err.after))
                require("yaca.sound").play("compacted")
            else
                compact_failed = true
                agent.ui.on_notice("Compaction failed: " .. tostring(err))
            end
        end
        -- A second instruction may have arrived while waiting for the summary.
        if hooks.cancelled() or not guide(agent) then return end
        local reply, err = complete(agent, model_settings, context, hooks)
        if reply and context.reporting and #reply.tool_calls > 0 then
            reply, err = nil, require("yaca.i18n").t("workers_report_only")
        end
        if not reply then
            if not hooks.cancelled() then
                agent.failed = true
                agent.ui.on_error(err)
            end
            return
        end
        local first = #session.messages + 1
        local results, invalid = history.append(session.messages, reply)
        if not results then
            agent.failed = true
            agent.ui.on_error(invalid)
            return
        end
        if session.facts then
            for i = first, #session.messages do session.facts[#session.facts + 1] = session.messages[i] end
        end
        session.metrics = reply.metrics
        if #reply.tool_calls == 0 then session.finished = os.time() end
        if reply.usage then
            session.last_input = reply.usage.input or session.last_input
            session.usage.input = session.usage.input + (reply.usage.input or 0)
            session.usage.output = session.usage.output + (reply.usage.output or 0)
            agent.ui.on_usage(session)
        end
        if not save(agent) then return end
        agent.ui.on_assistant_end(reply)
        if #reply.tool_calls == 0 then
            if reply.stop_reason == "max_tokens" then
                agent.session.state, agent.limited = "truncated", true
                agent.ui.on_notice("max_tokens")
            end
            return
        end
        dispatch(agent, context, reply.tool_calls, results)
        if hooks.cancelled() then return end
        if step == settings.max_steps then
            agent.session.state, agent.limited = "paused", true
            agent.ui.on_notice("max_steps")
        end
    end
end

-- Summarize the eligible history without showing the summarizer's stream as a normal reply.
--@param agent table Agent with an idle conversation selected for compaction.
--@param hooks table Cancellation callbacks.
--@return nil No return value.
--@effect Requests a summary and saves the session if it was installed.
local function compact_now(agent, hooks)
    agent.ui.on_notice("compacting")
    local ok, err = compact.run(agent.session, config.model(agent.settings), agent.settings.context_window, hooks,
        compact.trigger(agent.settings))
    if agent.cancelled then return end
    if ok then
        if save(agent) then
            agent.ui.on_usage(agent.session)
            agent.ui.on_notice("compacted_sizes", compact.amount(err.before), compact.amount(err.after))
            require("yaca.sound").play("compacted")
        end
    else
        agent.ui.on_error("Compaction failed: " .. tostring(err))
    end
end

-- Run a turn or manual compaction with one cancellation scope and one route back to idle.
--@param agent table Idle agent.
--@param operation function Scheduled operation taking the agent and model callbacks.
--@param initial string|table|nil Input to publish inside the coroutine when resuming an existing UI conversation.
--@return boolean False if the initial input failed before control returned to its editor.
--@effect Sets the busy state, runs the operation and clears all pending handles on exit.
local function start(agent, operation, initial)
    local handed_off, rejected = false, false
    local prior_state, prior_finish, prior_elapsed = agent.session.state, agent.session.finished, agent.session.elapsed
    agent.running, agent.cancelled, agent.steered = true, false, false
    agent.failed, agent.limited, agent.save_failed = false, false, false
    if operation == turn then
        agent.session.state, agent.session.finished = nil, nil
        agent.turn_tick = native.now_ms()
    end
    agent.accepts_input = operation == turn
    agent.publish = save
    agent.ui.on_busy(true)
    local hooks = {
        -- Record the active HTTP request for Stop.
        --@param id integer Native request id.
        --@return nil No return value.
        --@effect Replaces the agent's active request id.
        on_start = function(id) agent.http_id = id end,
        -- Ignore queued deltas after cancellation and forward only displayable content.
        --@param delta table Streamed text, reasoning or tool announcement.
        --@return nil No return value.
        --@effect Updates the transcript for text and reasoning deltas.
        on_event = function(delta)
            if agent.cancelled or agent.steered then return end
            local sample = agent.request
            if sample and (delta.type == "tool" or delta.text and delta.text ~= "") then
                sample.last = (native.now_ms() - sample.tick) & 0xffffffff
                -- Approximate tokens for the live rate: four ASCII bytes or three other bytes each.
                -- The provider's reported count replaces this once the request ends.
                if delta.text then
                    local _, ascii = delta.text:gsub("[%z\1-\127]", "")
                    sample.estimate = (sample.estimate or 0) + ascii / 4 + (#delta.text - ascii) / 3
                end
                if not sample.first then
                    sample.first, sample.at = sample.last, os.time()
                    if agent.ui.on_first then agent.ui.on_first(sample.first, sample) end
                end
            end
            if delta.type == "text" then agent.ui.on_text(delta.text)
            elseif delta.type == "reasoning" then agent.ui.on_reasoning(delta.text) end
        end,
        -- Let the summarizer check for a stop racing a completed response.
        --@param none No arguments.
        --@return boolean True once the user has stopped or redirected this model request.
        cancelled = function()
            return agent.cancelled or agent.steered or agent.parent ~= nil and (agent.parent.cancelled or agent.parent.steered)
        end,
    }
    -- Restore the idle state on success, cancellation or a coroutine error.
    --@param message string|nil Traceback on an unexpected error.
    --@return nil No return value.
    --@effect Releases pending operation references and reports the final status to the UI.
    local function finish(message)
        agent.accepts_input = false
        local last = agent.session.messages[#agent.session.messages]
        if operation == turn and not agent.save_failed and last and last.role ~= "assistant"
            and (message or agent.failed or agent.cancelled) then
            -- Retain only the outcome class. A provider's diagnostics never enter the saved transcript.
            agent.session.state = agent.cancelled and "stopped" or "error"
            agent.session.finished = os.time()
            save(agent)
        end
        local ticket = agent.handoff or agent.manual and agent.manual.ticket
        if ticket and ticket.target.ticket == ticket then
            ticket.target.ticket = nil
            delegate.restore(ticket.target, ticket.assignment)
        end
        if agent.group then
            delegate.leave(agent, "action")
            delegate.leave(agent, "write")
        end
        agent.running, agent.manual, agent.handoff = false, nil, nil
        for i = #agent.inserts, 1, -1 do table.insert(agent.guides, 1, agent.inserts[i]) end
        if agent.ui.on_return then agent.ui.on_return(agent.guides, agent.queue) end
        agent.guides, agent.queue, agent.inserts = {}, {}, {}
        agent.turn_tick, agent.request = nil, nil
        agent.http_id, agent.canceller, agent.pending_question, agent.retry = nil, nil, nil, nil
        if message then agent.ui.on_error("Internal error: " .. message)
        elseif agent.cancelled then agent.ui.on_notice("stopped") end
        agent.ui.on_busy(false)
    end
    -- Execute the selected operation in the scheduler.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Runs a turn or compaction and returns the UI to idle on success.
    --@error The scheduler reports exceptions through finish.
    local function run()
        if initial and not append_user(agent, initial) then
            agent.session.state, agent.session.finished, agent.session.elapsed = prior_state, prior_finish, prior_elapsed
            -- An immediate failure still has the original draft in its editor. Only restore it
            -- from the queue if submission already returned and the editor has cleared it.
            if handed_off then table.insert(agent.inserts, 1, initial) else rejected = true end
            finish()
            return
        end
        repeat
            agent.steered = false
            while #agent.inserts > 0 and not agent.cancelled do
                if not append_user(agent, agent.inserts[1], "insert") then break end
                table.remove(agent.inserts, 1)
                agent.steered = false
            end
            if not agent.cancelled then operation(agent, hooks) end
            if not agent.cancelled and not agent.failed and not agent.limited and not agent.steered and operation == turn then
                if #agent.guides > 0 then
                    agent.steered = guide(agent)
                elseif #agent.queue > 0 then
                    agent.steered = append_user(agent, agent.queue[1], "queue")
                    if agent.steered then table.remove(agent.queue, 1) end
                end
            end
            if #agent.inserts > 0 and not agent.cancelled then agent.steered = true end
        until not agent.steered or agent.cancelled
        finish()
    end
    sched.spawn(run, finish)
    handed_off = true
    return not rejected
end

-- Tell whether a new user message can redirect the turn at the next tool boundary.
--@param agent table Agent controlling the conversation.
--@return boolean False for idle, stopping, manual compaction or a pending approval.
function M.can_steer(agent)
    return agent.accepts_input == true and not agent.cancelled and not agent.pending_question
end

-- Route input during a task. Guidance waits for the next safe request, queued tasks wait for the turn to end.
--@param agent table Agent running a normal turn.
--@param text string|table New text, an image envelope or a queued local assignment.
--@param mode string|nil guide (default), insert or queue.
--@return boolean True if the message was accepted.
--@effect Queues guidance or work. An insert interrupts the turn but waits for an in-flight checkpoint.
function M.steer(agent, text, mode)
    if not M.can_steer(agent) then return false end
    if mode ~= "insert" then
        local pending = mode == "queue" and agent.queue or agent.guides
        pending[#pending + 1] = text
        return true
    end
    if agent.saving or agent.children then
        agent.inserts[#agent.inserts + 1] = text
        agent.steered = true
        if agent.children and agent.canceller then agent.canceller() end
        return true
    end
    local accepted = append_user(agent, text, "insert")
    agent.steered = accepted
    if accepted then
        if agent.canceller then agent.canceller() end
        if agent.http_id then native.http_cancel(agent.http_id) end
        if agent.retry then agent.retry() end
    end
    return accepted
end

-- Check whether the saved conversation is waiting for another model decision.
--@param agent table Agent controlling the selected session.
--@return boolean True after user input, a tool result or a length-limited text reply in an idle chat.
function M.can_resume(agent)
    local messages = agent.session.messages
    local last = messages[#messages]
    return not agent.running and last ~= nil and (last.role == "user" or last.role == "tool"
        or last.role == "assistant" and last.truncated == true and #(last.tool_calls or {}) == 0)
end

-- Request a fresh decision without replaying saved calls or duplicating the user's message.
--@param agent table Agent controlling the selected session.
--@param continuation string|nil Visible continuation instruction when explicitly resuming a truncated answer.
--@return boolean True if a new request was started.
--@effect Starts a normal turn. Only a truncated answer requires a new user instruction on the wire.
function M.resume(agent, continuation)
    if not M.can_resume(agent) then return false end
    if agent.session.messages[#agent.session.messages].truncated then
        if not continuation or not continuation:find("%S") then return false end
        return M.submit(agent, continuation)
    end
    start(agent, turn)
    return true
end

-- Start a turn for a new user message.
--@param agent table Agent state.
--@param text string|table User text, an image envelope or a local assignment from M.assign.
--@return boolean True when the turn started, false while another turn runs.
--@effect Saves the user's message before contacting the model and starts the turn coroutine.
function M.submit(agent, text)
    if agent.running then return false end
    if not agent.session.effort then agent.session.effort = agent.settings.effort or "default" end
    if agent.ui.yield_batch and agent.session.revision then
        return start(agent, turn, text)
    end
    if not append_user(agent, text) then return false end
    start(agent, turn)
    return true
end

-- Submit one explicit text-only assignment, deferring a busy chat until its current turn ends.
--@param agent table Parent chat selected by the user.
--@param text string Complete command shown in the transcript and restored on a rejected save.
--@param task string Trimmed task text passed to the child without the command prefix.
--@param target table|nil Explicit user-selected thread, never supplied by a model.
--@param role string|nil Optional specialist for a new local assignment.
--@return boolean True when the assignment has been accepted or queued.
--@effect Starts a cancellable turn, queues a continuation or sends guidance only to the live child.
function M.assign(agent, text, task, target, role)
    if target and target.fresh then role = target.role end
    if not team.valid(role) or (target and not target.fresh and role) then return false end
    if delegate.manual_issue(agent, task, target) then return false end
    local live = target and agent.children and agent.children[target]
    if live then
        if not M.steer(live, task, "guide") then return false end
        target.guides = #live.guides
        if agent.ui.children then agent.ui.children() end
        return true
    end
    local input = { content = text, assignment = task, target = target, worker_role = role }
    if target then target.ticket = input end
    local accepted
    if agent.running then accepted = M.steer(agent, input, "queue")
    else accepted = M.submit(agent, input) end
    if target and not accepted then target.ticket = nil end
    if target and agent.ui.children then agent.ui.children() end
    return accepted
end

-- Compact the conversation on request.
--@param agent table Agent state.
--@return boolean True if summarization started, false if busy or no older history exists.
--@effect Schedules a cancellable summary and saves the revised history on success.
function M.compact_now(agent)
    if agent.running or not compact.can_compact(agent.session.messages) then return false end
    start(agent, compact_now)
    return true
end

-- Stop the running turn as soon as possible.
--@param agent table Agent state.
--@return nil No return value.
--@effect Cancels the network request, kills a running command and refuses a pending approval.
function M.cancel(agent)
    if not agent.running then return end
    agent.cancelled = true
    if agent.waiting_action then delegate.withdraw(agent) return end
    if agent.http_id then native.http_cancel(agent.http_id) end
    if agent.canceller then agent.canceller() end
    if agent.retry then agent.retry() end
    if agent.pending_question then sched.wake(agent.pending_question, "deny") end
end

-- Deliver the user's answer to a pending approval request.
--@param agent table Agent state.
--@param key string Request key from ask().
--@param answer string "allow" or "deny".
--@return nil No return value.
--@effect Resumes the waiting turn.
function M.answer(agent, key, answer)
    if key == agent.pending_question and key ~= nil then sched.wake(key, answer) end
end

return M
