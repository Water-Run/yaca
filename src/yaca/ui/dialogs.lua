--[[
Author: WaterRun
Date: 2026-12-10
File: dialogs.lua
Description: The application's dialogs: model and connection settings with a live connection test, the tool approval prompt, and the saved conversation picker.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local i18n = require("yaca.i18n")
local http = require("yaca.http")
local sched = require("yaca.sched")
local model = require("yaca.model")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local util = require("yaca.util")

local t = i18n.t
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

-- Show the model and connection settings dialog.
--@param owner integer Owner window handle.
--@param settings table Settings table, updated and saved when the user presses Save.
--@param on_saved function Called with no arguments after a successful save.
--@return integer Dialog handle.
--@effect Creates a modal dialog; Save rewrites config.ini; Test sends a short request to the model.
function M.settings(owner, settings, on_saved)
    local width, label_width, control_width = 560, 170, 360
    local dialog = kit.create("dialog", owner, { text = t("settings_title"), width = width, height = 452 })
    local closed, test_request = false, nil
    local controls = {}
    -- Create a label and control pair for the form.
    --@param key string i18n key of the label.
    --@param kind string Control kind.
    --@param options table|nil Control options.
    --@return integer Control handle.
    local function field(key, kind, options)
        local label = kit.create("label", dialog, { text = t(key) })
        local control = kit.create(kind, dialog, options)
        controls[#controls + 1] = { label = label, control = control, drop = kind == "combo" }
        return control
    end
    local protocol = field("protocol", "combo")
    native.ui_items(protocol, PROTOCOL_LABELS, index_of(PROTOCOLS, settings.protocol))
    local endpoint = field("endpoint", "edit", { text = settings.endpoint })
    local hint = kit.create("label", dialog, { text = t("endpoint_hint") })
    local name = field("model_name", "edit", { text = settings.model })
    local key = field("api_key", "edit", { text = settings.api_key, password = true })
    local context_window = field("context_window", "edit", { text = tostring(settings.context_window) })
    local max_output = field("max_output", "edit", { text = tostring(settings.max_tokens) })
    local proxy = field("proxy", "edit", { text = settings.proxy })
    local timeout = field("timeout", "edit", { text = tostring(settings.timeout) })
    local language = field("language", "combo")
    native.ui_items(language, { t("language_auto"), "中文", "English" }, index_of(LANGUAGES, settings.language))
    local result = kit.create("label", dialog, { text = "" })
    local test = kit.create("button", dialog, { text = t("test") })
    local save = kit.create("button", dialog, { text = t("save"), default = true })
    local cancel = kit.create("button", dialog, { text = t("cancel") })

    -- Lay out the endpoint hint directly under the endpoint row, then the remaining rows.
    local y = kit.form({ controls[1], controls[2] }, 16, 16, label_width, control_width)
    native.ui_move(hint, kit.px(16 + label_width + 8), kit.px(y - 6), kit.px(control_width), kit.px(32))
    y = kit.form({ table.unpack(controls, 3) }, 16, y + 28, label_width, control_width)
    native.ui_move(result, kit.px(16), kit.px(y), kit.px(width - 32), kit.px(36))
    native.ui_move(test, kit.px(16), kit.px(452 - 40), kit.px(100), kit.px(26))
    native.ui_move(save, kit.px(width - 16 - 200 - 8), kit.px(452 - 40), kit.px(100), kit.px(26))
    native.ui_move(cancel, kit.px(width - 16 - 100), kit.px(452 - 40), kit.px(100), kit.px(26))

    -- Read the form into a settings copy and validate it.
    --@param none Reads the dialog controls.
    --@return table|nil Candidate settings, or nil when invalid.
    --@return string|nil Validation message.
    local function collect()
        local candidate = {}
        for field_name, value in pairs(settings) do candidate[field_name] = value end
        candidate.protocol = PROTOCOLS[native.ui_index(protocol)] or "openai"
        candidate.endpoint = util.trim(native.ui_text(endpoint))
        candidate.model = util.trim(native.ui_text(name))
        candidate.api_key = util.trim(native.ui_text(key))
        candidate.context_window = math.tointeger(tonumber(native.ui_text(context_window))) or settings.context_window
        candidate.max_tokens = math.tointeger(tonumber(native.ui_text(max_output))) or 0
        candidate.proxy = util.trim(native.ui_text(proxy))
        candidate.timeout = math.tointeger(tonumber(native.ui_text(timeout))) or settings.timeout
        candidate.language = LANGUAGES[native.ui_index(language)] or "auto"
        local ok, err = http.parse_url(candidate.endpoint)
        if not ok then return nil, t("invalid_endpoint", err) end
        if candidate.model == "" then return nil, t("need_model") end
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
    --@effect Writes config.ini before updating the live settings and closing the dialog.
    local function do_save(event)
        local candidate, err = collect()
        if not candidate then
            native.ui_text(result, err)
            return
        end
        local language_changed = candidate.language ~= settings.language
        local ok, save_err = config.save(candidate)
        if not ok then
            native.ui_text(result, tostring(save_err))
            return
        end
        for field_name, value in pairs(candidate) do settings[field_name] = value end
        close()
        if language_changed then native.ui_message(owner, t("app_title"), t("restart_language"), "info") end
        on_saved()
    end
    kit.on(save, "click", do_save)
    kit.on(dialog, "ok", do_save)

    -- Send a one-line request with the form values and show the outcome.
    --@param event table Native event (unused).
    --@return nil No return value.
    kit.on(test, "click", function(event)
        local candidate, err = collect()
        if not candidate then
            native.ui_text(result, err)
            return
        end
        native.ui_text(result, t("testing"))
        native.ui_enable(test, false)
        -- Record the request id so closing this dialog can stop its connection test.
        --@param id integer Native HTTP request id.
        --@return nil No return value.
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
            native.ui_enable(test, true)
            if reply then
                native.ui_text(result, t("test_ok", util.truncate(util.trim(reply.text), 80)))
            else
                native.ui_text(result, t("test_failed", tostring(request_err)))
            end
        end
        -- Show an unexpected failure of the test coroutine.
        --@param message string Error with traceback.
        --@return nil No return value.
        local function on_failure(message)
            test_request = nil
            if closed then return end
            native.ui_enable(test, true)
            native.ui_text(result, message)
        end
        sched.spawn(run_test, on_failure)
    end)

    kit.show_modal(dialog, owner)
    native.ui_focus(settings.endpoint == "" and endpoint or save)
    return dialog
end

-- Show the tool approval prompt.
--@param owner integer Owner window handle.
--@param request table Approval request: kind, reason and description.
--@param on_answer function Called once with "allow", "always" or "deny".
--@return integer Dialog handle.
--@return function Finish callback taking the answer; repeated calls have no effect.
--@effect Creates a modal dialog.
function M.approval(owner, request, on_answer)
    local width, height = 560, 340
    local dialog = kit.create("dialog", owner, { text = t("approval_title"), width = width, height = height })
    local kind = t("approval_kind_" .. request.kind)
    local label = kit.create("label", dialog, { text = t("approval_text", kind, t("reason_" .. request.reason)) })
    local detail = kit.create("multiline", dialog, { text = request.description:gsub("\r?\n", "\r\n"), readonly = true, mono = true })
    local allow = kit.create("button", dialog, { text = t("allow"), default = true })
    local always = kit.create("button", dialog, { text = t("allow_session") })
    local deny = kit.create("button", dialog, { text = t("deny") })
    native.ui_move(label, kit.px(16), kit.px(14), kit.px(width - 32), kit.px(20))
    native.ui_move(detail, kit.px(16), kit.px(40), kit.px(width - 32), kit.px(height - 96))
    native.ui_move(allow, kit.px(16), kit.px(height - 42), kit.px(100), kit.px(26))
    native.ui_move(always, kit.px(124), kit.px(height - 42), kit.px(170), kit.px(26))
    native.ui_move(deny, kit.px(width - 116), kit.px(height - 42), kit.px(100), kit.px(26))
    if request.reason ~= request.kind then native.ui_enable(always, false) end
    local answered = false
    -- Close the prompt and report the answer exactly once.
    --@param answer string "allow", "always" or "deny".
    --@return nil No return value.
    local function finish(answer)
        if answered then return end
        answered = true
        kit.close_modal(dialog)
        on_answer(answer)
    end
    -- Approve once.
    --@param event table Native event (unused).
    --@return nil No return value.
    kit.on(allow, "click", function(event) finish("allow") end)
    -- Approve this kind of action for the rest of the session.
    --@param event table Native event (unused).
    --@return nil No return value.
    kit.on(always, "click", function(event) finish("always") end)
    -- Refuse the action.
    --@param event table Native event (unused).
    --@return nil No return value.
    kit.on(deny, "click", function(event) finish("deny") end)
    -- Treat closing the window as a refusal.
    --@param event table Native event (unused).
    --@return nil No return value.
    kit.on(dialog, "close", function(event) finish("deny") end)
    -- Treat Esc as a refusal.
    --@param event table Native event (unused).
    --@return nil No return value.
    kit.on(dialog, "cancel", function(event) finish("deny") end)
    -- Treat Enter as approval of this one action.
    --@param event table Native event (unused).
    --@return nil No return value.
    kit.on(dialog, "ok", function(event) finish("allow") end)
    kit.show_modal(dialog, owner)
    native.ui_focus(allow)
    return dialog, finish
end

-- Show the saved conversation picker.
--@param owner integer Owner window handle.
--@param data_dir string Data folder holding the sessions.
--@param on_open function Called with the chosen session id.
--@return integer|nil Dialog handle, or nil when there is nothing to open.
--@effect Creates a modal dialog; Delete removes a session file after confirmation.
function M.open_session(owner, data_dir, on_open)
    local list = sessions.list(data_dir)
    if #list == 0 then
        native.ui_message(owner, t("open_title"), t("no_sessions"), "info")
        return nil
    end
    local width, height = 560, 150
    local dialog = kit.create("dialog", owner, { text = t("open_title"), width = width, height = height })
    local combo = kit.create("combo", dialog)
    local where = kit.create("label", dialog, { text = "", ellipsis = true })
    local open = kit.create("button", dialog, { text = t("open"), default = true })
    local delete = kit.create("button", dialog, { text = t("delete") })
    local cancel = kit.create("button", dialog, { text = t("cancel") })
    -- Fill the drop-down list from the current session list.
    --@param none Uses the enclosing list.
    --@return nil No return value.
    local function fill()
        local labels = {}
        for index, item in ipairs(list) do
            labels[index] = os.date("%Y-%m-%d %H:%M", item.updated) .. "   " .. (item.title ~= "" and item.title or t("untitled"))
        end
        native.ui_items(combo, labels, 1)
        native.ui_text(where, list[1] and list[1].workspace or "")
    end
    fill()
    native.ui_move(combo, kit.px(16), kit.px(16), kit.px(width - 32), kit.px(300))
    native.ui_move(where, kit.px(16), kit.px(50), kit.px(width - 32), kit.px(20))
    native.ui_move(open, kit.px(width - 224), kit.px(height - 42), kit.px(100), kit.px(26))
    native.ui_move(cancel, kit.px(width - 116), kit.px(height - 42), kit.px(100), kit.px(26))
    native.ui_move(delete, kit.px(16), kit.px(height - 42), kit.px(100), kit.px(26))
    -- Show the workspace of the highlighted conversation.
    --@param event table Native event (unused).
    --@return nil No return value.
    kit.on(combo, "select", function(event)
        local item = list[native.ui_index(combo)]
        native.ui_text(where, item and item.workspace or "")
    end)
    -- Open the highlighted conversation.
    --@param event table Native event (unused).
    --@return nil No return value.
    local function do_open(event)
        local item = list[native.ui_index(combo)]
        kit.close_modal(dialog)
        if item then on_open(item.id) end
    end
    kit.on(open, "click", do_open)
    kit.on(dialog, "ok", do_open)
    -- Close without opening.
    --@param event table Native event (unused).
    --@return nil No return value.
    local function close(event)
        kit.close_modal(dialog)
    end
    kit.on(cancel, "click", close)
    kit.on(dialog, "close", close)
    kit.on(dialog, "cancel", close)
    -- Delete the highlighted conversation after confirmation.
    --@param event table Native event (unused).
    --@return nil No return value.
    --@effect Removes the selected session file only after confirmation and refreshes the list on success.
    kit.on(delete, "click", function(event)
        local position = native.ui_index(combo)
        local item = list[position]
        if not item then return end
        if native.ui_message(dialog, t("delete"), t("delete_confirm"), "yesno") ~= "yes" then return end
        local removed, err = sessions.delete(data_dir, item.id)
        if not removed then
            native.ui_message(dialog, t("delete"), tostring(err), "error")
            return
        end
        table.remove(list, position)
        if #list == 0 then
            kit.close_modal(dialog)
            return
        end
        fill()
    end)
    kit.show_modal(dialog, owner)
    native.ui_focus(combo)
    return dialog
end

return M
