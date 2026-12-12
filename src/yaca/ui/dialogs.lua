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
local secret = require("yaca.secret")
local keys = require("yaca.ui.keys")
local catalog = require("yaca.providers.catalog")
local motion = require("yaca.ui.motion")
local config = require("yaca.config")
local appearance = require("yaca.ui.appearance")
local permission = require("yaca.agent.permission")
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

-- Display service logos only while choosing the type of a new profile.
--@param owner table New-model tab.
--@param choose function Receives the selected catalog index.
--@return nil No return value.
--@effect Creates accessible buttons without reading any saved key or making a request.
function M.providers(owner, choose)
    local form = kit.form(owner, { text = t("add_model"), resize = true, min_width = 356, min_height = 390 })
    local hint = kit.create("label", form, { text = t("service_hint"), muted = true })
    local buttons = {}
    local back = kit.create("button", form, { text = t("connections"), symbol = "prev", left = true, flat = true })
    -- Return to the list while keeping the selected category on the native tab strip.
    --@param event table Activation of the connections link.
    --@return nil No return value.
    --@effect Opens the saved profiles without creating a model.
    kit.on(back, "click", function(event) choose(nil) end)
    for index = 1, catalog.custom do
        local item = catalog.rows[index]
        local id = kit.create("button", form, { text = item and item.title or t("custom_service"), symbol = "provider" })
        native.ui_flag(id, item and 200 + index or 0)
        buttons[index] = id
        -- Open only the chosen service with a fresh, empty key.
        --@param event table Preset click.
        --@return nil No return value.
        --@effect Replaces the chooser with an independent editor.
        kit.on(id, "click", function(event) choose(index) end)
    end
    -- Center a compact service grid and preserve a usable target size on a narrow screen.
    --@param w integer Form width.
    --@param h integer Form height.
    --@return nil No return value.
    --@effect Positions the heading and service buttons together.
    kit.reflow(form, function(w, h)
        local columns = w >= 824 and 4 or w >= 540 and 3 or 2
        local n = (#buttons + columns - 1) // columns
        local step = w >= 540 and 52 or 42
        kit.place(back, 12, 6, 190, 30)
        local x, y, width = kit.group(form, 1, t("select_service"), 12, 42, w - 24, 75 + n * step)
        kit.place(hint, x, y, width, 36)
        for i, id in ipairs(buttons) do
            local cell = (width + 8) // columns
            kit.place(id, x + (i - 1) % columns * cell, y + 36 + (i - 1) // columns * step, cell - 8, step - 6)
        end
    end)
    kit.show_modal(form, owner)
    native.ui_focus(buttons[1])
end

-- Edit one connection without exposing protocol or URL fields for a built-in service.
--@param owner table Document for this connection.
--@param settings table Stable profile identity.
--@param on_saved function Applies a validated record to its current list position.
--@param navigate function Routes to the connection list.
--@return integer Live form handle.
--@effect Validates ongoing edits and starts a network probe only on an explicit click.
function M.settings(owner, settings, on_saved, navigate)
    local provider = settings.preset or catalog.index(settings)
    local service = catalog.rows[provider]
    local form = kit.form(owner, { text = t("settings_title"), resize = true, min_width = 464, min_height = service and 554 or 594 })
    local heading = kit.create("label", form, { text = service and service.title or t("custom_service"), heading = true })
    local list = kit.create("button", form, { text = t("connections"), symbol = "next", flat = true })
    local labels, inputs = {}, {}
    -- Add one aligned property with its accessible label.
    --@param id string Property key.
    --@param label string Caption key.
    --@param kind string Native field type.
    --@param options table|nil Initial values.
    --@return integer Field handle.
    --@effect Registers a pair of controls for layout and validation.
    local function property(id, label, kind, options)
        labels[id] = kit.create("label", form, { text = t(label) })
        inputs[id] = kit.create(kind, form, options)
        return inputs[id]
    end
    local protocol, endpoint, name, model, ids, selected
    if service then
        ids, selected = catalog.models(provider, settings.model)
        model = property("model", "model_name", "combo")
        local options, icons = { table.unpack(ids) }, {}
        for i = 1, #ids do icons[i] = provider + 200 end
        options[#options + 1] = t("custom_model")
        kit.items(model, options, selected, icons)
        name = property("name", "model_name", "edit")
    else
        protocol = property("protocol", "protocol", "combo")
        kit.items(protocol, PROTOCOL_LABELS, index_of(PROTOCOLS, settings.protocol))
        endpoint = property("endpoint", "endpoint", "edit", { text = settings.endpoint })
        name = property("name", "model_name", "edit", { text = settings.model })
    end
    local available = secret.windows_available()
    local locked, replacing = secret.mode(settings) ~= "plain", false
    local method = secret.mode(settings)
    if settings.new or not locked and (settings.api_key or "") == "" then method = available and "windows" or "password" end
    local methods = (available or method == "windows") and { "windows", "password", "plain" } or { "password", "plain" }
    local names = {}
    for i, id in ipairs(methods) do names[i] = t("key_" .. id) end
    local storage = property("storage", "key_storage", "combo")
    kit.items(storage, names, index_of(methods, method))
    local levels = catalog.efforts(settings)
    local level_labels = {}
    for i, level in ipairs(levels) do level_labels[i] = t("effort_" .. level) end
    local effort = kit.create("combo", form)
    local effort_label = kit.create("label", form, { text = t("effort") })
    kit.items(effort, level_labels, index_of(levels, settings.effort))
    native.ui_enable(effort, #levels > 1)
    local key = property("key", "api_key", "edit", { text = locked and "" or settings.api_key, password = true })
    local protect = kit.create("button", form, { text = t("key_set") })
    local replace = kit.create("button", form, { text = t("key_replace") })
    local advice = kit.create("label", form, { text = t("key_choices"), small = true, muted = true })
    local reveal = kit.create("check", form, { text = t("show_key") })
    local privacy = kit.create("label", form, { muted = true, small = true })
    local fields = { { "context_window", "context_window" }, { "max_tokens", "max_output" }, { "timeout", "timeout" } }
    for _, f in ipairs(fields) do property(f[1], f[2], "edit", { text = tostring(settings[f[1]]) }) end
    local proxy = property("proxy", "proxy", "edit", { text = settings.proxy })
    local test = kit.create("button", form, { symbol = "light", text = t("test"), flat = true })
    local result = kit.create("label", form, { muted = true, end_ellipsis = true })
    local busy, cancel_probe, custom_name, width, height
    -- Align credentials above optional connection tuning. Never create hidden credentials for another service.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Resizes the dialog in response to service-specific inputs and page size.
    local function layout(w, h)
        width, height = w, h
        local stacked = w < 670
        local rows = service and (custom_name and 4 or 3) or 5
        local height = 105 + rows * 36 + (stacked and 57 or 0)
        local x, y, body = kit.group(form, 1, t("model_access_group"), 12, 44, w - 24, height)
        local caption = body >= 550 and 146 or 113
        kit.place(heading, 14, 10, w - 208, 28)
        kit.place(list, w - 191, 7, 176, 30)
        for _, id in ipairs({ "protocol", "endpoint", "model", "name", "storage", "key" }) do
            if inputs[id] then
                local show = id ~= "name" or not service or custom_name == true
                native.ui_show(inputs[id], show)
                native.ui_show(labels[id], show and not (id == "name" and service))
                if show then
                    kit.place(labels[id], x, y + 6, caption - 4, 24)
                    if id == "storage" then
                        local ex = stacked and x or x + body - 231
                        local ey = stacked and y + 36 or y
                        kit.place(effort_label, ex, ey + 6, stacked and caption or 98, 22)
                        kit.place(effort, stacked and x + caption or ex + 100, ey, stacked and body - caption or 131, 220)
                    end
                    kit.place(inputs[id], x + caption, y, body - caption - (id == "storage" and not stacked and 243 or id == "key" and (locked and 240 or method == "password" and 196 or 78) or 0),
                        (id == "protocol" or id == "model" or id == "storage") and 220 or 31)
                    if id == "key" then
                        native.ui_show(protect, locked or method == "password")
                        native.ui_show(replace, locked)
                        native.ui_show(reveal, not locked)
                        native.ui_enable(key, not locked and not busy)
                        native.ui_enable(storage, not locked and not busy)
                        native.ui_text(protect, t(locked and "key_unlock" or secret.mode(settings) == "password" and "key_redo" or "key_set"))
                        kit.place(reveal, x + body - 72, y, 72, 30)
                        kit.place(protect, x + body - (locked and 234 or 190), y, 112, 31)
                        kit.place(replace, x + body - 116, y, 116, 31)
                    end
                    y = y + (id == "storage" and stacked and 72 or 36)
                end
            end
        end
        native.ui_text(privacy, t(method == "password" and "key_portable" or method == "windows" and "key_local" or "key_warning"))
        local advice_h = stacked and 38 or 23
        kit.place(advice, x, y + 2, body, advice_h)
        kit.place(privacy, x, y + advice_h + 3, body, 42)
        x, y, body = kit.group(form, 2, t("network_options"), 12, 53 + height, w - 24, 187)
        local col = (body + 12) // 3
        for i, f in ipairs(fields) do
            local left = x + (i - 1) * col
            kit.place(labels[f[1]], left, y, col - 12, 21)
            kit.place(inputs[f[1]], left, y + 23, col - 12, 30)
        end
        kit.place(labels.proxy, x, y + 70, caption, 22)
        kit.place(proxy, x + caption, y + 64, body - caption, 30)
        kit.place(test, x, y + 104, 30, 30)
        kit.place(result, x + 36, y + 109, body - 38, 44)
    end
    kit.reflow(form, layout)
    -- Keep a secret associated with its scheme, host and port.
    --@param url string Editable endpoint.
    --@return string|nil Normalized authority.
    local function origin(url)
        local address = http.parse_url(util.trim(url))
        if address then return address.scheme .. "://" .. address.host:lower() .. ":" .. address.port end
    end
    local authority = origin(settings.endpoint)
    -- Validate a complete form without changing the previous working record.
    --@param none Reads this editor only.
    --@return table|nil Connection snapshot.
    --@return string|nil Validation reason.
    --@effect Clears the previous key after a custom server origin change.
    local function collect()
        local selected_protocol = service and (service.protocol or "openai") or PROTOCOLS[native.ui_index(protocol)]
        local url = service and settings.endpoint or native.ui_text(endpoint)
        local candidate = { protocol = selected_protocol, endpoint = catalog.resolve(url, selected_protocol),
            effort = levels[native.ui_index(effort)] or "default",
            model = model and ids[native.ui_index(model)] or util.trim(native.ui_text(name)),
            api_key = util.trim(native.ui_text(key)), proxy = util.trim(native.ui_text(proxy)), protected_key = "", key_hint = "" }
        local host = origin(candidate.endpoint)
        if not host then return nil, t("bad_address") end
        if locked then
            if authority ~= host then return nil, t("new_key") end
            candidate.protected_key, candidate.key_hint = settings.protected_key, settings.key_hint
        elseif replacing and candidate.api_key == "" then return nil, t("missing_key") end
        if authority and authority ~= host and candidate.api_key ~= "" and candidate.api_key == secret.peek(settings) then
            authority = host
            native.ui_text(key, "")
            return nil, t("new_key")
        end
        authority = host
        local issue = config.missing(candidate)
        if issue then return nil, t(issue) end
        for _, f in ipairs(fields) do
            local n = config.number(f[1], native.ui_text(inputs[f[1]]))
            if not n then return nil, t("invalid_value", t(f[2]), table.unpack(config.LIMITS[f[1]])) end
            candidate[f[1]] = n
        end
        if candidate.proxy ~= "" and not http.parse_proxy(candidate.proxy) then return nil, t("invalid_proxy") end
        return candidate
    end
    -- Update the probe without stealing focus from another document.
    --@param state table Per-profile probe state.
    --@param error_text string|nil Validation error.
    --@return nil No return value.
    --@effect Enables editing only when the probe for this snapshot has finished.
    local function display(state, error_text)
        busy = state.flag == 4
        for _, control in pairs(inputs) do native.ui_enable(control, not busy) end
        native.ui_enable(reveal, not busy)
        native.ui_enable(storage, not busy and not locked)
        native.ui_enable(key, not busy and not locked)
        native.ui_enable(protect, not busy)
        native.ui_enable(replace, not busy)
        probe.paint(test, state)
        native.ui_text(result, error_text or state.detail or t(locked and "key_locked" or service and "model_access" or "live"))
    end
    -- Publish a valid record without ever sending a protected value through a plaintext field.
    --@param row table Complete candidate.
    --@return table|nil Persisted record.
    --@effect Writes the selected storage representation and refreshes live settings.
    local function commit(row)
        local ok, err = on_saved(row)
        owner.invalid = not ok
        if not ok then display({ text = t("test"), flag = 0 }, tostring(err)) return end
        display(probe.get(row))
        return row
    end
    -- Apply the selected storage mode. A new password requires explicit entry before any write.
    --@param none Reads the complete form.
    --@return table|nil Published profile ready for a connection test.
    --@effect Retains the previous credential on failed validation or protection, never downgrading silently.
    local function apply()
        if busy then return end
        local row, reason = collect()
        if row and row.api_key ~= "" and method ~= "plain" then
            if method == secret.mode(settings) and row.api_key == secret.peek(settings) then
                row.api_key, row.protected_key, row.key_hint = "", settings.protected_key, settings.key_hint
            elseif method == "windows" then
                if not secret.windows(row, row.api_key) then row, reason = nil, t("key_failed") end
            else row, reason = nil, t("key_set_first") end
        end
        if row then return commit(row) end
        owner.invalid = true
        display({ text = t("test"), flag = 0 }, t("not_applied", reason))
    end
    -- Coalesce typing without committing a stale connection test result.
    --@param event table Edit notification.
    --@return nil No return value.
    --@effect Arms validation, clearing the old lamp.
    local function changed(event)
        if busy then return end
        probe.paint(test, { text = t("test"), flag = 0 })
        kit.edited(owner, apply)
    end
    for _, control in pairs(inputs) do kit.on(control, "change", changed) end
    kit.on(effort, "select", changed)
    if service then
        -- Changing a model within one service retains its API key and never substitutes another host.
        --@param event table Model selection notification.
        --@return nil No return value.
        --@effect Shows manual entry only on the explicit Other choice and validates current fields.
        kit.on(model, "select", function(event)
            custom_name = not ids[native.ui_index(model)]
            layout(width, height)
            if custom_name then native.ui_focus(name) end
            apply()
        end)
    else kit.on(protocol, "select", changed) end
    -- Switch storage only after deliberate plaintext confirmation. A locked key must be opened first.
    --@param event table Selection change.
    --@return nil No return value.
    --@effect Changes guidance and applies valid records or waits for password entry.
    kit.on(storage, "select", function(event)
        local next_method = methods[native.ui_index(storage)]
        if next_method == "plain" and method ~= "plain" and
            native.ui_message(owner.root, t("key_storage"), t("key_confirm_plain"), "yesno") ~= "yes" then
            native.ui_index(storage, index_of(methods, method))
            return
        end
        method = next_method
        layout(width, height)
        if native.ui_text(key) ~= "" then apply() end
    end)
    -- Restore a verified key into the masked field, or protect a new value with a password.
    --@param event table Unlock or set password action.
    --@return nil No return value.
    --@effect Opens a protected prompt, retaining unsaved text on failure or cancel.
    kit.on(protect, "click", function(event)
        if locked then
            -- Load the secret for explicit editing only after successful authentication.
            --@param none Uses this profile's verified in-memory value.
            --@return nil No return value.
            --@effect Enables the masked editor without revealing its contents.
            local function unlock()
                locked = false
                native.ui_text(key, secret.peek(settings))
                layout(width, height)
                display(probe.get(settings))
                native.ui_focus(key)
            end
            if keys.ready(owner.root, settings, unlock) then unlock() end
            return
        end
        kit.flush(owner)
        local row, reason = collect()
        if not row or row.api_key == "" then native.ui_text(result, reason or t("missing_key")) return end
        row.key_hint = settings.key_hint or ""
        -- The worker has replaced the raw key in this private candidate before publication.
        --@param none Uses the authenticated candidate.
        --@return nil No return value.
        --@effect Updates the sealed profile and enables a later password change.
        keys.dialog(owner.root, row, row.api_key, function()
            if commit(row) then layout(width, height) end
        end)
    end)
    -- Allow the user to replace an unavailable device-bound key without requesting the old account.
    --@param event table Replace action.
    --@return nil No return value.
    --@effect Starts an empty masked edit. A valid replacement is required before this profile can be updated.
    kit.on(replace, "click", function(event)
        locked, replacing = false, true
        method = secret.windows_available() and "windows" or "password"
        native.ui_index(storage, index_of(methods, method))
        native.ui_text(key, "")
        layout(width, height)
        display({ flag = 0, text = t("test") }, t("missing_key"))
        native.ui_focus(key)
    end)
    -- Toggle the current key's mask.
    --@param event table Check box click.
    --@return nil No return value.
    --@effect Changes the native display only.
    kit.on(reveal, "click", function(event) native.ui_password(key, not native.ui_checked(reveal)) end)
    -- Test the validated snapshot with a synthetic ping.
    --@param event table Indicator click.
    --@return nil No return value.
    --@effect Starts an independent network worker.
    kit.on(test, "click", function(event)
        if busy then return end
        kit.flush(owner)
        local row = apply()
        if not row then return end
        -- Probe only the authenticated version of the current snapshot.
        --@param none Captures the validated record.
        --@return nil No return value.
        --@effect Starts a synthetic ping and tracks its cancellation.
        local function begin() cancel_probe = probe.run(row, display) end
        if keys.ready(owner.root, row, begin) then begin() end
    end)
    -- Open the connection ordering page.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Retains this editor while displaying its catalog.
    kit.on(list, "click", function(event) navigate("connections") end)
    -- Cancel a pending check before dropping the document.
    --@param event table Close notification.
    --@return nil No return value.
    --@effect Detaches network callbacks and releases the form.
    kit.on(form, "close", function(event)
        if cancel_probe then cancel_probe() end
        kit.close_modal(form)
    end)
    -- Restore only completed results for this exact connection.
    --@param event table|nil Activation or initial display.
    --@return nil No return value.
    --@effect Refreshes the indicator without discarding invalid edits.
    local function reload(event)
        if not owner.invalid and not busy then display(probe.get(settings)) end
    end
    kit.on(form, "reload", reload)
    reload()
    kit.show_modal(form, owner)
    native.ui_focus(model or endpoint)
    return form
end

-- Review a proposed tool action, its consequences and the scope of any lasting permission.
--@param owner integer Main window handle.
--@param request table Approval kind, reason, description, tool name and workspace.
--@param on_answer function Called once with the manual decision or the separate review verdict.
--@return integer Dialog handle.
--@return function Idempotent completion callback.
--@return function Updates the countdown or hands the pending action to the user.
--@effect Creates a modal dialog with denial focused by default.
function M.approval(owner, request, on_answer)
    local dialog = kit.create("dialog", owner, { text = t("approval_title"), width = 600, height = 394 })
    native.ui_frame(dialog, 0, kit.px(330))
    local heading = t("approval_kind_" .. request.kind) .. "  (" .. request.tool .. ")"
    child(dialog, "label", { text = heading, heading = true }, 24, 12, 552, 29)
    child(dialog, "label", { text = t("reason_" .. request.reason), muted = true }, 24, 43, 552, 22)
    child(dialog, "label", { text = request.workspace, ellipsis = true, small = true }, 24, 66, 552, 21)
    local preview = child(dialog, "rich", {}, 24, 91, 552, 184)
    local ink = require("yaca.ui.ink")
    native.ui_reading(preview, true)
    for _, line in ipairs(util.lines(util.lf(request.description))) do
        for _, part in ipairs(ink.line(line, false, true, request.tool)) do
            native.ui_rich_append(preview, part.text, part.style)
        end
    end
    native.ui_reading(preview, false, 0)
    child(dialog, "label", { text = t((request.kind == "exec" or request.kind == "lua") and "scope_note" or "approve_once"),
        muted = true, small = true }, 24, 286, 552, 40)
    local allow = child(dialog, "button", { text = t("allow") }, 358, 345, 104, 34)
    local deny = child(dialog, "button", { text = t("deny"), primary = true }, 472, 345, 104, 34)
    local status = child(dialog, "label", { muted = true, small = true }, 20, 341, 330, 44)
    local answered = false
    -- Show the deadline or explain why this action now needs explicit confirmation.
    --@param phase string Current independent review state.
    --@param seconds integer|nil Remaining seconds while checking.
    --@return nil No return value.
    --@effect Changes only the footer and never changes the default denial action.
    local function progress(phase, seconds)
        if answered then return end
        native.ui_text(status, phase == "checking" and t("review_checking", seconds)
            or t(phase == "timeout" and "review_timeout" or "review_manual"))
    end
    -- Close before resuming the agent so that a second approval can open immediately.
    --@param answer string User choice or model verdict for this action only.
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
    return dialog, finish, progress
end

-- Manage a complete or marked conversation catalog without loading message bodies.
--@param owner table Detail page.
--@param app table Application providing shared file operations.
--@param marked boolean True to restrict search to marked conversations.
--@return integer Native form id.
--@effect Registers storage, clipboard, search and navigation actions for the selected record.
function M.open_session(owner, app, marked)
    navigation.refresh(app)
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
        kit.items(results, rows, active, signals)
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

-- Preview the effective palette, motion and reading size inside the Settings viewport.
--@param owner table Appearance section.
--@param settings table Shared preferences.
--@param on_saved function Applies the palette without rebuilding any document.
--@return integer Form handle.
--@effect Updates valid display choices immediately. Windows high contrast takes precedence.
function M.appearance(owner, settings, on_saved)
    local form = kit.form(owner, { text = t("appearance"), resize = true, min_width = 454, min_height = 468 })
    local mode_label = kit.create("label", form, { text = t("mode") })
    local mode = kit.create("combo", form)
    kit.items(mode, { t("time"), t("light"), t("dark") }, index_of(appearance.modes, settings.theme))
    local start_label = kit.create("label", form, { text = t("light_start") })
    local end_label = kit.create("label", form, { text = t("light_end") })
    local start = kit.create("edit", form, { mono = true })
    local finish = kit.create("edit", form, { mono = true })
    local hint = kit.create("label", form, { muted = true, small = true })
    local size_label = kit.create("label", form, { text = t("reading_size") })
    local size = kit.create("combo", form)
    local steps = { 85, 100, 110, 125, 150 }
    kit.items(size, { "85%", "100%", "110%", "125%", "150%" }, index_of(steps, settings.text_scale))
    local contrast = kit.create("check", form, { text = t("contrast") })
    local compact = kit.create("check", form, { text = t("compact_ui") })
    local animate = kit.create("check", form, { text = t("animate") })
    local effects = kit.create("check", form, { text = t("animations") })
    native.ui_checked(effects, settings.animations ~= false)
    native.ui_tip(effects, t("animation_hint"))
    local note = kit.create("label", form, { text = t("theme_hint"), small = true, muted = true })
    local preview = kit.create("rich", form)
    owner.mark = { hero = kit.create("logo", form), shown = true, reduced = not settings.animate }
    native.ui_checked(contrast, settings.high_contrast)
    native.ui_checked(compact, settings.compact)
    native.ui_checked(animate, settings.animate)
    native.ui_rich_append(preview, "yaca\r", { bold = true, color = { 0x112b91, 0xa7bdff } })
    native.ui_rich_append(preview, t("preview_text"), {})
    native.ui_rich_top(preview)
    -- Fit the visual sample below the controls without allocating a separate window.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Keeps labels and controls aligned in two columns.
    kit.reflow(form, function(w, h)
        local x, y, span = kit.group(form, 1, t("appearance"), 12, 6, w - 24, 172)
        local half = (span - 20) // 2
        local right = x + half + 20
        kit.place(mode_label, x, y + 6, 131, 22)
        kit.place(mode, x + 138, y, math.min(232, span - 138), 164)
        kit.place(start_label, x, y + 40, half, 21)
        kit.place(end_label, right, y + 40, half, 21)
        kit.place(start, x, y + 64, math.min(half, 216), 29)
        kit.place(finish, right, y + 64, math.min(half, 216), 29)
        kit.place(hint, x, y + 102, span, 38)
        x, y, span = kit.group(form, 2, t("display_options"), 12, 187, w - 24, 156)
        kit.place(size_label, x, y + 6, 131, 23)
        kit.place(size, x + 138, y, math.min(180, span - 138), 194)
        kit.place(contrast, x, y + 40, half, 24)
        kit.place(compact, right, y + 40, half, 24)
        kit.place(effects, x, y + 69, half, 24)
        kit.place(animate, right, y + 69, half, 24)
        kit.place(note, x, y + 96, span, 30)
        local available = math.min(h - 360, 216)
        x, y, span = kit.group(form, 3, t("preview_group"), 12, 352, w - 24, available)
        local size_px = math.min(140, available - 35)
        kit.place(owner.mark.hero, x, y + (available - 35 - size_px) // 2, size_px, size_px)
        local text_h = math.min(86, available - 36)
        kit.place(preview, x + size_px + 22, y + (available - 36 - text_h) // 2, span - size_px - 30, text_h)
    end)
    -- Update the schedule editors after a clock format change.
    --@param event table|nil Activation or first display.
    --@return nil No return value.
    --@effect Preserves an incomplete schedule while reformatting valid values.
    local function reload(event)
        if not owner.invalid then
            native.ui_text(start, appearance.clock(appearance.minutes(settings.light_start), settings.clock12))
            native.ui_text(finish, appearance.clock(appearance.minutes(settings.light_end), settings.clock12))
            native.ui_text(hint, t(settings.clock12 and "hours_hint_12" or "hours_hint"))
        end
        native.ui_enable(start, settings.theme == "time")
        native.ui_enable(finish, settings.theme == "time")
        native.ui_enable(animate, settings.animations ~= false)
    end
    -- Validate the interval before updating the display.
    --@param event table Native control notification.
    --@return nil No return value.
    --@effect Restarts the scheduled palette only when the appearance changes.
    local function changed(event)
        local theme = appearance.modes[native.ui_index(mode)]
        native.ui_enable(start, theme == "time")
        native.ui_enable(finish, theme == "time")
        local from, until_time = appearance.schedule(native.ui_text(start), native.ui_text(finish))
        owner.invalid = theme == "time" and not from
        native.ui_text(hint, t(owner.invalid and "bad_hours" or settings.clock12 and "hours_hint_12" or "hours_hint"))
        native.ui_enable(animate, native.ui_checked(effects))
        local changes = { theme = theme, animate = native.ui_checked(animate), animations = native.ui_checked(effects),
            compact = native.ui_checked(compact),
            text_scale = steps[native.ui_index(size)], high_contrast = native.ui_checked(contrast),
            light_start = from, light_end = until_time }
        local different = false
        for key, value in pairs(changes) do if settings[key] ~= value then different = true end end
        if not different then return end
        local ok, err = config.change(settings, changes)
        if not ok then owner.invalid = true native.ui_text(hint, tostring(err)) return end
        on_saved()
    end
    kit.on(form, "reload", reload)
    kit.on(mode, "select", changed)
    kit.on(size, "select", changed)
    for _, control in ipairs({ start, finish }) do kit.on(control, "change", changed) end
    for _, control in ipairs({ contrast, compact, animate, effects }) do kit.on(control, "click", changed) end
    reload()
    kit.show_modal(form, owner)
    motion.set(owner.mark, "welcome")
    native.ui_focus(mode)
    return form
end

-- Configure a pinned SSH target. Only a complete validated record can replace the previous one.
--@param owner table SSH tab.
--@param settings table Current portable preferences.
--@param saved function Applies the new target to idle conversations.
--@return integer Form handle.
--@effect Persists public fields only. The password remains local to this process.
function M.ssh(owner, settings, saved)
    local ssh = require("yaca.agent.ssh")
    local dialog = kit.form(owner, { text = t("ssh_title"), resize = true, min_width = 450, min_height = 435 })
    local edits, labels = {}, {}
    local order = { "alias", "host", "port", "user", "fingerprint", "key", "secret" }
    for _, name in ipairs(order) do
        labels[name] = kit.create("label", dialog, { text = t(name == "fingerprint" and "ssh_pin" or "ssh_" .. name) })
        edits[name] = kit.create("edit", dialog, { text = tostring(settings.ssh[name] or ""), password = name == "secret" })
    end
    local hint = kit.create("label", dialog, { text = t("ssh_hint"), muted = true, small = true })
    -- Keep trust and authentication separate from host selection. Reserve the full field for the fingerprint.
    --@param w integer Logical page width.
    --@param h integer Logical page height.
    --@return nil No return value.
    --@effect Resizes the active editor without rereading credentials.
    kit.reflow(dialog, function(w, h)
        local x, y, span = kit.group(dialog, 1, t("server_settings"), 12, 6, w - 24, 186)
        local label = math.min(158, span // 3)
        for i, name in ipairs(order) do
            if i == 5 then x, y, span = kit.group(dialog, 2, t("authentication"), 12, 201, w - 24, 222) end
            kit.place(labels[name], x, y + 6, label - 5, 23)
            local field_width = name == "port" and 100 or span - label
            kit.place(edits[name], x + label, y, field_width, 30)
            y = y + 37
        end
        kit.place(hint, x, y + 5, span, 72)
    end)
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
    local dialog = kit.form(owner, { text = title, resize = true, min_width = 454, min_height = 368 })
    local empty = kit.create("label", dialog, { text = t("connection_empty"), muted = true })
    local hint = kit.create("label", dialog, { text = t("order_hint"), muted = true })
    local list = kit.create("list", dialog, { reorder = true, row_height = 35 })
    local note = kit.create("label", dialog, { text = t("connections_hint"), muted = true, small = true })
    local detail = kit.create("label", dialog, { muted = true, end_ellipsis = true })
    local check = kit.create("button", dialog, { text = t("test"), symbol = "light", flat = true })
    local up = kit.create("button", dialog, { text = t("move_up") })
    local down = kit.create("button", dialog, { text = t("move_down") })
    local add = kit.create("button", dialog, { text = t("add_connection"), primary = true })
    local modify = kit.create("button", dialog, { text = t("edit_connection") })
    local remove = kit.create("button", dialog, { text = t("delete"), danger = true })
    local cancel_probe, running, dots, selected
    local last_width, last_height, last_count
    -- Size the priority list and its vertical action column as one property group.
    --@param w integer Logical page width.
    --@param h integer Logical page height.
    --@return nil No return value.
    --@effect Keeps all row operations beside the selection and the probe below it.
    local function arrange(w, h)
        local count = #app.profiles
        last_width, last_height, last_count = w, h, count
        local bottom = math.min(h, math.max(371, 187 + count * 35))
        local x, y, span = kit.group(dialog, 1, title, 12, 6, w - 24, count == 0 and 103 or bottom - 19)
        local edge = x + span - 112
        for _, control in ipairs({ hint, list, modify, remove, up, down, note, check, detail }) do
            native.ui_show(control, count > 0)
        end
        native.ui_show(empty, count == 0)
        if count == 0 then
            kit.place(empty, x, y + 8, span - 128, 55)
            kit.place(add, edge, y + 2, 112, 30)
            return
        end
        kit.place(hint, x, y, span, 26)
        kit.place(add, edge, y + 30, 112, 30)
        kit.place(modify, edge, y + 66, 112, 30)
        kit.place(remove, edge, y + 102, 112, 30)
        kit.place(up, edge, y + 154, 112, 30)
        kit.place(down, edge, y + 190, 112, 30)
        kit.place(list, x, y + 30, span - 124, bottom - 174)
        kit.place(note, x, bottom - 97, span, 33)
        kit.place(check, x, bottom - 63, 30, 30)
        kit.place(detail, x + 36, bottom - 58, span - 36, 26)
    end
    kit.reflow(dialog, arrange)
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
        if last_count ~= #rows then native.ui_layout(dialog, arrange, last_width, last_height) end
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
            local result, brand = status(item), catalog.index(item)
            icons[i] = (brand < catalog.custom and 200 + brand or 0) + result.flag * 65536
            local label = (catalog.rows[brand] and catalog.rows[brand].title or t("custom_service")) .. "     " .. item.model
            rows[i] = i .. "     " .. util.truncate(label, 320) .. "\t" .. (result.flag > 0 and result.text or "")
            if selected == item then index = i end
        end
        kit.items(list, rows, index, icons)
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
        -- Retry exactly this row after authentication; the modal dialog prevents reselection.
        --@param none Uses the original button and settings section.
        --@return nil No return value.
        --@effect Restarts the user-requested probe only on a successful unlock.
        local function retry() kit.dispatch({ id = check, type = "click" }) end
        if not keys.ready(owner.root, selected, retry) then return end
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
    display()
    kit.show_modal(dialog, owner)
    native.ui_focus(#app.profiles == 0 and add or list)
    return dialog
end

-- Display general Windows preferences separately from tool rules and editor behavior.
--@param owner table General section.
--@param settings table Portable preferences.
--@param saved function Applies valid changes to all views.
--@return nil No return value.
--@effect Updates only general settings, leaving model and permission drafts untouched.
function M.options(owner, settings, saved)
    local form = kit.form(owner, { text = t("general"), resize = true, min_width = 452, min_height = 515 })
    local language, languages = settings.language, {}
    for i, text in ipairs({ t("language_auto"), "简体中文", "English" }) do
        languages[i] = kit.create("check", form, { text = text, radio = true, first = i == 1 })
        native.ui_checked(languages[i], LANGUAGES[i] == language)
    end
    local clock_label = kit.create("label", form, { text = t("time_format") })
    local clock = kit.create("combo", form)
    kit.items(clock, { t("hours_24"), t("hours_12") }, settings.clock12 and 2 or 1)
    local date_label = kit.create("label", form, { text = t("date_format") })
    local date = kit.create("combo", form)
    kit.items(date, { "yyyy-MM-dd", "yyyy/MM/dd", "dd/MM/yyyy", "MM/dd/yyyy" }, settings.date_style)
    local sample = kit.create("label", form, { muted = true })
    local restart = kit.create("label", form, { text = "*  " .. t("restart_language"), small = true, muted = true })
    local tray = kit.create("check", form, { text = t("tray") })
    native.ui_checked(tray, settings.tray)
    local sidebar = kit.create("check", form, { text = t("show_sidebar") })
    native.ui_checked(sidebar, settings.sidebar)
    local startup = kit.create("check", form, { text = t("update_auto") })
    native.ui_checked(startup, settings.automatic)
    local directory = kit.create("label", form, { text = settings.data_dir, ellipsis = true })
    local open_data = kit.create("button", form, { text = t("open_data"), symbol = "folder" })
    native.ui_tip(directory, settings.data_dir)
    -- Open only the local data directory of this running portable copy.
    --@param event table Button activation.
    --@return nil No return value.
    --@effect Asks Explorer to open the folder and reports any error in the active form.
    kit.on(open_data, "click", function(event)
        local ok, err = native.ui_file(owner.root, settings.data_dir, "folder")
        if not ok then native.ui_message(form, t("data_files"), tostring(err), "error") end
    end)
    local count_label = kit.create("label", form, { text = t("recent_limit") })
    local count = kit.create("edit", form, { text = tostring(settings.recent_limit) })
    local note = kit.create("label", form, { text = t("recent_hint"), small = true, muted = true })
    -- Arrange conventional property groups on a common left edge. Wrap options on small screens.
    --@param w integer Logical page width.
    --@param h integer Logical page height.
    --@return nil No return value.
    --@effect Keeps controls near their captions and preserves a readable width for long paths.
    kit.reflow(form, function(w, h)
        local page = w - 24
        local wide = w >= 760
        local x, y, span = kit.group(form, 1, t("language") .. " *", 12, 6, page, 88)
        local unit = math.min(187, span // 3)
        for i, button in ipairs(languages) do kit.place(button, x + (i - 1) * unit, y, unit - 3, 25) end
        kit.place(restart, x, y + 30, span, 26)
        local col = math.min(150, span // 3)
        local half = (span - 22) // 2
        local right = x + half + 22
        x, y, span = kit.group(form, 2, t("dates"), 12, 103, page, 110)
        kit.place(clock_label, x, y + 5, col, 21)
        kit.place(clock, x + col, y, math.min(205, (wide and half or span) - col), 150)
        local dx, dy = wide and right or x, wide and y or y + 39
        kit.place(date_label, dx, dy + 5, col, 21)
        kit.place(date, dx + col, dy, math.min(205, (wide and half or span) - col), 180)
        native.ui_show(sample, wide)
        kit.place(sample, x + col, y + 43, span - col, 23)
        local offset = wide and -25 or 0
        x, y, span = kit.group(form, 3, t("window_options"), 12, 222, page, 90 + offset)
        kit.place(tray, x, y, wide and half or span, 25)
        kit.place(startup, wide and right or x, wide and y or y + 28, wide and half or span, 25)
        x, y, span = kit.group(form, 4, t("navigation"), 12, 321 + offset, page, 108)
        kit.place(sidebar, x, y, wide and half or span, 26)
        local rx, ry = wide and right or x, wide and y or y + 35
        kit.place(count_label, rx, ry + 6, col, 23)
        kit.place(count, rx + col, ry, 83, 30)
        kit.place(note, wide and x or rx + col + 94, wide and y + 42 or ry + 5,
            wide and span or span - col - 94, 38)
        x, y, span = kit.group(form, 5, t("data_files"), 12, 438 + offset, page, 65)
        kit.place(directory, x, y + 4, span - 184, 22)
        kit.place(open_data, x + span - 176, y - 4, 176, 29)
    end)
    -- Persist independent general choices and reject an out-of-range recent count.
    --@param event table|nil Direct selection or completed typing.
    --@return nil No return value.
    --@effect Updates navigation visibility and tray behavior without changing the active chat.
    local function apply(event)
        local n = config.number("recent_limit", native.ui_text(count))
        local ok, err = config.change(settings, { recent_limit = n, language = language,
            date_style = native.ui_index(date), clock12 = native.ui_index(clock) == 2,
            tray = native.ui_checked(tray), automatic = native.ui_checked(startup), sidebar = native.ui_checked(sidebar) })
        native.ui_text(sample, appearance.stamp(settings, os.time()))
        owner.invalid = not ok or not n
        native.ui_text(note, ok and t(n and "recent_hint" or "bad_count") or tostring(err))
        if ok then saved() end
    end
    for i, button in ipairs(languages) do
        -- Select one explicit program language while indicating the restart boundary.
        --@param event table Language choice.
        --@return nil No return value.
        --@effect Persists the selected language without changing the Windows language.
        kit.on(button, "click", function(event)
            language = LANGUAGES[i]
            apply(event)
            for j, id in ipairs(languages) do native.ui_checked(id, LANGUAGES[j] == settings.language) end
        end)
    end
    native.ui_text(sample, appearance.stamp(settings, os.time()))
    kit.on(clock, "select", apply)
    kit.on(date, "select", apply)
    kit.on(tray, "click", apply)
    kit.on(startup, "click", apply)
    kit.on(sidebar, "click", apply)
    -- Validate the entire number after typing settles.
    --@param event table Edit notification.
    --@return nil No return value.
    --@effect Coalesces changes before publishing.
    kit.on(count, "change", function(event) kit.edited(owner, apply) end)
    -- Follow Ctrl+B changes made outside this section.
    --@param event table Activation event.
    --@return nil No return value.
    --@effect Restores the navigation check mark.
    kit.on(form, "reload", function(event)
        native.ui_checked(sidebar, settings.sidebar)
        native.ui_checked(startup, settings.automatic)
    end)
    kit.show_modal(form, owner)
    native.ui_focus(languages[index_of(LANGUAGES, language)])
end

-- Place one list of three send priorities, keyboard inversion and command prefix under Input.
--@param owner table Input section.
--@param settings table Portable preferences.
--@param saved function Updates current editors.
--@return nil No return value.
--@effect Applies input changes immediately without reordering permission modes.
function M.priorities(owner, settings, saved)
    local form = kit.form(owner, { text = t("send_options"), resize = true, min_width = 428, min_height = 425 })
    local hint = kit.create("label", form, { text = t("order_hint"), muted = true })
    local list = kit.create("list", form, { reorder = true, row_height = 36 })
    local reverse = kit.create("check", form, { text = t("reverse") })
    local info = kit.create("label", form, { text = t("order_help"), muted = true })
    local label = kit.create("label", form, { text = t("prefix") })
    local prefix = kit.create("combo", form)
    local example = kit.create("label", form, { muted = true, small = true })
    kit.items(prefix, config.symbols, index_of(config.symbols, settings.prefix))
    -- Align the fixed key column and place contextual help beneath its list.
    --@param w integer Available width.
    --@param h integer Available height.
    --@return nil No return value.
    --@effect Reflows keyboard preferences.
    kit.reflow(form, function(w, h)
        local x, y, span = kit.group(form, 1, t("send_options"), 12, 6, w - 24, 300)
        kit.place(hint, x, y, span, 26)
        kit.place(list, x, y + 28, span, 108)
        kit.place(reverse, x, y + 145, span, 28)
        kit.place(info, x, y + 181, span, 82)
        x, y, span = kit.group(form, 2, t("command_settings"), 12, 315, w - 24, 108)
        kit.place(label, x, y + 5, 130, 24)
        kit.place(prefix, x + 138, y, 105, 220)
        kit.place(example, x, y + 41, span, 34)
    end)
    -- Show the committed action for each shortcut.
    --@param selected integer Selected priority position.
    --@return nil No return value.
    --@effect Refreshes the list and current prefix example.
    local function display(selected)
        local keys = { settings.reverse and "Shift+Enter" or "Enter", "Ctrl+Enter", "Alt+Enter" }
        local rows = {}
        for i, key in ipairs(settings.order) do rows[i] = i .. "     " .. t("input_" .. key) .. "\t" .. keys[i] end
        kit.items(list, rows, selected)
        native.ui_checked(reverse, settings.reverse)
        native.ui_index(prefix, index_of(config.symbols, settings.prefix))
        native.ui_text(example, t("key_prefix", settings.prefix))
    end
    -- Handle drag or keyboard moves and publish the chosen send priority.
    --@param event table Selection, reorder or check box event.
    --@return nil No return value.
    --@effect Reverts the controls to the last committed state after an error.
    local function apply(event)
        local selected = native.ui_index(list)
        local order = { table.unpack(settings.order) }
        if event.id == list then
            local from, to = event.number // 65536, event.number % 65536
            if not order[from] or not order[to] then return end
            table.insert(order, to, table.remove(order, from))
            selected = to
        end
        local ok, err = config.change(settings, { order = order, reverse = native.ui_checked(reverse),
            prefix = config.symbols[native.ui_index(prefix)] })
        if ok then saved() else native.ui_message(form, t("send_options"), tostring(err), "error") end
        display(selected)
    end
    kit.on(list, "reorder", apply)
    kit.on(reverse, "click", apply)
    kit.on(prefix, "select", apply)
    display(1)
    kit.show_modal(form, owner)
    native.ui_focus(list)
end

-- Group default mode, confirmation, mode order, User rules and allowed shell discovery.
--@param owner table Permission preferences.
--@param settings table Portable preferences.
--@param saved function Publishes changes to idle pages and the running permission guard.
--@return nil No return value.
--@effect Keeps mode order independent of the default and active modes.
function M.modes(owner, settings, saved)
    local form = kit.form(owner, { text = t("permission_modes"), resize = true, min_width = 500, min_height = 516 })
    local label = kit.create("label", form, { text = t("default_mode") })
    local default = kit.create("combo", form)
    kit.items(default, permission.labels, index_of(permission.order, settings.default_mode))
    local confirm = kit.create("check", form, { text = t("confirm_yolo") })
    local shells = kit.create("check", form, { text = t("prefer_shell") })
    native.ui_checked(confirm, settings.confirm_yolo)
    native.ui_checked(shells, settings.prefer_shell)
    local modes = kit.create("list", form, { reorder = true, row_height = 34 })
    local up = kit.create("button", form, { text = t("move_up") })
    local down = kit.create("button", form, { text = t("move_down") })
    local labels, fields = {}, {}
    for _, axis in ipairs(permission.axes) do
        labels[axis] = kit.create("label", form, { text = t("axis_" .. axis) })
        fields[axis] = kit.create("combo", form)
        kit.items(fields[axis], { t("permitted"), t("prompt_each"), t("blocked"), t("auto_review") },
            index_of(permission.choices, settings.user_rules[axis]))
    end
    local text = kit.create("multiline", form, { text = settings.user_prompt:gsub("\n", "\r\n") })
    local note = kit.create("label", form, { text = t("scope_note"), small = true, muted = true })
    -- Assign the flexible bottom area to the User instructions.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Keeps the rule matrix beside the mode order.
    kit.reflow(form, function(w, h)
        local x, y, span = kit.group(form, 1, t("default_behavior"), 12, 6, w - 24, 127)
        local split = math.min(330, (w - 36) * 39 // 100)
        kit.place(label, x, y + 6, 165, 24)
        kit.place(default, x + 170, y, 163, 178)
        kit.place(confirm, x, y + 36, span, 25)
        kit.place(shells, x, y + 63, span, 25)
        local mx, my, mw = kit.group(form, 2, t("mode_order"), 12, 142, split, 212)
        local rx, ry, rw = kit.group(form, 3, t("user_rules"), split + 24, 142, w - split - 36, 212)
        kit.place(modes, mx, my, mw, 136)
        kit.place(up, mx, my + 144, (mw - 6) // 2, 28)
        kit.place(down, mx + (mw + 6) // 2, my + 144, (mw - 6) // 2, 28)
        local caption = math.min(158, rw * 43 // 100)
        for i, axis in ipairs(permission.axes) do
            kit.place(labels[axis], rx, ry + 6 + (i - 1) * 35, caption - 3, 24)
            kit.place(fields[axis], rx + caption, ry + (i - 1) * 35, rw - caption, 160)
        end
        x, y, span = kit.group(form, 4, t("user_prompt"), 12, 363, w - 24, h - 375)
        kit.place(text, x, y, span, h - y - 73)
        kit.place(note, x, h - 61, span, 44)
    end)
    -- Update movement availability from the current order.
    --@param event table|nil Selection notification.
    --@return nil No return value.
    --@effect Enables valid order changes only.
    local function selection(event)
        local i = native.ui_index(modes)
        native.ui_enable(up, i > 1)
        native.ui_enable(down, i > 0 and i < 4)
    end
    -- Rebuild the order list after one move.
    --@param selected integer Position of the moved mode.
    --@return nil No return value.
    --@effect Restores the selected mode and movement controls.
    local function display(selected)
        local rows = {}
        for i, key in ipairs(settings.mode_order) do rows[i] = i .. "     " .. permission.labels[index_of(permission.order, key)] end
        kit.items(modes, rows, selected)
        selection()
    end
    -- Change order without modifying which mode new conversations use.
    --@param event table Move button or drag notification.
    --@return nil No return value.
    --@effect Commits one mode permutation and updates all mode strips.
    local function move(event)
        local from, to = event.number // 65536, event.number % 65536
        if event.id ~= modes then from = native.ui_index(modes) to = from + (event.id == up and -1 or 1) end
        local order = { table.unpack(settings.mode_order) }
        if not order[from] or not order[to] then return end
        table.insert(order, to, table.remove(order, from))
        local ok, err = config.change(settings, { mode_order = order })
        if ok then saved() else native.ui_message(form, t("mode_order"), tostring(err), "error") end
        display(ok and to or from)
    end
    -- Confirm an all-tools default when requested and refresh the effective policy.
    --@param event table|nil Direct selection or deferred text update.
    --@return nil No return value.
    --@effect Attaches the current policy to the live harness after a successful write.
    local function apply(event)
        local changes = { default_mode = permission.order[native.ui_index(default)], user_rules = {},
            prefer_shell = native.ui_checked(shells), confirm_yolo = native.ui_checked(confirm),
            user_prompt = util.lf(native.ui_text(text)) }
        if changes.confirm_yolo and changes.default_mode == "yolo" and settings.default_mode ~= "yolo"
            and native.ui_message(form, "Yolo", t("default_confirm"), "yesno") ~= "yes" then
            native.ui_index(default, index_of(permission.order, settings.default_mode))
            changes.default_mode = settings.default_mode
        end
        for axis, field in pairs(fields) do changes.user_rules[axis] = permission.choices[native.ui_index(field)] end
        local ok, err = config.change(settings, changes)
        owner.invalid = not ok
        native.ui_text(note, ok and t("scope_note") or tostring(err))
        if ok then saved() end
    end
    kit.on(up, "click", move)
    kit.on(down, "click", move)
    kit.on(modes, "select", selection)
    kit.on(modes, "reorder", move)
    kit.on(default, "select", apply)
    kit.on(confirm, "click", apply)
    kit.on(shells, "click", apply)
    for _, field in pairs(fields) do kit.on(field, "select", apply) end
    -- Persist only the settled prompt or the final edit on navigation.
    --@param event table Multiline edit.
    --@return nil No return value.
    --@effect Coalesces the current property page's text notifications.
    kit.on(text, "change", function(event) kit.edited(owner, apply) end)
    display(1)
    kit.show_modal(form, owner)
    native.ui_focus(default)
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
            local key = matrix[axis] == "allow" and "permitted" or matrix[axis] == "deny" and "blocked"
                or matrix[axis] == "review" and "auto_review" or "prompt_each"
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
--@effect Saves the startup preference immediately, starts manual checks and can open the fixed GitHub page.
function M.updates(owner, state)
    local dialog = kit.form(owner, { text = t("updates"), resize = true, min_width = 512, min_height = 408 })
    local mark = { hero = kit.create("logo", dialog), shown = true, reduced = not state.settings.animate }
    if type(owner) == "table" then owner.mark = mark end
    native.ui_frame(dialog, 0, kit.px(420))
    local heading = child(dialog, "label", { text = t("update_installed", state.current), heading = true }, 22, 12, 580, 32)
    local source = child(dialog, "label", { text = t("source") .. "    https://github.com/Water-Run/yaca/releases", muted = true },
        22, 50, 580, 24)
    local status = child(dialog, "label", {}, 22, 80, 580, 34)
    local versions = child(dialog, "label", { text = t("versions"), strong = true }, 22, 119, 580, 24)
    local list = child(dialog, "list", { row_height = 29 }, 14, 146, 596, 175)
    local automatic = child(dialog, "check", { text = t("update_auto") }, 22, 326, 580, 30)
    native.ui_checked(automatic, state.settings.automatic)
    local note = child(dialog, "label", { text = t("update_note"), small = true, muted = true }, 22, 365, 580, 52)
    local check = child(dialog, "button", { text = t("update_check"), primary = true }, 466, 432, 136, 36)
    local page = child(dialog, "button", { text = t("update_open"), symbol = "github", left = true }, 304, 432, 152, 36)
    -- Let the release list take the space between version information and preferences.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Fits the list and actions within the current window.
    kit.reflow(dialog, function(w, h)
        local x, span = 18, w - 36
        native.ui_frame(dialog, 0, kit.px(h - 54))
        kit.place(mark.hero, x, 12, 86, 86)
        kit.place(heading, x + 100, 13, span - 100, 30)
        kit.place(source, x + 100, 46, span - 100, 29)
        kit.place(status, x + 100, 76, span - 100, 36)
        kit.place(versions, x, 116, span, 24)
        kit.place(list, x - 7, 143, span + 14, h - 291)
        kit.place(automatic, x, h - 142, span, 27)
        kit.place(note, x, h - 108, span, 50)
        kit.place(page, w - 324, h - 44, 160, 34)
        kit.place(check, w - 153, h - 44, 135, 34)
    end)
    -- Draw stable check results separately from the list of published releases.
    --@param none Uses the shared update state.
    --@return nil No return value.
    --@effect Updates only this page and prevents overlapping checks.
    state.display = function()
        native.ui_checked(automatic, state.settings.automatic)
        mark.activity = (state.busy or state.list_busy) and "searching" or "idle"
        motion.set(mark, mark.activity)
        native.ui_text(status, updates.status(state))
        native.ui_enable(check, not state.busy and not state.list_busy)
        local labels = {}
        for i, item in ipairs(state.versions or {}) do
            labels[i] = item.date .. "      " .. t(item.preview and "preview_version" or "stable_version") .. "      " .. item.tag
        end
        if state.list_busy then labels = { t("update_busy") }
        elseif #labels == 0 then labels[1] = t(state.list_error or "list_empty") end
        kit.items(list, labels, 0)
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
    -- Start a check even if the startup check is disabled.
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
        mark.shown = false
        motion.stop(mark)
        kit.close_modal(dialog)
    end
    for _, action in ipairs({ "ok", "cancel", "close" }) do kit.on(dialog, action, close) end
    -- Reflect a startup preference changed on the General page.
    --@param event table Property page activation.
    --@return nil No return value.
    --@effect Updates the check mark without triggering another update request.
    kit.on(dialog, "reload", function(event) native.ui_checked(automatic, state.settings.automatic) end)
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
    local form = kit.form(owner, { text = t("about_short"), resize = true, min_width = 432, min_height = 358 })
    local mark = kit.create("logo", form)
    owner.mark = { hero = mark, shown = true, reduced = not animate }
    local title = kit.create("label", form, { text = "yaca " .. version, title = true, center = true })
    local name = kit.create("label", form, { text = "Yet Another Coding Agent", strong = true, center = true })
    local runtime = kit.create("label", form, { text = t("app_type") .. "    ·    " .. native.lua_release,
        muted = true, center = true })
    local copyright = kit.create("label", form, { text = t("about_license"), muted = true, center = true })
    local caption = kit.create("label", form, { text = t("about_data"), muted = true, small = true, center = true })
    local folder = kit.create("label", form, { text = directory, ellipsis = true, center = true })
    local actions = { { "project", "github_link", "github" }, { "issues", "issues_link", "chat" },
        { "data", "open_data", "folder" }, { "updates", "updates", "update" } }
    local buttons = {}
    for i, action in ipairs(actions) do
        local id = kit.create("button", form, { text = t(action[2]), symbol = action[3], left = true, flat = true })
        buttons[i] = id
        -- Use only known GitHub pages or existing local application commands.
        --@param event table Action click.
        --@return nil No return value.
        --@effect Opens the system browser on explicit request or navigates locally.
        kit.on(id, "click", function(event)
            if i > 2 then navigate(action[1]) return end
            local ok, err = native.ui_open_releases(form, action[1])
            if not ok then native.ui_message(form, t("about_short"), tostring(err), "error") end
        end)
    end
    -- Center the identity block and scale the orbital mark to the available height.
    --@param w integer Logical client width.
    --@param h integer Logical client height.
    --@return nil No return value.
    --@effect Keeps the data path and paired actions visible even on a small desktop.
    kit.reflow(form, function(w, h)
        local diameter = math.max(64, math.min(174, (h - 264) * 2 // 5))
        local gap = math.min(32, math.max(8, (h - diameter - 228) // 5))
        local x, y, span = kit.block(w, h, 602, diameter + 227 + gap * 3)
        kit.place(mark, (w - diameter) // 2, y, diameter, diameter)
        y = y + diameter + gap
        kit.place(title, x, y, span, 34)
        kit.place(name, x, y + 38, span, 24)
        kit.place(runtime, x, y + 64, span, 24)
        kit.place(copyright, x, y + 89, span, 24)
        y = y + 111 + gap
        kit.place(caption, x, y, span, 18)
        kit.place(folder, x, y + 21, span, 24)
        local cell = math.min(216, (span - 8) // 2)
        for i, button in ipairs(buttons) do
            kit.place(button, w // 2 - cell - 4 + ((i - 1) % 2) * (cell + 8), y + 42 + gap + ((i - 1) // 2) * 39, cell, 34)
        end
    end)
    kit.show_modal(form, owner)
    motion.set(owner.mark, "welcome")
    native.ui_focus(buttons[1])
    return form
end

return M
