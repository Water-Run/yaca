--[[
Author: WaterRun
Date: 2026-12-12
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
local permission = require("yaca.agent.permission")
local compact = require("yaca.agent.compact")

local M = {}

-- Create an agent bound to settings, a session and user interface callbacks.
--@param settings table Loaded settings.
--@param session table Conversation record.
--@param ui table Callbacks: on_text(delta), on_reasoning(delta), on_assistant_end(reply), on_tool(call, description), on_tool_result(call, text, failed), on_notice(text, ...), on_error(text), on_busy(busy), on_usage(session), ask(request).
--@return table Agent state.
function M.new(settings, session, ui)
    return {
        settings = settings,
        session = session,
        ui = ui,
        grants = {},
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
        -- Tell a long-running tool that the user pressed Stop.
        --@param none No arguments.
        --@return boolean True after cancel.
        cancelled = function()
            return agent.cancelled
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
--@param request table Approval request: tool, kind, description, reason.
--@return string "allow", "always" or "deny".
--@effect Shows the approval prompt through the UI and yields until answered.
local function ask(agent, request)
    agent.question = agent.question + 1
    request.key = "permission:" .. tostring(agent) .. ":" .. agent.question
    agent.pending_question = request.key
    agent.ui.ask(request)
    local answer = sched.wait(request.key)
    agent.pending_question = nil
    return answer or "deny"
end

-- Execute one tool call, asking for approval when the policy requires it.
--@param agent table Agent state.
--@param call table Tool call with id, name and arguments (JSON text).
--@param context table Tool context.
--@return string Result text for the model.
--@return boolean True when the call failed or was refused.
--@effect Runs the tool, which may change files or start processes.
local function run_call(agent, call, context)
    local tool = tools.get(call.name)
    if not tool then return "Unknown tool: " .. tostring(call.name), true end
    local args, err = tools.arguments(tool, call.arguments)
    if not args then return "Invalid arguments: " .. err, true end
    local ok_paths, paths = pcall(tool.paths, context, args)
    if not ok_paths then return "Invalid arguments: " .. tostring(paths), true end
    local description = tool.describe(context, args)
    local decision, reason = permission.decide(agent.settings.permission, tool.kind, paths, context.workspace, agent.grants)
    -- Count equivalent calls across steps. A session grant never bypasses a loop warning.
    local signature = tool.name .. "\n" .. json.encode(args)
    context.repeats = signature == context.signature and context.repeats + 1 or 1
    context.signature = signature
    if context.repeats >= 3 and (decision == "allow" or reason == tool.kind) then
        decision, reason = "ask", "repeated"
    end
    if decision == "deny" then
        agent.ui.on_tool(call, description, "denied")
        return "Not allowed: " .. permission.REASONS[reason] .. ".", true
    end
    if decision == "ask" then
        local answer = ask(agent, { tool = tool.name, kind = tool.kind, description = description, reason = reason })
        if agent.cancelled then return "Stopped by the user before the action ran.", true end
        if answer ~= "allow" and answer ~= "always" then
            agent.ui.on_tool(call, description, "denied")
            return "The user denied this action. Do not retry it; ask or choose another way.", true
        end
        if answer == "always" and reason == tool.kind then agent.grants[tool.kind] = true end
    end
    agent.ui.on_tool(call, description, "running")
    return tool.run(context, args)
end

-- Persist the session, reporting failures without stopping the turn.
--@param agent table Agent state.
--@return nil No return value.
--@effect Writes the session file.
local function save(agent)
    local ok, err = sessions.save(agent.settings.data_dir, agent.session)
    if not ok then agent.ui.on_notice("Could not save the conversation: " .. tostring(err)) end
end

-- Execute a validated batch in order, updating its on-disk outcomes before the next action.
--@param agent table Agent owning the runnable turn.
--@param context table Workspace and cancellation hooks.
--@param calls table Ordered model tool calls.
--@param results table Matching result records already attached to the session.
--@return nil No return value.
--@effect Runs tools, updates results, saves each outcome and reports it to the UI.
local function dispatch(agent, context, calls, results)
    for index, call in ipairs(calls) do
        local result = results[index]
        if agent.cancelled or agent.steered then
            result.content = "Skipped before execution because the user interrupted the turn."
        else
            local ok, text, failed = pcall(run_call, agent, call, context)
            if not ok then text, failed = "Tool error: " .. tostring(text), true end
            result.content = util.clip_middle(util.valid_utf8(text), tools.RESULT_LIMIT)
            result.is_error = failed or nil
            save(agent)
            agent.ui.on_tool_result(call, result.content, failed)
        end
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
    agent.retry = wake
    sched.wait(key)
    agent.retry = nil
    stop_timer()
end

-- Request the next reply, retrying only explicitly retryable HTTP responses, at most twice.
--@param agent table Agent with the current session and UI callbacks.
--@param settings table Protocol settings for this turn.
--@param system string System prompt.
--@param definitions table Tools offered under the active permission profile.
--@param hooks table Model callbacks for streaming and cancellation.
--@return table|nil Completed reply or nil on failure or cancellation.
--@return string|nil Failure reason if no reply was obtained.
--@effect Sends model requests and may suspend the coroutine for a cancellable delay.
local function complete(agent, settings, system, definitions, hooks)
    for attempt = 1, 3 do
        if hooks.cancelled() then return nil, "cancelled" end
        local reply, err, delay = model.complete(settings, system, agent.session.messages, definitions, hooks)
        agent.http_id = nil
        if hooks.cancelled() then return nil, "cancelled" end
        if reply or not delay or attempt == 3 then return reply, err end
        local seconds = math.max(delay, attempt)
        agent.ui.on_notice("retrying", seconds, attempt)
        backoff(agent, seconds)
    end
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
    local definitions = tools.definitions(settings.permission == "readonly")
    local system = prompt.build({ workspace = context.workspace, data_dir = settings.data_dir, permission = settings.permission })
    local system_tokens = math.floor((#system + #json.encode(json.array(definitions))) / 3)
    local compact_failed = false
    for step = 1, settings.max_steps do
        if hooks.cancelled() then return end
        if not compact_failed and compact.needed(session, settings.context_window, system_tokens) then
            agent.ui.on_notice("compacting")
            local ok, err = compact.run(session, model_settings, settings.context_window, hooks)
            agent.http_id = nil
            if hooks.cancelled() then return end
            if ok then
                save(agent)
            else
                compact_failed = true
                agent.ui.on_notice("Compaction failed: " .. tostring(err))
            end
        end
        local reply, err = complete(agent, model_settings, system, definitions, hooks)
        if not reply then
            if not hooks.cancelled() then agent.ui.on_error(err) end
            return
        end
        local results, invalid = history.append(session.messages, reply)
        if not results then
            agent.ui.on_error(invalid)
            return
        end
        if reply.usage then
            session.last_input = reply.usage.input or session.last_input
            session.usage.input = session.usage.input + (reply.usage.input or 0)
            session.usage.output = session.usage.output + (reply.usage.output or 0)
            agent.ui.on_usage(session)
        end
        save(agent)
        agent.ui.on_assistant_end(reply)
        if #reply.tool_calls == 0 then
            if reply.stop_reason == "max_tokens" then agent.ui.on_notice("max_tokens") end
            return
        end
        dispatch(agent, context, reply.tool_calls, results)
        if hooks.cancelled() then return end
        if step == settings.max_steps then agent.ui.on_notice("max_steps") end
    end
end

-- Summarize the eligible history without showing the summarizer's stream as a normal reply.
--@param agent table Agent with an idle conversation selected for compaction.
--@param hooks table Cancellation callbacks.
--@return nil No return value.
--@effect Requests a summary and saves the session if it was installed.
local function compact_now(agent, hooks)
    agent.ui.on_notice("compacting")
    local ok, err = compact.run(agent.session, config.model(agent.settings), agent.settings.context_window, hooks)
    if agent.cancelled then return end
    if ok then
        save(agent)
        agent.ui.on_notice("compacted")
    else
        agent.ui.on_error("Compaction failed: " .. tostring(err))
    end
end

-- Run a turn or manual compaction with one cancellation scope and one route back to idle.
--@param agent table Idle agent.
--@param operation function Scheduled operation taking the agent and model callbacks.
--@return nil No return value.
--@effect Sets the busy state, runs the operation and clears all pending handles on exit.
local function start(agent, operation)
    agent.running, agent.cancelled, agent.steered = true, false, false
    agent.accepts_input = operation == turn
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
            if delta.type == "text" then agent.ui.on_text(delta.text)
            elseif delta.type == "reasoning" then agent.ui.on_reasoning(delta.text) end
        end,
        -- Let the summarizer check for a stop racing a completed response.
        --@param none No arguments.
        --@return boolean True once the user has stopped or redirected this model request.
        cancelled = function() return agent.cancelled or agent.steered end,
    }
    -- Restore the idle state on success, cancellation or a coroutine error.
    --@param message string|nil Traceback on an unexpected error.
    --@return nil No return value.
    --@effect Releases pending operation references and reports the final status to the UI.
    local function finish(message)
        agent.running, agent.accepts_input = false, false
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
        repeat
            agent.steered = false
            operation(agent, hooks)
        until not agent.steered or agent.cancelled
        finish()
    end
    sched.spawn(run, finish)
end

-- Tell whether a new user message can redirect the turn at the next tool boundary.
--@param agent table Agent controlling the conversation.
--@return boolean False for idle, stopping, manual compaction or a modal approval.
function M.can_steer(agent)
    return agent.accepts_input == true and not agent.cancelled and not agent.pending_question
end

-- Persist additional instructions immediately, keeping tool results adjacent to their calls.
--@param agent table Agent running a normal turn.
--@param text string New user message.
--@return boolean True if the message was accepted.
--@effect Interrupts stale requests and backoff. An active tool finishes before the new request.
function M.steer(agent, text)
    if not M.can_steer(agent) then return false end
    agent.steered = true
    local messages = agent.session.messages
    messages[#messages + 1] = { role = "user", content = text }
    save(agent)
    if agent.http_id then native.http_cancel(agent.http_id) end
    if agent.retry then agent.retry() end
    return true
end

-- Check whether the saved conversation is waiting for another model decision.
--@param agent table Agent controlling the selected session.
--@return boolean True for an idle session ending in user input or tool results.
function M.can_resume(agent)
    local messages = agent.session.messages
    local last = messages[#messages]
    return not agent.running and last ~= nil and (last.role == "user" or last.role == "tool")
end

-- Request a fresh decision without replaying saved calls or duplicating the user's message.
--@param agent table Agent controlling the selected session.
--@return boolean True if a new request was started.
--@effect Starts a normal turn using the current model, workspace and permission settings.
function M.resume(agent)
    if not M.can_resume(agent) then return false end
    start(agent, turn)
    return true
end

-- Start a turn for a new user message.
--@param agent table Agent state.
--@param text string User message.
--@return boolean True when the turn started, false while another turn runs.
--@effect Saves the user's message before contacting the model and starts the turn coroutine.
function M.submit(agent, text)
    if agent.running then return false end
    local session = agent.session
    session.messages[#session.messages + 1] = { role = "user", content = text }
    if session.title == "" then session.title = util.truncate(util.trim(text:gsub("%s+", " ")), 60) end
    save(agent)
    start(agent, turn)
    return true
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
    if agent.http_id then native.http_cancel(agent.http_id) end
    if agent.canceller then agent.canceller() end
    if agent.retry then agent.retry() end
    if agent.pending_question then sched.wake(agent.pending_question, "deny") end
end

-- Deliver the user's answer to a pending approval request.
--@param agent table Agent state.
--@param key string Request key from ask().
--@param answer string "allow", "always" or "deny".
--@return nil No return value.
--@effect Resumes the waiting turn.
function M.answer(agent, key, answer)
    if key == agent.pending_question and key ~= nil then sched.wake(key, answer) end
end

return M
