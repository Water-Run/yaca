--[[
Author: WaterRun
Date: 2027-01-01
File: loop.lua
Description: The agent loop. One user message starts a turn in a coroutine: call the model, stream its reply, check permission for each tool call, run the tool, feed results back and repeat until the model answers without tools, the step limit is reached or the user stops it.
]]

local native = require("yaca.native")
local media = require("yaca.media")
local http = require("yaca.http")
local json = require("yaca.json")
local util = require("yaca.util")
local sched = require("yaca.sched")
local model = require("yaca.model")
local context = require("yaca.context")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local history = require("yaca.agent.history")
local prompt = require("yaca.agent.prompt")
local tools = require("yaca.agent.tools")
local permission = require("yaca.agent.permission")
local control = require("yaca.agent.control")
local compact = require("yaca.agent.compact")
local redact = require("yaca.agent.redact")

local M = {}

-- Replies in a row that may continue by themselves after reaching the output limit.
M.CONTINUATIONS = 3
-- Times that a model is asked in one turn to go on with an unfinished task.
M.REMINDERS = 3
-- Encoded records of a conversation up to this size stay in memory between its turns.
M.KEPT_RECORDS = 16 * 1024 * 1024
-- Size of a conversation file from which the user is told of its limit of 32 MiB.
M.LARGE_FILE = 24 * 1024 * 1024
-- Bytes of reasoning that go along to a service that reads the whole conversation again at each step.
M.REREAD_THOUGHT = 48 * 1024
-- Milliseconds since the last save during which steps that only read go on without another one.
M.SAVE_DELAY = 10000

-- Create an agent bound to settings, a session and user interface callbacks.
--@param settings table Loaded settings.
--@param session table Conversation record.
--@param ui table Callbacks: optional bind_queue(route), on_submitted(text, delivery, pictures, item), on_first(ms, sample), on_text(delta), on_reasoning(delta), optional on_retry(seconds, attempt, err) before a failed reply is asked for again and on_retry(nil, attempt) once the wait is over, on_assistant_end(reply), on_tool(call, description, state, decision), on_tool_result(call, text, failed, decision, record), on_notice(text, ...), on_error(text), on_busy(busy), on_usage(session), ask(request).
--@return table Agent state.
--@effect Captures the workspace identity before the first user or model request.
function M.new(settings, session, ui)
    return {
        settings = settings,
        workspace_identity = native.fs_identity(session.workspace),
        session = session,
        ui = ui,
        guides = {}, queue = {}, inserts = {}, routes = {},
        kept = {},
        running = false,
        cancelled = false,
        http_id = nil,
        canceller = nil,
        question = 0,
    }
end

-- Check both independent roots before relying on any absolute path.
--@param agent table Agent bound to its original work folder and profile.
--@return boolean True only if both storage objects are still available.
--@effect Queries directory identities without retaining open handles. A chat that was opened while its work folder was
-- away gets bound to the folder found there when the user goes on with it.
function M.available(agent)
    local identity = native.fs_identity(agent.session.workspace)
    if not agent.workspace_identity and not agent.running then agent.workspace_identity = identity end
    return identity ~= nil and identity == agent.workspace_identity
        and media.attached(agent.settings.data_dir, agent.settings.data_identity)
end

-- Identify a connection by its address and model. A learned limit, a proven connection and the tasks that wait for the
-- same model are all looked up by this one key.
--@param settings table Live connection settings.
--@return string Key without the credential, which changes when the user selects another connection.
local function route(settings)
    return tostring(settings.endpoint) .. "\n" .. tostring(settings.model)
end

-- Use the smaller of the configured context window and the limit the service itself reported.
--@param agent table Agent with live settings.
--@return integer Context capacity in tokens.
local function window(agent)
    local learned = agent.learned
    if learned and learned.route == route(agent.settings) then
        return math.min(agent.settings.context_window, learned.window)
    end
    return agent.settings.context_window
end

