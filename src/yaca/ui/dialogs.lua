--[[
Author: WaterRun
Date: 2026-12-12
File: dialogs.lua
Description: The application's dialogs: model and connection settings with a live connection test, the tool approval prompt, the searchable conversation picker and a shortcut guide.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local i18n = require("yaca.i18n")
local http = require("yaca.http")
local probe = require("yaca.probe")
local catalog = require("yaca.providers.catalog")
local motion = require("yaca.ui.motion")
local config = require("yaca.config")
local appearance = require("yaca.ui.appearance")
local permission = require("yaca.agent.permission")
local prompt = require("yaca.agent.prompt")
local navigation = require("yaca.ui.navigation")
local sessions = require("yaca.sessions")
local util = require("yaca.util")

local t = i18n.t
local updates = require("yaca.updates")
local M = {}

local PROTOCOLS = { "openai", "anthropic" }
local PROTOCOL_LABELS = { "OpenAI Chat Completions", "Anthropic Messages" }
local LANGUAGES = { "auto", "zh", "en" }

-- Find the 1-based position of a value in a list.
--@param list table Array of values.
--@param value any Value to find.
--@return integer Position, or 1 when absent.
local function index_of(list, value)
    for index, item in ipairs(list) do
        if item == value then return index end
    end
    return 1
end

-- Add a positioned child to a dialog.
--@param dialog integer Dialog id.
--@param kind string Native child type.
--@param options table Native text, role and appearance options.
--@param x integer Left edge in 96-DPI units.
--@param y integer Top edge in 96-DPI units.
--@param width integer Width in 96-DPI units.
--@param height integer Height including the open drop-down list for combo boxes.
--@return integer Child control id.
--@effect Creates and positions a child.
local function child(dialog, kind, options, x, y, width, height)
    local id = kit.create(kind, dialog, options)
    kit.place(id, x, y, width, height)
    return id
end

-- Edit a connection in an independent document and apply complete fields as they change.
--@param owner table Connection editor tab.
--@param settings table Stable row object, shared with the connection list.
--@param on_saved function Publishes this validated connection and returns success or an error.
--@param navigate function Opens the connection list.
--@return integer Embedded form id.
--@effect Validates edits and allows a separate, explicit network test.
function M.settings(owner, settings, on_saved, navigate)
    local dialog = kit.form(owner, { text = t("settings_title"), width = 776, height = 488 })
    native.ui_frame(dialog, 0, kit.px(432))
    local cancel_probe, busy
    local provider = catalog.index(settings)
    local titles, icons, cache = {}, {}, {}
    child(dialog, "label", { text = t("provider"), strong = true }, 18, 17, 142, 24)
    local choices = child(dialog, "list", { row_height = 33 }, 10, 48, 146, 370)
    for i, item in ipairs(catalog.rows) do titles[i], icons[i] = item.title, 200 + i end
    titles[catalog.custom], icons[catalog.custom] = t("custom_service"), 0
    native.ui_items(choices, titles, provider, icons)
    -- Place a field to the right of the service list.
    --@param parent integer Form handle.
    --@param kind string Native field class.
    --@param options table Label and display attributes.
    --@param x integer Horizontal position relative to the settings pane.
    --@param y integer Top of the field.
    --@param width integer Field width.
    --@param height integer Field or drop-down height.
    --@return integer Native control handle.
    --@effect Creates one child with the shared form inset.
    local function place_field(parent, kind, options, x, y, width, height)
        return child(parent, kind, options, x + 152, y, width, height)
    end
    place_field(dialog, "label", { text = t("model_group"), heading = true }, 24, 12, 500, 29)
    -- Place one fixed-width label alongside its input.
    --@param key string Translation key.
    --@param y integer Top of the corresponding input.
    --@return nil No return value.
    --@effect Creates a label in the current dialog.
    local function caption(key, y)
        place_field(dialog, "label", { text = t(key) }, 24, y + 5, 124, 22)
    end
    caption("protocol", 50)
    local protocol = place_field(dialog, "combo", {}, 150, 48, 450, 160)
    native.ui_items(protocol, PROTOCOL_LABELS, index_of(PROTOCOLS, settings.protocol))
    caption("endpoint", 88)
    local endpoint = place_field(dialog, "edit", { text = settings.endpoint }, 150, 88, 450, 30)
    local hint = place_field(dialog, "label", { muted = true, small = true }, 150, 121, 450, 20)
    caption("model_name", 145)
    local name = place_field(dialog, "edit", { text = settings.model }, 150, 145, 450, 30)
    caption("api_key", 184)
    local key = place_field(dialog, "edit", { text = settings.api_key, password = true }, 150, 184, 360, 30)
    local show_key = place_field(dialog, "check", { text = t("show_key") }, 523, 184, 77, 30)
    place_field(dialog, "label", { text = t("key_hint_private"), muted = true, small = true }, 24, 219, 576, 22)
    place_field(dialog, "label", { text = t("limits_group"), heading = true }, 24, 246, 576, 28)
    local numeric = {}
    local fields = {
        { "context_window", "context_window", 24, 164 },
        { "max_tokens", "max_output", 206, 202 },
        { "timeout", "timeout", 426, 174 },
    }
    for _, field in ipairs(fields) do
        local option, label, x, width = table.unpack(field)
        place_field(dialog, "label", { text = t(label) }, x, 282, width, 21)
        numeric[option] = place_field(dialog, "edit", { text = tostring(settings[option]) }, x, 305, width, 30)
    end
    place_field(dialog, "label", { text = t("proxy") }, 24, 351, 157, 24)
    local proxy = place_field(dialog, "edit", { text = settings.proxy }, 182, 342, 418, 30)
    local result = place_field(dialog, "label", { muted = true }, 24, 378, 576, 55)
    local test = place_field(dialog, "button", { text = t("test"), symbol = "light" }, 24, 442, 204, 34)
    local list = place_field(dialog, "button", { text = t("connections"), symbol = "next" }, 404, 442, 196, 34)
    local authority, blocked_key
    -- Track the origin separately from its path so correcting a missing API suffix keeps the key.
    --@param url string Editable endpoint.
    --@return string|nil Normalized service identity.
    local function origin(url)
        local address = http.parse_url(util.trim(url))
        if address then return address.scheme .. "://" .. address.host:lower() .. ":" .. address.port end
    end
    authority = origin(settings.endpoint)
    -- Keep the password masked unless the user explicitly reveals it.
    --@param event table Check box click.
    --@return nil No return value.
    --@effect Changes only the edit control's mask.
    kit.on(show_key, "click", function(event) native.ui_password(key, not native.ui_checked(show_key)) end)
    -- Validate the entire connection before it can replace the last working profile.
    --@param none Reads this editor only.
    --@return table|nil A complete record, or nil if incomplete.
    --@return string|nil Failure reason.
    --@effect Clears an existing password if the edited origin has changed.
    local function collect()
        local selected = PROTOCOLS[native.ui_index(protocol)]
        local candidate = { protocol = selected, endpoint = catalog.resolve(native.ui_text(endpoint), selected),
            model = util.trim(native.ui_text(name)), api_key = util.trim(native.ui_text(key)), proxy = util.trim(native.ui_text(proxy)) }
        local host = origin(candidate.endpoint)
        if not host then return nil, t("bad_address") end
        if authority and host ~= authority and candidate.api_key ~= "" then
            blocked_key = true
            native.ui_text(key, "")
            candidate.api_key = ""
        end
        authority = host
        if candidate.api_key ~= "" then blocked_key = false end
        if blocked_key then return nil, t("new_key") end
        local issue = config.missing(candidate)
        if issue then return nil, t(issue) end
        for _, column in ipairs(fields) do
            local option, label = column[1], column[2]
            local value = config.number(option, native.ui_text(numeric[option]))
            if not value then return nil, t("invalid_value", t(label), table.unpack(config.LIMITS[option])) end
            candidate[option] = value
        end
        if candidate.proxy ~= "" and not http.parse_proxy(candidate.proxy) then return nil, t("invalid_proxy") end
        return candidate
    end
    -- Update the editor after validation or a completed probe.
    --@param state table Test status or neutral state.
    --@param diagnostic string|nil Reason this edit is not yet active.
    --@return nil No return value.
    --@effect Refreshes the status and enables the appropriate controls.
    local function display(state, diagnostic)
        busy = state.flag == 4
        for _, control in ipairs({ choices, protocol, endpoint, name, key, show_key, proxy }) do
            native.ui_enable(control, not busy)
        end
        for _, control in pairs(numeric) do native.ui_enable(control, not busy) end
        probe.paint(test, state)
        native.ui_text(result, diagnostic or state.detail or t("live"))
    end
    -- Publish only a valid connection. Partial edits never change an active tool request.
    --@param none Uses the live values of this tab.
    --@return table|nil Applied connection for an explicit test.
    --@effect Updates the row through the application controller and reports incomplete edits in place.
    local function apply()
        if busy then return end
        local candidate, reason = collect()
        if candidate then
            local ok, err = on_saved(candidate)
            if not ok then reason, candidate = tostring(err), nil end
        end
        owner.invalid = not candidate
        if not candidate then
            display({ text = t("test"), flag = 0 }, t("not_applied", reason))
            return
        end
        if candidate.endpoint ~= util.trim(native.ui_text(endpoint)) then native.ui_text(hint, candidate.endpoint) end
        display(probe.get(candidate))
        return candidate
    end
    -- Keep address feedback current while the user is typing.
    --@param event table|nil Field or protocol change.
    --@return nil No return value.
    --@effect Coalesces changes and validates before enabling the new connection.
    local function changed(event)
        if busy then return end
        local selected = PROTOCOLS[native.ui_index(protocol)]
        local url, matched = catalog.resolve(native.ui_text(endpoint), selected)
        native.ui_text(hint, matched == catalog.custom and t("protocol_hint_" .. selected) or url)
        probe.paint(test, { text = t("test"), flag = 0 })
        native.ui_text(result, "")
        kit.edited(owner, apply)
    end
    kit.on(protocol, "select", changed)
    for _, control in ipairs({ endpoint, name, key, proxy, numeric.context_window, numeric.max_tokens, numeric.timeout }) do
        kit.on(control, "change", changed)
    end
    -- Restore the selected draft without sharing its password or pending status with another provider.
    --@param event table Preset list selection.
    --@return nil No return value.
    --@effect Replaces editable fields. No network request is made.
    kit.on(choices, "select", function(event)
        local index = native.ui_index(choices)
        if index == provider or index < 1 or busy then return end
        cache[provider] = { protocol = PROTOCOLS[native.ui_index(protocol)], endpoint = native.ui_text(endpoint),
            model = native.ui_text(name), api_key = native.ui_text(key), context_window = native.ui_text(numeric.context_window),
            max_tokens = native.ui_text(numeric.max_tokens), authority = authority, blocked_key = blocked_key }
        provider = index
        local entry = cache[index] or catalog.defaults(index)
        authority, blocked_key = entry.authority or origin(entry.endpoint), entry.blocked_key
        native.ui_checked(show_key, false)
        native.ui_password(key, true)
        native.ui_text(key, "")
        native.ui_index(protocol, index_of(PROTOCOLS, entry.protocol))
        native.ui_text(endpoint, entry.endpoint)
        native.ui_text(name, entry.model)
        native.ui_text(numeric.context_window, tostring(entry.context_window))
        native.ui_text(numeric.max_tokens, tostring(entry.max_tokens))
        native.ui_text(key, entry.api_key)
        changed()
    end)
    -- Test only the validated connection with a synthetic message.
    --@param event table User test action.
    --@return nil No return value.
    --@effect Starts a cancellable stream without including conversation history or tools.
    kit.on(test, "click", function(event)
        if busy then return end
        kit.flush(owner)
        local candidate = apply()
        if candidate then cancel_probe = probe.run(candidate, display) end
    end)
    -- Open the ordered connections while retaining this record's editor.
    --@param event table Link click.
    --@return nil No return value.
    --@effect Reuses the connection catalog page.
    kit.on(list, "click", function(event) navigate("connections") end)
    -- Release the status callback before destroying this editor.
    --@param event table Tab close.
    --@return nil No return value.
    --@effect Detaches any probe from its native controls.
    kit.on(dialog, "close", function(event)
        if cancel_probe then cancel_probe() end
        kit.close_modal(dialog)
    end)
    -- Refresh completed checks from a different tab without erasing partial edits.
    --@param event table|nil Tab activation.
    --@return nil No return value.
    --@effect Updates the lamp for this connection only.
    local function reload(event)
        if not owner.invalid and not busy then display(probe.get(settings)) end
    end
    kit.on(dialog, "reload", reload)
    native.ui_text(hint, catalog.rows[provider] and catalog.resolve(settings.endpoint, settings.protocol)
        or t("protocol_hint_" .. settings.protocol))
    reload()
    kit.show_modal(dialog, owner)
    native.ui_focus(settings.endpoint == "" and choices or name)
    return dialog
end

-- Review a proposed tool action, its consequences and the scope of any lasting permission.
--@param owner integer Main window handle.
--@param request table Approval kind, reason, description, tool name and workspace.
--@param on_answer function Called exactly once with allow or deny.
--@return integer Dialog handle.
--@return function Idempotent completion callback.
--@effect Creates a modal dialog with denial focused by default.
function M.approval(owner, request, on_answer)
    local dialog = kit.create("dialog", owner, { text = t("approval_title"), width = 600, height = 394 })
    native.ui_frame(dialog, 0, kit.px(330))
    local heading = t("approval_kind_" .. request.kind) .. "  (" .. request.tool .. ")"
    child(dialog, "label", { text = heading, heading = true }, 24, 12, 552, 29)
    child(dialog, "label", { text = t("reason_" .. request.reason), muted = true }, 24, 43, 552, 22)
    child(dialog, "label", { text = request.workspace, ellipsis = true, small = true }, 24, 66, 552, 21)
    child(dialog, "multiline", { text = util.lf(request.description):gsub("\n", "\r\n"), readonly = true,
        mono = true }, 24, 91, 552, 184)
    child(dialog, "label", { text = t((request.kind == "exec" or request.kind == "lua") and "scope_note" or "approve_once"),
        muted = true, small = true }, 24, 286, 552, 40)
    local allow = child(dialog, "button", { text = t("allow") }, 358, 345, 104, 34)
    local deny = child(dialog, "button", { text = t("deny"), primary = true }, 472, 345, 104, 34)
    local answered = false
    -- Close before resuming the agent so that a second approval can open immediately.
    --@param answer string User choice.
    --@return nil No return value.
    --@effect Destroys the dialog and forwards the decision at most once.
    local function finish(answer)
        if answered then return end
        answered = true
        kit.close_modal(dialog)
        on_answer(answer)
    end
    -- Approve the single operation.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Completes the dialog and resumes the waiting turn.
    kit.on(allow, "click", function(event) finish("allow") end)
    -- Decline the operation on Cancel, close or a default dialog action.
    --@param event table Button or window notification.
    --@return nil No return value.
    --@effect Closes this prompt and reports a denial.
    local function decline(event) finish("deny") end
    kit.on(deny, "click", decline)
    kit.on(dialog, "close", decline)
    kit.on(dialog, "cancel", decline)
    kit.on(dialog, "ok", decline)
    kit.show_modal(dialog, owner)
    native.ui_focus(deny)
    return dialog, finish
end

-- Manage a complete or marked conversation catalog without loading message bodies.
--@param owner table Detail page.
--@param app table Application providing shared file operations.
--@param marked boolean True to restrict search to marked conversations.
--@return integer Native form id.
--@effect Registers storage, clipboard, search and navigation actions for the selected record.
function M.open_session(owner, app, marked)
    local list = marked and app.marked or app.catalog
    local dialog = kit.form(owner, { text = t(marked and "marked" or "open_title"), width = 600, height = 442, resize = true })
    local label = child(dialog, "label", { text = t("search_label"), strong = true }, 24, 16, 552, 22)
    local search = child(dialog, "edit", {}, 24, 44, 552, 32)
    local results = child(dialog, "list", {}, 24, 90, 552, 224)
    local empty = child(dialog, "label", { center = true, muted = true }, 24, 192, 552, 32)
    local where = child(dialog, "label", { text = "", ellipsis = true, muted = true }, 24, 337, 552, 22)
    local delete = child(dialog, "button", { text = t("delete"), danger = true }, 24, 392, 112, 36)
    local open = child(dialog, "button", { text = t("open"), primary = true }, 464, 392, 112, 36)
    local mark = kit.create("button", dialog, { text = t("mark") })
    -- Give the catalog the full available page. Reserve the footer for path details and actions.
    --@param event table|nil Page resize notification or nil for initial placement.
    --@return nil No return value.
    --@effect Resizes the list without changing search, selection or scroll position.
    local function layout(event)
        local w, h = native.ui_size(dialog)
        local dpi = kit.px(96)
        w, h = w * 96 // dpi, h * 96 // dpi
        local margin = w < 640 and 14 or 24
        local width = w - margin * 2
        native.ui_frame(dialog, 0, kit.px(h - 60))
        kit.place(label, margin, 15, width, 22)
        kit.place(search, margin, 42, width, 32)
        kit.place(results, margin, 86, width, h - 192)
        kit.place(empty, margin, h // 2 - 10, width, 32)
        kit.place(where, margin, h - 94, width, 22)
        kit.place(delete, margin, h - 48, 100, 36)
        kit.place(mark, margin + 110, h - 48, 152, 36)
        kit.place(open, w - margin - 102, h - 48, 102, 36)
    end
    kit.on(dialog, "resize", layout)
    layout()
    local filtered = {}
    -- Show the selected folder or explain the empty list.
    --@param event table|nil Selection notification or nil after refilling the list.
    --@return nil No return value.
    --@effect Synchronizes the folder label and available actions.
    local function selection(event)
        local item = filtered[native.ui_index(results)]
        native.ui_show(results, #filtered > 0)
        native.ui_show(empty, #filtered == 0)
        native.ui_text(empty, t(#list == 0 and "no_sessions" or "no_matches"))
        native.ui_text(where, item and (item.hash .. "    " .. item.workspace) or "")
        native.ui_enable(open, item ~= nil)
        native.ui_enable(delete, item ~= nil)
        native.ui_enable(mark, item ~= nil)
        native.ui_text(mark, t(item and app.settings.marked[item.hash] and "unmark" or "mark"))
    end
    -- Filter the in-memory summaries without reopening files on every keystroke.
    --@param event table|nil Text change notification or nil on initial display and after deletion.
    --@return nil No return value.
    --@effect Replaces the list contents and selects the first match.
    local function fill(event)
        local selected = filtered[native.ui_index(results)]
        filtered = sessions.filter(list, native.ui_text(search))
        local rows, signals, active = {}, {}, #filtered > 0 and 1 or 0
        for index, item in ipairs(filtered) do
            rows[index], signals[index] = navigation.row(app, item, false)
            if selected and selected.id == item.id then active = index end
        end
        native.ui_items(results, rows, active, signals)
        selection()
    end
    -- Reuse cached headers when activity changes and fetch new headers when reactivating the page.
    --@param none Reads the application's current summaries.
    --@return nil No return value.
    --@effect Keeps a mark change or a deletion in sync with both detail pages.
    owner.redraw = function()
        list = marked and app.marked or app.catalog
        fill()
    end
    -- Reload after a possible write from another running instance.
    --@param event table Page activation.
    --@return nil No return value.
    --@effect Refreshes the application's cached summary list.
    kit.on(dialog, "reload", function(event) navigation.refresh(app) end)
    -- Display menu commands for the precise row that was clicked.
    --@param event table Context request and row.
    --@return nil No return value.
    --@effect Routes a file or clipboard action to the shared controller.
    kit.on(results, "context", function(event) navigation.context(app, filtered[event.number], event) end)
    -- Toggle membership without rewriting this conversation.
    --@param event table Mark action.
    --@return nil No return value.
    --@effect Updates all views of this reference.
    kit.on(mark, "click", function(event)
        local item = filtered[native.ui_index(results)]
        if item then navigation.mark(app, item) end
    end)
    kit.on(search, "change", fill)
    kit.on(results, "select", selection)
    fill()
    -- Open the highlighted conversation, ignoring an empty search.
    --@param event table Button click, Enter or double-click.
    --@return nil No return value.
    --@effect Keeps the history tab accessible and gives the selected address to the controller.
    local function do_open(event)
        local item = filtered[native.ui_index(results)]
        if not item then return end
        app.open(item.id)
    end
    kit.on(open, "click", do_open)
    kit.on(results, "activate", do_open)
    kit.on(dialog, "ok", do_open)
    -- Close without opening.
    --@param event table Cancel or close notification.
    --@return nil No return value.
    --@effect Destroys the picker.
    local function close(event) kit.close_modal(dialog) end
    kit.on(dialog, "close", close)
    kit.on(dialog, "cancel", close)
    -- Delete only a confirmed conversation that is idle and has no unsent draft.
    --@param event table Delete button click.
    --@return nil No return value.
    --@effect Invokes the shared deletion guard.
    kit.on(delete, "click", function(event)
        local item = filtered[native.ui_index(results)]
        if item then app.remove(item) end
    end)
    kit.show_modal(dialog, owner)
    native.ui_focus(search)
    return dialog
end

-- Apply display preferences directly. Incomplete clock edits preserve the previous interval.
--@param owner table Appearance tab.
--@param settings table Shared preferences.
--@param on_saved function Refreshes the palette and clock.
--@return integer Form id.
--@effect Restarts the local clock only after a valid change and animates a local preview.
function M.appearance(owner, settings, on_saved)
    local dialog = kit.form(owner, { text = t("appearance"), width = 590, height = 315 })
    child(dialog, "label", { text = t("mode"), heading = true }, 16, 12, 380, 28)
    local mode = child(dialog, "combo", {}, 16, 48, 386, 148)
    native.ui_items(mode, { t("time"), t("light"), t("dark") }, index_of(appearance.modes, settings.theme))
    child(dialog, "label", { text = t("light_start") }, 16, 93, 185, 22)
    child(dialog, "label", { text = t("light_end") }, 216, 93, 185, 22)
    local start = child(dialog, "edit", { text = settings.light_start, mono = true }, 16, 118, 186, 32)
    local finish = child(dialog, "edit", { text = settings.light_end, mono = true }, 216, 118, 186, 32)
    local hint = child(dialog, "label", { muted = true, small = true }, 16, 160, 558, 40)
    local animate = child(dialog, "check", { text = t("animate") }, 16, 201, 558, 28)
    native.ui_checked(animate, settings.animate)
    child(dialog, "label", { text = t("animation_hint"), muted = true, small = true }, 16, 236, 558, 52)
    owner.mark = { shown = true, reduced = not settings.animate, hero = child(dialog, "logo", {}, 443, 30, 114, 114) }
    -- Check a clock pair and apply independent choices immediately.
    --@param event table|nil User input or nil for the first display.
    --@return nil No return value.
    --@effect Keeps the last complete schedule and explains invalid input without moving focus.
    local function changed(event)
        local theme = appearance.modes[native.ui_index(mode)] or "time"
        native.ui_enable(start, theme == "time")
        native.ui_enable(finish, theme == "time")
        local from, until_time = appearance.schedule(native.ui_text(start), native.ui_text(finish))
        owner.invalid = theme == "time" and not from
        native.ui_text(hint, t(owner.invalid and "bad_hours" or "hours_hint"))
        if not event then return end
        local ok, err = config.change(settings, { theme = theme, animate = native.ui_checked(animate),
            light_start = from, light_end = until_time })
        if not ok then owner.invalid = true native.ui_text(hint, tostring(err)) return end
        on_saved()
    end
    kit.on(mode, "select", changed)
    kit.on(start, "change", changed)
    kit.on(finish, "change", changed)
    kit.on(animate, "click", changed)
    changed()
    kit.show_modal(dialog, owner)
    motion.set(owner.mark, "welcome")
    native.ui_focus(mode)
    return dialog
end

-- Configure a pinned SSH target. Only a complete validated record can replace the previous one.
--@param owner table SSH tab.
--@param settings table Current portable preferences.
--@param saved function Applies the new target to idle conversations.
--@return integer Form handle.
--@effect Persists public fields only. The password remains local to this process.
function M.ssh(owner, settings, saved)
    local ssh = require("yaca.agent.ssh")
    local dialog = kit.form(owner, { text = t("ssh_title"), width = 660, height = 392 })
    local edits = {}
    child(dialog, "label", { text = t("ssh_title"), heading = true }, 16, 10, 628, 30)
    for i, name in ipairs({ "alias", "host", "port", "user", "fingerprint", "key", "secret" }) do
        local y = 45 + (i - 1) * 37
        child(dialog, "label", { text = t(name == "fingerprint" and "ssh_pin" or "ssh_" .. name) }, 16, y + 5, 154, 24)
        edits[name] = child(dialog, "edit", { text = tostring(settings.ssh[name] or ""),
            password = name == "secret" }, 174, y, 470, 30)
    end
    local hint = child(dialog, "label", { text = t("ssh_hint"), muted = true }, 16, 313, 628, 76)
    -- Validate the host fingerprint and port before changing a connection.
    --@param none Reads all fields in this editor.
    --@return nil No return value.
    --@effect Keeps invalid data in the editor and prevents use of a password with a different endpoint.
    local function apply()
        local target = {}
        for key, edit in pairs(edits) do target[key] = util.trim(native.ui_text(edit)) end
        target.secret = native.ui_text(edits.secret)
        target.port = math.tointeger(tonumber(target.port) or 0)
        if target.host == "" then
            target = { alias = "server", host = "", port = 22, user = "", key = "", fingerprint = "" }
        elseif not ssh.valid(target) then
            owner.invalid = true
            native.ui_text(hint, t("ssh_invalid"))
            return
        end
        local ok, err = config.change(settings, { ssh = target })
        owner.invalid = not ok
        native.ui_text(hint, ok and t("ssh_hint") or tostring(err))
        if ok then saved() end
    end
    -- Forget any previously entered SSH password when the account or key changes.
    --@param event table Edit notification.
    --@return nil No return value.
    --@effect Schedules validation after a short typing pause.
    local function change(event)
        if event.id ~= edits.secret and event.id ~= edits.alias and native.ui_text(edits.secret) ~= "" then
            native.ui_text(edits.secret, "")
        end
        kit.edited(owner, apply)
    end
    for _, edit in pairs(edits) do kit.on(edit, "change", change) end
    kit.show_modal(dialog, owner)
    native.ui_focus(edits.host)
    return dialog
end

-- Show all live connections and offer immediate reordering, editing and independent checks.
--@param owner table Connection list tab.
--@param app table Application holding the stable row identities.
--@param edit function Opens the editor associated with a row.
--@param publish function Commits an order or removes a confirmed connection.
--@return integer Form id.
--@effect Updates connection priority without requiring a second confirmation after each edit.
function M.connections(owner, app, edit, publish)
    local title = t("connections")
    local dialog = kit.form(owner, { text = title, resize = true, min_width = 630, min_height = 310 })
    local heading = kit.create("label", dialog, { text = title, heading = true })
    local hint = kit.create("label", dialog, { text = t("order_hint"), muted = true })
    local list = kit.create("list", dialog, { reorder = true, row_height = 35 })
    local note = kit.create("label", dialog, { text = t("connections_hint"), muted = true, small = true })
    local detail = kit.create("label", dialog, { muted = true, end_ellipsis = true })
    local check = kit.create("button", dialog, { text = t("test"), symbol = "light" })
    local up = kit.create("button", dialog, { text = t("move_up") })
    local down = kit.create("button", dialog, { text = t("move_down") })
    local add = kit.create("button", dialog, { text = t("add_connection"), primary = true })
    local modify = kit.create("button", dialog, { text = t("edit_connection") })
    local remove = kit.create("button", dialog, { text = t("delete"), danger = true })
    local cancel_probe, running, dots, selected
    -- Place actions above the expanding rows and reserve a footer for results.
    --@param event table|nil Resize notification.
    --@return nil No return value.
    --@effect Adapts to shorter windows and a resized navigation pane.
    local function layout(event)
        local w, h = native.ui_size(dialog)
        w, h = w * 96 // kit.px(96), h * 96 // kit.px(96)
        kit.place(heading, 16, 13, w - 325, 30)
        kit.place(hint, 16, 49, w - 210, 23)
        kit.place(add, w - 286, 10, 84, 31)
        kit.place(modify, w - 196, 10, 84, 31)
        kit.place(remove, w - 106, 10, 90, 31)
        kit.place(up, w - 196, 46, 84, 30)
        kit.place(down, w - 106, 46, 90, 30)
        kit.place(list, 12, 86, w - 24, h - 174)
        kit.place(note, 16, h - 80, w - 32, 26)
        kit.place(check, 16, h - 46, 190, 32)
        kit.place(detail, 218, h - 41, w - 234, 24)
    end
    -- Keep a pending probe local while allowing a completed test to be reused by any view.
    --@param row table Connection being drawn.
    --@return table Test status for the current row.
    local function status(row)
        if running and catalog.key(row, true) == running then return dots end
        return probe.get(row)
    end
    -- Keep test and edit actions attached to the current row.
    --@param event table|nil List selection or a programmatic refill.
    --@return nil No return value.
    --@effect Changes action availability at the ends of the list.
    local function selection(event)
        local i, rows = native.ui_index(list), app.profiles
        selected = rows[i]
        native.ui_enable(up, i > 1)
        native.ui_enable(down, i > 0 and i < #rows)
        native.ui_enable(add, #rows < 128)
        native.ui_enable(modify, selected ~= nil)
        native.ui_enable(remove, selected ~= nil)
        local state = selected and status(selected) or { text = t("test"), flag = 0 }
        probe.paint(check, state)
        native.ui_text(detail, state.detail or "")
        native.ui_enable(check, selected ~= nil and not running)
    end
    -- Refresh available names, icons and latency without disclosing credential values or URL queries.
    --@param event table|nil Activation or update notification.
    --@return nil No return value.
    --@effect Restores the last selected profile by identity.
    local function display(event)
        local rows, icons, index = {}, {}, 1
        for i, item in ipairs(app.profiles) do
            local address, result, brand = http.parse_url(item.endpoint), status(item), catalog.index(item)
            icons[i] = (brand < catalog.custom and 200 + brand or 0) + result.flag * 65536
            local label = item.model .. "     " .. (address and address.host or "") .. "     " .. item.protocol
            rows[i] = i .. "     " .. util.truncate(label, 320) .. "\t" .. (result.flag > 0 and result.text or "")
            if selected == item then index = i end
        end
        native.ui_items(list, rows, index, icons)
        selection()
    end
    -- Start a synthetic ping from the list without entering an editor.
    --@param event table Test click.
    --@return nil No return value.
    --@effect Refreshes only the tested record and never replays conversation content.
    kit.on(check, "click", function(event)
        if running or not selected then return end
        local reason = config.missing(selected)
        if reason then native.ui_message(dialog, title, t(reason), "info") return end
        local key = catalog.key(selected, true)
        -- Attach pending status to the original connection after any subsequent reorder.
        --@param state table Result from the test service.
        --@return nil No return value.
        --@effect Updates the list unless its tab is closed.
        cancel_probe = probe.run(selected, function(state)
            running, dots = state.flag == 4 and key or nil, state
            display()
        end)
    end)
    -- Commit a reordered copy before repainting the selection.
    --@param from integer Original row.
    --@param to integer One-based destination.
    --@return nil No return value.
    --@effect Changes priority only upon a successful INI update.
    local function move(from, to)
        local rows = { table.unpack(app.profiles) }
        if not rows[from] or not rows[to] or from == to then return end
        selected = rows[from]
        table.insert(rows, to, table.remove(rows, from))
        local ok, err = publish(rows)
        if not ok then native.ui_message(dialog, title, tostring(err), "error") end
        display()
    end
    kit.on(list, "select", selection)
    -- Reorder with a drag or a keyboard command.
    --@param event table Packed pair of positions.
    --@return nil No return value.
    --@effect Moves one record.
    kit.on(list, "reorder", function(event) move(event.number // 65536, event.number % 65536) end)
    -- Move the current record by one step.
    --@param event table Up or down button click.
    --@return nil No return value.
    --@effect Changes the order of two adjacent rows.
    local function step(event)
        local i = native.ui_index(list)
        move(i, i + (event.id == up and -1 or 1))
    end
    kit.on(up, "click", step)
    kit.on(down, "click", step)
    -- Open the shared new record or the specific selected record.
    --@param event table Add, edit or list activation.
    --@return nil No return value.
    --@effect Selects the corresponding editor tab.
    local function configure(event)
        if event.id == add then edit(nil) elseif selected then edit(selected) end
    end
    kit.on(add, "click", configure)
    kit.on(modify, "click", configure)
    kit.on(list, "activate", configure)
    kit.on(dialog, "ok", configure)
    -- Confirm a destructive change before removing its public and private fields.
    --@param event table Delete action.
    --@return nil No return value.
    --@effect Removes the selected record and its editor on successful publication.
    kit.on(remove, "click", function(event)
        if not selected or native.ui_message(dialog, title, t("delete_connection", selected.model), "yesno") ~= "yes" then return end
        local rows = { table.unpack(app.profiles) }
        local i = native.ui_index(list)
        table.remove(rows, i)
        local ok, err = publish(rows, selected)
        if ok then selected = rows[i] or rows[i - 1] else native.ui_message(dialog, title, tostring(err), "error") end
        display()
    end)
    -- Detach a test before its form is destroyed.
    --@param event table Tab close notification.
    --@return nil No return value.
    --@effect Retires a pending test and destroys the document.
    kit.on(dialog, "close", function(event)
        if cancel_probe then cancel_probe() end
        kit.close_modal(dialog)
    end)
    kit.on(dialog, "reload", display)
    kit.on(dialog, "resize", layout)
    display()
    layout()
    kit.show_modal(dialog, owner)
    native.ui_focus(#app.profiles == 0 and add or list)
    return dialog
end

-- Show the two draggable priority lists together. The first list controls keys, the second mode positions.
--@param owner table Ordering tab.
--@param settings table Shared preferences.
--@param saved function Refreshes chat controls.
--@param focus_modes boolean True to focus the permission order on entry.
--@return integer Form id.
--@effect Publishes each drop, keyboard move or check box change independently.
function M.priorities(owner, settings, saved, focus_modes)
    local dialog = kit.form(owner, { text = t("priorities"), resize = true, min_width = 524, min_height = 436 })
    local heading = kit.create("label", dialog, { text = t("priorities"), heading = true })
    local hint = kit.create("label", dialog, { text = t("order_hint"), muted = true })
    local list = kit.create("list", dialog, { reorder = true })
    local reverse = kit.create("check", dialog, { text = t("reverse") })
    local info = kit.create("label", dialog, { text = t("order_help"), muted = true })
    local title = kit.create("label", dialog, { text = t("mode_order"), heading = true })
    local modes = kit.create("list", dialog, { reorder = true })
    local up = kit.create("button", dialog, { text = t("move_up") })
    local down = kit.create("button", dialog, { text = t("move_down") })
    -- Keep both lists next to each other on a full-sized desktop.
    --@param event table|nil Resize notification or nil for initial display.
    --@return nil No return value.
    --@effect Positions controls and the live keyboard summary.
    local function layout(event)
        local w = native.ui_size(dialog) * 96 // kit.px(96)
        local split = math.max(290, w * 53 // 100)
        kit.place(hint, 16, 12, w - 32, 25)
        kit.place(heading, 16, 51, split - 24, 29)
        kit.place(title, split + 12, 51, w - split - 28, 29)
        kit.place(list, 16, 89, split - 26, 120)
        kit.place(reverse, 16, 219, split - 24, 30)
        kit.place(modes, split + 12, 89, w - split - 28, 160)
        kit.place(up, split + 12, 260, 94, 30)
        kit.place(down, split + 112, 260, 100, 30)
        kit.place(info, 16, 308, w - 32, 116)
    end
    -- Restore selection after an update and show the effective mapping.
    --@param first integer Selected send action.
    --@param second integer Selected permission button.
    --@return nil No return value.
    --@effect Shows the committed order even after a write error.
    local function display(first, second)
        local keys = { settings.reverse and "Shift+Enter" or "Enter", "Ctrl+Enter", "Alt+Enter" }
        local rows, labels = {}, {}
        for i, action in ipairs(settings.order) do rows[i] = i .. "     " .. t("input_" .. action) .. "\t" .. keys[i] end
        for i, mode in ipairs(settings.mode_order) do
            labels[i] = i .. "     " .. permission.labels[index_of(permission.order, mode)]
        end
        native.ui_checked(reverse, settings.reverse)
        native.ui_items(list, rows, first)
        native.ui_items(modes, labels, second)
        native.ui_enable(up, second > 1)
        native.ui_enable(down, second > 0 and second < 4)
    end
    -- Apply one edit without changing the default mode.
    --@param event table Drop, move or keyboard inversion.
    --@return nil No return value.
    --@effect Refreshes the order in all open conversations.
    local function change(event)
        local first, second = native.ui_index(list), native.ui_index(modes)
        local values = {}
        if event.id == reverse then values.reverse = native.ui_checked(reverse)
        else
            local key = event.id == list and "order" or "mode_order"
            local order = { table.unpack(settings[key]) }
            local from, to = event.number // 65536, event.number % 65536
            if event.type == "click" then from, to = second, second + (event.id == up and -1 or 1) end
            if not order[from] or not order[to] then return end
            table.insert(order, to, table.remove(order, from))
            values[key] = order
            if event.id == list then first = to else second = to end
        end
        local ok, err = config.change(settings, values)
        if ok then saved() else native.ui_message(dialog, t("priorities"), tostring(err), "error") end
        display(first, second)
    end
    kit.on(list, "reorder", change)
    kit.on(modes, "reorder", change)
    for _, button in ipairs({ reverse, up, down }) do kit.on(button, "click", change) end
    -- Keep keyboard move controls in step with the selected row.
    --@param event table List selection.
    --@return nil No return value.
    --@effect Enables only the moves that exist.
    kit.on(modes, "select", function(event)
        local i = native.ui_index(modes)
        native.ui_enable(up, i > 1)
        native.ui_enable(down, i > 0 and i < 4)
    end)
    -- Return focus to the list requested by the original settings link.
    --@param choose_modes boolean True for the permission button list.
    --@return nil No return value.
    --@effect Focuses one priority list without changing its order.
    owner.order_focus = function(choose_modes) native.ui_focus(choose_modes and modes or list) end
    kit.on(dialog, "resize", layout)
    layout()
    display(1, 1)
    kit.show_modal(dialog, owner)
    owner.order_focus(focus_modes)
    return dialog
end

-- Edit current preferences in a property page. A growing instruction field uses the spare height.
--@param owner table Settings document.
--@param settings table Shared live preferences.
--@param navigate function Opens a related document.
--@param saved function Applies the latest values to the active windows.
--@return integer Form handle.
--@effect Applies selections immediately and writes the User instruction after a typing pause.
function M.options(owner, settings, navigate, saved)
    local dialog = kit.form(owner, { text = t("options"), resize = true, min_width = 724, min_height = 468 })
    local targets = { { "connections", "connections", "model" }, { "ssh", "ssh_title", "monitor" },
        { "appearance", "appearance", "settings" }, { "priorities", "priorities", "chat" },
        { "modes", "mode_order", "panel" }, { "permissions", "permissions", "shield" },
        { "admin", "win_rights", "uac" }, { "updates", "updates_short", "info" },
        { "shortcuts", "shortcuts", "keyboard" }, { "help", "guide_title", "info" } }
    child(dialog, "label", { text = t("related"), strong = true }, 14, 16, 166, 24)
    for i, item in ipairs(targets) do
        local button = child(dialog, "button", { text = t(item[2]), flat = true, left = true,
            symbol = item[3] }, 8, 43 + 34 * (i - 1), 174, 33)
        -- Open the related document without discarding partially entered text.
        --@param event table Settings category activation.
        --@return nil No return value.
        --@effect Switches to an existing page or creates one.
        kit.on(button, "click", function(event) navigate(item[1]) end)
    end
    local heading = kit.create("label", dialog, { text = t("general"), heading = true })
    local language_label = kit.create("label", dialog, { text = t("language") .. " *" })
    local restart = kit.create("label", dialog, { text = "*  " .. t("restart_language"), small = true, muted = true })
    local mode_label = kit.create("label", dialog, { text = t("default_mode") })
    local default = kit.create("combo", dialog)
    native.ui_items(default, permission.labels, index_of(permission.order, settings.default_mode))
    local prefix_label = kit.create("label", dialog, { text = t("prefix") })
    local prefix = kit.create("combo", dialog)
    native.ui_items(prefix, config.symbols, index_of(config.symbols, settings.prefix))
    local language = kit.create("combo", dialog)
    native.ui_items(language, { t("language_auto"), "中文", "English" }, index_of(LANGUAGES, settings.language))
    local confirm = kit.create("check", dialog, { text = t("confirm_yolo") })
    local tray = kit.create("check", dialog, { text = t("tray") })
    local shells = kit.create("check", dialog, { text = t("prefer_shell") })
    native.ui_checked(confirm, settings.confirm_yolo)
    native.ui_checked(tray, settings.tray)
    native.ui_checked(shells, settings.prefer_shell)
    local group = kit.create("label", dialog, { text = t("user_rules"), heading = true })
    local fields, labels = {}, {}
    for _, axis in ipairs(permission.axes) do
        labels[axis] = kit.create("label", dialog, { text = t("axis_" .. axis) })
        fields[axis] = kit.create("combo", dialog)
        native.ui_items(fields[axis], { t("permitted"), t("prompt_each"), t("blocked") },
            index_of(permission.choices, settings.user_rules[axis]))
    end
    local count_label = kit.create("label", dialog, { text = t("recent_limit") })
    local count = kit.create("edit", dialog, { text = tostring(settings.recent_limit) })
    local prompt_label = kit.create("label", dialog, { text = t("user_prompt"), strong = true })
    local instructions = kit.create("multiline", dialog, { text = settings.user_prompt:gsub("\n", "\r\n") })
    local note = kit.create("label", dialog, { text = t("scope_note"), small = true, muted = true })
    -- Align conventional two-column labels and controls to the viewport.
    --@param event table|nil Resize notification.
    --@return nil No return value.
    --@effect Uses the remaining vertical room for a scrollable User prompt.
    local function layout(event)
        local w, h = native.ui_size(dialog)
        w, h = w * 96 // kit.px(96), h * 96 // kit.px(96)
        local x, span = 199, w - 215
        local half = (span - 20) // 2
        local right = x + half + 20
        kit.place(heading, x, 9, span, 29)
        kit.place(mode_label, x, 50, 146, 24)
        kit.place(default, x + 146, 44, half - 146, 174)
        kit.place(prefix_label, right, 50, 112, 25)
        kit.place(prefix, right + 112, 44, half - 112, 225)
        kit.place(language_label, x, 88, 145, 24)
        kit.place(language, x + 146, 82, half - 146, 150)
        kit.place(restart, right, 84, half, 34)
        kit.place(confirm, x, 120, half + 8, 26)
        kit.place(tray, right, 120, half + 1, 26)
        kit.place(shells, x, 150, span, 26)
        kit.place(group, x, 189, span, 28)
        for i, axis in ipairs(permission.axes) do
            local left, y = i % 2 == 1 and x or right, 224 + ((i - 1) // 2) * 36
            kit.place(labels[axis], left, y + 5, 108, 24)
            kit.place(fields[axis], left + 112, y, half - 112, 142)
        end
        kit.place(count_label, right, 301, 111, 24)
        kit.place(count, right + 112, 296, half - 112, 30)
        kit.place(prompt_label, x, 340, span, 22)
        kit.place(instructions, x, 364, span, h - 410)
        kit.place(note, x, h - 38, span, 34)
    end
    -- Validate elevated defaults and publish the complete current form.
    --@param event table|nil Selection or deferred typing completion.
    --@return nil No return value.
    --@effect Propagates rules and keyboard choices only after an atomic configuration update.
    local function apply(event)
        local changes = { recent_limit = config.number("recent_limit", native.ui_text(count)),
            default_mode = permission.order[native.ui_index(default)],
            prefer_shell = native.ui_checked(shells), confirm_yolo = native.ui_checked(confirm),
            prefix = config.symbols[native.ui_index(prefix)], tray = native.ui_checked(tray),
            language = LANGUAGES[native.ui_index(language)], user_prompt = util.lf(native.ui_text(instructions)), user_rules = {} }
        for key, field in pairs(fields) do changes.user_rules[key] = permission.choices[native.ui_index(field)] end
        if changes.confirm_yolo and changes.default_mode == "yolo" and settings.default_mode ~= "yolo"
            and native.ui_message(dialog, "Yolo", t("default_confirm"), "yesno") ~= "yes" then
            native.ui_index(default, index_of(permission.order, settings.default_mode))
            changes.default_mode = settings.default_mode
        end
        local ok, err = config.change(settings, changes)
        owner.invalid = not ok or changes.recent_limit == nil
        native.ui_text(note, not ok and tostring(err) or t(owner.invalid and "bad_count" or "scope_note"))
        if ok then saved() end
    end
    for _, field in ipairs({ default, prefix, language }) do kit.on(field, "select", apply) end
    for _, field in pairs(fields) do kit.on(field, "select", apply) end
    for _, field in ipairs({ shells, confirm, tray }) do kit.on(field, "click", apply) end
    -- Combine text input without delaying checkbox or selection changes.
    --@param event table Instruction edit.
    --@return nil No return value.
    --@effect Arms a short idle write, flushed on tab changes or exit.
    local function typing(event) kit.edited(owner, apply) end
    kit.on(instructions, "change", typing)
    kit.on(count, "change", typing)
    kit.on(dialog, "resize", layout)
    layout()
    kit.show_modal(dialog, owner)
    native.ui_focus(default)
    return dialog
end

-- Inspect the process token without implying that changing chat mode elevates Windows.
--@param owner table Window privileges tab.
--@param restart function Initiates the application's guarded elevation request.
--@return nil No return value.
--@effect Displays the current Windows identity and a restart action if applicable.
function M.identity(owner, restart)
    local dialog = kit.form(owner, { text = t("win_rights"), width = 560, height = 248 })
    local info, admin = native.sys_info(), native.sys_admin()
    local token = t(admin == nil and "admin_unknown" or admin and "admin_on" or "admin_off")
    child(dialog, "label", { text = t("win_rights"), heading = true }, 24, 16, 512, 32)
    child(dialog, "label", { text = prompt.windows_name(info) .. "    " .. info.computer .. "\\" .. info.user,
        end_ellipsis = true }, 24, 58, 512, 24)
    child(dialog, "label", { text = token, strong = true }, 24, 94, 512, 24)
    child(dialog, "label", { text = t("process_note"), muted = true }, 24, 126, 512, 51)
    local elevate = child(dialog, "button", { text = t("restart_admin"), symbol = "uac", left = true }, 24, 184, 286, 36)
    native.ui_enable(elevate, admin ~= true)
    -- Request elevation only if this instance is not already elevated.
    --@param event table Click from this privileges page.
    --@return nil No return value.
    --@effect Delegates confirmation and relaunch to the controller.
    kit.on(elevate, "click", function(event) if admin ~= true then restart() end end)
    kit.show_modal(dialog, owner)
end

-- Show only the workspace and tool policy for the most recently selected chat.
--@param owner table Permissions page.
--@param agent table Initial agent whose settings are inspected.
--@return integer Embedded page handle.
--@effect Displays the current chat's effective tool matrix.
function M.permissions(owner, agent)
    local dialog = kit.form(owner, { text = t("permissions"), width = 560, height = 346 })
    child(dialog, "label", { text = t("grant_title"), heading = true }, 24, 16, 332, 31)
    local mode_label = child(dialog, "label", { strong = true, right = true }, 360, 21, 176, 22)
    child(dialog, "label", { text = t("current_scope"), small = true, muted = true }, 24, 59, 512, 18)
    local path = child(dialog, "label", { ellipsis = true }, 24, 81, 512, 22)
    local rows = {}
    for i, axis in ipairs(permission.axes) do
        local y = 122 + (i - 1) * 29
        child(dialog, "label", { text = t("axis_" .. axis) }, 24, y, 306, 24)
        rows[axis] = child(dialog, "label", { right = true, strong = true }, 330, y, 206, 24)
    end
    -- Always reflect the last selected conversation, including changes made while this tab was hidden.
    --@param event table|nil Reactivation notification or nil on first display.
    --@return nil No return value.
    --@effect Updates mode, path and all five capability values from the same agent.
    local function reload(event)
        local active = type(owner) == "table" and owner.subject.agent or agent
        local mode = active.settings.permission
        local matrix = permission.matrix(mode, active.settings.user_rules)
        native.ui_text(mode_label, permission.labels[index_of(permission.order, mode)])
        native.ui_text(path, active.session.workspace)
        for axis, row in pairs(rows) do
            local key = matrix[axis] == "allow" and "permitted" or matrix[axis] == "deny" and "blocked" or "prompt_each"
            native.ui_text(row, t(key))
        end
    end
    kit.on(dialog, "reload", reload)
    reload()
    child(dialog, "label", { text = t("scope_note"), small = true, muted = true }, 24, 279, 512, 58)
    kit.show_modal(dialog, owner)
    return dialog
end

-- Show update preferences and the last verified release without blocking the GUI thread.
--@param owner integer|table Tab descriptor or native owner.
--@param state table Window's shared update state.
--@return integer Update dialog handle.
--@effect Saves the daily preference immediately, starts manual checks and can open the fixed GitHub page.
function M.updates(owner, state)
    local dialog = kit.form(owner, { text = t("updates"), width = 624, height = 480 })
    native.ui_frame(dialog, 0, kit.px(420))
    child(dialog, "label", { text = t("update_installed", state.current), heading = true }, 22, 12, 580, 32)
    child(dialog, "label", { text = t("source") .. "    https://github.com/Water-Run/yaca/releases", muted = true },
        22, 50, 580, 24)
    local status = child(dialog, "label", {}, 22, 80, 580, 34)
    child(dialog, "label", { text = t("versions"), strong = true }, 22, 119, 580, 24)
    local list = child(dialog, "list", { row_height = 29 }, 14, 146, 596, 175)
    local automatic = child(dialog, "check", { text = t("update_auto") }, 22, 326, 580, 30)
    native.ui_checked(automatic, state.settings.automatic)
    child(dialog, "label", { text = t("update_note"), small = true, muted = true }, 22, 365, 580, 52)
    local check = child(dialog, "button", { text = t("update_check"), primary = true }, 466, 432, 136, 36)
    local page = child(dialog, "button", { text = t("update_open") }, 304, 432, 152, 36)
    -- Draw stable check results separately from the list of published releases.
    --@param none Uses the shared update state.
    --@return nil No return value.
    --@effect Updates only this page and prevents overlapping checks.
    state.display = function()
        native.ui_text(status, updates.status(state))
        native.ui_enable(check, not state.busy and not state.list_busy)
        local labels = {}
        for i, item in ipairs(state.versions or {}) do
            labels[i] = item.date .. "      " .. t(item.preview and "preview_version" or "stable_version") .. "      " .. item.tag
        end
        if state.list_busy then labels = { t("update_busy") }
        elseif #labels == 0 then labels[1] = t(state.list_error or "list_empty") end
        native.ui_items(list, labels, 0)
    end
    -- Persist a checkbox change or restore the previous value on failure.
    --@param event table User checkbox notification.
    --@return nil No return value.
    --@effect Updates the portable INI file and reports any write failure.
    kit.on(automatic, "click", function(event)
        local settings = state.settings
        local previous = settings.automatic
        settings.automatic = native.ui_checked(automatic)
        local ok, err = config.save(settings)
        if not ok then
            settings.automatic = previous
            native.ui_checked(automatic, previous)
            native.ui_message(dialog, t("updates"), tostring(err), "error")
        end
    end)
    -- Start a check even if the daily preference is disabled.
    --@param event table Check button event.
    --@return nil No return value.
    --@effect Queues the background request.
    kit.on(check, "click", function(event) updates.check(state) updates.list(state) end)
    -- Open the fixed repository releases page in the system browser.
    --@param event table Open button notification.
    --@return nil No return value.
    --@effect Invokes the Windows shell or displays a shell error.
    kit.on(page, "click", function(event)
        local ok, err = native.ui_open_releases(dialog)
        if not ok then native.ui_message(dialog, t("updates"), tostring(err), "error") end
    end)
    -- Detach the optional display before destroying its controls.
    --@param event table Button or dialog notification.
    --@return nil No return value.
    --@effect Leaves current network work attached only to the main window.
    local function close(event)
        state.display = nil
        kit.close_modal(dialog)
    end
    for _, action in ipairs({ "ok", "cancel", "close" }) do kit.on(dialog, action, close) end
    state.display()
    kit.show_modal(dialog, owner)
    if not state.versions then updates.list(state) end
    native.ui_focus(page)
    return dialog
end

-- Show product identity, portable location and release controls in a first-class page.
--@param owner table Tab descriptor.
--@param version string Application version.
--@param directory string Full portable data folder.
--@param navigate function Routes a named command through the shell.
--@param animate boolean Enable the idle motion and pointer response.
--@return integer Embedded page content handle.
--@effect Displays the local path and allows explicit navigation to the folder or updates.
function M.about(owner, version, directory, navigate, animate)
    local form = kit.form(owner, { text = t("about_short"), width = 492, height = 367 })
    local mark = child(form, "logo", {}, 202, 16, 88, 88)
    owner.mark = { hero = mark, shown = true, reduced = not animate }
    child(form, "label", { text = "yaca " .. version, center = true, title = true }, 16, 115, 460, 36)
    child(form, "label", { text = "Yet Another Coding Agent", center = true, strong = true }, 16, 153, 460, 24)
    child(form, "label", { text = t("app_type"), center = true, muted = true }, 16, 178, 460, 24)
    child(form, "label", { text = t("about_license"), center = true, muted = true }, 16, 204, 460, 24)
    child(form, "label", { text = t("about_data"), center = true, small = true, muted = true }, 16, 249, 460, 18)
    child(form, "label", { text = directory, center = true, ellipsis = true }, 16, 270, 460, 24)
    local folder = child(form, "button", { text = t("open_data"), symbol = "folder" }, 62, 313, 184, 36)
    local updates_button = child(form, "button", { text = t("updates"), primary = true }, 258, 313, 172, 36)
    -- Open the application's data directory.
    --@param event table Folder button click.
    --@return nil No return value.
    --@effect Starts Windows Explorer for the known data folder.
    kit.on(folder, "click", function(event) navigate("data") end)
    -- Switch to the software update page.
    --@param event table Update button click.
    --@return nil No return value.
    --@effect Opens or selects an update tab.
    kit.on(updates_button, "click", function(event) navigate("updates") end)
    -- Close the about page.
    --@param event table Tab close notification.
    --@return nil No return value.
    --@effect Releases the native form and its children.
    kit.on(form, "close", function(event) kit.close_modal(form) end)
    kit.show_modal(form, owner)
    motion.set(owner.mark, "welcome")
    native.ui_focus(updates_button)
    return form
end

return M
