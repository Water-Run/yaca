--[[
Author: WaterRun
Date: 2026-12-10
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
local prompt = require("yaca.agent.prompt")
local tools = require("yaca.agent.tools")
local permission = require("yaca.agent.permission")
local compact = require("yaca.agent.compact")

local M = {}

-- Create an agent bound to settings, a session and user interface callbacks.
--@param settings table Loaded settings.
--@param session table Conversation record.
--@param ui table Callbacks: on_text(delta), on_reasoning(delta), on_assistant_end(reply), on_tool(call, description), on_tool_result(call, text, failed), on_notice(text), on_error(text), on_busy(busy), on_usage(session), ask(request).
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
    request.key = "permission:" .. agent.question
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
    local args = json.decode(call.arguments ~= "" and call.arguments or "{}")
    if not json.is_object(args) then return "Tool arguments must be a JSON object.", true end
    for key, value in pairs(args) do args[key] = json.value(value) end
    local ok_paths, paths = pcall(tool.paths, context, args)
    if not ok_paths then return "Invalid arguments: " .. tostring(paths), true end
    local description = tool.describe(context, args)
    local decision, reason = permission.decide(agent.settings.permission, tool.kind, paths, context.workspace, agent.grants)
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
    local ok, text, failed = pcall(tool.run, context, args)
    if not ok then return "Tool error: " .. tostring(text), true end
    return util.clip_middle(text, tools.RESULT_LIMIT), failed
end

-- Persist the session, reporting failures without stopping the turn.
--@param agent table Agent state.
--@return nil No return value.
--@effect Writes the session file.
local function save(agent)
    local ok, err = sessions.save(agent.settings.data_dir, agent.session)
    if not ok then agent.ui.on_notice("Could not save the conversation: " .. tostring(err)) end
end

-- Run one turn to completion (inside a scheduled coroutine).
--@param agent table Agent state.
--@return nil No return value.
--@effect Calls the model, runs tools, updates and saves the session.
local function turn(agent)
    local session = agent.session
    local settings = agent.settings
    local context = tool_context(agent)
    local model_settings = config.model(settings)
    local readonly = settings.permission == "readonly"
    local definitions = tools.definitions(readonly)
    local system = prompt.build({ workspace = context.workspace, data_dir = settings.data_dir, permission = settings.permission })
    local system_tokens = math.floor((#system + #json.encode(json.array(definitions))) / 3)
    -- Remember the in-flight request so Stop can cancel it.
    --@param id integer Native request id.
    --@return nil No return value.
    --@effect Stores the active HTTP id on the agent.
    local function on_start(id)
        agent.http_id = id
    end
    for step = 1, settings.max_steps do
        if agent.cancelled then break end
        if compact.needed(session, settings.context_window, system_tokens) then
            agent.ui.on_notice("compacting")
            local ok, err = compact.run(session, model_settings, settings.context_window, { on_start = on_start })
            agent.http_id = nil
            if not ok and not agent.cancelled then agent.ui.on_notice("Compaction failed: " .. tostring(err)) end
            if agent.cancelled then break end
        end
        -- Forward live text and reasoning deltas to the window.
        --@param delta table Live delta from the protocol adapter.
        --@return nil No return value.
        local function on_event(delta)
            if delta.type == "text" then agent.ui.on_text(delta.text)
            elseif delta.type == "reasoning" then agent.ui.on_reasoning(delta.text) end
        end
        local reply, err = model.complete(model_settings, system, session.messages, definitions,
            { on_event = on_event, on_start = on_start })
        agent.http_id = nil
        if not reply then
            if err == "cancelled" or agent.cancelled then
                agent.ui.on_notice("stopped")
            else
                agent.ui.on_error(err)
            end
            break
        end
        if reply.usage then
            session.last_input = reply.usage.input or session.last_input
            session.usage.input = (session.usage.input or 0) + (reply.usage.input or 0)
            session.usage.output = (session.usage.output or 0) + (reply.usage.output or 0)
            agent.ui.on_usage(session)
        end
        session.messages[#session.messages + 1] = { role = "assistant", content = reply.text, tool_calls = reply.tool_calls }
        agent.ui.on_assistant_end(reply)
        if #reply.tool_calls == 0 then
            if reply.stop_reason == "max_tokens" then agent.ui.on_notice("max_tokens") end
            save(agent)
            break
        end
        for _, call in ipairs(reply.tool_calls) do
            local text, failed
            if agent.cancelled then
                text, failed = "Stopped by the user.", true
            else
                text, failed = run_call(agent, call, context)
                agent.ui.on_tool_result(call, text, failed)
            end
            session.messages[#session.messages + 1] = {
                role = "tool", tool_call_id = call.id, name = call.name, content = text, is_error = failed or nil,
            }
        end
        save(agent)
        if step == settings.max_steps then agent.ui.on_notice("max_steps") end
    end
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
    agent.running = true
    agent.cancelled = false
    agent.ui.on_busy(true)
    -- Report an unexpected failure inside the turn and leave the agent usable.
    --@param message string Error with traceback.
    --@return nil No return value.
    local function on_failure(message)
        agent.running = false
        agent.ui.on_error("Internal error: " .. message)
        agent.ui.on_busy(false)
    end
    -- Run the turn and return the agent to idle afterwards.
    --@param none No arguments.
    --@return nil No return value.
    local function run()
        turn(agent)
        agent.running = false
        agent.canceller = nil
        agent.ui.on_busy(false)
    end
    sched.spawn(run, on_failure)
    return true
end

-- Compact the conversation on request.
--@param agent table Agent state.
--@return boolean True when compaction started.
--@effect Calls the model in a coroutine and replaces older history.
function M.compact_now(agent)
    if agent.running or #agent.session.messages < 3 then return false end
    agent.running = true
    agent.cancelled = false
    agent.ui.on_busy(true)
    -- Report an unexpected failure during manual compaction.
    --@param message string Error with traceback.
    --@return nil No return value.
    local function on_failure(message)
        agent.running = false
        agent.ui.on_error("Internal error: " .. message)
        agent.ui.on_busy(false)
    end
    -- Remember the summary request so Stop can cancel it.
    --@param id integer Native request id.
    --@return nil No return value.
    --@effect Stores the active HTTP id on the agent.
    local function on_start(id)
        agent.http_id = id
    end
    -- Summarize the history and return the agent to idle afterwards.
    --@param none No arguments.
    --@return nil No return value.
    local function run()
        agent.ui.on_notice("compacting")
        local ok, err = compact.run(agent.session, config.model(agent.settings), agent.settings.context_window,
            { on_start = on_start })
        agent.http_id = nil
        if ok then
            save(agent)
            agent.ui.on_notice("compacted")
        elseif not agent.cancelled then
            agent.ui.on_error("Compaction failed: " .. tostring(err))
        end
        agent.running = false
        agent.ui.on_busy(false)
    end
    sched.spawn(run, on_failure)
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
    if agent.pending_question then sched.wake(agent.pending_question, "deny") end
end

-- Deliver the user's answer to a pending approval request.
--@param agent table Agent state.
--@param key string Request key from ask().
--@param answer string "allow", "always" or "deny".
--@return nil No return value.
--@effect Resumes the waiting turn.
function M.answer(agent, key, answer)
    sched.wake(key, answer)
end

return M
