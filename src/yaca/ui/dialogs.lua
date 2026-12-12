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
local sched = require("yaca.sched")
local model = require("yaca.model")
local config = require("yaca.config")
local appearance = require("yaca.ui.appearance")
local permission = require("yaca.agent.permission")
local prompt = require("yaca.agent.prompt")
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

-- Show the model and connection settings dialog.
--@param owner integer|table Tab descriptor or native owner.
--@param settings table Settings table, updated only on successful save.
--@param on_saved function Called after a successful save.
--@param draft_only boolean|nil Edit a row of a larger configuration draft without writing the INI.
--@return integer Dialog handle.
--@effect Opens a modal dialog; testing sends a request and saving writes config.ini.
function M.settings(owner, settings, on_saved, draft_only)
    local dialog = kit.form(owner, { text = t("settings_title"), width = 624, height = 488 })
    native.ui_frame(dialog, 0, kit.px(424))
    local closed, test_request = false, nil
    child(dialog, "label", { text = t("model_group"), heading = true }, 24, 12, 500, 29)
    -- Place one fixed-width label alongside its input.
    --@param key string Translation key.
    --@param y integer Top of the corresponding input.
    --@return nil No return value.
    --@effect Creates a label in the current dialog.
    local function caption(key, y)
        child(dialog, "label", { text = t(key) }, 24, y + 5, 124, 22)
    end
    caption("protocol", 50)
    local protocol = child(dialog, "combo", {}, 150, 48, 450, 160)
    native.ui_items(protocol, PROTOCOL_LABELS, index_of(PROTOCOLS, settings.protocol))
    caption("endpoint", 88)
    local endpoint = child(dialog, "edit", { text = settings.endpoint }, 150, 88, 450, 30)
    local hint = child(dialog, "label", { muted = true, small = true }, 150, 121, 450, 20)
    caption("model_name", 145)
    local name = child(dialog, "edit", { text = settings.model }, 150, 145, 450, 30)
    caption("api_key", 184)
    local key = child(dialog, "edit", { text = settings.api_key, password = true }, 150, 184, 360, 30)
    local show_key = child(dialog, "check", { text = t("show_key") }, 523, 184, 77, 30)
    child(dialog, "label", { text = t("key_hint_private"), muted = true, small = true }, 24, 219, 576, 22)
    child(dialog, "label", { text = t("limits_group"), heading = true }, 24, 246, 576, 28)
    local numeric = {}
    local fields = {
        { "context_window", "context_window", 24, 164 },
        { "max_tokens", "max_output", 206, 202 },
        { "timeout", "timeout", 426, 174 },
    }
    for _, field in ipairs(fields) do
        local option, label, x, width = table.unpack(field)
        child(dialog, "label", { text = t(label) }, x, 282, width, 21)
        numeric[option] = child(dialog, "edit", { text = tostring(settings[option]) }, x, 305, width, 30)
    end
    child(dialog, "label", { text = t("proxy") }, 24, 351, 157, 24)
    local proxy = child(dialog, "edit", { text = settings.proxy }, 182, 346, 170, 30)
    child(dialog, "label", { text = t("language") }, 369, 351, 86, 24)
    local language = child(dialog, "combo", {}, 456, 346, 144, 150)
    native.ui_items(language, { t("language_auto"), "中文", "English" }, index_of(LANGUAGES, settings.language))
    local result = child(dialog, "label", { muted = true }, 24, 383, 576, 39)
    local test = child(dialog, "button", { text = t("test") }, 24, 438, 174, 36)
    local save = child(dialog, "button", { text = t("save"), primary = true }, 488, 438, 112, 36)
    local cancel = child(dialog, "button", { text = t("cancel") }, 360, 438, 112, 36)
    -- Keep the endpoint example aligned with the selected protocol without overwriting user data.
    --@param event table|nil Selection change or nil on initial display.
    --@return nil No return value.
    --@effect Replaces the protocol hint.
    local function update_hint(event)
        native.ui_text(hint, t("protocol_hint_" .. PROTOCOLS[native.ui_index(protocol)]))
        native.ui_text(result, "")
    end
    kit.on(protocol, "select", update_hint)
    update_hint()
    -- Reveal the key only while this check box is checked.
    --@param event table Click event.
    --@return nil No return value.
    --@effect Updates password masking on the current edit control.
    kit.on(show_key, "click", function(event)
        native.ui_password(key, not native.ui_checked(show_key))
    end)

    -- Read and validate the form, focusing the first field that needs correction.
    --@param none Uses the current dialog fields.
    --@return table|nil Candidate settings or nil if invalid.
    --@return string|nil Validation message for the form.
    --@effect Moves keyboard focus on a validation error.
    local function collect()
        local candidate = {}
        for field_name, value in pairs(settings) do candidate[field_name] = value end
        candidate.protocol = PROTOCOLS[native.ui_index(protocol)] or "openai"
        candidate.endpoint = util.trim(native.ui_text(endpoint))
        candidate.model = util.trim(native.ui_text(name))
        candidate.api_key = util.trim(native.ui_text(key))
        candidate.proxy = util.trim(native.ui_text(proxy))
        candidate.language = LANGUAGES[native.ui_index(language)] or "auto"
        local ok, err = http.parse_url(candidate.endpoint)
        if not ok then
            native.ui_focus(endpoint)
            return nil, t("invalid_endpoint", err)
        end
        if candidate.model == "" then
            native.ui_focus(name)
            return nil, t("need_model")
        end
        for _, field in ipairs(fields) do
            local option, label = field[1], field[2]
            local value = config.number(option, native.ui_text(numeric[option]))
            if not value then
                native.ui_focus(numeric[option])
                return nil, t("invalid_value", t(label), table.unpack(config.LIMITS[option]))
            end
            candidate[option] = value
        end
        if candidate.proxy ~= "" and not http.parse_proxy(candidate.proxy) then
            native.ui_focus(proxy)
            return nil, t("invalid_proxy")
        end
        return candidate
    end

    -- Retire this dialog before its control ids can be reused by another window.
    --@param event table|nil Native event, or nil after a successful save (unused).
    --@return nil No return value.
    --@effect Cancels a pending connection test and destroys the modal window.
    local function close(event)
        closed = true
        if test_request then native.http_cancel(test_request) end
        kit.close_modal(dialog)
    end
    kit.on(dialog, "close", close)
    kit.on(dialog, "cancel", close)
    kit.on(cancel, "click", close)

    -- Validate, save and close.
    --@param event table Native event (unused).
    --@return nil No return value.
    --@effect Updates the enclosing draft or writes config.ini before closing the dialog.
    local function do_save(event)
        if test_request then return end
        local candidate, err = collect()
        if not candidate then
            native.ui_text(result, err)
            return
        end
        local language_changed = candidate.language ~= settings.language
        local ok, save_err = true, nil
        if not draft_only then ok, save_err = config.save(candidate) end
        if not ok then
            native.ui_text(result, tostring(save_err))
            return
        end
        for field_name, value in pairs(candidate) do settings[field_name] = value end
        close()
        if language_changed and not draft_only then native.ui_message(kit.root(owner), t("app_title"), t("restart_language"), "info") end
        on_saved()
    end
    kit.on(save, "click", do_save)
    kit.on(dialog, "ok", do_save)

    -- Prevent a delayed result from being associated with different connection details.
    --@param active boolean True during a test, false after completion or failure.
    --@return nil No return value.
    --@effect Locks or unlocks the tested fields and actions. Cancel remains available.
    local function testing(active)
        for _, id in ipairs({ protocol, endpoint, name, key, proxy, language, test, save }) do
            native.ui_enable(id, not active)
        end
        for _, id in pairs(numeric) do native.ui_enable(id, not active) end
        native.ui_focus(active and cancel or test)
    end
    -- Clear the previous result after editing the tested fields.
    --@param event table Edit notification.
    --@return nil No return value.
    --@effect Clears the status text.
    local function changed(event) native.ui_text(result, "") end
    for _, id in ipairs({ endpoint, name, key, proxy, numeric.context_window, numeric.max_tokens, numeric.timeout }) do
        kit.on(id, "change", changed)
    end
    -- Send a one-line request with the form values and show the outcome.
    --@param event table Native event (unused).
    --@return nil No return value.
    --@effect Starts a cancellable model request and updates the test indicators.
    kit.on(test, "click", function(event)
        if test_request then return end
        local candidate, err = collect()
        if not candidate then
            native.ui_text(result, err)
            return
        end
        native.ui_text(result, t("testing"))
        testing(true)
        -- Record the request id so closing this dialog can stop its connection test.
        --@param id integer Native HTTP request id.
        --@return nil No return value.
        --@effect Remembers the cancellable request in the dialog.
        local function on_start(id)
            test_request = id
        end
        -- Run the test request in a coroutine and report back to the dialog if it is still open.
        --@param none No arguments.
        --@return nil No return value.
        --@effect Sends a ping using the candidate connection, then updates the label if still open.
        local function run_test()
            local settings_for_test = config.model(candidate)
            settings_for_test.timeout_ms = 30000
            local reply, request_err = model.complete(settings_for_test, "Reply with the single word OK.",
                { { role = "user", content = "ping" } }, {}, { on_start = on_start })
            test_request = nil
            if closed then return end
            testing(false)
            if reply then
                native.ui_text(result, t("test_ok", util.truncate(util.trim(reply.text), 80)))
            else
                native.ui_text(result, t("test_failed", tostring(request_err)))
            end
        end
        -- Show an unexpected failure of the test coroutine.
        --@param message string Error with traceback.
        --@return nil No return value.
        --@effect Restores the form and displays the error when the dialog is still open.
        local function on_failure(message)
            test_request = nil
            if closed then return end
            testing(false)
            native.ui_text(result, message)
        end
        sched.spawn(run_test, on_failure)
    end)

    kit.show_modal(dialog, owner)
    native.ui_focus(settings.endpoint == "" and endpoint or save)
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

