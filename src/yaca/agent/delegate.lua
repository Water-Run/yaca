--[[
Author: WaterRun
Date: 2026-12-15
File: delegate.lua
Description: Bounded child turns with independent model history, live parent permission ceilings, serialized actions and durable summaries owned by the parent conversation.
]]

local sched = require("yaca.sched")
local permission = require("yaca.agent.permission")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local json = require("yaca.json")
local M = { MAX = 5, MANUAL = 0, TASK_BYTES = 12000 }
local active = 0
local rank = { allow = 1, review = 2, confirm = 3, deny = 4 }
local modes = { standard = true, readonly = true, user = true, yolo = true, inherit = true }
local guidance = {
    "Delegate only when this user explicitly asks for subagents.",
    "Delegate independent, substantial subtasks when this will improve the result.",
    "Prefer delegation for separable implementation, investigation or verification work.",
    "Actively split nontrivial work into independent subtasks. Keep trivial work local.",
}

-- Read the launch-time availability switch, ignoring an unsaved or pending restart.
--@param settings table Active conversation settings.
--@return boolean True only for eligible top-level agents.
function M.enabled(settings)
    if not settings or settings.child then return false end
    if settings.startup and settings.startup.subagents ~= nil then return settings.startup.subagents end
    return settings.subagents == true
end

-- Interpret directions about delegation separately from restrictions on the assigned work.
--@param text string One direct user message, never tool output or the generated summary.
--@return boolean|nil Explicit request, explicit refusal or no clear direction.
local function direction(text)
    text = text:lower():gsub("子智能体", "子代理"):gsub("%f[%a]sub[%s_%-]*agents?%f[%A]", "子代理")
        :gsub("’", "'"):gsub("，", ","):gsub("。", "."):gsub("；", ";"):gsub("！", "!"):gsub("？", "?")
    local requested
    for clause in text:gmatch("[^,.;!?\r\n]+") do
        local prefix = clause:match("^(.*)子代理") or clause:match("^(.*)%f[%a]delegate%f[%A]")
        if prefix then
            -- A veto in any clause takes precedence. A following "do not edit" is independent.
            for _, word in ipairs({ "不要", "不用", "禁止", "别用", "别让", "别派", "别开", "无需", "不使用", "不允许",
                "不得", "严禁", "do not", "don't", "never", "without", "avoid" }) do
                if prefix:find(word, 1, true) then return false end
            end
            if prefix:find("%f[%a]no%f[%A]") or prefix:find("%f[%a]not%f[%A]") then return false end
            if clause:match("^%s*子代理%s*:") or clause:match("^%s*子代理%s*：")
                or clause:match("^%s*delegate%f[%A]") or clause:match("^%s*please%s+delegate%f[%A]") then
                requested = true
            elseif not prefix:find("如何") and not prefix:find("怎么") and not prefix:find("%f[%a]how%f[%A]") then
                for _, verb in ipairs({ "启动", "派", "交给", "让", "用", "分给", "开", "安排" }) do
                    if prefix:find(verb, 1, true) then requested = true end
                end
                for _, verb in ipairs({ "use", "spawn", "start", "ask", "run", "launch", "assign" }) do
                    if prefix:find("%f[%a]" .. verb .. "%f[%A]") then requested = true end
                end
            end
        end
    end
    return requested
end

-- Identify a handoff in live or restored history. This can only restrict subsequent work.
--@param message table|nil Latest conversation entry.
--@return boolean Whether the parent should report a manually assigned task.
function M.is_report(message)
    return message ~= nil and message.role == "tool" and message.name == "delegate"
        and (message.tool_call_id or ""):match("^manual_%x+$") ~= nil
end

-- Apply the latest direct delegation instruction in this turn, including live guidance.
--@param messages table Active conversation messages.
--@param automatic boolean|nil Whether to offer delegation in the absence of an explicit instruction.
--@return boolean Whether the request permits delegation.
function M.requested(messages, automatic)
    for i = #messages, 1, -1 do
        local message = messages[i]
        -- A local assignment already consumed this request. Its id only suppresses repeat offers.
        if M.is_report(message) then return false end
        if message.role == "user" and not message.summary then
            local choice = direction(message.content or "")
            if choice ~= nil then return choice end
            if message.delivery ~= "guide" then break end
        end
    end
    return automatic == true
