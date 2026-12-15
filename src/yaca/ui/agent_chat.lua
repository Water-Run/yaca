--[[
Author: WaterRun
Date: 2026-12-16
File: agent_chat.lua
Description: Shared central subagent conversation. Only the selected record owns this editor. Message data and unsent drafts stay with the originating conversation.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")
local kit = require("yaca.ui.kit")
local window = require("yaca.ui.window")
local timeline = require("yaca.ui.timeline")
local motion = require("yaca.ui.motion")
local delegate = require("yaca.agent.delegate")
local team = require("yaca.agent.team")
local permission = require("yaca.agent.permission")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = {}
local limits = { "inherit", "readonly", "standard", "user" }
local rules = { allow = "permitted", review = "auto_review", confirm = "prompt_each", deny = "blocked" }

-- Translate one effective mode to the same short name as the primary editor.
--@param mode string Internal mode.
--@return string Display label.
function M.mode(mode)
    for i, name in ipairs(permission.order) do if mode == name then return permission.labels[i] end end
    return t("multi_policy")
end

-- Summarize a row without disclosing commands or tool output.
--@param row table Agent record in an open chat.
--@return string Localized state.
function M.state(row)
    if row.ticket then return t("multi_queued") end
    if row.fresh then return t("multi_draft") end
    return t("workers_" .. row.state)
end

-- Show all effective restrictions, including any mixed intersection reported as User.
--@param chat table Primary conversation.
--@param row table Selected child or unsent local task.
--@return nil No return value.
--@effect Opens a read-only explanation owned by the current application.
function M.permissions(chat, row)
    local mode, access = delegate.effective(chat.settings, row)
    local policy = chat.settings.sub_policy
    local target = policy == "fixed" and chat.settings.sub_mode or policy == "auto" and row.requested or "inherit"
    local source = target == "inherit" and M.mode(chat.settings.permission) or M.mode(target)
    local lines = { row.title, t("multi_policy_line", M.mode(chat.settings.permission), M.mode(mode)),
        t("workers_" .. policy) .. "   ·   " .. source, t("multi_limit") .. "    " .. M.mode(row.cap), "" }
    lines[#lines + 1] = t("worker_identity", t("worker_" .. (row.role or "general")), team.style(chat.settings))
    if team.readonly(row.role) then lines[#lines + 1] = t("worker_readonly") end
    for _, axis in ipairs(permission.axes) do
        lines[#lines + 1] = t("axis_" .. axis) .. "    " .. t(rules[access[axis]])
    end
    lines[#lines + 1] = "\n" .. t("workers_guard")
    native.ui_message(chat.host.root, t("workers_permission"), table.concat(lines, "\n"), "info")
end

-- Keep the user's place and pending text completely independent of the primary composer.
--@param view table Reusable child view bound to one record.
--@return nil No return value.
--@effect Stores a local draft and the detached viewport in memory only.
local function remember(view)
    if not view.row then return end
    local text = native.ui_text(view.input)
    view.row.draft = text ~= "" and text or nil
    view.row.line = view.detached and native.ui_reading(view.transcript) or nil
end

-- Reconcile committed turns and the live suffix. Ordinary deltas append only the new text.
--@param view table Shared child view.
--@param row table Destination of this paint.
--@param switched boolean True if the editor has just been rebound.
--@return nil No return value.
--@effect Preserves the scroll anchor while replaying formatted replies and tool-free thread history.
local function render(view, row, switched)
    -- Native cells take their width at insertion time. Wait for the tab's first real placement.
    if native.ui_size(view.transcript) < kit.px(128) then view.waiting = true return end
    switched = switched or view.waiting
    view.waiting = nil
    local version = #(row.dialogue or {})
    if switched or view.version ~= version or view.answer ~= row.answer or (view.preview and not row.preview) then
        if view.stream and view.stream.cancel then view.stream.cancel() end
        local line = switched and row.line or not switched and view.detached and native.ui_reading(view.transcript)
        view.stream, view.version, view.answer, view.preview = nil, version, row.answer, nil
        local messages = delegate.thread(row)
        local last = messages[#messages]
        if last and last.role == "assistant" then
            last.model, last.metrics = row.reply_model, row.reply_metrics
        end
        window.render_conversation(view, messages)
        view.detached = line ~= nil and line ~= false
        if view.detached then
            native.ui_reading(view.transcript, true)
            native.ui_reading(view.transcript, false, line)
        else native.ui_chat(view.transcript, "tail") end
        native.ui_show(view.latest, view.detached)
    end
    local preview = row.preview or ""
    if preview ~= (view.preview or "") then
        if not view.stream then window.begin_reply(view) end
        local previous = view.preview or ""
        if preview:sub(1, #previous) ~= previous then
            window.truncate(view, view.stream.start)
            previous = ""
        end
        window.append(view, preview:sub(#previous + 1))
        view.preview = preview
        motion.set(view, "speaking")
    end
end

-- Create the central workspace for an agent, independent of the primary task's controls.
--@param app table Main application.
--@param pane table Multi-agent switcher with permission, send and navigation callbacks.
--@return table Conversation controller with bind, release and focus operations.
--@effect Installs one shared native page and a set of actions, regardless of the number of stored workers.
function M.create(app, pane)
    local page = kit.create("page", app.root, { text = t("multi_child") })
    local view = { page = page, window = app.root, side = true, shown = false }
    local back = kit.create("button", page, { text = t("multi_parent"), symbol = "prev", flat = true, left = true })
    view.hero = kit.create("logo", page)
    local title = kit.create("label", page, { strong = true, end_ellipsis = true })
    local meta = kit.create("label", page, { muted = true, small = true, end_ellipsis = true })
    local trace = kit.create("button", page, { text = t("workers_trace"), flat = true })
    window.mount_transcript(view)
    local intro = kit.create("label", page, { text = t("worker_hint_general"), center = true, muted = true })
    local role_names = {}
    for i, key in ipairs(team.roles) do role_names[i] = t("worker_" .. key) end
    local roles = kit.radios(page, role_names, 1)
    for i, id in ipairs(roles) do native.ui_tip(id, t("worker_hint_" .. team.roles[i])) end
    local limit = kit.create("combo", page)
    local caption = kit.create("label", page, { text = t("multi_limit"), small = true, muted = true, rail = true })
    local access = kit.create("button", page, { flat = true, text = t("workers_permission") })
    local stop = kit.create("button", page, { text = t("stop"), danger = true })
    local send = kit.create("button", page, { text = t("send"), primary = true })
    view.input = kit.create("input", page)
    view.status = kit.create("label", page, { muted = true, small = true, end_ellipsis = true })
    timeline.mount(view)
    local labels = { t("multi_policy"), "Readonly", "Std", "User" }
    native.ui_tip(limit, t("workers_guard"))
    native.ui_tip(access, t("workers_permission"))
    native.ui_tip(trace, t("workers_trace"))

    -- Fit the message body between the agent header and a fixed, scrollable editor.
    --@param w integer Width in logical pixels.
    --@param h integer Height in logical pixels.
    --@return nil No return value.
    --@effect Places controls using the active display scale and avoids a hidden command row in compact views.
    kit.reflow(page, function(w, h)
        local edge = w < 570 and 10 or 15
        local top, bottom = h - math.min(158, math.max(120, h // 4)), h - 31
        local right, y = w - edge, bottom - 41
        native.ui_frame(page, 0, kit.px(63), kit.px(edge), kit.px(top), kit.px(right), kit.px(bottom))
        kit.place(view.hero, edge, 10, 42, 42)
        kit.place(title, edge + 50, 9, w - 2 * edge - 179, 22)
        kit.place(meta, edge + 50, 33, w - 2 * edge - 155, 22)
        kit.place(back, right - 128, 4, 128, 29)
        kit.place(trace, right - 97, 33, 97, 26)
        kit.place(view.transcript, edge, 73, w - 2 * edge, math.max(1, top - 82))
        kit.place(view.latest, (w - 34) // 2, top - 44, 34, 31)
        local columns = w >= 488 and 4 or 2
        local pitch = math.min(119, (w - 2 * edge - 12) // columns)
        local left = (w - columns * pitch) // 2
        local rows = #roles // columns
        local first = 73 + math.max(0, (top - 147 - rows * 31) // 2)
        for i, id in ipairs(roles) do
            kit.place(id, left + (i - 1) % columns * pitch, first + (i - 1) // columns * 31, pitch - 3, 26)
        end
        local help = first + rows * 31 + 6
        kit.place(intro, edge + 20, help, w - 2 * edge - 40, math.min(60, math.max(1, top - help - 6)))
        kit.place(view.input, edge + 11, top + 8, w - 2 * edge - 22, math.max(21, y - top - 19))
        local wide = w >= 595
        native.ui_show(caption, wide)
        if wide then kit.place(caption, edge + 10, y + 6, 80, 23) end
        local left = edge + (wide and 91 or 8)
        kit.place(limit, left, y + 1, 109, 180)
        kit.place(access, left + 113, y, math.min(175, right - left - 310), 32)
        kit.place(stop, right - 185, y, 78, 32)
        kit.place(send, right - 100, y, 92, 32)
        kit.place(view.status, edge, h - 26, w - 2 * edge, 22)
        local pixels = kit.px(w - 2 * edge)
        if pixels ~= view.width or view.waiting then
            view.width = pixels
            if view.fit then view.fit() view.fit = nil end
            if view.waiting or view.blocks then
                -- Apply the final width after the native sibling layout has committed.
                --@param none Uses the currently bound agent and its visible transcript.
                --@return nil No return value.
                --@effect Delays the first replay by one event or coalesces a continuous resize.
                view.fit = sched.after(view.waiting and 1 or 64, function()
                    view.fit = nil
                    if not view.row then return end
                    if view.waiting then render(view, view.row, true)
                    elseif view.blocks then window.refresh_blocks(view) end
                end)
            end
        end
    end)

    -- Report an acceptance or a recoverable editor error without replacing a draft.
    --@param message string Localized hint.
    --@param failed boolean|nil True for an error.
    --@return nil No return value.
    --@effect Updates visible and full tooltip text.
    function view.hint(message, failed)
        native.ui_text(view.status, message)
        native.ui_tip(view.status, message)
        native.ui_flag(view.status, failed and 1 or 0)
    end

    -- Unbind before another document can receive focus or an asynchronous notification.
    --@param none Uses this page's current binding.
    --@return nil No return value.
    --@effect Stores only a private draft and anchor, and stops the animation.
    function view.release()
        remember(view)
        if view.fit then view.fit() view.fit = nil end
        view.waiting = nil
        view.shown, view.chat, view.row = false, nil, nil
        motion.stop(view)
        native.ui_show(page, false)
        window.truncate(view, 0)
        timeline.sync(view)
        view.stream, view.answer, view.preview = nil, nil, nil
        native.ui_text(view.input, "")
    end

    -- Append one coalesced child preview only for the currently displayed record.
    --@param row table Source child identity.
    --@return nil No return value.
    --@effect Touches only the visible transcript and its expression.
    function view.streamed(row)
        if view.row == row and view.shown and not app.minimized and not pane.full then render(view, row, false) end
    end

    -- Refresh one selected child without touching text or focus for unrelated updates.
    --@param chat table Primary controller.
    --@param row table Current selected record.
    --@return nil No return value.
    --@effect Restores the right draft, live permissions, task state and visible conversation.
    function view.bind(chat, row)
        local switched = view.row ~= row
        if switched then
            remember(view)
            view.chat, view.row, view.shown = chat, row, true
            native.ui_text(view.input, row.draft or "")
        end
        local name = row.number and (t("multi_number", row.number) .. "   ·   " .. row.title) or row.title
        if switched or view.detail_title ~= name then
            view.detail_title = name
            native.ui_text(title, name)
            native.ui_tip(title, name)
        end
        native.ui_tip(back, t(chat.parent_reply and "multi_return" or "multi_parent"))
        native.ui_flag(back, chat.parent_reply and 1 or 0)
        if row.returned then
            local draft = native.ui_text(view.input)
            native.ui_text(view.input, row.returned .. (draft ~= "" and "\r\n\r\n" .. draft or ""))
            row.returned = nil
            remember(view)
        end
        view.current_model = chat.settings.model
        view.reduced = not app.settings.animate or app.settings.high_contrast or app.minimized
        local child = chat.agent.children and chat.agent.children[row]
        local enabled = delegate.enabled(chat.settings)
        local running = child or row.ticket
        local mode, matrix = delegate.effective(chat.settings, row)
        local state = M.state(row)
        local step = row.action and "   ·   " .. window.step_label(row.action) or ""
        local role = t("worker_" .. (row.role or "general"))
        local failure = row.failure and "  HTTP " .. row.failure or ""
        local model = chat.settings.model
        if not model or model == "" then model = t("not_configured") end
        local info = table.concat({ state .. failure, role, M.mode(mode) .. step, model }, "   ·   ")
        native.ui_text(meta, info)
        local details = { info, t("worker_identity", role, team.style(chat.settings)), chat.session.workspace }
        if row.usage then details[#details + 1] = t("worker_usage", row.usage.input, row.usage.output) end
        native.ui_tip(meta, table.concat(details, "\n"))
        native.ui_text(access, t("multi_access", M.mode(mode)))
        native.ui_text(trace, t("multi_step", row.steps or 0))
        native.ui_show(trace, (row.steps or 0) > 0)
        local selected = 1
        for i, key in ipairs(limits) do if row.cap == key then selected = i end end
        kit.items(limit, labels, selected)
        native.ui_enable(limit, enabled)
        native.ui_reverse(view.input, app.settings.reverse)
        native.ui_enable(view.input, enabled)
        native.ui_text(send, t(child and "multi_send" or row.fresh and "multi_start" or "multi_resume"))
        local allowed = enabled and matrix.Read ~= "deny" and not row.ticket and not (chat.agent.running and chat.agent.cancelled)
        native.ui_enable(send, allowed and not (child and child.cancelled))
        native.ui_show(stop, not not running)
        native.ui_enable(stop, running and not (child and child.cancelled) or false)
        if row.fresh then native.ui_text(intro, t("worker_hint_" .. (row.role or "general"))) end
        for i, id in ipairs(roles) do
            native.ui_show(id, row.fresh ~= nil)
            if row.fresh then
                native.ui_checked(id, team.roles[i] == (row.role or "general"))
                native.ui_enable(id, enabled and not row.ticket)
            end
        end
        native.ui_show(intro, row.fresh ~= nil)
        native.ui_show(view.transcript, not row.fresh)
        local note = not enabled and t("workers_off") or matrix.Read == "deny" and t("workers_denied")
            or row.ticket and t("workers_queued") or (row.guides or 0) > 0 and t("multi_guide", row.guides)
            or row.fresh and t("multi_new_note") or t("multi_talk")
        if switched or view.note ~= note then view.note = note view.hint(note) end
        view.active = not not child
        if switched or view.motion ~= "speaking" then motion.set(view, motion.quiet(view)) end
        render(view, row, switched)
    end

    -- Reject stale events from a previous tab, a child hidden by approval or an inactive page.
    --@param none Reads the current window and displayed row.
    --@return boolean True for the active child editor only.
    local function active()
        return view.chat and view.chat.tab.selected and view.row == view.chat.worker and not view.chat.closed
            and not view.chat.pending_approval and not pane.full and not view.row.closed
    end

    -- A role is chosen only for the unsent draft. Once queued it travels with the ticket.
    --@param event table Click from this page's role group.
    --@return nil No return value.
    --@effect Updates the draft's local read ceiling and effective permission display.
    local function choose_role(event)
        if not active() or not view.row.fresh or view.row.ticket then return end
        view.row.role = team.roles[kit.radio_index(roles)]
        pane.refresh(view.chat)
    end
    for _, id in ipairs(roles) do kit.on(id, "click", choose_role) end

    -- Keep child drafts separate even when a tab is closed or the application exits while this editor has focus.
    --@param event table Local edit change.
    --@return nil No return value.
    --@effect Mirrors pending text in memory for close guards.
    kit.on(view.input, "change", function(event)
        if active() then remember(view) end
    end)
    -- Send only to the bound thread, preserving the draft through validation and credential prompts.
    --@param event table Explicit Enter or button activation.
    --@return nil No return value.
    --@effect Routes to the host's guarded dispatch callback.
    local function submit(event)
        if not active() then return end
        local text = util.trim(util.lf(native.ui_text(view.input)))
        if text ~= "" then app.send_child(view.chat, view.row, text) end
    end
    kit.on(view.input, "submit", submit)
    kit.on(send, "click", submit)
    -- Return to the parent chat and its independent composer.
    --@param event table Back activation.
    --@return nil No return value.
    --@effect Changes focus without interrupting the child.
    kit.on(back, "click", function(event)
        if active() then pane.select(view.chat, nil) end
    end)
    -- Cancel one live assignment or its queued follow-up.
    --@param event table Stop activation.
    --@return nil No return value.
    --@effect Cancels the selected task only.
    kit.on(stop, "click", function(event)
        if active() then delegate.stop(view.chat.agent, view.row) end
    end)
    -- Apply an additional restriction without changing the parent or other children.
    --@param event table Native limit selection.
    --@return nil No return value.
    --@effect Requests revalidation and restores the effective selection if cancelled.
    kit.on(limit, "select", function(event)
        if not active() then return end
        local choice = limits[native.ui_index(limit)]
        if choice then pane.limit(view.chat, view.row, choice) end
    end)
    -- Show the live capability intersection.
    --@param event table Permission details click.
    --@return nil No return value.
    --@effect Opens the local access summary.
    kit.on(access, "click", function(event)
        if active() then M.permissions(view.chat, view.row) end
    end)
    -- Show the bounded log of operation names and outcomes.
    --@param event table Step count click.
    --@return nil No return value.
    --@effect Displays a local text-only summary.
    kit.on(trace, "click", function(event)
        if active() then native.ui_message(app.root, t("workers_trace"), view.row.trace, "info") end
    end)
    native.ui_show(page, false)
    return view
end

return M
