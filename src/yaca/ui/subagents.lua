--[[
Author: WaterRun
Date: 2026-12-15
File: subagents.lua
Description: Subagent policy controls and an agent switcher bound to the active conversation. The primary chat retains approval authority.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local kit = require("yaca.ui.kit")
local motion = require("yaca.ui.motion")
local tabs = require("yaca.ui.tabs")
local permission = require("yaca.agent.permission")
local delegate = require("yaca.agent.delegate")
local sessions = require("yaca.sessions")
local agent_chat = require("yaca.ui.agent_chat")
local util = require("yaca.util")
local i18n = require("yaca.i18n")
local t = i18n.t
local M = {}
local policies = { "auto", "inherit", "fixed" }

-- Locate a stored preference in a fixed native chooser.
--@param values table Ordered configuration values.
--@param selected string Preference to locate.
--@return integer Selection index with a first-item fallback.
local function index(values, selected)
    for i, key in ipairs(values) do if key == selected then return i end end
    return 1
end

-- Build the dedicated settings page with a launch-time master switch and live restrictions.
--@param owner table Property section descriptor.
--@param app table Application frame.
--@param saved function Callback after a successful configuration write.
--@return nil No return value.
--@effect Stores choices, updates active child policies and links to the current conversation history.
function M.show(owner, app, saved)
    local s = app.settings
    local form = kit.form(owner, { text = t("subagents"), resize = true, min_width = 440, min_height = 300 })
    local enabled = kit.create("check", form, { text = t("workers_enabled") })
    native.ui_tip(enabled, t("workers_note") .. "\r\n" .. t("workers_roles"))
    local number = kit.create("label", form, { text = t("workers_limit") })
    local limit = kit.create("edit", form, { text = tostring(s.sub_limit) })
    kit.number(form, limit, "sub_limit", t("workers_limit"), 3)
    local use_label = kit.create("label", form, { text = t("workers_use") })
    local use = kit.create("slider", form, { min = 0, max = 4, step = 1, tick = 1, value = s.sub_use, default = 2 })
    local level = kit.create("label", form, { strong = true, right = true })
    local labels = {}
    for i = 0, 4 do labels[i + 1] = t("workers_use_" .. i) end
    native.ui_tip(use, table.concat(labels, "  ·  "))
    -- Show each discrete position immediately, including keyboard movement and double-click reset.
    --@param none Reads the trackbar's zero-based position.
    --@return nil No return value.
    --@effect Updates the current localized level and ordinal without writing the profile.
    local function show_level()
        local position = native.ui_index(use) + 1
        native.ui_text(level, labels[position] .. "    " .. position .. " / " .. #labels)
    end
    local note = kit.create("label", form, { text = t("workers_note"), muted = true, small = true })
    local policy = kit.create("combo", form)
    local modes = kit.create("combo", form)
    local mode_label = kit.create("label", form, { text = t("workers_mode") })
    kit.items(policy, { t("workers_auto"), t("workers_inherit"), t("workers_fixed") }, index(policies, s.sub_policy))
    kit.items(modes, permission.labels, index(permission.order, s.sub_mode))
    local guard = kit.create("label", form, { text = t("workers_guard"), muted = true, small = true })
    local feedback = kit.create("label", form, { small = true, muted = true })
    local history = kit.create("button", form, { text = t("workers_open"), symbol = "next" })
    local restart = kit.create("button", form, { text = t("restart") })
    -- Use the existing restart preflight to protect work in both parent and child agents.
    --@param event table Explicit restart click.
    --@return nil No return value.
    --@effect Invokes the ordinary application restart confirmation.
    kit.on(restart, "click", function(event) app.menu(require("yaca.ui.window").MENU.restart) end)
    -- Keep the history command bound to the same chat as the strip, even after a background close.
    --@param none Reads the most recently visited open chat.
    --@return nil No return value.
    --@effect Updates only the history button without resetting pending settings edits.
    function owner.refresh_history()
        local target = app.last
        native.ui_enable(history, target ~= nil and not target.closed)
        native.ui_tip(history, target and t("workers_return", target.tab.title) or t("workers_no_chat"))
    end
    -- Keep the launch-time value visible until an actual restart.
    --@param event table|nil Property activation.
    --@return nil No return value.
    --@effect Refreshes pending markers, mode availability and history access.
    local function refresh(event)
        local pending = delegate.enabled(s) ~= s.subagents
        native.ui_show(restart, pending)
        native.ui_checked(enabled, s.subagents)
        native.ui_text(enabled, t("workers_enabled") .. (pending and " *" or ""))
        native.ui_index(use, s.sub_use)
        show_level()
        native.ui_enable(modes, s.sub_policy == "fixed")
        owner.refresh_history()
        native.ui_text(feedback, t(pending and "restart_saved" or "workers_policy_note"))
    end
    -- Apply the bounded count and permissions without changing the current process's master switch.
    --@param event table|nil Native selection or debounced edit.
    --@return nil No return value.
    --@effect Writes settings and revalidates child operations after publication.
    local function apply(event)
        local count = config.number("sub_limit", native.ui_text(limit))
        if not count then owner.invalid = true native.ui_text(feedback, t("invalid_value", t("workers_limit"), 1, 5)) return end
        local ok, err = config.change(s, { subagents = native.ui_checked(enabled), sub_limit = count,
            sub_use = native.ui_index(use), sub_policy = policies[native.ui_index(policy)],
            sub_mode = permission.order[native.ui_index(modes)] })
        owner.invalid = not ok
        refresh()
        if ok then saved() else native.ui_text(feedback, tostring(err)) end
    end
    -- Avoid a write for each partial keystroke.
    --@param event table Edit notification.
    --@return nil No return value.
    --@effect Schedules the limit validation.
    kit.on(limit, "change", function(event) kit.edited(owner, apply) end)
    kit.on(enabled, "click", apply)
    kit.track(owner, use, "select", show_level, apply)
    for _, id in ipairs({ policy, modes }) do kit.on(id, "select", apply) end
    -- Keep the history accessible after a restart with delegation disabled.
    --@param event table Explicit history click.
    --@return nil No return value.
    --@effect Restores the most recent live chat and opens its records.
    kit.on(history, "click", function(event)
        app.tabs.workers.toggle(nil)
    end)
    -- Place two compact groups with a fixed cap on field widths.
    --@param w integer Client width.
    --@param h integer Client height.
    --@return nil No return value.
    --@effect Positions controls without requiring a wide screen or hiding the active policy.
    kit.reflow(form, function(w, h)
        local span, right = kit.pair(w, i18n.language == "zh" and 330 or 351)
        local first_h = right and 225 or 207
        local x, y, space = kit.group(form, 1, t("subagents"), 12, 6, span, first_h)
        kit.place(enabled, x, y, space, 26)
        kit.place(number, x, y + 38, 135, 24)
        kit.place(limit, x + 138, y + 32, 141, 30)
        kit.place(use_label, x, y + 69, 96, 23)
        kit.place(level, x + 98, y + 69, space - 98, 23)
        kit.place(use, x, y + 93, space, 32)
        kit.place(note, x, y + 132, space, first_h - 157)
        local second_top, second_h = right and 6 or first_h + 15, right and first_h or 168
        x, y, space = kit.group(form, 2, t("workers_permission"), right or 12, second_top, span, second_h)
        kit.place(policy, x, y, space, 172)
        kit.place(mode_label, x, y + 43, 116, 23)
        kit.place(modes, x + 120, y + 36, space - 120, 180)
        kit.place(guard, x, y + 78, space, second_h - 103)
        local top = second_top + second_h + 11
        local actions = w < 641 and 42 or 0
        kit.place(feedback, 24, top + 3, w - (actions == 0 and 372 or 48), 38)
        kit.place(restart, w - 340, top + actions, 150, 32)
        kit.place(history, w - 184, top + actions, 160, 32)
        native.ui_extent(form, top + actions + 47)
    end)
    kit.on(form, "reload", refresh)
    refresh()
    kit.show_modal(form, owner)
end

-- Build a process-wide switcher. Each tab owns its selection, history and independent drafts.
--@param app table Main desktop controller.
--@return table Switcher and central child editor.
--@effect Creates a right-hand list and a shared center page. Only the primary page hosts approvals.
function M.panel(app)
    local pane = { page = kit.create("page", app.root, { text = t("multi_panel"), rail = true }) }
    local root, serial = pane.page, 0
    local head = kit.create("label", root, { text = t("multi_panel"), strong = true, end_ellipsis = true })
    local count = kit.create("label", root, { muted = true, small = true })
    local mark = { hero = kit.create("logo", root), side = true }
    local close = kit.create("button", root, { text = t("close"), tab = 3, symbol = "close", tip = t("workers_toggle") })
    local list = kit.create("list", root, { row_height = 53, agents = true })
    local empty = kit.create("label", root, { muted = true, center = true })
    local create = kit.create("button", root, { text = t("multi_new"), symbol = "plus", primary = true })
    native.ui_tip(create, t("workers_roles"))
    local history = kit.create("button", root, { text = t("workers_history"), flat = true })
    local settings = kit.create("button", root, { text = t("options"), flat = true, symbol = "settings" })
    pane.focus = list
    local current, bindings, displayed, archive = nil, {}, nil, false

    -- Persist a UI-only choice through the parent checkpoint, rolling it back on a rejected idle save.
    --@param chat table Owning chat.
    --@param row table Verified child.
    --@param key string UI preference field.
    --@param value any New local preference.
    --@return boolean True if saved or queued for the running parent's next checkpoint.
    --@effect Writes only the owning conversation when it is idle.
    local function update(chat, row, key, value)
        local previous = row[key]
        row[key] = value
        if row.fresh then return true end
        if chat.agent.running then chat.worker_changed = true return true end
        local ok, err = sessions.save(app.settings.data_dir, chat.session)
        if not ok then
            row[key] = previous
            native.ui_message(app.root, t("multi_panel"), tostring(err), "error")
            return false
        end
        return true
    end

    -- Flush changes made during a running checkpoint once its owner is idle.
    --@param chat table Owning conversation.
    --@return nil No return value.
    --@effect Serializes the final archive and access flags without racing a background save.
    function pane.commit(chat)
        if not chat.worker_changed or chat.agent.save_failed then return end
        local ok, err = sessions.save(app.settings.data_dir, chat.session)
        if ok then chat.worker_changed = nil
        else native.ui_message(app.root, t("multi_panel"), tostring(err), "error") end
    end

    -- Change only the selected agent's additional ceiling. The parent and live global policy always win.
    --@param chat table Primary chat.
    --@param row table Child whose access is being adjusted.
    --@param choice string One of inherit, standard, readonly or user.
    --@return nil No return value.
    --@effect Confirms wider access, persists the restriction and invalidates pending grants.
    function pane.limit(chat, row, choice)
        if chat ~= current or row ~= chat.worker or not delegate.enabled(chat.settings) then return end
        local cap = choice ~= "inherit" and choice or nil
        if row.cap == cap then return end
        local _, before = delegate.effective(chat.settings, row)
        local _, after = delegate.access(chat.settings, row.requested, cap, row.role)
        for _, axis in ipairs(permission.axes) do
            if index(permission.choices, after[axis]) < index(permission.choices, before[axis]) then
                if native.ui_message(app.root, t("workers_permission"), t("multi_elevate"), "yesno") ~= "yes" then
                    pane.refresh(chat)
                    return
                end
                break
            end
        end
        if current ~= chat or chat.worker ~= row or row.closed then return end
        if update(chat, row, "cap", cap) then delegate.revise(chat.agent) end
        app.worker_menu()
        pane.refresh(chat)
    end

    -- Activate a destination without changing tabs. In a narrow frame, selecting a row dismisses the picker.
    --@param chat table Current parent conversation.
    --@param row table|nil Child destination or nil for the primary editor.
    --@return nil No return value.
    --@effect Changes the displayed page, preserving both drafts and the selected tab's navigation.
    function pane.select(chat, row)
        if not chat or chat.closed or app.tabs.active ~= chat.tab then return end
        if row and (row.closed or not delegate.owns(chat.agent, row)) then return end
        if row and chat.pending_approval then
            pane.refresh(chat)
            native.ui_message(app.root, t("multi_panel"), t("multi_denied"), "info")
            return
        end
        if row and not pane.editor then
            if native.ui_available() < 42 then
                native.ui_message(app.root, t("multi_panel"), t("tab_limit"), "info")
                pane.refresh(chat)
                return
            end
            pane.editor = agent_chat.create(app, pane)
        end
        if pane.full then chat.children_open = false end
        chat.worker, chat.archive = row, false
        if not row then chat.parent_reply = nil end
        app.reflow()
        app.worker_menu()
        native.ui_focus(row and pane.editor.input or chat.window.input)
    end

    -- Close exactly one list entry. Completed records stay in XML and are available from History.
    --@param chat table Owner captured before entering the confirmation dialog.
    --@param row table Child captured by stable binding identity.
    --@return nil No return value.
    --@effect Stops only the confirmed child, then falls back to the primary conversation when needed.
    function pane.dismiss(chat, row)
        if not chat or current ~= chat or not row or row.closed or not delegate.owns(chat.agent, row) then return end
        local child = chat.agent.children and chat.agent.children[row]
        local ticket = row.ticket
        if child or ticket then
            if native.ui_message(app.root, t("multi_close"), t("multi_confirm", row.title), "yesno") ~= "yes" then return end
        elseif row.fresh and row.draft then
            if native.ui_message(app.root, t("multi_new"), t("multi_ask_draft"), "yesno") ~= "yes" then return end
        end
        if current ~= chat or chat.closed or row.closed then return end
        local live = chat.agent.children and chat.agent.children[row]
        if (live and live ~= child) or (row.ticket and row.ticket ~= ticket) then return end
        if live or row.ticket then delegate.stop(chat.agent, row) end
        if row.fresh then chat.fresh = nil
        elseif not update(chat, row, "closed", true) then return end
        if chat.worker == row then pane.select(chat, nil) else pane.refresh(chat) end
    end

    -- Rebuild row bindings only when membership changes. The serial also guards delayed mouse releases.
    --@param chat table Current primary controller.
    --@return boolean True when the list has no subagents to show.
    --@effect Updates only row titles, status, selection and running counts.
    local function rows(chat)
        local records = chat.session.workers or {}
        local visible = {}
        if chat.archive then
            for i = #records, 1, -1 do
                if records[i].closed then visible[#visible + 1] = records[i] end
            end
        else
            visible[1] = chat
            if chat.fresh and chat.fresh.fresh then visible[#visible + 1] = chat.fresh end
            for i = #records, 1, -1 do
                if not records[i].closed then visible[#visible + 1] = records[i] end
            end
        end
        local labels, flags, bind, selected = {}, {}, {}, 0
        for i, row in ipairs(visible) do
            if not row.binding then serial = serial + 1 row.binding = serial end
            local main = row == chat
            local busy = main and chat.agent.running or row.state == "running"
            local approval = main and chat.pending_approval or row.state == "wait"
            local signal = approval and 2 or busy and 4 or row.state == "error" and 3 or row.state == "done" and 1 or 0
            local mode = main and chat.settings.permission or delegate.effective(chat.settings, row)
            local state = main and (approval and t("workers_wait") or busy and t("workers_running") or t("multi_idle"))
                or agent_chat.state(row)
            if main and chat.parent_reply and not approval then signal, state = 1, t("multi_unread") end
            local label = main and t("multi_parent") or row.number and (row.number .. "   " .. row.title) or row.title
            if not main and row.number and row.role and row.role ~= "general" then
                label = row.number .. "   " .. t("worker_" .. row.role) .. "  ·  " .. row.title
            end
            local line = state .. "   ·   " .. agent_chat.mode(mode)
            if main then line = line .. "   ·   " .. chat.settings.model
            elseif not row.fresh then line = line .. "   ·   " .. t("multi_step", row.steps) end
            labels[i] = util.truncate(label:gsub("%c", " "), 150) .. "\t" .. line
            flags[i] = row.binding * 16 + signal + (not main and not chat.archive and 8 or 0)
            bind[row.binding] = row
            if row == (displayed or chat) then selected = i end
        end
        bindings, archive = bind, chat.archive or false
        kit.items(list, labels, selected, flags)
        local vacant = #visible == (archive and 0 or 1)
        native.ui_text(empty, t(archive and "multi_blank" or delegate.enabled(chat.settings) and "multi_intro" or "workers_off"))
        native.ui_show(empty, vacant)
        native.ui_show(list, #visible > 0)
        native.ui_text(history, t(archive and "multi_open" or "workers_history"))
        native.ui_text(head, t(archive and "multi_archive" or "multi_panel"))
        native.ui_enable(create, delegate.enabled(chat.settings) and not chat.pending_approval)
        local total = delegate.active()
        native.ui_text(count, t("multi_running", total, app.settings.sub_limit))
        mark.active = total > 0
        mark.reduced = not app.settings.animate or app.settings.high_contrast
        if mark.shown then motion.set(mark, motion.quiet(mark)) else motion.stop(mark) end
        return vacant
    end

    local width, height, idle
    -- Preserve a stable header and footer when the active list grows or collapses.
    --@param w integer Logical pane width.
    --@param h integer Logical pane height.
    --@return nil No return value.
    --@effect Positions the scrollable rows and keeps the two navigation actions visible.
    local function arrange(w, h)
        width, height = w, h
        native.ui_frame(root, 0, kit.px(h - 49))
        kit.place(mark.hero, 10, 8, 39, 39)
        kit.place(head, 56, 6, w - 104, 23)
        kit.place(count, 56, 29, w - 104, 20)
        kit.place(close, w - 40, 10, 32, 32)
        kit.place(create, 11, 57, w - 22, 32)
        kit.place(list, 7, 99, w - 14, idle and 54 or math.max(53, h - 150))
        kit.place(empty, 17, 166, w - 34, math.max(1, math.min(72, h - 219)))
        kit.place(history, 8, h - 41, (w - 20) // 2, 32)
        kit.place(settings, w // 2, h - 41, w // 2 - 8, 32)
    end
    kit.reflow(root, arrange)

    -- Update the bound destination on an action boundary. Hidden agents never take focus.
    --@param chat table Source parent.
    --@return nil No return value.
    --@effect Reconciles the active page and shared limit label without selecting any new agent.
    function pane.refresh(chat)
        if not current or app.quitting or current.closed then return end
        if chat ~= current then
            if current.children_open then
                local total = delegate.active()
                native.ui_text(count, t("multi_running", total, app.settings.sub_limit))
                mark.active = total > 0
                if mark.shown then motion.set(mark, motion.quiet(mark)) end
            end
            return
        end
        if chat.fresh and not chat.fresh.fresh then chat.fresh = nil end
        if displayed then pane.editor.bind(chat, displayed) end
        if chat.children_open then
            local vacant = rows(chat)
            if vacant ~= idle and width then
                idle = vacant
                native.ui_layout(root, arrange, width, height)
            end
        end
    end

    -- Place the right-hand picker. Pending approvals always reveal the issuing primary view.
    --@param chat table|nil Active chat or nil on a utility page.
    --@param w integer Frame width in logical pixels.
    --@param top integer Tab strip height.
    --@param h integer Remaining logical height.
    --@return integer Reserved width for the list, full width in compact selection mode.
    --@effect Restores per-chat visibility and keeps an active agent visible after the picker closes.
    function pane.place(chat, w, top, h)
        local blocked = chat and chat.pending_approval and w < 780
        if blocked then chat.children_open = false end
        local visible = chat and chat.children_open or false
        if app.tabs.children then
            local target = chat or app.last
            local tip = not target and t("workers_no_chat") or blocked and t("workers_approval")
                or not chat and t("workers_return", target.tab.title) or t("workers_toggle")
            tabs.action(app.tabs, app.tabs.children, "agents", visible, target ~= nil and not blocked, tip)
        end
        local full = visible and w < 780
        local row = chat and not chat.pending_approval and chat.worker or nil
        if row and (row.closed or not delegate.owns(chat.agent, row)) then chat.worker, row = nil, nil end
        if displayed and displayed ~= row then pane.editor.release() end
        current, displayed = chat, row
        pane.showing = row ~= nil
        mark.shown = visible and not app.minimized
        if not mark.shown then motion.stop(mark) end
        native.ui_show(root, visible)
        if full and not pane.full then native.ui_focus(list) end
        pane.full = full
        local span = visible and (full and w or math.min(348, math.max(259, w // 4))) or 0
        if visible then kit.place(root, w - span, top, span, h) end
        if chat then pane.refresh(chat) end
        if pane.editor then native.ui_show(pane.editor.page, pane.showing and not full) end
        return span
    end

    -- Reveal the requested conversation's selection and keyboard navigation.
    --@param chat table Open primary conversation controller.
    --@return nil No return value.
    --@effect Reflows the application and focuses the switcher.
    function pane.open(chat)
        chat.children_open = true
        app.reflow()
        native.ui_focus(list)
    end

    -- Toggle the switcher and return focus to the correct draft.
    --@param chat table|nil Current conversation or nil to return from a utility tab.
    --@return nil No return value.
    --@effect Selects the most recently visited open chat from outside the conversation area.
    function pane.toggle(chat)
        local target = chat or app.last
        if not target or target.closed then return end
        if not chat then tabs.select(target.tab) end
        if target.pending_approval and native.ui_size(app.root) < kit.px(780) then return end
        if not chat or not target.children_open then pane.open(target) return end
        target.children_open = false
        app.reflow()
        native.ui_focus(displayed and pane.editor.input or target.window.input)
    end

    -- Resolve the exact row the control displayed at activation, never a newly sorted numeric index.
    --@param event table Selection carrying the stable agent identity.
    --@return nil No return value.
    --@effect Reopens an archived entry only on explicit selection and switches the center page.
    kit.on(list, "select", function(event)
        local chat, row = current, bindings[event.number]
        if not chat or not chat.children_open or not row then return end
        if row == chat then pane.select(chat, nil) return end
        if not delegate.owns(chat.agent, row) or archive ~= (row.closed == true) then return end
        if chat.pending_approval then pane.select(chat, row) return end
        if row.closed and not update(chat, row, "closed", nil) then return end
        pane.select(chat, row)
    end)
    -- Close a single row without activating or stopping its siblings.
    --@param event table Close glyph or Delete key carrying the originating row identity.
    --@return nil No return value.
    --@effect Runs confirmation before cancellation or archiving.
    kit.on(list, "agent_close", function(event)
        local row = bindings[event.number]
        if current and current.children_open and row and row ~= current then pane.dismiss(current, row) end
    end)
    -- Open a local assignment draft. A model is contacted only after explicit submission.
    --@param event table New subagent button.
    --@return nil No return value.
    --@effect Keeps one unsent assignment per primary conversation.
    kit.on(create, "click", function(event)
        if not current or current.pending_approval or not delegate.enabled(current.settings) then return end
        current.fresh = current.fresh or { fresh = current.agent, title = t("multi_new"), requested = "inherit" }
        pane.select(current, current.fresh)
    end)
    -- Switch between archived entries and the list of available destinations.
    --@param event table History click.
    --@return nil No return value.
    --@effect Changes the list without reopening a task or affecting its draft.
    kit.on(history, "click", function(event)
        if not current then return end
        current.archive = not current.archive
        pane.refresh(current)
        native.ui_focus(list)
    end)
    -- Hide the switcher while keeping the current conversation visible.
    --@param event table Panel close button.
    --@return nil No return value.
    --@effect Returns to the active input.
    kit.on(close, "click", function(event) if current then pane.toggle(current) end end)
    -- Open the independent global subagent preferences.
    --@param event table Settings button.
    --@return nil No return value.
    --@effect Selects the dedicated property page.
    kit.on(settings, "click", function(event) app.menu(require("yaca.ui.window").MENU.subagents) end)
    native.ui_show(root, false)
    return pane
end

return M