end

-- Decide whether the model may initiate delegation at the current decision boundary.
--@param settings table Live settings of the originating agent.
--@param messages table Conversation including the latest submitted guidance.
--@return boolean True only when the initiative and user request both permit automatic dispatch.
function M.offer(settings, messages)
    return M.enabled(settings) and settings.sub_use ~= M.MANUAL and M.requested(messages, settings.sub_use ~= 1)
end

-- Reject invalid local assignments before opening credentials or consuming the draft.
--@param agent table Issuing agent. Busy chats queue behind the current turn.
--@param task string Trimmed text following the command.
--@return string|nil Localized message key on rejection, nil if the task can be submitted.
function M.manual_issue(agent, task)
    local settings = agent.settings
    if not M.enabled(settings) then return "workers_off" end
    if not task:find("%S") or task:find("\0", 1, true) then return "workers_usage" end
    if #task > M.TASK_BYTES then return "workers_long" end
    if permission.matrix(settings.permission, settings.user_rules).Read == "deny" then return "workers_denied" end
    if not agent.running and active >= math.min(M.MAX, settings.sub_limit or 3) then return "workers_full" end
end

-- Explain the current concurrency limit and delegation policy to the primary model.
--@param settings table Active task preferences.
--@return string Compact tool instructions without credentials or project content.
function M.description(settings)
    return guidance[settings.sub_use or 2] .. " Run 1 to " .. math.min(M.MAX, settings.sub_limit or 3)
        .. " tasks together. Each receives only its task, environment and project instructions. "
        .. "Give concrete context and disjoint files. Use readonly for investigation. "
        .. "Child permission policy: " .. (settings.sub_policy or "auto") .. ". No nested delegation. Check results yourself."
end

-- Combine requested access and current parent restrictions, including the user's live custom rules.
--@param parent table Parent settings with a named permission mode.
--@param requested string|nil Model's per-task preference.
--@return string Effective preset or user for a restricted intersection.
--@return table Effective capability matrix, independent of the parent's mutable values.
function M.access(parent, requested)
    local policy = parent.sub_policy or "auto"
    local target = policy == "fixed" and parent.sub_mode or policy == "inherit" and parent.permission or requested
    if not target or target == "inherit" then target = parent.permission end
    local base = permission.matrix(parent.permission, parent.user_rules)
    local proposed = permission.matrix(target, parent.user_rules)
    local rules, same, identical = {}, true, true
    for _, axis in ipairs(permission.axes) do
        local a, b = base[axis], proposed[axis]
        rules[axis] = rank[a] >= rank[b] and a or b
        if rules[axis] ~= a then same = false end
        if rules[axis] ~= b then identical = false end
    end
    return same and parent.permission or identical and target or "user", rules
end

