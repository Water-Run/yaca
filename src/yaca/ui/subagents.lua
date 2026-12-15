--[[
Author: WaterRun
Date: 2026-12-15
File: subagents.lua
Description: Settings, status and read-only history of child tasks. One right pane follows the selected chat and never acquires approval authority.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local kit = require("yaca.ui.kit")
local motion = require("yaca.ui.motion")
local tabs = require("yaca.ui.tabs")
local permission = require("yaca.agent.permission")
local delegate = require("yaca.agent.delegate")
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
    -- Save the final choice once the thumb has settled.
    --@param event table Native slider change.
    --@return nil No return value.
    --@effect Refreshes the label and replaces the pending settings timer.
    kit.on(use, "select", function(event)
        show_level()
        kit.edited(owner, apply)
    end)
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

-- Build one panel whose selection and open state are owned by individual chat tabs.
--@param app table Main application with an initialized tab strip.
--@return table Panel controller with place, refresh, open and toggle functions.
--@effect Creates one shared child viewport. Closing it never cancels the underlying jobs.
function M.panel(app)
    local pane = { page = kit.create("page", app.root, { text = t("subagents") }) }
    local root = pane.page
    local head = kit.create("label", root, { text = t("subagents"), strong = true })
    local mark = { hero = kit.create("logo", root), side = true }
    local close = kit.create("button", root, { text = t("close"), tab = 3, symbol = "close" })
    native.ui_tip(close, t("workers_toggle"))
    local list = kit.create("list", root, { row_height = 30 })
    pane.focus = list
    local meta = kit.create("label", root, { small = true, muted = true, end_ellipsis = true })
    local details = kit.create("rich", root, {})
    local stop = kit.create("button", root, { text = t("workers_stop"), danger = true })
    local settings = kit.create("button", root, { text = t("options"), flat = true })
    local selected, rendered, current
    -- Display task details without reloading or clearing the conversation's RichEdit.
    --@param event table|nil List notification, or nil for a live update.
    --@return nil No return value.
    --@effect Updates text only when it changed, preserving the reading position for the same child.
    local function inspect(event)
        if not current then return end
        local records = current.session.workers or {}
        if event then current.child_index = native.ui_index(list) end
        local row = records[current.child_index or #records]
        local running = row and current.agent.children and current.agent.children[row]
        local caption = row and t("workers_meta", t("workers_" .. row.state),
            permission.labels[index(permission.order, row.mode)], row.steps) or t("workers_none")
        native.ui_text(meta, caption)
        native.ui_tip(meta, caption)
        native.ui_enable(stop, running ~= nil and running ~= false)
        local content = row and table.concat({ t("workers_task"), row.task, "",
            t("workers_answer"), row.preview or row.answer, "", t("workers_trace"), row.trace .. (row.action or "") }, "\n")
            or t(delegate.enabled(app.settings) and "workers_note" or "workers_off")
        if row == selected and rendered == content then return end
        native.ui_reading(details, true)
        native.ui_rich_truncate(details, 0)
        native.ui_rich_append(details, content, {})
        if selected == row then native.ui_reading(details, false) else native.ui_reading(details, false, 0) end
        selected, rendered = row, content
    end
    -- Update visible tasks and the current running count in the right pane.
    --@param chat table Source conversation controller.
    --@return nil No return value.
    --@effect Invalidates only the visible panel and its status indicator.
    function pane.refresh(chat)
        if not chat or chat.closed or chat ~= current then return end
        local records, labels, colors = chat.session.workers or {}, {}, {}
        local lines = math.max(2, math.min(5, #records))
        if pane.lines ~= lines then
            pane.lines = lines
            if pane.layout then pane.layout() end
        end
        local count = 0
        for i, row in ipairs(records) do
            local busy = row.state == "running" or row.state == "wait"
            if busy then count = count + 1 end
            labels[i] = i .. "  " .. row.title .. "   ·   " .. t("workers_" .. row.state)
            colors[i] = row.state == "wait" and 2 or row.state == "running" and 4 or row.state == "error" and 3 or 0
        end
        chat.child_index = math.max(1, math.min(#records, chat.child_index or #records))
        kit.items(list, labels, chat.child_index, colors)
        native.ui_text(head, t("subagents") .. "   " .. count .. " / " .. app.settings.sub_limit)
        if not mark.shown then motion.stop(mark) return end
        mark.active = count > 0
        mark.reduced = not app.settings.animate or app.settings.high_contrast
        motion.set(mark, motion.quiet(mark))
        inspect()
    end
    -- Fit the list, transcript and stop action to the available panel height.
    --@param w integer Logical pane width.
    --@param h integer Logical pane height.
    --@return nil No return value.
    --@effect Resizes native child controls in one sibling transaction.
    local function arrange(w, h)
        local rows = math.min((pane.lines or 2) * 30 + 4, math.max(64, (h - 132) // 3))
        kit.place(mark.hero, 9, 5, 38, 38)
        kit.place(head, 53, 15, w - 99, 24)
        kit.place(close, w - 40, 7, 32, 32)
        kit.place(list, 10, 50, w - 20, rows)
        kit.place(meta, 12, rows + 58, w - 24, 23)
        kit.place(details, 10, rows + 86, w - 20, math.max(16, h - rows - 140))
        kit.place(settings, 10, h - 42, 83, 32)
        kit.place(stop, w - 153, h - 42, 143, 32)
    end
    kit.reflow(root, arrange)
    -- Adapt the reserved list height to the number of tasks without rebuilding the pane.
    --@param none Uses the current viewport dimensions and row count.
    --@return nil No return value.
    --@effect Resizes the list and its read-only detail surface.
    function pane.layout()
        local width, height = native.ui_size(root)
        local dpi = kit.px(96)
        if width > 0 then native.ui_layout(root, arrange, width * 96 // dpi, height * 96 // dpi) end
    end
    -- Anchor to the right. A very narrow window switches between the two surfaces.
    --@param chat table|nil Active conversation or nil while an unrelated page is open.
    --@param width integer Logical frame width.
    --@param top integer Tab strip height.
    --@param height integer Logical client height below the strip.
    --@return integer Reserved width, including the whole body on small displays.
    --@effect Restores per-tab visibility and suspends the inactive mark.
    function pane.place(chat, width, top, height)
        local blocked = chat and chat.pending_approval and width < 780
        if blocked then chat.children_open = false end
        local visible = chat and chat.children_open or false
        if app.tabs.children then
            local target = chat or app.last
            local tip = not target and t("workers_no_chat") or blocked and t("workers_approval")
                or not chat and t("workers_return", target.tab.title) or t("workers_toggle")
            tabs.action(app.tabs, app.tabs.children, "agents", visible, target ~= nil and not blocked, tip)
        end
        if current ~= chat or not visible then
            motion.stop(mark)
            mark.shown, current, selected, rendered = false, nil, nil, nil
        end
        native.ui_show(root, visible)
        local full = visible and width < 780
        if full and not pane.full then native.ui_focus(list) end
        pane.full = full
        if not visible then return 0 end
        local span = width < 780 and width or math.min(370, math.max(256, width // 4))
        kit.place(root, width - span, top, span, height)
        current, mark.shown = chat, not app.minimized
        pane.refresh(chat)
        return span
    end
    -- Select the requested chat's records and focus the task list.
    --@param chat table Live conversation.
    --@return nil No return value.
    --@effect Reflows the application and focuses the panel.
    function pane.open(chat)
        chat.children_open = true
        app.reflow()
        native.ui_focus(list)
    end
    -- Toggle the active right panel without losing the chat's editor contents or selection.
    --@param chat table|nil Current conversation or nil when opening from another document.
    --@return nil No return value.
    --@effect Returns to the last open chat from a utility tab, giving compact approvals priority.
    function pane.toggle(chat)
        local target = chat or app.last
        if not target or target.closed then return end
        if not chat then tabs.select(target.tab) end
        if target.pending_approval and native.ui_size(app.root) < kit.px(780) then return end
        if not chat or not target.children_open then pane.open(target) return end
        target.children_open = false
        app.reflow()
        native.ui_focus(target.window.input)
    end
    kit.on(list, "select", inspect)
    -- Return to the editor without cancelling work.
    --@param event table Panel close click.
    --@return nil No return value.
    --@effect Collapses the currently visible panel.
    kit.on(close, "click", function(event) pane.toggle(current) end)
    -- Stop just the selected child of this conversation.
    --@param event table Local stop click.
    --@return nil No return value.
    --@effect Cancels the child's network, approval or process hook.
    kit.on(stop, "click", function(event)
        if current and selected then delegate.stop(current.agent, selected) end
    end)
    -- Open the independent subagent preferences page.
    --@param event table Settings click.
    --@return nil No return value.
    --@effect Activates the global property sheet.
    kit.on(settings, "click", function(event) app.menu(require("yaca.ui.window").MENU.subagents) end)
    native.ui_show(root, false)
    return pane
end

return M