-- Browse, search and manage the saved sessions in a native keyboard-accessible list.
--@param owner integer|table Tab descriptor or native owner.
--@param data_dir string Absolute portable data directory.
--@param on_open function Receives a selected session id after the dialog closes.
--@param on_delete function|nil Receives a successfully deleted session id.
--@param removable function|nil Reject deletion of a running or edited conversation.
--@return integer Dialog handle.
--@effect Reads headers, opens a modal picker and removes a file only after confirmation.
function M.open_session(owner, data_dir, on_open, on_delete, removable)
    local list = sessions.list(data_dir)
    local dialog = kit.form(owner, { text = t("open_title"), width = 600, height = 442, resize = true })
    local label = child(dialog, "label", { text = t("search_label"), strong = true }, 24, 16, 552, 22)
    local search = child(dialog, "edit", {}, 24, 44, 552, 32)
    local results = child(dialog, "list", {}, 24, 90, 552, 224)
    local empty = child(dialog, "label", { center = true, muted = true }, 24, 192, 552, 32)
    local where = child(dialog, "label", { text = "", ellipsis = true, muted = true }, 24, 337, 552, 22)
    local delete = child(dialog, "button", { text = t("delete"), danger = true }, 24, 392, 112, 36)
    local open = child(dialog, "button", { text = t("open"), primary = true }, 464, 392, 112, 36)
    local cancel = child(dialog, "button", { text = t("cancel") }, 336, 392, 112, 36)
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
        kit.place(cancel, w - margin - 212, h - 48, 100, 36)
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
    end
    -- Filter the in-memory summaries without reopening files on every keystroke.
    --@param event table|nil Text change notification or nil on initial display and after deletion.
    --@return nil No return value.
    --@effect Replaces the list contents and selects the first match.
    local function fill(event)
        local selected = filtered[native.ui_index(results)]
        filtered = sessions.filter(list, native.ui_text(search))
        local rows, active = {}, #filtered > 0 and 1 or 0
        for index, item in ipairs(filtered) do
            rows[index] = kit.session_row(item, false)
            if selected and selected.id == item.id then active = index end
        end
        native.ui_items(results, rows, active)
        selection()
    end
    -- Refresh after background saves or revisiting this tab, retaining the current search.
    --@param event table Activation or catalog invalidation.
    --@return nil No return value.
    --@effect Rebuilds the visible results from the current XML headers.
    kit.on(dialog, "reload", function(event)
        list = sessions.list(data_dir)
        fill()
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
        if type(owner) ~= "table" then kit.close_modal(dialog) end
        on_open(item.id)
    end
    kit.on(open, "click", do_open)
    kit.on(results, "activate", do_open)
    kit.on(dialog, "ok", do_open)
    -- Close without opening.
    --@param event table Cancel or close notification.
    --@return nil No return value.
    --@effect Destroys the picker.
    local function close(event) kit.close_modal(dialog) end
    kit.on(cancel, "click", close)
    kit.on(dialog, "close", close)
    kit.on(dialog, "cancel", close)
    -- Delete by identity, never by the index into the filtered subset.
    --@param event table Click notification.
    --@return nil No return value.
    --@effect Asks for confirmation, deletes the selected file and refreshes both views.
    kit.on(delete, "click", function(event)
        local item = filtered[native.ui_index(results)]
        if not item or (removable and not removable(item.id)) then return end
        local title = item.title ~= "" and item.title or t("untitled")
        if native.ui_message(dialog, t("delete"), t("delete_confirm", title), "yesno") ~= "yes" then return end
        local removed, err = sessions.delete(data_dir, item.id)
        if not removed then
            native.ui_message(dialog, t("delete"), tostring(err), "error")
            return
        end
        table.remove(list, index_of(list, item))
        if on_delete then on_delete(item.id) end
        fill()
        native.ui_focus(search)
    end)
    kit.show_modal(dialog, owner)
    native.ui_focus(search)
    return dialog
end

-- Edit the light interval and icon motion without requiring a configured model.
--@param owner integer|table Tab descriptor or native owner.
--@param settings table Active configuration to replace after a successful write.
--@param on_saved function Applies the saved palette and motion setting to the open windows.
--@return integer Dialog id.
--@effect Opens a modal form; Save validates and atomically writes the portable configuration.
function M.appearance(owner, settings, on_saved)
    local dialog = kit.form(owner, { text = t("appearance"), width = 528, height = 376 })
    native.ui_frame(dialog, 0, kit.px(312))
    child(dialog, "label", { text = t("mode"), heading = true }, 24, 16, 480, 32)
    local mode = child(dialog, "combo", {}, 24, 56, 480, 148)
    native.ui_items(mode, { t("time"), t("light"), t("dark") }, index_of(appearance.modes, settings.theme))
    child(dialog, "label", { text = t("light_start") }, 24, 104, 232, 22)
    child(dialog, "label", { text = t("light_end") }, 272, 104, 232, 22)
    local start = child(dialog, "edit", { text = settings.light_start, mono = true }, 24, 128, 232, 32)
    local finish = child(dialog, "edit", { text = settings.light_end, mono = true }, 272, 128, 232, 32)
    local hint = child(dialog, "label", { muted = true, small = true }, 24, 169, 480, 36)
    local animate = child(dialog, "check", { text = t("animate") }, 24, 216, 480, 28)
    native.ui_checked(animate, settings.animate)
    child(dialog, "label", { text = t("animation_hint"), muted = true, small = true }, 24, 251, 480, 50)
    local cancel = child(dialog, "button", { text = t("cancel") }, 264, 326, 112, 36)
    local save = child(dialog, "button", { text = t("save"), primary = true }, 392, 326, 112, 36)
    -- Enable both clock fields only when scheduling by local time.
    --@param event table|nil Combo notification or initial call.
    --@return nil No return value.
    --@effect Refreshes the clock controls and clears an earlier validation failure.
    local function changed(event)
        local timed = native.ui_index(mode) == 1
        native.ui_enable(start, timed)
        native.ui_enable(finish, timed)
        native.ui_text(hint, t("hours_hint"))
    end
    -- Dismiss without mutating the live configuration.
    --@param event table Cancel or close notification.
    --@return nil No return value.
    --@effect Destroys the modal window.
    local function close(event) kit.close_modal(dialog) end
    -- Validate both times before changing the live palette or timer.
    --@param event table OK or button action.
    --@return nil No return value.
    --@effect Writes the candidate settings, then updates the controller and closes on success.
    local function commit(event)
        local candidate = {}
        for key, value in pairs(settings) do candidate[key] = value end
        candidate.theme = appearance.modes[native.ui_index(mode)] or "time"
        local from, until_time = appearance.schedule(native.ui_text(start), native.ui_text(finish))
        if from then
            candidate.light_start, candidate.light_end = from, until_time
        elseif candidate.theme == "time" then
            native.ui_text(hint, t("bad_hours"))
            native.ui_focus(appearance.minutes(native.ui_text(start)) and finish or start)
            return
        end
        candidate.animate = native.ui_checked(animate)
        local ok, err = config.save(candidate)
        if not ok then native.ui_text(hint, tostring(err)) return end
        for key, value in pairs(candidate) do settings[key] = value end
        kit.close_modal(dialog)
        on_saved()
    end
    kit.on(mode, "select", changed)
    kit.on(cancel, "click", close)
    kit.on(dialog, "cancel", close)
    kit.on(dialog, "close", close)
    kit.on(save, "click", commit)
    kit.on(dialog, "ok", commit)
    changed()
    kit.show_modal(dialog, owner)
    native.ui_focus(mode)
    return dialog
end

-- Configure one pinned SSH target and an optional password held only by this process.
--@param owner integer|table Tab descriptor or native owner.
--@param settings table Live portable preferences.
--@return integer Dialog handle.
--@effect Writes public target fields to the INI. Does not connect or expose a secret to the model.
function M.ssh(owner, settings)
    local ssh = require("yaca.agent.ssh")
    local dialog = kit.form(owner, { text = t("ssh_title"), width = 590, height = 464 })
    native.ui_frame(dialog, 0, kit.px(402))
    local edits = {}
    for i, name in ipairs({ "alias", "host", "port", "user", "fingerprint", "key", "secret" }) do
        local y = 18 + (i - 1) * 41
        child(dialog, "label", { text = t(name == "fingerprint" and "ssh_pin" or "ssh_" .. name) }, 22, y + 5, 154, 24)
        edits[name] = child(dialog, "edit", { text = tostring(settings.ssh[name] or ""),
            password = name == "secret" }, 178, y, 390, 32)
    end
    local hint = child(dialog, "label", { text = t("ssh_hint"), muted = true }, 22, 314, 546, 78)
    local cancel = child(dialog, "button", { text = t("cancel") }, 336, 415, 112, 36)
    local save = child(dialog, "button", { text = t("save"), primary = true }, 456, 415, 112, 36)
    -- Forget the temporary masked editor on any exit.
    --@param event table Dialog or button notification.
    --@return nil No return value.
    --@effect Closes the editor without changing a cancelled draft.
    local function close(event)
        native.ui_text(edits.secret, "")
        kit.close_modal(dialog)
    end
    -- Never reuse a password for a different account, key or endpoint.
    --@param event table Edit change notification.
    --@return nil No return value.
    --@effect Clears the masked text when a target field changes.
    local function clear(event) native.ui_text(edits.secret, "") end
    for _, name in ipairs({ "user", "host", "port", "fingerprint", "key" }) do kit.on(edits[name], "change", clear) end
    -- Validate the host key independently of user authentication.
    --@param event table Save click.
    --@return nil No return value.
    --@effect Publishes the target only after a successful INI save.
    kit.on(save, "click", function(event)
        local target = {}
        for key, edit in pairs(edits) do target[key] = util.trim(native.ui_text(edit)) end
        target.secret = native.ui_text(edits.secret)
        target.port = math.tointeger(tonumber(target.port) or 0)
        if target.host == "" then
            target = { alias = "server", host = "", port = 22, user = "", key = "", fingerprint = "" }
        elseif not ssh.valid(target) then
            native.ui_text(hint, t("ssh_invalid"))
            return
        end
        local previous = settings.ssh
        settings.ssh = target
        local ok, err = config.save(settings)
        if not ok then settings.ssh = previous native.ui_text(hint, tostring(err)) return end
        close(event)
    end)
    kit.on(cancel, "click", close)
    kit.on(dialog, "cancel", close)
    kit.on(dialog, "close", close)
    kit.show_modal(dialog, owner)
    native.ui_focus(edits.host)
    return dialog
end

-- Edit one ordered list using the same keyboard and pointer handling as send priorities.
--@param owner integer|table Tab descriptor or native owner. Owner window id.
--@param settings table Portable configuration.
--@param saved function Repaint the main window after a successful save.
--@param connections boolean True to edit model connections, false for the permission button order.
--@return integer Dialog id.
--@effect Reorders private copies. Only an explicit Save publishes the edited list.
function M.ranking(owner, settings, saved, connections)
    local title = t(connections and "connections" or "mode_order")
    local height = connections and 466 or 366
    local dialog = kit.form(owner, { text = title, width = 576, height = height })
    native.ui_frame(dialog, 0, kit.px(height - 60))
    local draft, language = {}, settings.language
    if connections then
        if config.is_configured(settings) then draft[1] = config.connection(settings) end
        for _, row in ipairs(settings.alternatives) do draft[#draft + 1] = config.connection(row) end
    else
        draft = { table.unpack(settings.mode_order) }
    end
    child(dialog, "label", { text = t("order_hint"), muted = true }, 20, 14, 536, 40)
    local list = child(dialog, "list", { reorder = true }, 20, 62, 536, connections and 200 or 160)
    local y = connections and 274 or 242
    local up = child(dialog, "button", { text = t("move_up") }, 20, y, 102, 34)
    local down = child(dialog, "button", { text = t("move_down") }, 130, y, 108, 34)
    local add, edit, remove
    if connections then
        add = child(dialog, "button", { text = t("add_connection") }, 274, y, 88, 34)
        edit = child(dialog, "button", { text = t("edit_connection") }, 370, y, 88, 34)
        remove = child(dialog, "button", { text = t("delete"), danger = true }, 466, y, 90, 34)
        child(dialog, "label", { text = t("connections_hint"), muted = true, small = true }, 20, 328, 536, 60)
    end
    local cancel = child(dialog, "button", { text = t("cancel") }, 324, height - 48, 112, 36)
    local save = child(dialog, "button", { text = t("save"), primary = true }, 444, height - 48, 112, 36)
    -- Disable actions at either end and when there are no model records.
    --@param event table|nil Selection notification or nil after painting.
    --@return nil No return value.
    --@effect Updates available list commands.
    local function selection(event)
        local i = native.ui_index(list)
        native.ui_enable(up, i > 1)
        native.ui_enable(down, i > 0 and i < #draft)
        if connections then
            native.ui_enable(add, #draft < 128)
            native.ui_enable(edit, draft[i] ~= nil)
            native.ui_enable(remove, draft[i] ~= nil)
        end
    end
    -- Enumerate sanitized labels without ever exposing keys or URL query strings.
    --@param selected integer One-based selection, zero for an empty list.
    --@return nil No return value.
    --@effect Repopulates native rows and restores selection.
    local function display(selected)
        local rows = {}
        for i, item in ipairs(draft) do
            local label
            if connections then
                local address = http.parse_url(item.endpoint)
                label = item.model .. "    " .. (address and address.host or "") .. "\t" .. item.protocol
            else
                label = permission.labels[index_of(permission.order, item)]
            end
            rows[i] = i .. "     " .. util.truncate(label, 340)
        end
        native.ui_items(list, rows, selected)
        selection()
    end
    -- Apply one checked move and retain the selection on the moved item.
    --@param from integer Source index.
    --@param to integer Target index.
    --@return nil No return value.
    --@effect Reorders the local draft.
    local function move(from, to)
        if not draft[from] or not draft[to] then return end
        kit.modified(dialog)
        table.insert(draft, to, table.remove(draft, from))
        display(to)
    end
    kit.on(list, "select", selection)
    -- Decode the source and destination of one native drop.
    --@param event table Packed pair of row indices.
    --@return nil No return value.
    --@effect Moves the selected priority.
    kit.on(list, "reorder", function(event) move(event.number // 65536, event.number % 65536) end)
    -- Move the selected row up one position.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Changes draft order.
    kit.on(up, "click", function(event)
        local i = native.ui_index(list)
        move(i, i - 1)
    end)
    -- Move the selected row down one position.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Changes draft order.
    kit.on(down, "click", function(event)
        local i = native.ui_index(list)
        move(i, i + 1)
    end)
    if connections then
        -- Edit one isolated record. New rows start without an endpoint or credential.
        --@param event table Add, edit or double-click notification.
        --@return nil No return value.
        --@effect Opens a nested form and updates only its draft entry on success.
        local function configure(event)
            local index = event.id == add and #draft + 1 or native.ui_index(list)
            if index <= 0 or index > 128 then return end
            local row = draft[index] and config.connection(draft[index]) or {
                protocol = "openai", endpoint = "", api_key = "", model = "", context_window = 128000,
                max_tokens = 0, timeout = 300, proxy = "" }
            row.language = language
            -- Return the edited values to the order list.
            --@param none Uses the row validated by the connection form.
            --@return nil No return value.
            --@effect Replaces only the selected connection in memory.
            M.settings(dialog, row, function()
                kit.modified(dialog)
                draft[index], language = config.connection(row), row.language
                display(index)
            end, true)
        end
        kit.on(add, "click", configure)
        kit.on(edit, "click", configure)
        kit.on(list, "activate", configure)
        -- Remove a confirmed row from the pending list.
        --@param event table Delete button notification.
        --@return nil No return value.
        --@effect Keeps the other connections in priority order.
        kit.on(remove, "click", function(event)
            local index = native.ui_index(list)
            local item = draft[index]
            if not item or native.ui_message(dialog, title, t("delete_connection", item.model), "yesno") ~= "yes" then return end
            kit.modified(dialog)
            table.remove(draft, index)
            display(math.min(index, #draft))
        end)
    end
    -- Close the list with no further changes.
    --@param event table Close or button notification.
    --@return nil No return value.
    --@effect Restores the owner window.
    local function close(event) kit.close_modal(dialog) end
    -- Publish the ordered records and propagate a successful change to all active views.
    --@param event table Save button notification.
    --@return nil No return value.
    --@effect Writes the portable INI and clears discarded credentials from superseded slots.
    kit.on(save, "click", function(event)
        local candidate = {}
        for key, value in pairs(settings) do candidate[key] = value end
        if connections then
            local first = draft[1] or { protocol = "openai", endpoint = "", model = "", api_key = "",
                timeout = 300, max_tokens = 0, context_window = 128000, proxy = "" }
            for key, value in pairs(first) do candidate[key] = value end
            candidate.alternatives, candidate.language = {}, language
            for i = 2, #draft do candidate.alternatives[i - 1] = draft[i] end
        else
            candidate.mode_order = draft
        end
        local ok, err = config.save(candidate)
        if not ok then native.ui_message(dialog, title, tostring(err), "error") return end
        local changed = settings.language ~= language
        for key, value in pairs(candidate) do settings[key] = value end
        close(event)
        if changed then native.ui_message(kit.root(owner), title, t("restart_language"), "info") end
        saved()
    end)
    kit.on(cancel, "click", close)
    kit.on(dialog, "close", close)
    kit.on(dialog, "cancel", close)
    display(math.min(1, #draft))
    kit.show_modal(dialog, owner)
    native.ui_focus(#draft == 0 and add or list)
    return dialog
end

-- Edit the order of the three send actions while keeping their shortcuts fixed by position.
--@param owner integer|table Tab descriptor or settings window.
--@param settings table Current portable preferences.
--@param saved function Applies a successful change to the main editor.
--@return integer Dialog id.
--@effect Opens a modal reorder list with keyboard alternatives and a separate Enter inversion preference.
function M.priorities(owner, settings, saved)
    local dialog = kit.form(owner, { text = t("priorities"), width = 480, height = 396 })
    native.ui_frame(dialog, 0, kit.px(334))
    local order = { table.unpack(settings.order) }
    child(dialog, "label", { text = t("order_hint"), muted = true }, 22, 14, 436, 42)
    local list = child(dialog, "list", { reorder = true }, 22, 66, 436, 120)
    local reverse = child(dialog, "check", { text = t("reverse") }, 22, 202, 436, 28)
    native.ui_checked(reverse, settings.reverse)
    child(dialog, "label", { text = t("order_help"), muted = true, small = true }, 22, 244, 436, 82)
    local cancel = child(dialog, "button", { text = t("cancel") }, 226, 347, 112, 36)
    local save = child(dialog, "button", { text = t("save"), primary = true }, 346, 347, 112, 36)
    -- Rebuild the three numbered rows without changing the selected action.
    --@param selected integer One-based index after a move.
    --@return nil No return value.
    --@effect Updates the shortcut column and retains native keyboard selection.
    local function display(selected)
        local keys = { native.ui_checked(reverse) and "Shift+Enter" or "Enter", "Ctrl+Enter", "Alt+Enter" }
        local rows = {}
        for i, action in ipairs(order) do rows[i] = i .. "     " .. t("input_" .. action) .. "\t" .. keys[i] end
        native.ui_items(list, rows, selected)
    end
    -- Dragging and Ctrl+Arrow both produce a source and destination pair.
    --@param event table Reorder event with the two one-based row numbers.
    --@return nil No return value.
    --@effect Changes only the local draft until saved.
    kit.on(list, "reorder", function(event)
        local from, to = event.number // 65536, event.number % 65536
        if not order[from] or not order[to] then return end
        kit.modified(dialog)
        table.insert(order, to, table.remove(order, from))
        display(to)
    end)
    -- Swap the first shortcut and line break key in the preview.
    --@param event table Checkbox notification.
    --@return nil No return value.
    --@effect Repaints the keyboard column.
    kit.on(reverse, "click", function(event) display(native.ui_index(list)) end)
    -- Discard the local order if Save was not used.
    --@param event table Cancel, close or successful Save notification.
    --@return nil No return value.
    --@effect Restores the settings page.
    local function close(event) kit.close_modal(dialog) end
    -- Commit both preference fields in one INI write.
    --@param event table Save notification.
    --@return nil No return value.
    --@effect Changes the active editor only after successful persistence.
    kit.on(save, "click", function(event)
        local old, inverted = settings.order, settings.reverse
        settings.order, settings.reverse = order, native.ui_checked(reverse)
        local ok, err = config.save(settings)
        if not ok then
            settings.order, settings.reverse = old, inverted
            native.ui_message(dialog, t("priorities"), tostring(err), "error")
            return
        end
        close(event)
        saved()
    end)
    kit.on(cancel, "click", close)
    kit.on(dialog, "cancel", close)
    kit.on(dialog, "close", close)
    display(1)
    kit.show_modal(dialog, owner)
    native.ui_focus(list)
    return dialog
end

-- Edit defaults and the five User capabilities without changing the active mode.
--@param owner integer|table Tab descriptor or native owner.
--@param settings table Live portable preferences.
--@param navigate function Opens a related page while retaining this settings draft.
--@param saved function Refreshes the conversation after a successful preference change.
--@return integer Dialog id.
--@effect Shows a private settings draft, persisting it only on Save.
function M.options(owner, settings, navigate, saved)
    local dialog = kit.form(owner, { text = t("options"), width = 580, height = 548 })
    native.ui_frame(dialog, 0, kit.px(486))
    local targets = { { "connections", "connections", 22, 146 }, { "ssh", "ssh_short", 174, 58 },
        { "appearance", "appearance", 238, 102 }, { "permissions", "permissions", 346, 114 },
        { "updates", "updates_short", 466, 92 } }
    for _, item in ipairs(targets) do
        local button = child(dialog, "button", { text = t(item[2]) }, item[3], 16, item[4], 34)
        -- Route directly to the chosen settings page.
        --@param event table Navigation button event.
        --@return nil No return value.
        --@effect Opens a related page without discarding the settings draft.
        kit.on(button, "click", function(event) navigate(item[1]) end)
    end
    child(dialog, "label", { text = t("default_mode"), strong = true }, 22, 70, 155, 25)
    local default = child(dialog, "combo", {}, 184, 64, 116, 170)
    local modes = child(dialog, "button", { text = t("mode_order") }, 312, 64, 116, 32)
    -- Change only the horizontal arrangement, independently of the default for new conversations.
    --@param event table Mode-order button notification.
    --@return nil No return value.
    --@effect Opens or activates the mode-order tab.
    kit.on(modes, "click", function(event) navigate("modes") end)
    native.ui_items(default, permission.labels, index_of(permission.order, settings.default_mode))
    local shells = child(dialog, "check", { text = t("prefer_shell") }, 22, 109, 536, 29)
    native.ui_checked(shells, settings.prefer_shell)
    child(dialog, "label", { text = t("user_rules"), heading = true }, 22, 152, 266, 30)
    local inputs = child(dialog, "button", { text = t("priorities") }, 436, 64, 122, 32)
    -- Open input preferences while preserving any unsaved User values.
    --@param event table Input settings button notification.
    --@return nil No return value.
    --@effect Opens or activates the keyboard preferences tab.
    kit.on(inputs, "click", function(event) navigate("priorities") end)
    local fields = {}
    for index, key in ipairs(permission.axes) do
        local x, y = 22 + ((index - 1) % 2) * 274, 196 + ((index - 1) // 2) * 40
        child(dialog, "label", { text = t("axis_" .. key) }, x, y + 5, 111, 24)
        fields[key] = child(dialog, "combo", {}, x + 114, y, 148, 142)
        native.ui_items(fields[key], { t("permitted"), t("prompt_each"), t("blocked") },
            index_of(permission.choices, settings.user_rules[key]))
    end
    child(dialog, "label", { text = t("user_prompt"), strong = true }, 22, 322, 536, 22)
    local prompt_field = child(dialog, "multiline", { text = settings.user_prompt:gsub("\n", "\r\n") }, 22, 348, 536, 90)
    child(dialog, "label", { text = t("scope_note"), small = true, muted = true }, 22, 446, 536, 36)
    local cancel = child(dialog, "button", { text = t("cancel") }, 326, 499, 112, 36)
    local save = child(dialog, "button", { text = t("save"), primary = true }, 446, 499, 112, 36)
    -- Cancel the preference draft without changing the current mode.
    --@param event table Button or frame notification.
    --@return nil No return value.
    --@effect Returns focus to the main window.
    local function close(event) kit.close_modal(dialog) end
    -- Apply the edited matrix and default to the portable configuration.
    --@param event table Save notification.
    --@return nil No return value.
    --@effect Confirms automatic execution as a default, writes the INI and refreshes the view.
    local function commit(event)
        local candidate = {}
        for key, value in pairs(settings) do candidate[key] = value end
        candidate.default_mode = permission.order[native.ui_index(default)]
        candidate.prefer_shell = native.ui_checked(shells)
        candidate.user_prompt = util.lf(native.ui_text(prompt_field))
        candidate.user_rules = {}
        for key, field in pairs(fields) do candidate.user_rules[key] = permission.choices[native.ui_index(field)] end
        if candidate.default_mode == "yolo" and settings.default_mode ~= "yolo"
            and native.ui_message(dialog, "Yolo", t("default_confirm"), "yesno") ~= "yes" then return end
        local ok, err = config.save(candidate)
        if not ok then native.ui_message(dialog, t("options"), tostring(err), "error") return end
        for key, value in pairs(candidate) do settings[key] = value end
        close(event)
        saved()
    end
    kit.on(save, "click", commit)
    kit.on(cancel, "click", close)
    kit.on(dialog, "close", close)
    kit.on(dialog, "cancel", close)
    kit.show_modal(dialog, owner)
    native.ui_focus(default)
    return dialog
end

-- Show the Windows identity, selected workspace and the effective matrix of this conversation.
--@param owner integer|table Tab descriptor or native owner.
--@param agent table Initial agent whose settings are inspected.
--@param restart function|nil Callback requesting a user-confirmed elevation.
--@return integer Dialog id.
--@effect Queries Windows and opens a modal scope inspector.
function M.permissions(owner, agent, restart)
    local dialog = kit.form(owner, { text = t("permissions"), width = 560, height = 464 })
    native.ui_frame(dialog, 0, kit.px(400))
    local info = native.sys_info()
    local admin = native.sys_admin()
    local token = t(admin == nil and "admin_unknown" or admin and "admin_on" or "admin_off")
    child(dialog, "label", { text = t("grant_title"), heading = true }, 24, 16, 332, 31)
    local mode_label = child(dialog, "label", { strong = true, right = true }, 360, 21, 176, 22)
    child(dialog, "label", { text = prompt.windows_name(info) .. "    " .. info.computer .. "\\" .. info.user,
        muted = true, end_ellipsis = true }, 24, 56, 512, 22)
    child(dialog, "label", { text = token, strong = admin == true, end_ellipsis = true }, 24, 86, 263, 22)
    local elevate = child(dialog, "button", { text = t("restart_admin"), symbol = "uac", left = true }, 292, 78, 244, 36)
    native.ui_enable(elevate, admin ~= true and restart ~= nil)
    -- Close the inspector before the controller requests Windows consent.
    --@param event table Click notification from the administrator button.
    --@return nil No return value.
    --@effect Closes this dialog before Windows requests consent.
    kit.on(elevate, "click", function(event)
        if admin == true or not restart then return end
        kit.close_modal(dialog)
        restart()
    end)
    child(dialog, "label", { text = t("current_scope"), small = true, muted = true }, 24, 119, 512, 18)
    local path = child(dialog, "label", { ellipsis = true }, 24, 141, 512, 22)
    local rows = {}
    for i, axis in ipairs(permission.axes) do
        local y = 178 + (i - 1) * 29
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
    child(dialog, "label", { text = t("scope_note"), small = true, muted = true }, 24, 335, 512, 58)
    local done = child(dialog, "button", { text = t("close"), primary = true }, 424, 414, 112, 36)
    -- Return to the conversation with no other changes.
    --@param event table Window or button notification.
    --@return nil No return value.
    --@effect Destroys this dialog.
    local function close(event) kit.close_modal(dialog) end
    kit.on(done, "click", close)
    for _, action in ipairs({ "ok", "cancel", "close" }) do kit.on(dialog, action, close) end
    kit.show_modal(dialog, owner)
    native.ui_focus(done)
    return dialog
end

-- Show update preferences and the last verified release without blocking the GUI thread.
--@param owner integer|table Tab descriptor or native owner.
--@param state table Window's shared update state.
--@return integer Update dialog handle.
--@effect Saves the daily preference immediately, starts manual checks and can open the fixed GitHub page.
function M.updates(owner, state)
    local dialog = kit.form(owner, { text = t("updates"), width = 536, height = 310 })
    native.ui_frame(dialog, 0, kit.px(246))
    child(dialog, "label", { text = t("update_installed", state.current), heading = true }, 24, 16, 488, 32)
    local status = child(dialog, "label", {}, 24, 60, 488, 48)
    local automatic = child(dialog, "check", { text = t("update_auto") }, 24, 117, 488, 30)
    native.ui_checked(automatic, state.settings.automatic)
    child(dialog, "label", { text = t("update_note"), small = true, muted = true }, 24, 163, 488, 72)
    local check = child(dialog, "button", { text = t("update_check"), primary = true }, 24, 260, 136, 36)
    local page = child(dialog, "button", { text = t("update_open") }, 168, 260, 152, 36)
    local done = child(dialog, "button", { text = t("close") }, 400, 260, 112, 36)
    -- Refresh text and prevent overlapping manual requests.
    --@param none Uses the current check state.
    --@return nil No return value.
    --@effect Paints only the open dialog.
    state.display = function()
        native.ui_text(status, updates.status(state))
        native.ui_enable(check, not state.busy)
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
    kit.on(check, "click", function(event) updates.check(state) end)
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
    kit.on(done, "click", close)
    for _, action in ipairs({ "ok", "cancel", "close" }) do kit.on(dialog, action, close) end
    state.display()
    kit.show_modal(dialog, owner)
    native.ui_focus(done)
    return dialog
end

-- Show the primary keyboard commands and permission guidance without opening a browser.
--@param owner integer|table Tab descriptor or native owner.
--@param settings table|nil Optional keyboard mapping preferences.
--@return integer Dialog handle.
--@effect Creates a local, modal quick reference.
function M.guide(owner, settings)
    local dialog = kit.form(owner, { text = t("guide_title"), width = 520, height = 504 })
    native.ui_frame(dialog, 0, kit.px(440))
    child(dialog, "label", { text = t("guide_body"), muted = true }, 24, 19, 448, 41)
    local keys = { "Ctrl+N", "Ctrl+O", "Ctrl+Shift+O", "Ctrl+,", "Ctrl+L", "Enter", "Shift+Enter", "Esc", "Ctrl+Shift+C", "Ctrl+J", "Ctrl+W", "Ctrl+Tab", "Ctrl+Shift+Tab" }
    if settings and settings.reverse then keys[6], keys[7] = keys[7], keys[6] end
    local labels = util.lines(t("guide_keys"))
    for index, key in ipairs(keys) do
        local y = 64 + (index - 1) * 24
        child(dialog, "label", { text = labels[index] }, 24, y, 280, 22)
        child(dialog, "label", { text = key, mono = true, right = true }, 311, y, 159, 22)
    end
    child(dialog, "label", { text = t("guide_note"), muted = true, small = true }, 24, 380, 472, 56)
    local button = child(dialog, "button", { text = t("close"), primary = true }, 384, 454, 112, 36)
    -- Return to the main window.
    --@param event table Button or dialog event.
    --@return nil No return value.
    --@effect Destroys the guide.
    local function close(event) kit.close_modal(dialog) end
    kit.on(button, "click", close)
    for _, kind in ipairs({ "close", "ok", "cancel" }) do kit.on(dialog, kind, close) end
    kit.show_modal(dialog, owner)
    native.ui_focus(button)
    return dialog
end

-- Show product identity, portable location and release controls in a first-class page.
--@param owner table Tab descriptor.
--@param version string Application version.
--@param directory string Full portable data folder.
--@param navigate function Routes a named command through the shell.
--@return integer Embedded page content handle.
--@effect Displays the local path and allows explicit navigation to the folder or updates.
function M.about(owner, version, directory, navigate)
    local form = kit.form(owner, { text = t("about_short"), width = 492, height = 367 })
    local mark = child(form, "logo", {}, 202, 16, 88, 88)
    native.ui_orbit(mark, 0)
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
    native.ui_focus(updates_button)
    return form
end

return M