-- Check the nested task schema again at dispatch, even for a tool the model invented.
--@param tasks table Ordered array decoded from the model.
--@param limit integer Per-process limit chosen in settings.
--@return boolean Whether every task is valid and the batch has an admissible size.
function M.valid(tasks, limit)
    if type(tasks) ~= "table" or json.is_object(tasks) or #tasks < 1 or #tasks > math.min(limit, M.MAX) then return false end
    for _, item in ipairs(tasks) do
        if not json.is_object(item) or type(item.task) ~= "string" or not item.task:find("%S")
            or #item.task > M.TASK_BYTES or item.task:find("\0", 1, true) then return false end
        if item.mode ~= nil and not modes[item.mode] then return false end
        if item.title ~= nil and (type(item.title) ~= "string" or #item.title > 160 or item.title:find("%c")) then return false end
        for key in pairs(item) do
            if key ~= "task" and key ~= "mode" and key ~= "title" then return false end
        end
    end
    return true
end

-- Paint only the owner of an active group, including when a different chat has focus.
--@param parent table Top-level agent.
--@param select_index integer|nil Select this newly dispatched task once on explicit user submission.
--@return nil No return value.
--@effect Notifies the optional right-hand panel.
local function changed(parent, select_index)
    if parent.ui.children then parent.ui.children(select_index) end
end

-- Update a child before a model decision and before each new action.
--@param child table One live child agent with a parent and durable record.
--@return boolean True when the effective capability matrix changed.
--@effect Replaces policy references only on change, invalidating stale grants without mutating parent settings.
function M.sync(child)
    local source, target = child.parent.settings, child.settings
    local mode, rules = M.access(source, child.record.requested)
    local altered = target.permission ~= mode
    for _, axis in ipairs(permission.axes) do
        if not target.user_rules or target.user_rules[axis] ~= rules[axis] then altered = true end
    end
    if altered then target.permission, target.user_rules = mode, rules end
    child.record.mode = mode
    for _, key in ipairs({ "remotes", "shell_order", "lua_enabled", "lua_budget", "lua_timeout", "lua_libraries",
        "review_seconds", "compact_percent" }) do target[key] = source[key] end
    return altered
end

-- Wait for exclusive access to local actions or to the parent's checkpoint stream.
--@param agent table Child turn or a top-level turn that needs no gate.
--@param name string Gate name, action or write.
--@return nil No return value.
--@effect Enqueues at most one waiting coroutine per child on each FIFO gate.
function M.enter(agent, name)
    if not agent.group then return end
    local gate = agent.group[name]
    if gate.owner then
        local key = name .. ":" .. tostring(agent)
        gate[#gate + 1] = key
        sched.wait(key)
    end
    gate.owner = agent
end

-- Hand a gate to the oldest waiter, retaining serialization during synchronous continuation.
--@param agent table Owner of this gate, or a primary agent.
--@param name string Gate being released.
--@return nil No return value.
--@effect Wakes exactly one successor when one is waiting.
function M.leave(agent, name)
    if not agent.group then return end
    local gate = agent.group[name]
    gate.owner = nil
    if #gate > 0 then sched.wake(table.remove(gate, 1)) end
end

-- Record child progress in the parent's XML without publishing another chat or mutating model history.
--@param child table Scheduled child whose internal history stays in memory.
--@param save function Primary checkpoint operation.
--@return boolean True when the child may continue.
--@effect Serializes parent commits and stops the batch if publication fails.
function M.checkpoint(child, save)
    local parent = child.parent
    if not child.running then return true end
    M.enter(child, "write")
    local ok = not parent.save_failed and save(parent)
    M.leave(child, "write")
    if not ok then
        child.cancelled = true
        if parent.canceller then parent.canceller() end
    end
    return ok
end

-- Request cancellation of a particular child and invalidate any visible approval that belongs to it.
--@param parent table Primary agent.
--@param record table Entry selected in the parent panel.
--@return boolean True for a live child.
--@effect Cancels only this worker's current request or tool and removes its matching prompt.
function M.stop(parent, record)
    local child = parent.children and parent.children[record]
    if not child then return false end
    if parent.reviewer == child and parent.ui.dismiss_child then parent.ui.dismiss_child() end
    if child.running then child.group.loop.cancel(child) else child.cancelled = true end
    return true
end

-- Refresh all live children and withdraw an outstanding decision when its policy has changed.
--@param parent table Primary agent whose permissions or configuration changed.
--@return nil No return value.
--@effect Rejects one stale question and asks the panel to reflect the new effective modes.
function M.revise(parent)
    if not parent or not parent.children then return end
    local stale
    for _, child in pairs(parent.children) do
        if M.sync(child) and parent.reviewer == child then stale = child.pending_question end
    end
    if stale then
        if parent.ui.dismiss_child then parent.ui.dismiss_child() end
        sched.wake(stale, "deny")
    end
    changed(parent)
end

-- Forward one child decision through the parent tab and its existing review and cancellation logic.
--@param child table Child holding the action gate.
--@param request table Single proposed operation with a unique coroutine key.
--@return nil No return value.
--@effect Binds the shared approval strip to this child, preserving only the current tool grant.
function M.ask(child, request)
    local parent, record = child.parent, child.record
    parent.pending_question, parent.reviewer = request.key, child
    record.state = "wait"
    request.description = "[" .. record.title .. "] " .. request.description
    request.delegated = record.task
    changed(parent)
    parent.ui.ask(request)
end

-- Clear a completed child grant before another local action is permitted to start.
--@param child table Owner of the just-answered prompt.
--@return nil No return value.
--@effect Detaches only this child's pending identity from its parent.
function M.answered(child)
    local parent = child.parent
    if parent.reviewer == child then parent.pending_question, parent.reviewer = nil, nil end
    child.record.state = "running"
    changed(parent)
end

-- Consume an unused stream or notice callback without touching the main transcript.
--@param ... any Event values local to a child model.
--@return nil No return value.
local function ignore(...)
end

-- Construct a child with its own loop, history, cancellation hooks and approval identity.
--@param parent table Primary agent waiting for this batch.
--@param group table Shared queue and batch completion state.
--@param task table Validated child task including an optional title and requested mode.
--@return table Child agent registered with the parent.
--@effect Adds one bounded inspection record to the parent and registers a new child turn.
local function create(parent, group, task)
    local settings = {}
    for key, value in pairs(parent.settings) do settings[key] = value end
    settings.child, settings.control_mode, settings.control_modes, settings.sshd_model = true, "off", false, false
    local records = parent.session.workers
    local title = task.title and util.trim(task.title) or ""
    if title == "" then title = util.truncate(task.task:gsub("%c", " "), 68) end
    local row = { title = title, task = task.task, requested = task.mode or "inherit", state = "running",
        answer = "", trace = "", steps = 0, at = os.time() }
    records[#records + 1] = row
    local ui = { yield_batch = true, on_notice = ignore, on_reasoning = ignore, on_usage = ignore }
    local child = group.loop.new(settings, sessions.new(parent.session.workspace), ui)
    child.parent, child.group, child.record = parent, group, row
    parent.children[row] = child
    M.sync(child)
    -- Stream only plain answer text into the transient detail preview, coalescing frequent updates.
    --@param text string New visible fragment from this child.
    --@return nil No return value.
    --@effect Updates a bounded preview and arms at most one delayed redraw.
    function ui.on_text(text)
        row.preview = util.clip_middle((row.preview or "") .. text, 6000)
        if row.timer then return end
        -- Deliver the latest coalesced preview only while the child exists.
        --@param none Uses the parent and this row's live identity.
        --@return nil No return value.
        --@effect Releases the pending timer reference and requests a panel update.
        row.timer = sched.after(120, function()
            row.timer = nil
            if parent.children and parent.children[row] then changed(parent) end
        end)
    end
    -- Capture the final plain answer of a completed model decision.
    --@param reply table Parsed child model response.
    --@return nil No return value.
    --@effect Replaces the transient stream and discards provider-only continuation data.
    function ui.on_assistant_end(reply)
        row.preview = nil
        if reply.text ~= "" then row.answer = util.clip_middle(reply.text, 16000) end
        changed(parent)
    end
    -- Publish a short action label without copying shell arguments or tool output to the child record.
    --@param call table Checked operation.
    --@param description string Localized target description, not stored.
    --@param state string Running or denied.
    --@param decision string|nil One-shot approval result.
    --@return nil No return value.
    --@effect Highlights this action in the live panel.
    function ui.on_tool(call, description, state, decision)
        row.action = call.name
        changed(parent)
    end
    -- Preserve only the completed tool names and outcome classes for inspection.
    --@param call table Completed invocation.
    --@param text string Child-only result text.
    --@param failed boolean|nil True for a failure or refusal.
    --@return nil No return value.
    --@effect Adds an operation label to the bounded trace.
    function ui.on_tool_result(call, text, failed)
        row.steps, row.action = row.steps + 1, nil
        row.trace = util.clip_middle(row.trace .. (failed and "− " or "+ ") .. call.name .. "\n", 4096)
        changed(parent)
    end
    -- Keep raw transport diagnostics out of XML and the parent model.
    --@param reason string Error from the child request.
    --@return nil No return value.
    --@effect Marks this operation as failed.
    function ui.on_error(reason) row.state = "error" end
    -- Retire one slot after the child coroutine has unwound, including cancellation and exceptions.
    --@param busy boolean True for startup and false for terminal notification.
    --@return nil No return value.
    --@effect Releases the active count, accounts usage once and wakes the parent only for the final child.
    function ui.on_busy(busy)
        if busy or not parent.children[row] then return end
        if row.timer then row.timer() row.timer = nil end
        row.preview, row.action = nil, nil
        row.state = child.cancelled and "stopped" or (child.failed or row.state == "error") and "error"
            or child.limited and "paused" or "done"
        row.finished = os.time()
        for _, field in ipairs({ "input", "output" }) do
            parent.session.usage[field] = parent.session.usage[field] + (child.session.usage[field] or 0)
        end
        parent.children[row] = nil
        active, group.left = active - 1, group.left - 1
        changed(parent)
        if group.left == 0 then sched.wake(group.key) end
    end
    return child
end

-- Execute one nonrecursive batch, returning results in submission order after all children settle.
--@param parent table Owning agent with stable connection and workspace.
--@param args table Validated array of independent task descriptions.
--@param loop table Agent loop API passed by the caller to avoid a require cycle.
--@param manual boolean|nil True only for the locally created assignment, never a model argument.
--@return string Bounded ordered answers or a validation diagnostic.
--@return boolean True when any child failed, stopped or could not be started.
--@effect Schedules independent model requests and installs a parent cancellation callback until completion.
function M.run(parent, args, loop, manual)
    local settings = parent.settings
    local limit = math.max(1, math.min(M.MAX, settings.sub_limit or 3))
    if not M.enabled(settings) or (not manual and not M.offer(settings, parent.session.messages)) then
        return "Delegation is disabled or requires an explicit user request.", true
    end
    if not M.valid(args.tasks, limit) or active + #args.tasks > limit then
        return "Invalid tasks or insufficient free subagent slots. Limit: " .. limit, true
    end
    local group = { key = "delegate:" .. tostring(parent), left = #args.tasks, loop = loop, action = {}, write = {} }
    local children = {}
    parent.session.workers = parent.session.workers or {}
    parent.children = {}
    for _, task in ipairs(args.tasks) do children[#children + 1] = create(parent, group, task) end
    active = active + #children
    -- Cancel the owned batch without touching another tab or its side question.
    --@param none Uses this batch's registered children.
    --@return nil No return value.
    --@effect Stops pending network calls, processes and approvals.
    local function cancel()
        for _, child in ipairs(children) do M.stop(parent, child.record) end
    end
    parent.canceller = cancel
    changed(parent, manual and #parent.session.workers or nil)
    -- Commit the assignments before the first child can contact the model or change a file.
    local published = parent.publish(parent)
    for _, child in ipairs(children) do
        if not published or child.cancelled or parent.cancelled or parent.steered then
            child.cancelled = true
            child.ui.on_busy(false)
        else
            local ok, accepted = pcall(loop.submit, child, child.record.task)
            if not ok or not accepted then
                child.failed = true
                child.ui.on_busy(false)
            end
        end
    end
    if group.left > 0 then sched.wait(group.key) end
    parent.children, parent.canceller = nil, nil
    changed(parent)
    if manual then
        local record = children[1].record
        local t = require("yaca.i18n").t
        return t("subagents") .. " · " .. t("workers_" .. record.state) .. "\n" .. record.answer, record.state ~= "done"
    end
    local results, failed = {}, false
    for i, child in ipairs(children) do
        local record = child.record
        if record.state ~= "done" then failed = true end
        results[i] = ("%d. %s [%s]\n%s"):format(i, record.title, record.state,
            util.clip_middle(record.answer, 28000 // #children))
    end
    return table.concat(results, "\n\n"), failed
end

return M