-- Build the tool context handed to tool implementations.
--@param agent table Agent state.
--@return table Context with workspace, cancelled() and set_canceller(fn).
local function tool_context(agent)
    return {
        workspace = util.canonical(agent.session.workspace),
        data_dir = agent.settings.data_dir and util.canonical(agent.settings.data_dir),
        isolated_lua = true,
        on_notice = agent.ui.on_notice,
        control = agent.ui.control,
        unlock = agent.ui.unlock,
        kept = agent.kept,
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

-- Wait for a transient failure to clear, allowing Stop to wake the same coroutine.
--@param agent table Agent running a task.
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

-- Seconds to wait before each further attempt of a failed model request.
local DELAYS = { 1, 2, 4, 8, 15, 30, 30 }
-- A working connection that cannot be reached at all is tried every 30 seconds for about this many minutes, because a
-- wireless network can take that long to return and nobody may be there to go on.
local OUTAGE_MINUTES = 30

-- Stop the current turn before a request or tool can touch a replacement drive.
--@param agent table Running conversation.
--@return boolean True when the current bindings are usable.
--@effect Waits for a work folder on the network as long as for a model service. Marks a lost binding as a failed turn and
-- reports it.
local function connected(agent)
    if M.available(agent) then return true end
    local folder = agent.session.workspace
    if agent.workspace_identity and not native.fs_identity(folder) and native.fs_remote(folder) and coroutine.isyieldable()
        and media.attached(agent.settings.data_dir, agent.settings.data_identity) then
        agent.ui.on_notice("folder_away", OUTAGE_MINUTES)
        local spent, attempt = 0, 0
        while spent < OUTAGE_MINUTES * 60 and not agent.cancelled and not agent.steered do
            attempt = attempt + 1
            local seconds = DELAYS[attempt] or DELAYS[#DELAYS]
            backoff(agent, seconds)
            if M.available(agent) then return true end
            spent = spent + seconds
        end
        if agent.cancelled or agent.steered then return false end
    end
    agent.cancelled, agent.failed = true, true
    agent.ui.on_error(media.error())
    return false
end

-- Seconds between attempts to save while another program holds the conversation file.
local HELD = { 1, 2, 4, 8, 15, 30 }

-- Publish a complete generation before the next action.
--@param agent table Agent state.
--@param reversible boolean|nil True for a newly appended user message rolled back on failure.
--@return boolean True when it is safe to proceed.
--@effect Waits for scheduled UI checkpoints, and up to a minute for a file that another program has open. Says once that
-- the conversation is becoming too large. Reports failures before allowing another tool.
local function save(agent, reversible)
    if agent.turn_tick then
        agent.session.elapsed = (native.now_ms() - agent.turn_tick) & 0xffffffff
    end
    local called, ok, err
    for attempt = 1, #HELD + 1 do
        local started = native.now_ms()
        agent.saving = true
        called, ok, err = pcall(sessions.save, agent.settings.data_dir, agent.session, nil,
            agent.ui.yield_batch and agent.running)
        agent.saving = false
        agent.last_save_ms = (native.now_ms() - started) & 0xffffffff
        if not called then ok, err = nil, ok end
        -- A scanner, an indexer or a backup reads the file for a moment. That must not end a long task.
        if ok or not HELD[attempt] or not sessions.held(err) or not agent.running or agent.cancelled
            or not coroutine.isyieldable() then break end
        if attempt == 1 then agent.ui.on_notice("save_held") end
        backoff(agent, HELD[attempt])
    end
    if ok then
        agent.behind, agent.saved_at = nil, native.now_ms()
        local size = (agent.session.checkpoint_cache or {}).size or 0
        if size > M.LARGE_FILE and not agent.large then
            agent.large = true
            agent.ui.on_notice("chat_large", size // 1048576)
        end
    end
    if not ok then
        agent.save_failed = true
        if not reversible then agent.session.unsaved = tostring(err) end
        if agent.running then agent.cancelled = true end
        local full = tostring(err):find("Context exceeds", 1, true)
        agent.ui.on_error(full and "chat_full" or sessions.held(err) and "chat_held" or "chat_not_saved", tostring(err))
    end
    return not not ok
end

-- Ask the user to approve a tool call and wait for the answer.
--@param agent table Agent state.
--@param request table Approval request with tool, kind, description, reason and workspace.
--@return string Single-action allow or deny, optionally prefixed with review_ for an independent verdict, or again.
--@effect Shows the approval prompt through the UI and yields until answered.
local function ask(agent, request)
    -- The answer may take hours. What led to the question has to be on disk by then.
    if agent.behind and not save(agent) then return "deny" end
    if agent.cancelled or agent.steered then return "deny" end
    agent.question = agent.question + 1
    request.key = "permission:" .. tostring(agent) .. ":" .. agent.question
    agent.pending_question = request.key
    agent.ui.ask(request)
    local answer = sched.wait(request.key)
    agent.pending_question = nil
    return answer or "deny"
end

-- Check only metadata until a proposed direct file operation has been authorized.
--@param paths table Resolved file or directory names for this single action.
--@return function Probe returning false if a destination was created, removed, replaced or updated.
--@effect Reads file attributes without opening the document or exposing its contents.
local function watch_targets(paths)
    local observed = {}
    for i, path in ipairs(paths) do
        local parent, key = media.parent(path)
        local entry = native.fs_stat(path)
        observed[i] = { parent = parent, key = key, entry = entry, file = entry and native.fs_identity(path) }
    end
    -- Compare the current metadata with the proposal, including the full Windows write timestamp.
    --@param none Uses the original path order, including both names of a move.
    --@return boolean True if every metadata record still matches.
    --@effect Reads only the target attributes after the decision.
    return function()
        for i, path in ipairs(paths) do
            local target = observed[i]
            if not target.parent or native.fs_identity(target.parent) ~= target.key then return false end
            local before, now = target.entry, native.fs_stat(path)
            if before and (not target.file or native.fs_identity(path) ~= target.file) then return false end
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
    if not connected(agent) then return media.error(), true end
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
    if call.name == "web_search" and agent.settings.web_search == false then return "Web search tool disabled.", true end
    if call.name == "web_fetch" and agent.settings.web_fetch == false then return "Web fetch tool disabled.", true end
    local ok_paths, paths = pcall(tool.paths, context, args)
    if not ok_paths then return "Invalid arguments: " .. tostring(paths), true end
    for _, path in ipairs(paths) do
        if not native.fs_answers(path) then
            return "The server of " .. path .. " does not answer, so nothing was done. Check its name and the network before you try again.", true
        end
    end
    if context.data_dir and (kind == "read" or kind == "write") then
        for _, path in ipairs(paths) do
            if util.is_within(path, context.data_dir) or native.fs_within(path, context.data_dir) or
                (kind == "write" and (util.is_within(context.data_dir, path) or native.fs_within(context.data_dir, path))) then
                return "Yaca's private data folder is reserved for the application. Use the yaca tool for public settings.", true
            end
        end
    end
    local description = tool.describe(context, args)
    -- Count equivalent calls across steps. Repeated actions require review even in an unattended mode.
    local signature = native.sha256(tool.name .. "\n" .. json.encode(args))
    local recent = context.recent or {}
    context.recent = recent
    table.insert(recent, 1, signature)
    recent[7] = nil
    local repeated = recent[1] == recent[2] and recent[1] == recent[3]
    local alternating = recent[1] == recent[3] and recent[1] == recent[5]
        and recent[2] == recent[4] and recent[2] == recent[6]
    -- Apply the rules in force now. The user can change them while a question is open.
    --@param none Captures this call and its resolved paths.
    --@return string One of allow, ask, review and deny.
    --@return string Reason for the decision.
    local function judge()
        local verdict, why = permission.decide(agent.settings.permission, kind, paths, context.workspace,
            agent.settings.user_rules, call.name)
        if (repeated or alternating) and verdict ~= "deny" then return "ask", "repeated" end
        return verdict, why
    end
    local decision, reason = judge()
    local unchanged = (decision == "ask" or decision == "review") and kind == "write" and #paths > 0 and watch_targets(paths)
    while decision == "ask" or decision == "review" do
        local mode, rules = agent.settings.permission, agent.settings.user_rules
        local request = { tool = tool.name, kind = kind, description = description,
            reason = reason, workspace = context.workspace, automatic = decision == "review",
            arguments = call.arguments, paths = paths, application = tool.name == "yaca" and args or nil }
        local answer = ask(agent, request)
        if agent.cancelled or agent.steered then return "Stopped by the user before the action ran.", true end
        if not connected(agent) then return media.error(), true end
        local settled = answer ~= "again" and mode == agent.settings.permission and rules == agent.settings.user_rules
        if answer == "deny" or (settled and answer ~= "allow" and answer ~= "review_allow") then
            result.decision = answer == "review_deny" and answer or "deny"
            agent.ui.on_tool(call, description, "denied", result.decision)
            if answer == "review_deny" then return permission.REVIEW_DENIED, true end
            return "The user denied this action. Do not retry it; ask or choose another way.", true
        end
        if unchanged and not unchanged() then
            agent.ui.on_tool(call, description, "denied")
            return "The target changed during review. The action was not run.", true
        end
        local current, why = judge()
        if settled and current ~= "deny" and (answer == "allow" or current == decision and why == reason) then
            if request.validate and not request.validate() then
                agent.ui.on_tool(call, description, "denied")
                return "Application target changed during approval. The action was not run. Inspect the current page and positions again.", true
            end
            result.decision = answer
            break
        end
        -- The rules are no longer those of the question, so the answer does not count and the new ones apply.
        decision, reason = current, why
    end
    if decision == "deny" then
        agent.ui.on_tool(call, description, "denied")
        return "Not allowed: " .. permission.REASONS[reason] .. ".", true
    end
    if call.name == "lua" and agent.settings.lua_enabled == false then return "Lua tool disabled.", true end
    if call.name == "web_search" and agent.settings.web_search == false then return "Web search tool disabled.", true end
    if call.name == "web_fetch" and agent.settings.web_fetch == false then return "Web fetch tool disabled.", true end
    agent.ui.on_tool(call, description, "running", result.decision)
    return tool.run(context, args)
end

-- Tell whether a call can only look at something. If the program ends unexpectedly, the model simply asks for it
-- again, so its record may wait for a later save.
--@param call table Tool call with a name.
--@return boolean True for the reading tools.
local function harmless(call)
    local tool = tools.get(call.name)
    return tool ~= nil and tool.kind == "read"
end

-- Note that the conversation is ahead of its file, unless the file is due.
--@param agent table Agent of a running turn whose last step only read something.
--@return boolean False when a save was due and failed.
--@effect Every action, question, message and end of a turn saves first. In between, a series of reading steps saves
-- about every ten seconds instead of writing a long conversation again for each of them.
local function defer(agent)
    agent.behind = true
    local recent = agent.saved_at and ((native.now_ms() - agent.saved_at) & 0xffffffff) < M.SAVE_DELAY
    return recent or save(agent)
end

-- Execute a validated batch in order. Everything before an action that can change something is on disk first.
--@param agent table Agent owning the runnable turn.
--@param context table Workspace and cancellation hooks.
--@param calls table Ordered model tool calls.
--@param results table Matching result records already attached to the session.
--@return nil No return value.
--@effect Runs tools, updates results and reports each outcome to the UI. Saves before and after every action that can
-- change something.
local function dispatch(agent, context, calls, results)
    local reads, remaining = 0
    for _, call in ipairs(calls) do
        if call.name == "read" then reads = reads + 1 end
    end
    if reads > 0 then
        -- The newest batch must fit even after compaction. Hold back up to half the
        -- free space for the next reply, then divide the rest among pending reads.
        local free = math.max(0, window(agent) - context.overhead - compact.estimate(agent.session.messages))
        local output = agent.settings.max_tokens or 0
        remaining = 3 * (free - math.min(free // 2, output > 0 and output or 2048))
    end
    for index, call in ipairs(calls) do
        -- Let queued Stop and mode changes reach the executor between synchronous file operations and before the first
        -- one that changes something.
        if (index > 1 or not harmless(call)) and not agent.cancelled and not agent.steered and agent.ui.yield_batch then sched.tick() end
        local result = results[index]
        if agent.behind and not harmless(call) and not agent.cancelled and not agent.steered and not save(agent) then return end
        if agent.cancelled or agent.steered then
            for i = index, #calls do results[i].content = "Skipped before execution because the user interrupted the turn." end
            break
        end
        local tick = native.now_ms()
        result.at = os.time()
        if call.name == "read" then
            context.read_bytes = remaining // reads
            reads = reads - 1
        end
        local ok, text, failed = pcall(run_call, agent, call, context, result)
        result.elapsed = (native.now_ms() - tick) & 0xffffffff
        if not ok then text, failed = "Tool error: " .. tostring(text), true end
        text = util.valid_utf8(text)
        if context.prompt_rules and context.prompt_rules.mask_secrets then text = redact.mask(text) end
        result.content = util.clip_middle(text, tools.RESULT_LIMIT)
        if reads > 0 then remaining = math.max(0, remaining - #result.content) end
        result.is_error = failed or nil
        local stored
        if harmless(call) then stored = defer(agent) else stored = save(agent) end
        if not stored then return end
        agent.ui.on_tool_result(call, result.content, failed, result.decision, result)
    end
    if agent.cancelled or agent.steered then save(agent) end
end

-- Rebuild the model contract when the user changed modes during a previous request or tool.
--@param agent table Agent with live permission settings.
--@param context table Workspace, discovered shells and current request snapshot.
--@return nil No return value.
--@effect Refreshes advertised tools and prompt for the next request, including retries.
local function contract(agent, context)
    local settings = agent.settings
    -- The approach, standing rules and extra instructions are fixed for the run, which keeps the
    -- prompt identical between requests and lets the service reuse its cache. Changes need a restart.
    local frozen = settings.startup and settings.startup.prompt or {}
    local style, standing = frozen.style or settings.prompt_style or "Codewhale", frozen.rules or settings.prompt_rules
    local extra = frozen.user or settings.user_prompt
    if context.mode == settings.permission and context.user_rules == settings.user_rules
        and context.window == window(agent)
        and context.control_mode == settings.control_mode and context.control_modes == settings.control_modes
        and context.shell_order == settings.shell_order
        and context.lua_enabled == settings.lua_enabled and context.lua_budget == settings.lua_budget
        and context.lua_libraries == settings.lua_libraries
        and context.lua_timeout == settings.lua_timeout and context.prompt_style == style
        and context.web_search == settings.web_search and context.web_fetch == settings.web_fetch
        and context.web_engine == settings.web_engine and context.web_remote == settings.web_remote
        and context.proxy == settings.proxy
        and context.web_anysearch_key == settings.web_anysearch_key and context.web_tavily_key == settings.web_tavily_key
        and context.web_jina_key == settings.web_jina_key
        and context.web_anysearch_protected == settings.web_anysearch_protected
        and context.web_anysearch_hint == settings.web_anysearch_hint
        and context.web_tavily_protected == settings.web_tavily_protected
        and context.web_tavily_hint == settings.web_tavily_hint
        and context.web_jina_protected == settings.web_jina_protected
        and context.web_jina_hint == settings.web_jina_hint
        and context.prompt_rules == standing and context.user_prompt == extra then return end
    context.user_rules, context.user_prompt = settings.user_rules, extra
    context.prompt_rules = standing
    context.shell_order = settings.shell_order
    context.lua_enabled, context.lua_budget, context.lua_timeout = settings.lua_enabled, settings.lua_budget, settings.lua_timeout
    context.lua_libraries = settings.lua_libraries
    context.web_search, context.web_fetch = settings.web_search, settings.web_fetch
    context.web_engine, context.web_remote = settings.web_engine, settings.web_remote
    context.proxy = settings.proxy
    context.web_anysearch_key, context.web_tavily_key, context.web_jina_key =
        settings.web_anysearch_key, settings.web_tavily_key, settings.web_jina_key
    context.web_anysearch_protected, context.web_anysearch_hint =
        settings.web_anysearch_protected, settings.web_anysearch_hint
    context.web_tavily_protected, context.web_tavily_hint = settings.web_tavily_protected, settings.web_tavily_hint
    context.web_jina_protected, context.web_jina_hint = settings.web_jina_protected, settings.web_jina_hint
    context.prompt_style = style
    context.control_mode, context.control_modes = settings.control_mode, settings.control_modes
    context.mode = settings.permission
    local rules = permission.matrix(context.mode, settings.user_rules)
    context.shells = tools.shells(rules.Shell ~= "deny")
    context.definitions = tools.definitions(context.mode, settings.user_rules, context.shells, settings)
    local schema_bytes = #json.encode(json.array(context.definitions))
    local capacity = window(agent)
    context.window = capacity
    local prompt_bytes = (capacity - math.min(4096, capacity // 3)) * 3 - schema_bytes
    local system, notice = prompt.build({ workspace = context.workspace, data_dir = settings.data_dir,
        prompt_bytes = prompt_bytes, short_role = capacity <= 6144, concise = capacity <= tools.CONCISE_WINDOW,
        permission = context.mode, user_rules = settings.user_rules, user_prompt = extra,
        prompt_style = style, prompt_rules = standing, lua_budget = settings.lua_budget, lua_timeout = settings.lua_timeout,
        lua_libraries = settings.lua_libraries,
        definitions = context.definitions })
    context.system = system
    context.overhead = (#system + schema_bytes + 2) // 3
    if notice and notice ~= context.notice then agent.ui.on_notice("instructions_shortened", notice) end
    context.notice = notice
end

-- Attach the same message to the full history and the active model view.
--@param agent table Current agent.
--@param text string|table User text or an image envelope.
--@param delivery string|nil Mode selected for instructions entered during a running turn.
--@return boolean True if the instruction was committed.
--@effect Saves the user entry and rolls it back on failure.
local function append_user(agent, text, delivery)
    local session = agent.session
    local pictures
    if type(text) == "table" then text, pictures = text.content, text.images end
    if pictures then
        local valid, reason = require("yaca.images").check(pictures)
        if not valid then agent.ui.on_error(require("yaca.i18n").t(reason)) return false end
    end
    local previous, previous_state = session.title, session.state
    local count, facts = #session.messages, session.facts and #session.facts
    session.state = nil
    local item = { role = "user", content = text, delivery = delivery, images = pictures, at = os.time() }
    session.messages[#session.messages + 1] = item
    if session.facts then session.facts[facts + 1] = item end
    if session.title == "" then
        local name = sessions.stem(text)
        local cut = utf8.offset(name, 65)
        session.title = cut and name:sub(1, cut - 1) or name
    end
    if save(agent, true) then
        if agent.ui.on_submitted then agent.ui.on_submitted(text, delivery, pictures, item) end
        return true
    end
    session.title, session.state = previous, previous_state
    session.messages[count + 1] = nil
    if session.facts then session.facts[facts + 1] = nil end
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
        if agent.ui.on_pending then agent.ui.on_pending() end
    end
    return true
end

-- Attempts end once this much time has passed since the first one began.
local RETRY_LIMIT_MS = 600000
-- Most that a single attempt counts towards these limits, however long it took.
local LONGEST_MS = 120000
-- A reply that has begun and then brings nothing for this long has probably lost its connection.
local STALL_MS = 120000
-- Connections that have answered since the program started.
local worked = {}

--@metatable active Agents that have run a task and may be using a connection now.
--@field __mode string Fixed "k": a closed conversation is released together with its agent.
local active = setmetatable({}, { __mode = "k" })

-- Count the other tasks that wait for the same model. A service on the user's own computer answers one after another.
--@param agent table Agent that is waiting.
--@return integer Requests of other conversations that use the same connection.
local function peers(agent)
    local count, key = 0, route(agent.settings)
    for other in pairs(active) do
        if other ~= agent and other.running and other.request and route(other.settings) == key then count = count + 1 end
    end
    return count
end

-- Failures that end by themselves while nobody is there: no network, a server that has lost the model behind it, and a
-- model computer whose memory is taken by other requests.
local PASSING = { network = true, gateway = true, memory = true }

-- Decide how often a failed request may be sent again. A conversation that has already received a reply from this
-- model has a working connection, so an outage is waited out, such as Wi-Fi that is not up yet after a restart.
-- The same holds for a connection that has answered another conversation, and for a server on the way that has lost the
-- model behind it. Before that, a wrong address must be reported soon.
--@param agent table Agent running the model call.
--@param kind string|nil Failure kind reported by model.complete.
--@return integer Number of attempts after the first one.
local function allowance(agent, kind)
    if kind == "reply" then return 2 end
    -- An unknown error may be final. It is worth another try only where the same connection has just worked.
    if kind == "strange" then return (agent.progressed or worked[route(agent.settings)]) and 2 or 0 end
    local patient = PASSING[kind] and #DELAYS + OUTAGE_MINUTES * 60 // DELAYS[#DELAYS] or #DELAYS
    if agent.progressed or worked[route(agent.settings)] then return patient end
    local messages = agent.session.messages
    for index = #messages, 1, -1 do
        if messages[index].role == "assistant" then
            if messages[index].model == agent.settings.model then return patient end
            break
        end
    end
    return (kind == "service" or kind == "gateway" or kind == "memory") and 4 or 2
end

-- Repeat a model request until it succeeds, fails for good or is stopped.
--@param agent table Agent whose status shows the wait.
--@param hooks table Callbacks with cancelled().
--@param send function Sends one request and returns a reply, or nil, an error, a delay and a failure kind.
--@return table|nil Completed reply, or nil on failure or cancellation.
--@return string|nil Failure reason if no reply was obtained.
--@return string|nil Kind of the last failure.
--@effect May suspend for cancellable delays. Discards the shown part of a reply before asking for it again.
local function persist(agent, hooks, send)
    local attempt, spent, mark = 0, 0, native.now_ms()
    -- What the attempts together show. A busy service at times drops a connection between two answers, and that one
    -- failure must not send the user to look for a fault of the network.
    local cause
    while true do
        local reply, err, delay, kind = send()
        if hooks.cancelled() then return nil, "cancelled" end
        if reply then
            agent.progressed, worked[route(agent.settings)] = true, true
            return reply
        end
        attempt = attempt + 1
        cause = (kind == "memory" or cause == "memory") and "memory" or (kind ~= "network" or cause) and "gateway" or nil
        -- The clock goes on while the computer sleeps. An hour of that is one attempt, not the end of the task.
        local now = native.now_ms()
        spent, mark = spent + math.min((now - mark) & 0xffffffff, LONGEST_MS), now
        if not delay or attempt > allowance(agent, kind)
            or spent > (PASSING[kind] and OUTAGE_MINUTES * 60000 or RETRY_LIMIT_MS) then
            return nil, err, kind
        end
        local seconds = math.max(delay, DELAYS[attempt] or DELAYS[#DELAYS])
        if attempt == #DELAYS + 1 then agent.ui.on_notice(cause and "outage_" .. cause or "outage", seconds, OUTAGE_MINUTES) end
        if agent.ui.on_retry then agent.ui.on_retry(seconds, attempt, err) end
        backoff(agent, seconds)
        if hooks.cancelled() then return nil, "cancelled" end
        if agent.ui.on_retry then agent.ui.on_retry(nil, attempt) end
    end
end

-- Decide how long the first output of a request may take before the connection is taken for dead. A tunnel can stay open
-- although nothing passes through it any more, which the keep-alive of the system does not notice.
--@param agent table Agent with the current conversation.
--@return integer|nil Milliseconds, six times the slowest of the last replies of this model and at least 90 seconds, or nil
-- while fewer than three are known or right after a summary, when a service has to read everything again.
local function patience(agent)
    local messages, known, slowest = agent.session.messages, 0, 0
    for index = #messages, math.max(1, #messages - 60), -1 do
        local message = messages[index]
        if message.summary then break end
        if message.role == "assistant" and message.metrics and message.metrics.ttft then
            if message.model ~= agent.settings.model then break end
            known, slowest = known + 1, math.max(slowest, message.metrics.ttft)
            if known == 10 then break end
        end
    end
    return known >= 3 and math.max(90000, slowest * 6) or nil
end

-- Watch one request for a connection that is still open but brings nothing any more.
--@param agent table Agent with the active request.
--@param sample table Timing of this request.
--@param first integer|nil Limit for the first output in milliseconds, nil when it is unknown.
--@param total integer Limit of the connection itself, which ends the request in any case.
--@param expire function Called once with the seconds without output.
--@return function Ends the watch.
--@effect Checks again as long as the request runs. Before the first output a task that shares the model may be served
-- first, so the request keeps its place in the queue.
local function watch(agent, sample, first, total, expire)
    local stop
    -- Compare the silence with the limit that applies now.
    --@param none Captures the request.
    --@return nil No return value.
    --@effect Reports the silence or schedules the next check.
    local function check()
        stop = nil
        if agent.request ~= sample then return end
        local quiet = ((native.now_ms() - sample.tick) & 0xffffffff) - (sample.last or 0)
        local limit = sample.first and STALL_MS or first
        if limit and limit >= total then limit = nil end
        if limit and quiet >= limit and agent.http_id and (sample.first or peers(agent) == 0) then
            expire(quiet // 1000)
            return
        end
        stop = sched.after(limit and math.max(5000, limit - quiet) or 30000, check)
    end
    check()
    -- Cancel the next check.
    --@param none Captures the timer.
    --@return nil No return value.
    --@effect Releases the timer when one is armed.
    return function() if stop then stop() end end
end

-- Request the next reply. A failed request is repeated when nothing of it was kept.
--@param agent table Agent with the current session and UI callbacks.
--@param settings table Protocol settings for this turn.
--@param context table Request contract and live tool context.
--@param hooks table Model callbacks for streaming and cancellation.
--@return table|nil Completed reply or nil on failure or cancellation.
--@return string|nil Failure reason if no reply was obtained.
--@return string|nil Kind of the failure, "window" when the request does not fit and was not sent.
--@effect Saves pending guidance, sends model requests and may suspend for a cancellable delay.
local function complete(agent, settings, context, hooks)
    local limit, watched = patience(agent), true
    -- Send one request built from the current history and guidance.
    --@param none Captures the enclosing request.
    --@return table|nil Reply with its measured timing.
    --@return string|nil Failure reason.
    --@return integer|nil Minimum wait in seconds before another attempt.
    --@return string|nil Kind of a retryable failure.
    --@effect Consumes pending guidance and contacts the model service.
    local function send()
        if hooks.cancelled() then return nil, "cancelled" end
        if not connected(agent) then return nil, media.error() end
        if not guide(agent) or hooks.cancelled() then return nil, "cancelled" end
        contract(agent, context)
        local capacity = window(agent)
        local messages, free = compact.request_view(agent.session.messages, capacity - context.overhead)
        if free < 1 then return nil, require("yaca.i18n").t("context_overflow", capacity, context.overhead), nil, "window" end
        -- A small window has no room for the reminder of the working style.
        if capacity > tools.CONCISE_WINDOW then
            local added
            messages, added = history.remark(messages, prompt.cue(context.prompt_style))
            if agent.ending then
                local more
                messages, more = history.ending(messages, agent.ending, M.LAST_STEPS)
                added = added + more
            end
            free = math.max(1, free - (added + 2) // 3)
        end
        local options = compact.fit(settings, free)
        local sample = { tick = native.now_ms(),
            -- Tell the status bar how many other tasks may be served first.
            --@param none Captures the agent.
            --@return integer Other requests on this connection.
            peers = function() return peers(agent) end }
        agent.request = sample
        if agent.ui.on_request then agent.ui.on_request(sample) end
        local silent
        -- Give up a request without output. Only the first attempt is watched, the next ones wait in full.
        --@param seconds integer Time without output.
        --@return nil No return value.
        --@effect Cancels the request, which persist then repeats.
        local stop = watched and watch(agent, sample, limit, settings.timeout_ms or 0, function(seconds)
            silent = seconds
            http.cancel(agent.http_id)
        end)
        local reply, err, delay, kind = model.complete(options, context.system, messages, context.definitions, hooks)
        if stop then stop() end
        if silent and not reply and not hooks.cancelled() then
            err, delay, kind = require("yaca.i18n").t("no_output", silent), 0, "network"
        end
        watched = false
        agent.request = nil
        sample.done = true
        agent.http_id = nil
        if reply then
            history.settle(reply)
            tools.settle(reply)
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
        return reply, err, delay, kind
    end
    return persist(agent, hooks, send)
end

-- Summarize the earlier history and let the user follow it: what is being waited for, how much has been written and for
-- how long.
--@param agent table Running agent.
--@param settings table Protocol settings.
--@param hooks table Cancellation callbacks.
--@param trigger number Share of the window that starts compaction.
--@param overhead integer Tokens of the system prompt and the tool definitions, 0 when unknown.
--@return boolean|nil True when the history was replaced, nil without a summary.
--@return string|table Failure, or the sizes before and after with the milliseconds it took.
--@effect Requests a summary and reports its progress to the UI. Clears the active request.
local function summarize(agent, settings, hooks, trigger, overhead)
    local progress = { tick = native.now_ms(), last = 0, tokens = compact.load(agent.session, overhead), written = 0 }
    -- Count what has arrived. The text itself is not shown, because it is no reply.
    --@param delta table Streamed text or reasoning.
    --@return nil No return value.
    --@effect Updates the progress that the status bar reads.
    hooks.on_summary = function(delta)
        if (delta.text or "") == "" then return end
        progress.last = (native.now_ms() - progress.tick) & 0xffffffff
        if delta.type == "text" then progress.written = progress.written + (utf8.len(delta.text) or #delta.text) end
    end
    if agent.ui.on_compact then agent.ui.on_compact(progress) end
    local ok, result = compact.run(agent.session, settings, window(agent), hooks, trigger)
    agent.http_id, hooks.on_summary = nil, nil
    if agent.ui.on_compact then agent.ui.on_compact(nil) end
    if ok then
        result.elapsed = (native.now_ms() - progress.tick) & 0xffffffff
        -- The results have moved.
        agent.ending = nil
    end
    return ok, result
end

-- Shorten the history before the next request.
--@param agent table Running agent.
--@param settings table Protocol settings for this turn.
--@param hooks table Cancellation callbacks.
--@param trigger number Share of the window that starts compaction, shown to the user and used to keep the tail.
--@param overhead integer Tokens of the system prompt and the tool definitions.
--@param refused boolean|nil True when the service has refused the request as too long.
--@return boolean|nil True when the history was shortened and saved, false when saving failed, nil without a summary.
--@effect Requests a summary, saves the session and reports the outcome.
local function shorten(agent, settings, hooks, trigger, overhead, refused)
    local session = agent.session
    if refused then agent.ui.on_notice("compacting_full")
    else
        agent.ui.on_notice("compacting_auto", compact.amount(compact.load(session, overhead)), math.floor(trigger * 100 + 0.5),
            compact.amount(window(agent)))
    end
    local ok, err = summarize(agent, settings, hooks, trigger, overhead)
    if hooks.cancelled() then return nil end
    if not ok then
        agent.ui.on_notice("compact_failed", tostring(err))
        return nil
    end
    if not save(agent) then return false end
    agent.ui.on_usage(session)
    agent.ui.on_notice("compacted_sizes", compact.amount(err.before), compact.amount(err.after), err.elapsed // 1000)
    require("yaca.sound").play("compacted")
    return true
end

-- Replies before the limit of a turn at which the model is asked to round the work off.
M.LAST_STEPS = 6

-- Run one turn, advancing the step budget only for completed model decisions.
--@param agent table Agent state.
--@param hooks table Streaming and cancellation callbacks.
--@return nil No return value.
--@effect Calls the model, checks approval, runs tools and checkpoints the session.
local function turn(agent, hooks)
    local session, settings = agent.session, agent.settings
    local context = tool_context(agent)
    local model_settings = config.model(settings)
    local compact_failed, overflowed, continued = false, false, 0
    -- Requests to go on so far, and whether the model has used a tool since the last one.
    local reminders, moved = 0, true
    agent.ending = nil
    for step = 1, settings.max_steps do
        if hooks.cancelled() or not connected(agent) or not guide(agent) or hooks.cancelled() then return end
        if settings.pending_permission then
            settings.permission = settings.pending_permission
            settings.pending_permission = nil
            if agent.ui.on_mode then agent.ui.on_mode() end
        end
        contract(agent, context)
        local trigger = compact.trigger(settings)
        -- Three bytes make about a token. A service that reads everything again at each step gets less to read.
        history.hold(session.messages, math.min(window(agent) * 3 // 4, agent.reread == route(settings) and M.REREAD_THOUGHT or math.maxinteger))
        if not compact_failed and compact.needed(session, window(agent), context.overhead, trigger)
            and history.hold(session.messages, 0) > 0 then session.last_input = nil end
        if not compact_failed and compact.needed(session, window(agent), context.overhead, trigger) then
            local ok = shorten(agent, model_settings, hooks, trigger, context.overhead)
            if hooks.cancelled() or ok == false then return end
            compact_failed = not ok
        end
        -- A second instruction may have arrived while waiting for the summary.
        local reply, err, kind = complete(agent, model_settings, context, hooks)
        local limit = not reply and kind ~= "window" and not overflowed and not hooks.cancelled() and model.overflow(err)
        if limit then
            -- The service counts more tokens than the estimate or has a smaller window than configured.
            overflowed = true
            if limit > 0 and limit < window(agent) then
                agent.learned = { route = route(settings), window = limit }
                agent.ui.on_notice("window_reduced", limit)
                contract(agent, context)
            end
            if compact.can_compact(session.messages) then
                local ok = shorten(agent, model_settings, hooks, trigger, context.overhead, true)
                if hooks.cancelled() or ok == false then return end
            end
            reply, err = complete(agent, model_settings, context, hooks)
        end
        if not reply then
            if not hooks.cancelled() then
                agent.failed = true
                agent.ui.on_error(err)
            end
            return
        end
        if reply.dropped and not reply.text:find("%S") then reply.text = require("yaca.i18n").t("dropped_call") end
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
        -- A reply cut off by the output limit continues by itself unless the model makes no headway.
        local cut = #reply.tool_calls == 0 and reply.stop_reason == "max_tokens"
        continued = cut and continued + 1 or 0
        local proceed = cut and continued <= M.CONTINUATIONS and step < settings.max_steps and "continuing"
        local blank = history.blank(session.messages[#session.messages])
        if #reply.tool_calls > 0 then moved = true end
        if #reply.tool_calls == 0 and not cut and (moved or blank) and reminders < M.REMINDERS and step < settings.max_steps
            and history.unfinished(session.messages) then
            reminders, moved, proceed = reminders + 1, false, "unfinished"
        end
        if #reply.tool_calls == 0 and not proceed and not blank then session.finished = os.time() end
        -- Until the next reply arrives, this one does not end the task.
        agent.open = not not proceed
        if reply.usage then
            session.last_input = reply.usage.input or session.last_input
            session.usage.input = session.usage.input + (reply.usage.input or 0)
            session.usage.output = session.usage.output + (reply.usage.output or 0)
            agent.ui.on_usage(session)
        end
        local reading = #reply.tool_calls > 0
        for _, call in ipairs(reply.tool_calls) do reading = reading and harmless(call) end
        -- The calls follow at once and decide about the save.
        if reading then agent.behind = true elseif not save(agent) then return end
        agent.ui.on_assistant_end(reply)
        if agent.reread ~= route(settings) and #reply.tool_calls > 0 then
            local read, wait = history.reread(session.messages, settings.model)
            if read then
                agent.reread = route(settings)
                agent.ui.on_notice("no_cache", compact.amount(read), wait // 1000)
            end
        end
        if proceed then
            agent.ui.on_notice(proceed)
        elseif #reply.tool_calls == 0 then
            if cut then
                agent.session.state, agent.limited = "truncated", true
                agent.ui.on_notice("max_tokens")
            elseif blank then
                agent.session.state, agent.limited = "paused", true
                agent.ui.on_notice("empty_reply")
            end
            return
        else
            dispatch(agent, context, reply.tool_calls, results)
            if hooks.cancelled() then return end
            if step == settings.max_steps then
                agent.session.state, agent.limited = "paused", true
                agent.ui.on_notice("max_steps")
            elseif settings.max_steps - step == M.LAST_STEPS and settings.max_steps >= 4 * M.LAST_STEPS then
                agent.ending = #session.messages
            end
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
    local ok, err = summarize(agent, config.model(agent.settings), hooks, compact.trigger(agent.settings), 0)
    if agent.cancelled then return end
    if ok then
        if save(agent) then
            agent.ui.on_usage(agent.session)
            agent.ui.on_notice("compacted_sizes", compact.amount(err.before), compact.amount(err.after), err.elapsed // 1000)
            require("yaca.sound").play("compacted")
        end
    else
        agent.ui.on_error("compact_stopped", tostring(err))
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
    active[agent] = true
    if agent.ui.yield_batch then agent.session.checkpoint_cache = agent.session.checkpoint_cache or {} end
    agent.prepared = true
    agent.failed, agent.limited, agent.save_failed, agent.progressed = false, false, false, false
    if operation == turn then
        agent.session.state, agent.session.finished = nil, nil
        agent.turn_tick = native.now_ms()
    end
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
            local sample = agent.request
            if sample and (delta.type == "tool" or delta.text and delta.text ~= "") then
                sample.last = (native.now_ms() - sample.tick) & 0xffffffff
                sample.kind = delta.type == "arguments" and "tool" or delta.type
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
            return agent.cancelled or agent.steered
        end,
    }
    -- Give the summarizer the same patience with a failing connection as the task itself.
    --@param send function Sends one summary request and returns the results of model.complete.
    --@return table|nil Reply, or nil on failure.
    --@return string|nil Failure reason.
    --@effect May suspend for cancellable delays between attempts.
    hooks.persist = function(send)
        return persist(agent, hooks, send)
    end
    -- Restore the idle state on success, cancellation or a coroutine error.
    --@param message string|nil Traceback on an unexpected error.
    --@return nil No return value.
    --@effect Releases pending operation references and reports the final status to the UI.
    local function finish(message)
        agent.accepts_input = false
        local last = agent.session.messages[#agent.session.messages]
        if operation == turn and last and (last.role ~= "assistant" or agent.open)
            and (message or agent.failed or agent.cancelled) then
            -- Retain only the outcome class. A provider's diagnostics never enter the saved transcript.
            if not agent.save_failed then
                agent.session.state = agent.cancelled and "stopped" or "error"
                agent.session.finished = os.time()
            end
            agent.behind = true
        end
        if agent.behind and not agent.save_failed then save(agent) end
        agent.running, agent.initial, agent.behind = false, nil, nil
        local records = agent.session.checkpoint_cache
        if records and (records.size or 0) > M.KEPT_RECORDS then
            agent.session.checkpoint_cache, agent.prepared = nil, nil
        end
        if agent.offered and #agent.inserts > 0 then
            -- The editor still holds the message being handed over. Refuse it instead of returning a second copy.
            agent.inserts[#agent.inserts], agent.offered = nil, false
        end
        for i = #agent.inserts, 1, -1 do table.insert(agent.guides, 1, agent.inserts[i]) end
        if agent.ui.on_return then agent.ui.on_return(agent.guides, agent.queue) end
        agent.guides, agent.queue, agent.inserts, agent.routes = {}, {}, {}, {}
        agent.turn_tick, agent.request = nil, nil
        agent.http_id, agent.canceller, agent.pending_question, agent.retry = nil, nil, nil, nil
        if message then agent.ui.on_error("Internal error: " .. message)
        elseif agent.cancelled and not agent.save_failed then agent.ui.on_notice("stopped") end
        agent.ui.on_busy(false)
    end
    -- Execute the selected operation in the scheduler.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Runs a turn or compaction and returns the UI to idle on success.
    --@error The scheduler reports exceptions through finish.
    local function run()
        agent.initial = initial
        if initial and not append_user(agent, initial) then
            agent.session.state, agent.session.finished, agent.session.elapsed = prior_state, prior_finish, prior_elapsed
            -- An immediate failure still has the original draft in its editor. Only restore it
            -- from the queue if submission already returned and the editor has cleared it.
            if handed_off then table.insert(agent.inserts, 1, initial) else rejected = true end
            finish()
            return
        end
        agent.initial = nil
        repeat
            agent.steered = false
            while #agent.inserts > 0 and not agent.cancelled do
                if not append_user(agent, agent.inserts[1], "insert") then break end
                table.remove(agent.inserts, 1)
                agent.steered = false
                if agent.ui.on_pending then agent.ui.on_pending() end
            end
            if not agent.cancelled then operation(agent, hooks) end
            if not agent.cancelled and not agent.failed and not agent.limited and not agent.steered and operation == turn then
                if #agent.guides > 0 then
                    agent.steered = guide(agent)
                elseif #agent.queue > 0 then
                    local route = agent.routes[1]
                    if route and not agent.ui.bind_queue(route) then break end
                    agent.steered = append_user(agent, agent.queue[1], "queue")
                    if agent.steered then
                        table.remove(agent.queue, 1)
                        table.remove(agent.routes, 1)
                        if agent.ui.on_pending then agent.ui.on_pending() end
                        -- Saving can yield. Recheck after the commit, before a new service
                        -- sees the conversation. A committed task remains resumable on disk.
                        if route and not agent.ui.bind_queue(route) then
                            agent.failed, agent.steered = true, false
                            break
                        end
                        agent.turn_tick, agent.session.finished = native.now_ms(), nil
                    end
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

-- Encode a long conversation while its next message is being typed, so that sending it takes no time.
--@param agent table Agent of an idle, saved conversation.
--@return nil No return value.
--@effect Works in short slices and keeps the records for the next save and request. Stops when a turn starts, which
-- uses what is there and does the rest itself.
function M.prepare(agent)
    local session = agent.session
    if agent.prepared or agent.running or not session.revision or not agent.ui.yield_batch then return end
    agent.prepared = true
    session.checkpoint_cache = session.checkpoint_cache or {}
    local rest = sched.slices()
    -- Give way to the window, and to a turn.
    --@param none Uses the captured time slice.
    --@return nil No return value.
    --@effect May suspend the work.
    --@error Ends the work once a turn has started.
    local function progress()
        rest()
        if agent.running then error("overtaken", 0) end
    end
    -- Make the saved form and the form sent to the current connection.
    --@param none Uses the captured conversation.
    --@return nil No return value.
    --@effect Fills the caches.
    --@error Raises when a turn starts, a message cannot be encoded or the connection is not usable yet.
    local function work()
        sched.tick()
        context.prepare(session, progress)
        model.prepare(config.model(agent.settings), session.messages, progress)
    end
    -- Any problem is reported when the message is saved or sent.
    --@param none Runs the prepared work.
    --@return nil No return value.
    --@effect Ignores a failure.
    sched.spawn(function() pcall(work) end)
end

-- Tell whether a new user message can redirect the turn at the next tool boundary.
--@param agent table Agent controlling the conversation.
--@return boolean False for idle, stopping, manual compaction or a pending approval.
function M.can_steer(agent)
    return agent.accepts_input == true and not agent.cancelled and not agent.pending_question
end

-- Route input during a task. Guidance waits for the next safe request, queued tasks wait for the turn to end.
--@param agent table Agent running a normal turn.
--@param text string|table New text or an image envelope.
--@param mode string|nil guide (default), insert or queue.
--@param route table|nil Connection and fingerprint for UI-queued tasks only.
--@return boolean True if the message was accepted.
--@effect Queues guidance or work. An insert interrupts the turn, which then saves and sends the message.
function M.steer(agent, text, mode, route)
    if not M.can_steer(agent) then return false end
    if type(text) == "table" and not require("yaca.images").check(text.images) then return false end
    if mode ~= "insert" then
        local pending = mode == "queue" and agent.queue or agent.guides
        pending[#pending + 1] = text
        if mode == "queue" then agent.routes[#pending] = route or false end
        return true
    end
    -- The turn saves the message itself, off the window's thread. Until then finish() would return it to the draft.
    agent.inserts[#agent.inserts + 1] = text
    agent.steered = true
    if agent.saving then return true end
    agent.offered = true
    if agent.canceller then agent.canceller() end
    if agent.http_id then http.cancel(agent.http_id) end
    -- Ending a retry delay continues the turn at once, which may already have failed to save the message.
    if agent.retry then agent.retry() end
    local kept = agent.offered
    agent.offered = nil
    return kept
end

-- Check whether the saved conversation is waiting for another model decision.
--@param agent table Agent controlling the selected session.
--@return boolean True after user input, a tool result, an empty or length-limited reply or an interrupted request to go
-- on with an unfinished task in an idle chat.
function M.can_resume(agent)
    local messages, state = agent.session.messages, agent.session.state
    local last = messages[#messages]
    return not agent.running and last ~= nil and (last.role == "user" or last.role == "tool"
        or last.role == "assistant" and #(last.tool_calls or {}) == 0
            and (last.truncated == true or state == "stopped" or state == "error" or history.blank(last)))
end

-- Request a fresh decision without replaying saved calls or duplicating the user's message.
--@param agent table Agent controlling the selected session.
--@param continuation string|nil Visible continuation instruction when explicitly resuming a truncated answer.
--@return boolean True if a new request was started.
--@effect Starts a normal turn. Only a truncated answer requires a new user instruction on the wire.
function M.resume(agent, continuation)
    if not M.can_resume(agent) or agent.session.unsaved or not M.available(agent) then return false end
    local last = agent.session.messages[#agent.session.messages]
    if last.truncated then
        if not continuation or not continuation:find("%S") then return false end
        return M.submit(agent, continuation)
    end
    -- The request says again that the task is unfinished, because a reply without calls is the last message.
    agent.open = last.role == "assistant"
    start(agent, turn)
    return true
end

-- Start a turn for a new user message.
--@param agent table Agent state.
--@param text string|table User text or an image envelope.
--@return boolean True when the turn started, false while another turn runs.
--@effect Saves the user's message before contacting the model and starts the turn coroutine.
function M.submit(agent, text)
    if agent.running then return false end
    if not M.available(agent) then agent.ui.on_error(media.error()) return false end
    if not agent.session.effort then agent.session.effort = agent.settings.effort or "default" end
    if agent.ui.yield_batch and agent.session.revision then
        return start(agent, turn, text)
    end
    if not append_user(agent, text) then return false end
    start(agent, turn)
    return true
end

-- Compact the conversation on request.
--@param agent table Agent state.
--@return boolean True if summarization started, false if busy or no older history exists.
--@effect Schedules a cancellable summary and saves the revised history on success.
function M.compact_now(agent)
    if agent.running or agent.session.unsaved or not M.available(agent)
        or not compact.can_compact(agent.session.messages) then return false end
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
    if agent.http_id then http.cancel(agent.http_id) end
    if agent.canceller then agent.canceller() end
    if agent.retry then agent.retry() end
    if agent.pending_question then sched.wake(agent.pending_question, "deny") end
end

-- Deliver the user's answer to a pending approval request.
--@param agent table Agent state.
--@param key string Request key from ask().
--@param answer string "allow", "deny" or a verdict of the review, or "again" after a change of the permissions.
--@return nil No return value.
--@effect Resumes the waiting turn.
function M.answer(agent, key, answer)
    if key == agent.pending_question and key ~= nil then sched.wake(key, answer) end
end

return M
