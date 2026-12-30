--[[
Author: WaterRun
Date: 2026-12-30
File: dialogs.lua
Description: Application property pages, model and connection settings with a live connection test, the searchable conversation picker and standalone settings dialogs.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local sched = require("yaca.sched")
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

-- Select a localized service name without using it to identify a saved account.
--@param service table|nil Catalog entry, or nil for user-supplied endpoints.
--@return string Label in the active interface language.
local function service_name(service)
    if not service then return t("custom_service") end
    return i18n.language == "zh" and service.zh or service.title
end

-- Display service logos only while choosing the type of a new profile.
--@param owner table New-model tab.
--@param choose function Receives the selected catalog index.
--@return nil No return value.
--@effect Creates accessible buttons without reading any saved key or making a request.
function M.providers(owner, choose)
    local form = kit.form(owner, { text = t("add_model"), resize = true, min_width = 420, min_height = 320 })
    local title = kit.create("label", form, { text = t("service_step"), heading = true })
    local buttons = {}
    local back = kit.create("button", form, { text = t("connections"), symbol = "prev", left = true, flat = true })
    -- Return to the list while keeping the selected category on the native tab strip.
    --@param event table Activation of the connections link.
    --@return nil No return value.
    --@effect Opens the saved profiles without creating a model.
    owner.back_step = function(event) choose(nil) end
    kit.on(back, "click", owner.back_step)
    for index = 1, catalog.custom do
        local item = catalog.rows[index]
        local id = kit.create("button", form, { text = service_name(item), symbol = "provider",
            detail = item and (item.example or item.model:lower()) or t("custom_guide") })
        native.ui_tip(id, item and (t("model_defaults") .. "  " .. item.model) or t("custom_guide"))
        native.ui_flag(id, item and 200 + index or 0)
        buttons[index] = id
        -- Open only the chosen service with a fresh, empty key.
        --@param event table Preset click.
        --@return nil No return value.
        --@effect Replaces the chooser with an independent editor.
        kit.on(id, "click", function(event) choose(index) end)
    end
    -- Fit provider buttons in two or three columns above a full-width custom option.
    --@param w integer Form width.
    --@param h integer Form height.
    --@return nil No return value.
    --@effect Positions the heading and service buttons together.
    kit.reflow(form, function(w, h)
        local columns = w >= 790 and 3 or 2
        local rows = (#buttons - 2 + columns) // columns
        local minimum = 57 + (rows + 1) * 42
        native.ui_extent(form, minimum)
        local step = math.min(74, (math.max(h, minimum) - 57) // (rows + 1))
        local x, width = 17, w - 34
        kit.place(title, x, 9, width - 180, 30)
        kit.place(back, x + width - 168, 8, 168, 30)
        local cell = (width + 10) // columns
        for i = 1, #buttons - 1 do
            kit.place(buttons[i], x + (i - 1) % columns * cell, 50 + (i - 1) // columns * step, cell - 10, step - 6)
        end
        kit.place(buttons[#buttons], x, 54 + rows * step, width, step - 6)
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
    local form, frame, viewport = kit.action_form(owner, { text = t("settings_title"), resize = true,
        min_width = 495, min_height = 395 })
    local heading = kit.create("label", form, { text = (settings.new and t("account_step") .. "   ·   " or t("edit_profile") .. "   ·   ") ..
        service_name(service), heading = true, end_ellipsis = true })
    local adding = settings.new
    local list = kit.create("button", form, { text = t(adding and "choose_channel" or "connections"),
        symbol = "prev", left = true, flat = true })
    local save_button = kit.create("button", frame, { text = t("save"), primary = true })
    local cancel_button = kit.create("button", frame, { text = t("cancel") })
    native.ui_tip(save_button, t("save") .. "  Ctrl+S")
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
    local protocol, endpoint, name, model, ids, all_ids, selected
    local filter, filter_label, count_label, clear_filter
    local chosen, uncertain, custom_name
    -- Preserve the explicit selection while filtering. The label never becomes the wire id.
    --@param query string Search text or an empty string.
    --@return integer Number of actual matches, excluding the retained selection and the manual option.
    --@effect Replaces the dropdown rows without changing credentials, model choice or save state.
    local function refill(query)
        ids = catalog.filter(provider, all_ids, query)
        local count, current = #ids, 0
        for i, id in ipairs(ids) do if chosen == id then current = i break end end
        local keep = chosen and current == 0
        if keep then table.insert(ids, 1, chosen) current = 1 end
        local options, icons = {}, {}
        for i, id in ipairs(ids) do
            local icon, _, check = catalog.describe(provider, id)
            icons[i] = icon
            options[i] = (keep and i == 1 and t("keep_model", id) or catalog.label(provider, id))
                .. (check and "  ·  " .. t("model_unverified") or "")
        end
        options[#options + 1] = t("custom_model")
        kit.items(model, options, custom_name and #options or current, icons)
        if filter then
            owner.match_count = count
            native.ui_text(count_label, t("model_matches", count, #all_ids))
            native.ui_enable(clear_filter, query ~= "")
        end
        return count
    end
    if service then
        all_ids, selected = catalog.models(provider, settings.model)
        chosen = all_ids[selected]
        local _, _, requires_test = catalog.describe(provider, chosen)
        uncertain = requires_test
        model = property("model", "model_name", "combo")
        name = property("name", "custom_model_id", "edit")
        refill("")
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
    local preferred = settings.effort or "default"
    local level_labels = {}
    for i, level in ipairs(levels) do level_labels[i] = catalog.effort_label(level) end
    local effort = kit.create("combo", form)
    local effort_label = kit.create("label", form, { text = t("effort_default_label") })
    kit.items(effort, level_labels, index_of(levels, settings.effort))
    native.ui_enable(effort, #levels > 1)
    local key = property("key", "api_key", "edit", { text = locked and "" or settings.api_key, password = true, eye = "key" })
    local protect = kit.create("button", form, { text = t("key_unlock") })
    local replace = kit.create("button", form, { text = t("key_replace") })
    native.ui_tip(storage, t("key_choices"))
    local advice = kit.create("label", form, { small = true, muted = true })
    local target = catalog.resolve(settings.endpoint, settings.protocol or "openai")
    local regions, selected_region, workspace = catalog.regions(provider, chosen, target)
    local region, space
    if #regions > 0 then
        region = property("region", "service_region", "combo")
        if #regions > 2 then space = property("space", "service_space", "edit", { text = workspace }) end
    end
    -- Always show the actual host family in the selector, including the separate Kimi Code service.
    --@param none Reads the selected model and service region.
    --@return nil No return value.
    --@effect Replaces the choices without changing the selected region.
    local function region_labels()
        if not region then return end
        local captions = {}
        for i, id in ipairs(regions) do
            local url = catalog.destination(provider, chosen, i, "id")
            local host = url:match("^https://([^/]+)"):gsub("^id%.", "")
            captions[i] = t(id) .. "  ·  " .. host
        end
        kit.items(region, captions, selected_region)
    end
    region_labels()
    local privacy = kit.create("label", form, { muted = true, small = true })
    local fields = { { "context_window", "context_window" }, { "max_tokens", "max_output" }, { "timeout", "timeout" } }
    local defaults = { context_window = catalog.context_size(provider, chosen), max_tokens = 0, timeout = 300 }
    for _, f in ipairs(fields) do
        local input = property(f[1], f[2], "edit", { text = tostring(settings[f[1]]) })
        kit.number(form, input, f[1], t(f[2]), defaults[f[1]])
    end
    local proxy = property("proxy", "proxy", "edit", { text = settings.proxy, tip = t("proxy_tip") })
    local password = property("password", "key_required", "edit", { password = true, eye = true })
    local repeat_key = property("confirmation", "key_repeat", "edit", { password = true, eye = true })
    local reminder = property("hint", "key_hint", "edit", { text = settings.key_hint or "" })
    if all_ids and #all_ids > 7 then
        filter_label = kit.create("label", form, { text = t("filter_models") })
        filter = kit.create("edit", form, { tip = t("filter_models_tip") })
        owner.search_field = filter
        count_label = kit.create("label", form, { small = true, muted = true })
        clear_filter = kit.create("button", form, { text = t("clear_model_filter"), symbol = "close", tab = 3 })
        native.ui_text(count_label, t("model_matches", #all_ids, #all_ids))
        native.ui_enable(clear_filter, false)
    end
    local alias, grades, automatic, destination
    if not service then
        alias = property("label", "profile_name", "edit", { text = settings.label or "" })
        grades = property("effort_levels", "profile_levels", "edit", { text = settings.effort_levels or "" })
        native.ui_tip(grades, t("profile_level_tip"))
        automatic = kit.create("check", form, { text = t("profile_auto") })
        native.ui_checked(automatic, settings.auto_endpoint ~= "0")
        destination = kit.create("label", form, { small = true, muted = true, end_ellipsis = true })
    end
    -- Preview the effective URL without showing a secret carried in the query.
    --@param none Uses the current protocol, address and completion preference.
    --@return nil No return value.
    --@effect Updates only the URL label and its tooltip.
    local function preview_url()
        if not automatic then return end
        local value = catalog.endpoint({ protocol = PROTOCOLS[native.ui_index(protocol)], variant = "custom",
            endpoint = native.ui_text(endpoint), auto_endpoint = native.ui_checked(automatic) })
        value = value:gsub("[?#].*$", ""):gsub("://[^/]*@", "://")
        native.ui_text(destination, value)
        native.ui_tip(destination, value)
    end
    preview_url()
    local seal
    -- Testing belongs to the key it checks: a lamp link under the key field, its outcome beside it.
    local test = kit.create("button", form, { symbol = "light", text = t("test"), tab = 4 })
    local result = kit.create("label", form, { small = true, muted = true, end_ellipsis = true })
    kit.action_bar(frame, viewport, nil, cancel_button, save_button, nil)
    local busy, cancel_probe, width, height
    -- Align credentials above optional connection tuning. Never create hidden credentials for another service.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Resizes the dialog in response to service-specific inputs and page size.
    local function layout(w, h)
        width, height = w, h
        local zh = i18n.language == "zh"
        local stacked = w < (zh and 631 or 721)
        local paired = not service and not stacked
        local creating = not locked and method == "password"
        local x, y, body = 24, 43, w - 48
        local caption = zh and 129 or 142
        local guidance = provider == 10 or region ~= nil
        native.ui_show(advice, guidance)
        kit.place(heading, 17, 9, w - 214, 30)
        kit.place(list, w - 185, 8, 168, 30)
        kit.show_field(key, true, locked)
        if provider == 10 then
            native.ui_text(advice, t(catalog.coding(provider, chosen) and "kimi_code_key" or "kimi_platform_key"))
        elseif region then
            native.ui_text(advice, t("region_key"))
        end
        native.ui_text(labels.key, t(locked and "api_key_locked" or "api_key"))
        if filter then
            local space = math.min(410, body - caption - 158)
            kit.place(filter_label, x, y + 6, caption - 4, 24)
            kit.place(filter, x + caption, y, space, 30)
            kit.place(clear_filter, x + caption + space + 4, y, 30, 30)
            kit.place(count_label, x + caption + space + 44, y + 6, 112, 22)
            y = y + 36
        end
        for _, id in ipairs({ "protocol", "endpoint", "model", "name", "region", "space", "label", "effort_levels", "storage", "key" }) do
            if inputs[id] then
                local show = id ~= "name" or not service or custom_name == true
                if id == "space" then show = selected_region > 1 end
                native.ui_show(inputs[id], show)
                native.ui_show(labels[id], show)
                if show then
                    local paired_field = paired and (id == "label" or id == "name")
                    local field_x = paired and id == "label" and x + (body + 16) // 2 or x
                    local field_width = paired_field and (body - 16) // 2 or body
                    kit.place(labels[id], field_x, y + 6, caption - 4, 24)
                    if id == "storage" then
                        local ex = stacked and x or x + (body + 16) // 2
                        local ey = stacked and y + 35 or y
                        kit.place(effort_label, ex, ey + 6, caption - 4, 22)
                        kit.place(effort, ex + caption, ey, x + body - ex - caption, 220)
                    end
                    local auto_w = zh and 182 or 213
                    local reserve = id == "storage" and not stacked and (body + 17) // 2 or id == "key" and locked and 240
                        or id == "protocol" and automatic and not stacked and auto_w or 0
                    if id == "protocol" and automatic then
                        kit.place(automatic, stacked and x + caption or x + body - auto_w + 9, stacked and y + 35 or y + 2,
                            stacked and body - caption or auto_w - 9, 26)
                    end
                    kit.place(inputs[id], field_x + caption, y, field_width - caption - reserve,
                        id == "model" and filter and 330 or (id == "protocol" or id == "model" or id == "storage" or id == "region") and 220 or 31)
                    if id == "key" then
                        native.ui_show(protect, locked)
                        native.ui_show(replace, locked)
                        kit.enable(key, not locked and not busy)
                        native.ui_enable(storage, not locked and not busy)
                        if locked then kit.place(protect, x + body - 234, y, 112, 31) end
                        kit.place(replace, x + body - 116, y, 116, 31)
                    end
                    if not paired or id ~= "name" then
                        y = y + ((id == "storage" or id == "protocol" and automatic) and stacked and 70 or 35)
                    end
                    if id == "endpoint" and destination then
                        kit.place(destination, x + caption, y - 2, body - caption, 18)
                        y = y + 18
                    end
                    if id == "key" then
                        local link = zh and 128 or 156
                        kit.place(result, x, y, body - link - 8, 24)
                        kit.place(test, x + body - link, y, link, 24)
                        y = y + 25
                    end
                end
            end
        end
        for _, id in ipairs({ "password", "confirmation", "hint" }) do
            native.ui_show(labels[id], creating)
            kit.show_field(inputs[id], creating)
        end
        if creating then
            local half = (body - 16) // 2
            local tx, ty = stacked and x or x + half + 16, stacked and y + 36 or y
            kit.place(labels.password, x, y + 6, caption - 2, 23)
            kit.place(password, x + caption, y, (stacked and body or half) - caption, 31)
            kit.place(labels.confirmation, tx, ty + 6, caption - 2, 23)
            kit.place(repeat_key, tx + caption, ty, (stacked and body or half) - caption, 31)
            y = ty + 36
            kit.place(labels.hint, x, y + 6, caption - 2, 23)
            kit.place(reminder, x + caption, y, body - caption, 31)
            y = y + 36
        end
        native.ui_text(privacy, t(creating and "key_hint_note" or method == "password" and "key_portable" or method == "windows" and "key_local" or "key_warning"))
        local lines = body < (zh and 534 or 661) and 36 or 22
        if guidance then
            local advice_h = math.max(lines, zh and 23 or 35)
            kit.place(advice, x, y, body, advice_h)
            y = y + advice_h
        end
        kit.place(privacy, x, y, body, lines)
        local top = y + lines + 4
        local labels_w = zh and { 83, 151, 81 } or { 101, 153, 84 }
        for i, f in ipairs(fields) do
            labels_w[i] = math.max(labels_w[i], native.ui_caption_width(labels[f[1]]) + 6)
        end
        local available = w - 48 - labels_w[1] - labels_w[2] - labels_w[3] - 24
        local inline = w >= 737 and available >= 3 * 105
        local block = inline and 94 or 116
        native.ui_extent(form, top + block + 2)
        x, y, body = kit.group(form, 1, t("network_options"), 12, top, w - 24, block)
        local field_width = available // 3
        local col, left = (body + 12) // 3, x
        for i, f in ipairs(fields) do
            local offset = inline and labels_w[i] or 0
            local width = inline and field_width or col - 12
            kit.place(labels[f[1]], left, y + (inline and 5 or 0), inline and offset - 3 or width, 21)
            kit.place(inputs[f[1]], left + offset, y + (inline and 0 or 21), width, 30)
            left = left + offset + width + 12
        end
        local proxy_y = y + (inline and 35 or 56)
        kit.place(labels.proxy, x, proxy_y + 5, caption - 2, 22)
        kit.place(proxy, x + caption, proxy_y, body - caption, 30)
    end
    kit.reflow(form, layout)
    -- Keep a secret associated with its scheme, host and port.
    --@param url string Editable endpoint.
    --@return string|nil Normalized authority.
    local function origin(url)
        if not url or url == "" then return nil end
        local address = http.parse_url(util.trim(url))
        if address then return address.scheme .. "://" .. address.host:lower() .. ":" .. address.port end
    end
    local authority = origin(settings.endpoint)
    -- A locked blob, a revealed key and a draft password all belong to the previous authority.
    --@param none Uses the selected model, region and optional workspace.
    --@return nil No return value.
    --@effect Clears the draft credentials on a host transition, leaving the saved row untouched.
    local function retarget()
        if not region then return end
        local url = catalog.destination(provider, chosen, selected_region, space and native.ui_text(space))
        if origin(target) ~= origin(url) then
            locked, replacing = false, true
            kit.mask(key, false)
            for _, field in ipairs({ key, password, repeat_key, reminder }) do native.ui_text(field, "") end
            native.ui_enable(storage, true)
            kit.enable(key, true)
        end
        target = url or ""
        native.ui_tip(region, url or t("invalid_space"))
    end
    -- Validate a complete form without changing the previous working record.
    --@param none Reads this editor only.
    --@return table|nil Connection snapshot.
    --@return string|nil Validation reason.
    --@return integer|nil Visible field requiring correction.
    --@effect Clears the previous key after a custom server origin change.
    local function collect()
        local selected_protocol = service and (service.protocol or "openai") or PROTOCOLS[native.ui_index(protocol)]
        if region and target == "" then return nil, t("invalid_space"), space end
        local url = service and target or native.ui_text(endpoint)
        local ids_text = grades and util.trim(native.ui_text(grades)) or ""
        if not catalog.custom_levels(ids_text) then return nil, t("profile_bad_levels"), grades end
        local candidate = { protocol = selected_protocol, endpoint = service and catalog.resolve(url, selected_protocol) or util.trim(url),
            variant = service and (service.variant or "") or "custom",
            label = alias and util.trim(native.ui_text(alias)):gsub("%c", " ") or "",
            effort_levels = ids_text, auto_endpoint = automatic and not native.ui_checked(automatic) and "0" or "1",
            effort = levels[native.ui_index(effort)] or "default",
            model = chosen or util.trim(native.ui_text(name)),
            api_key = util.trim(native.ui_text(key)), proxy = util.trim(native.ui_text(proxy)), protected_key = "", key_hint = "" }
        local host = origin(candidate.endpoint)
        if not host then return nil, t("bad_address"), endpoint end
        if locked then
            if authority ~= host then return nil, t("new_key"), replace end
            candidate.protected_key, candidate.key_hint = settings.protected_key, settings.key_hint
        elseif replacing and candidate.api_key == "" then return nil, t("missing_key"), key end
        if authority and authority ~= host and candidate.api_key ~= "" and candidate.api_key == secret.peek(settings) then
            authority = host
            native.ui_text(key, "")
            return nil, t("new_key"), key
        end
        authority = host
        local issue = config.missing(candidate)
        if issue == "invalid_proxy" then return nil, t(issue), proxy end
        if issue then return nil, t(issue), issue == "missing_model" and name or locked and replace or key end
        for _, f in ipairs(fields) do
            local n = config.number(f[1], native.ui_text(inputs[f[1]]))
            if not n then return nil, t("invalid_value", t(f[2]), table.unpack(config.LIMITS[f[1]])), inputs[f[1]] end
            candidate[f[1]] = n
        end
        return candidate
    end
    -- Update the probe without stealing focus from another document.
    --@param state table Per-profile probe state.
    --@param error_text string|nil Validation error.
    --@return nil No return value.
    --@effect Enables editing only when the probe for this snapshot has finished.
    local function display(state, error_text)
        busy = state.flag == 4
        owner.probing = busy
        for _, control in pairs(inputs) do kit.enable(control, not busy) end
        native.ui_enable(save_button, not busy)
        native.ui_enable(list, not owner.running)
        native.ui_text(cancel_button, t(busy and not owner.running and "cancel_test" or "cancel"))
        if busy then kit.mask(key, false) end
        native.ui_enable(storage, not busy and not locked)
        kit.enable(key, not busy and not locked)
        native.ui_enable(protect, not busy)
        native.ui_enable(replace, not busy)
        native.ui_enable(effort, not busy and #levels > 1)
        if automatic then native.ui_enable(automatic, not busy) end
        if filter then
            native.ui_enable(filter, not busy)
            native.ui_enable(clear_filter, not busy and native.ui_text(filter) ~= "")
        end
        probe.paint(test, state)
        local message = error_text or state.detail or t(locked and "key_locked" or uncertain and "poe_unknown" or "model_access")
        native.ui_flag(result, (owner.invalid or state.flag == 3) and 1 or 0)
        native.ui_text(result, message)
        native.ui_tip(result, message)
    end
    -- Validate a draft without publishing it, including during probes and ordinary typing.
    --@param event table|nil Field notification or manual refresh.
    --@return nil No return value.
    --@effect Marks this editor only. The active chat keeps its last explicitly saved connection.
    local function changed(event)
        if busy then return end
        if automatic then
            preview_url()
            if event and event.id == grades then
                levels = catalog.custom_levels(native.ui_text(grades)) or { "default" }
                local captions = {}
                for i, level in ipairs(levels) do captions[i] = catalog.effort_label(level) end
                kit.items(effort, captions, index_of(levels, preferred))
                native.ui_enable(effort, #levels > 1)
            end
        end
        owner.dirty = true
        owner.invalid = false
        probe.paint(test, { text = t("test"), flag = 0 })
        local text = t(uncertain and "poe_unknown" or "draft_profile")
        native.ui_flag(result, 0)
        native.ui_text(result, text)
        native.ui_tip(result, text)
    end
    if filter then
        -- Searching is presentation only, even when no rows match.
        --@param event table Search edit change.
        --@return nil No return value.
        --@effect Keeps the current selection accessible without marking a connection as changed.
        kit.on(filter, "change", function(event)
            local query = native.ui_text(filter)
            local count = refill(query)
            if owner.invalid or busy then return end
            local tip = t(count == 0 and "no_model_matches" or query ~= "" and "filtered_model"
                or uncertain and "poe_unknown" or owner.dirty and "draft_profile" or "model_access")
            native.ui_text(result, tip)
            native.ui_tip(result, tip)
        end)
        -- Restore every known model without replacing the currently selected id.
        --@param event table Clear-filter action.
        --@return nil No return value.
        --@effect Clears the search and restores input focus.
        kit.on(clear_filter, "click", function(event)
            native.ui_text(filter, "")
            native.ui_focus(filter)
        end)
    end
    -- Keep the editor open with a visible diagnostic and restore all input controls.
    --@param message string Localized validation or persistence failure.
    --@return nil No return value.
    --@effect Leaves both the existing INI and the entered draft untouched.
    local function reject(message)
        owner.invalid = true
        display({ text = t("test"), flag = 0 }, message)
    end
    -- Publish exactly one complete candidate, then retire the editor and select the saved row.
    --@param row table Candidate whose key has already been protected if necessary.
    --@return nil No return value.
    --@effect Refuses stale writes, releases temporary keys on failure and returns to the list on success.
    local function commit(row)
        local ok, err = on_saved(row)
        if not ok then
            if row.protected_key ~= settings.protected_key then secret.forget(row) end
            reject(tostring(err))
            return
        end
        owner.dirty, owner.invalid, owner.probing = false, false, false
        navigate("connections")
    end
    -- Save, protecting new credentials only at the explicit commit boundary.
    --@param event table|nil Save button, Enter or Ctrl+S.
    --@return nil No return value.
    --@effect Starts at most one password derivation. No asynchronous work survives a discarded editor.
    local function save(event)
        if busy or owner.running then return end
        local row, reason, field = collect()
        if not row then reject(reason) if field then native.ui_focus(field) end return end
        if locked or method == "plain" then commit(row) return end
        local pass = native.ui_text(password)
        local confirmation = native.ui_text(repeat_key)
        if row.api_key == "" then
            if method == "password" and (pass ~= "" or confirmation ~= "" or native.ui_text(reminder) ~= "") then
                reject(t("missing_key"))
            else commit(row) end
            return
        end
        if method == secret.mode(settings) and row.api_key == secret.peek(settings) and pass == "" and confirmation == ""
            and (method ~= "password" or util.trim(native.ui_text(reminder)) == (settings.key_hint or "")) then
            row.api_key, row.protected_key, row.key_hint = "", settings.protected_key, settings.key_hint
            commit(row)
            return
        end
        if method == "windows" then
            if secret.windows(row, row.api_key) then commit(row) else reject(t("key_failed")) end
            return
        end
        if #row.api_key > native.secret_capacity then
            reject(t("key_too_long", native.secret_capacity))
            native.ui_focus(key)
            return
        end
        local n = utf8.len(pass) or 0
        if n < 3 or n > 36 then reject(t("key_empty")) native.ui_focus(password) return end
        if pass ~= confirmation then reject(t("key_mismatch")) native.ui_focus(repeat_key) return end
        row.key_hint = util.trim(native.ui_text(reminder))
        if row.key_hint:find(pass, 1, true) or row.key_hint:find(row.api_key, 1, true) then
            reject(t("key_bad_hint"))
            native.ui_focus(reminder)
            return
        end
        owner.running = true
        display({ flag = 4, text = t("key_wait") }, t("key_wait"))
        -- Publish the completed envelope only while the same editor owns its worker.
        --@param ok boolean True when the candidate was sealed.
        --@return nil No return value.
        --@effect Re-enables correction on failure or closes this specific editor on success.
        local function protected(ok)
            seal, owner.running = nil, false
            if ok then commit(row) else reject(t("key_failed")) end
        end
        seal = secret.password(row, pass, row.api_key, protected)
        if not seal then protected(false) end
    end
    owner.save = save
    kit.on(save_button, "click", save)
    kit.on(form, "ok", save)
    for _, control in pairs(inputs) do kit.on(control, "change", changed) end
    -- Remember an explicit intensity across temporary model choices with fewer supported levels.
    --@param event table Reasoning dropdown notification.
    --@return nil No return value.
    --@effect Changes the draft only. Switching services does not update an existing conversation.
    kit.on(effort, "select", function(event)
        preferred = levels[native.ui_index(effort)] or "default"
        changed(event)
    end)
    if service then
        -- Preserve the region and discard credentials only when the service host changes.
        --@param event table Model selection notification.
        --@return nil No return value.
        --@effect Shows manual entry only on the explicit Other choice and validates current fields.
        kit.on(model, "select", function(event)
            chosen = ids[native.ui_index(model)]
            if provider == 10 then region_labels() retarget() end
            custom_name = not chosen
            if filter then refill(native.ui_text(filter)) end
            local _, _, needs_check = catalog.describe(provider, chosen or "")
            uncertain = needs_check
            local next_size = catalog.context_size(provider, chosen)
            local context = inputs.context_window
            local previous = defaults.context_window
            defaults.context_window = next_size
            kit.number_default(context, next_size)
            if previous ~= next_size and tonumber(native.ui_text(context)) == previous then
                native.ui_text(context, tostring(next_size))
            end
            if service.title == "Poe" then
                local row = { endpoint = settings.endpoint, protocol = settings.protocol, model = chosen }
                local mapped = catalog.map_effort(row, preferred)
                levels, level_labels = catalog.efforts(row), {}
                for i, level in ipairs(levels) do level_labels[i] = catalog.effort_label(level) end
                kit.items(effort, level_labels, index_of(levels, mapped))
                native.ui_enable(effort, #levels > 1)
            end
            native.ui_layout(form, layout, width, height)
            if custom_name then native.ui_focus(name) end
            changed(event)
        end)
    else
        kit.on(protocol, "select", changed)
        kit.on(automatic, "click", changed)
    end
    if region then
        native.ui_tip(region, target)
        -- Switch to the selected billing region and reveal the workspace field when required.
        --@param event table Selection change or workspace edit.
        --@return nil No return value.
        --@effect Invalidates previous test results and clears credentials bound to another host.
        local function switch(event)
            selected_region = native.ui_index(region)
            retarget()
            native.ui_layout(form, layout, width, height)
            changed(event)
        end
        kit.on(region, "select", switch)
        if space then kit.on(space, "change", switch) end
    end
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
        if method ~= "password" then native.ui_text(password, "") native.ui_text(repeat_key, "") end
        native.ui_layout(form, layout, width, height)
        changed(event)
    end)
    -- Restore a verified key into the masked field for deliberate edits.
    --@param event table Unlock action.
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
                native.ui_layout(form, layout, width, height)
                display(probe.get(settings))
                native.ui_focus(key)
            end
            if keys.ready(owner.root, settings, unlock) then unlock() end
            return
        end
    end)
    -- Allow the user to replace an unavailable device-bound key without requesting the old account.
    --@param event table Replace action.
    --@return nil No return value.
    --@effect Starts an empty masked edit. A valid replacement is required before this profile can be updated.
    kit.on(replace, "click", function(event)
        locked, replacing = false, true
        owner.dirty = true
        method = secret.windows_available() and "windows" or "password"
        native.ui_index(storage, index_of(methods, method))
        native.ui_text(key, "")
        native.ui_layout(form, layout, width, height)
        display({ flag = 0, text = t("test") }, t("missing_key"))
        native.ui_focus(key)
    end)
    -- Probe an in-memory snapshot without writing a new record or changing the selected one.
    --@param event table Click on the connection light.
    --@return nil No return value.
    --@effect Performs a single ping only after the selected credential has been unlocked.
    kit.on(test, "click", function(event)
        if busy then return end
        local row, reason, field = collect()
        if not row then reject(reason) if field then native.ui_focus(field) end return end
        -- Start the bounded probe with no conversation context.
        --@param none Uses only the checked snapshot.
        --@return nil No return value.
        --@effect Registers a cancellable probe with the live page.
        local function begin() cancel_probe = probe.run(row, display) end
        if keys.ready(owner.root, row, begin) then begin() end
    end)
    -- Ensure navigation cannot commit partial credentials or discard changes without notice.
    --@param none Uses the current editor state.
    --@return boolean True if the old form can be retired.
    --@effect Confirms a discard with the user, including when changing settings categories.
    function owner.can_leave()
        if owner.running then return false end
        if not owner.dirty then return true end
        return native.ui_message(owner.root, t("settings_title"), t("discard_profile"), "yesno") == "yes"
    end
    -- Go back one step without changing the active connection.
    --@param event table|nil Native Back button or Escape.
    --@return nil No return value.
    --@effect Closes only a confirmed draft and restores its actual caller.
    owner.back_step = function(event)
        if not event and filter and kit.clear_search(filter) then return end
        if owner.can_leave() then navigate(adding and "choose_channel" or "connections") end
    end
    kit.on(list, "click", owner.back_step)
    -- Cancel an in-progress test or discard this draft without persisting any edits.
    --@param event table Explicit Cancel button.
    --@return nil No return value.
    --@effect Detaches pending work before returning to the saved connection list.
    kit.on(cancel_button, "click", function(event)
        if busy and not owner.running then
            if cancel_probe then cancel_probe() cancel_probe = nil end
            display({ text = t("test"), flag = 0 }, t("stopped"))
        else navigate("connections") end
    end)
    -- Cancel a pending check before dropping the document.
    --@param event table Close notification.
    --@return nil No return value.
    --@effect Detaches network callbacks and releases the form.
    kit.on(form, "close", function(event)
        if cancel_probe then cancel_probe() end
        if seal then seal() seal = nil end
        if owner.retired then owner.retired() end
        kit.close_modal(form)
    end)
    -- Restore only completed results for this exact connection.
    --@param event table|nil Activation or initial display.
    --@return nil No return value.
    --@effect Refreshes the indicator without discarding invalid edits.
    local function reload(event)
        if not owner.invalid and not busy and not owner.dirty then display(probe.get(settings)) end
    end
    kit.on(form, "reload", reload)
    reload()
    kit.show_modal(form, owner)
    native.ui_focus(model or endpoint)
    return form
end



-- Manage the current, archived or marked conversations without loading message bodies.
--@param owner table Detail page.
--@param app table Application providing shared file operations.
--@param marked boolean True to restrict search to marked conversations.
--@return integer Native form id.
--@effect Registers storage, clipboard, search and navigation actions for the selected record.
function M.open_session(owner, app, marked)
    navigation.refresh(app)
    local archived, list, others = false, nil, nil
    -- Divide the catalog into the shown list and the one behind the other filter.
    --@param none Uses the application's current summaries and the selected filter.
    --@return nil No return value.
    --@effect Replaces both source lists.
    local function divide()
        if marked then list, others = app.marked, {} return end
        list, others = {}, {}
        for _, item in ipairs(app.catalog) do
            local target = (app.settings.archived[item.hash] ~= nil) == archived and list or others
            target[#target + 1] = item
        end
    end
    divide()
    local dialog = kit.form(owner, { text = t(marked and "marked" or "open_title"), width = 600, height = 442, resize = true })
    local label = child(dialog, "label", { text = t("search_label"), strong = true }, 24, 16, 552, 22)
    local search = child(dialog, "edit", {}, 24, 44, 552, 32)
    if type(owner) == "table" then
        owner.search_field = search
        -- Keep the history page open when the user dismisses a search.
        --@param none Uses the search field in this history page.
        --@return boolean True if the query was cleared, false to close the tab.
        --@effect Resets the history filter without changing the selected chat.
        function owner.back_step() return kit.clear_search(search) end
    end
    local results = child(dialog, "list", { history = true, pinned = marked, tip = marked and t("tip_pinned") or nil }, 24, 90, 552, 224)
    local empty = child(dialog, "label", { center = true, muted = true }, 24, 192, 552, 32)
    local where = child(dialog, "label", { text = "", ellipsis = true, muted = true }, 24, 337, 552, 22)
    local delete = child(dialog, "button", { text = t("delete"), danger = true }, 24, 392, 112, 36)
    local open = child(dialog, "button", { text = t("open"), primary = true }, 464, 392, 112, 36)
    local mark = kit.create("button", dialog, { text = t("mark") })
    local store = kit.create("button", dialog, { text = t("archive") })
    -- Marked chats need no filter. Elsewhere two adjacent segments show both totals at a glance.
    local scopes = {}
    if not marked then
        for i = 1, 2 do scopes[i] = kit.create("button", dialog, { flat = true, segment = true }) end
    end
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
        local segment = w < 640 and 100 or 120
        kit.place(label, margin, 15, width - (marked and 0 or segment * 2 + 14), 22)
        for i, id in ipairs(scopes) do kit.place(id, w - margin - (3 - i) * segment + i - 2, 9, segment, 29) end
        kit.place(search, margin, 44, width, 32)
        kit.place(results, margin, 88, width, h - 194)
        kit.place(empty, margin, h // 2 - 10, width, 32)
        kit.place(where, margin, h - 94, width, 22)
        local gap = w < 560 and 6 or 10
        local widths = w < 560 and { 80, 112, 112, 92 } or { 100, 132, 132, 102 }
        kit.place(delete, margin, h - 48, widths[1], 36)
        kit.place(mark, margin + widths[1] + gap, h - 48, widths[2], 36)
        kit.place(store, margin + widths[1] + widths[2] + gap * 2, h - 48, widths[3], 36)
        kit.place(open, w - margin - widths[4], h - 48, widths[4], 36)
    end
    kit.on(dialog, "resize", layout)
    layout()
    local filtered, elsewhere = {}, 0
    -- Show the selected folder or explain the empty list.
    --@param event table|nil Selection notification or nil after refilling the list.
    --@return nil No return value.
    --@effect Synchronizes the folder label and available actions.
    local function selection(event)
        local item = filtered[native.ui_index(results)]
        native.ui_show(results, #filtered > 0)
        native.ui_show(empty, #filtered == 0)
        native.ui_text(empty, #others > 0 and #filtered == 0 and native.ui_text(search) ~= "" and elsewhere > 0
            and t(archived and "matches_current" or "matches_archived", elsewhere)
            or t(#list > 0 and "no_matches" or archived and "no_archived" or marked and "no_marks" or "no_sessions"))
        native.ui_text(where, item and (item.hash .. "    " .. item.workspace) or "")
        native.ui_enable(open, item ~= nil)
        native.ui_enable(delete, item ~= nil)
        native.ui_enable(mark, item ~= nil)
        native.ui_text(mark, t(item and app.settings.marked[item.hash] and "unmark" or "mark"))
        native.ui_enable(store, item ~= nil)
        native.ui_text(store, t(archived and "unarchive" or "archive"))
    end
    -- Filter the in-memory summaries without reopening files on every keystroke.
    --@param event table|nil Text change notification or nil on initial display and after deletion.
    --@return nil No return value.
    --@effect Replaces the list contents and selects the first match.
    local function fill(event)
        local selected = filtered[native.ui_index(results)]
        filtered = sessions.filter(list, native.ui_text(search))
        elsewhere = #filtered == 0 and #sessions.filter(others, native.ui_text(search)) or 0
        if type(owner) == "table" then owner.match_count = #filtered end
        for i, id in ipairs(scopes) do
            local count = (i == 2) == archived and #list or #others
            native.ui_text(id, t(i == 1 and "current_chats" or "archived") .. "  " .. count)
            native.ui_segment(id, (i == 2) == archived)
        end
        local rows, signals, active = {}, {}, #filtered > 0 and 1 or 0
        for index, item in ipairs(filtered) do
            rows[index], signals[index] = navigation.row(app, item, false)
            if selected and selected.id == item.id then active = index end
        end
        kit.items(results, rows, active, signals, filtered)
        selection()
    end
    -- Reuse cached headers when activity changes and fetch new headers when reactivating the page.
    --@param none Reads the application's current summaries.
    --@return nil No return value.
    --@effect Keeps a mark change or a deletion in sync with both detail pages.
    owner.redraw = function()
        divide()
        fill()
    end
    -- Switch between current and archived chats, keeping the search text.
    --@param state boolean True for the archive.
    --@return nil No return value.
    --@effect Replaces the list contents.
    owner.show_archived = function(state)
        if archived == state then return end
        archived = state
        owner.redraw()
    end
    for i, id in ipairs(scopes) do
        -- Choose the list behind this segment.
        --@param event table Click notification.
        --@return nil No return value.
        --@effect Shows current or archived chats.
        kit.on(id, "click", function(event) owner.show_archived(i == 2) end)
    end
    -- Archive the highlighted conversation, or return it to the current ones.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Uses the shared operation, which refreshes this page.
    kit.on(store, "click", function(event)
        local item = filtered[native.ui_index(results)]
        if item then app.archive(item, app.settings.archived[item.hash] == nil) end
    end)
    -- Reload after a possible write from another running instance.
    --@param event table Page activation.
    --@return nil No return value.
    --@effect Refreshes the application's cached summary list.
    kit.on(dialog, "reload", function(event) navigation.refresh(app) end)
    -- Display menu commands for the precise row that was clicked.
    --@param event table Context request and row.
    --@return nil No return value.
    --@effect Routes a file or clipboard action to the shared controller.
    kit.on(results, "context", function(event) navigation.context(app, navigation.clicked(app, event), event) end)
    -- Use the filtered order rather than a selection that could point at another conversation.
    --@param event table One-based position in this result list.
    --@return nil No return value.
    --@effect Updates the bookmark and the saved conversation list.
    kit.on(results, "bookmark", function(event)
        local item = navigation.clicked(app, event)
        if item then navigation.mark(app, item) end
    end)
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
    if marked then
        -- Keep search exclusions in place and retain the highlighted row by identity after a drop.
        --@param event table Source and destination packed into a single notification.
        --@return nil No return value.
        --@effect Reorders the visible subset without opening or changing a conversation.
        kit.on(results, "reorder", function(event)
            navigation.move_mark(app, filtered, event.number // 65536, event.number % 65536)
        end)
    end
    fill()
    -- Open the highlighted conversation, ignoring an empty search.
    --@param event table Button click, Enter or double-click.
    --@return nil No return value.
    --@effect Keeps the history tab accessible and gives the selected address to the controller.
    local function do_open(event)
        local item = navigation.clicked(app, event) or filtered[native.ui_index(results)]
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
    local form = kit.form(owner, { text = t("appearance"), resize = true, min_width = 454, min_height = 390 })
    local mode_label = kit.create("label", form, { text = t("mode") })
    local mode = kit.radios(form, { t("time"), t("light"), t("dark") }, index_of(appearance.modes, settings.theme))
    local start_label = kit.create("label", form, { text = t("light_start") })
    local end_label = kit.create("label", form, { text = t("light_end") })
    local range = kit.create("button", form, { text = t("time_axis"), symbol = "dayrange", flat = true })
    local hint = kit.create("label", form, { muted = true, small = true, text = t("axis_hint") })
    local morning, evening
    native.ui_tip(range, t("axis_hint"))
    local size_label = kit.create("label", form, { text = t("reading_size") })
    local size = kit.create("slider", form, { value = settings.text_scale })
    local amount = kit.create("label", form, { text = settings.text_scale .. "%", right = true })
    native.ui_tip(size, t("reading_size"))
    local contrast = kit.create("check", form, { text = t("contrast") })
    local sans = kit.create("check", form, { text = t("prefer_sans") })
    local mono = kit.create("check", form, { text = t("prefer_mono") })
    local viewer_check = kit.create("check", form, { text = t("viewer_auto") })
    local animate = kit.create("check", form, { text = t("animations") })
    native.ui_tip(animate, t("animation_hint"))
    local stamp_label = kit.create("label", form, { text = t("stamp_position") })
    local stamp = kit.radios(form, { t("stamp_beside"), t("stamp_right") }, settings.stamp_right and 2 or 1)
    local date_label = kit.create("label", form, { text = t("message_date") })
    local date_choice = kit.create("combo", form)
    kit.items(date_choice, { t("date_auto"), t("date_full"), t("date_clock") }, settings.message_date or 1)
    local thought_label = kit.create("label", form, { text = t("reasoning_display") })
    local thought = kit.radios(form, { t("reasoning_collapsed"), t("reasoning_expanded") }, settings.reasoning_open and 2 or 1)
    local chat_note = kit.create("label", form, { text = t("conversation_hint"), small = true, muted = true })
    local note = kit.create("label", form, { text = t("theme_hint"), small = true, muted = true })
    -- Track stored choices separately from the fonts currently selected into native controls.
    --@param none No parameters.
    --@return nil No return value.
    --@effect Removes each asterisk as soon as its setting is restored.
    local function font_notice()
        local base = settings.startup or settings
        local a, b = base.prefer_sans ~= settings.prefer_sans, base.prefer_mono ~= settings.prefer_mono
        local resized = base.text_scale ~= settings.text_scale
        native.ui_text(size_label, t("reading_size") .. (resized and " *" or ""))
        native.ui_text(sans, t("prefer_sans") .. (a and " *" or ""))
        native.ui_text(mono, t("prefer_mono") .. (b and " *" or ""))
        native.ui_text(note, (a or b or resized) and "*  " .. t("restart_saved") or t("theme_hint"))
    end
    local preview = kit.create("rich", form)
    owner.mark = { hero = kit.create("logo", form), shown = true, reduced = not settings.animate }
    native.ui_checked(contrast, settings.high_contrast)
    native.ui_checked(sans, settings.prefer_sans)
    native.ui_checked(mono, settings.prefer_mono)
    native.ui_checked(viewer_check, settings.viewer_highlight ~= false)
    native.ui_checked(animate, settings.animate)
    native.ui_rich_append(preview, "yaca\r", { bold = true, color = { 0x112b91, 0xa7bdff } })
    native.ui_rich_append(preview, t("preview_text"), {})
    native.ui_rich_append(preview, "\nlocal t = os.date('%H:%M')", { mono = true, color = { 0x196b44, 0x78ceac } })
    native.ui_rich_top(preview)
    -- Fit the visual sample below the controls without allocating a separate window.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Keeps labels and controls aligned in two columns.
    kit.reflow(form, function(w, h)
        local zh = i18n.language == "zh"
        local column, second = kit.pair(w, zh and 343 or 349)
        local wrap_fonts = not zh and column < 418
        local display_h = (second and 167 or 152) + (wrap_fonts and 30 or 0)
        local right = second or 12
        local display_top = second and 6 or 183
        local conversation_top = display_top + display_h + 10
        local preview_top = second and conversation_top or conversation_top + 192
        local minimum = preview_top + (second and 194 or 125)
        native.ui_extent(form, minimum)
        local x, y, span = kit.group(form, 1, t("appearance"), 12, 6, column, 167)
        local label = zh and 84 or wrap_fonts and 96 or 120
        kit.place(mode_label, x, y + 5, label - 4, 23)
        kit.radio_row(mode, x + label, y, span - label, 115)
        local half = (span - 10) // 2
        kit.place(start_label, x, y + 35, half, 23)
        kit.place(end_label, x + half + 10, y + 35, half, 23)
        kit.place(range, x, y + 59, span, 33)
        kit.place(hint, x, y + 98, span, 38)

        x, y, span = kit.group(form, 2, t("display_options"), right, display_top, column, display_h)
        local slider_w = math.min(410, span - label - 60)
        kit.place(size_label, x, y + 6, label - 4, 23)
        kit.place(size, x + label, y - 1, slider_w, 32)
        kit.place(amount, x + label + slider_w + 4, y + 5, 54, 23)
        local split = (span - 8) * (zh and 48 or 46) // 100
        kit.place(contrast, x, y + 37, split, 25)
        kit.place(animate, x + split + 8, y + 37, span - split - 8, 25)
        kit.place(sans, x, y + 67, wrap_fonts and span or split, 25)
        local offset = wrap_fonts and 0 or split + 8
        kit.place(mono, x + offset, y + (wrap_fonts and 97 or 67), span - offset, 25)
        kit.place(note, x, y + (wrap_fonts and 126 or 96), span, second and 40 or 28)

        x, y, span = kit.group(form, 3, t("conversation_group"), 12, conversation_top, column, 183)
        kit.place(stamp_label, x, y + 5, label - 4, 22)
        local first = math.min((span - label) // 2, 152)
        kit.place(stamp[1], x + label, y, first, 25)
        kit.place(stamp[2], x + label + first, y, span - label - first, 25)
        kit.place(thought_label, x, y + 36, label - 4, 22)
        local thought_w = zh and first or math.min(first, span - label - 131)
        kit.place(thought[1], x + label, y + 31, thought_w, 25)
        kit.place(thought[2], x + label + thought_w, y + 31, span - label - thought_w, 25)
        kit.place(date_label, x, y + 68, label - 4, 23)
        kit.place(date_choice, x + label, y + 62, span - label, 160)
        kit.place(viewer_check, x, y + 99, span, 25)
        kit.place(chat_note, x, y + 128, span, 26)
        local available = second and 183 or math.min(math.max(115, h - preview_top - 10), 183)
        x, y, span = kit.group(form, 4, t("preview_group"), right, preview_top, column, available)
        local size_px = math.min(96, span // 4, available - 36)
        local text_h = math.min(99, available - 36)
        kit.place(owner.mark.hero, x, y + (available - 36 - size_px) // 2, size_px, size_px)
        kit.place(preview, x + size_px + 14, y + (available - 36 - text_h) // 2, span - size_px - 14, text_h)
    end)
    -- Update the schedule editors after a clock format change.
    --@param event table|nil Activation or first display.
    --@return nil No return value.
    --@effect Preserves an incomplete schedule while reformatting valid values.
    local function reload(event)
        font_notice()
        native.ui_index(date_choice, settings.message_date or 1)
        native.ui_zoom(preview, settings.text_scale)
        for i, id in ipairs(mode) do native.ui_checked(id, appearance.modes[i] == settings.theme) end
        for i, id in ipairs(stamp) do native.ui_checked(id, (i == 2) == (settings.stamp_right == true)) end
        for i, id in ipairs(thought) do native.ui_checked(id, (i == 2) == (settings.reasoning_open == true)) end
        morning, evening = appearance.minutes(settings.light_start), appearance.minutes(settings.light_end)
        native.ui_flag(range, morning * 2048 + evening)
        native.ui_text(start_label, t("light_start") .. "    " .. appearance.clock(morning, settings.clock12))
        native.ui_text(end_label, t("light_end") .. "    " .. appearance.clock(evening, settings.clock12))
        for _, id in ipairs({ range, start_label, end_label, hint }) do native.ui_enable(id, settings.theme == "time") end
    end
    -- Validate the interval before updating the display.
    --@param event table Native control notification.
    --@return nil No return value.
    --@effect Restarts the scheduled palette only when the appearance changes.
    local function changed(event)
        local theme = appearance.modes[kit.radio_index(mode)]
        for _, id in ipairs({ range, start_label, end_label, hint }) do native.ui_enable(id, theme == "time") end
        local from, until_time = appearance.clock(morning, false), appearance.clock(evening, false)
        local changes = { theme = theme, animate = native.ui_checked(animate),
            prefer_sans = native.ui_checked(sans), prefer_mono = native.ui_checked(mono),
            viewer_highlight = native.ui_checked(viewer_check),
            text_scale = native.ui_index(size), high_contrast = native.ui_checked(contrast),
            light_start = from, light_end = until_time,
            message_date = native.ui_index(date_choice), stamp_right = kit.radio_index(stamp) == 2, reasoning_open = kit.radio_index(thought) == 2 }
        local different, immediate = false, false
        for key, value in pairs(changes) do
            if settings[key] ~= value then
                different = true
                if not settings.startup or settings.startup[key] == nil then immediate = true end
            end
        end
        if not different then return end
        local ok, err = config.change(settings, changes)
        if not ok then owner.invalid = true native.ui_text(hint, tostring(err)) return end
        owner.invalid = false
        native.ui_text(hint, t("axis_hint"))
        font_notice()
        if immediate then on_saved() end
    end
    kit.on(form, "reload", reload)
    for _, id in ipairs(mode) do kit.on(id, "click", changed) end
    kit.on(date_choice, "select", changed)
    for _, id in ipairs(stamp) do kit.on(id, "click", changed) end
    for _, id in ipairs(thought) do kit.on(id, "click", changed) end
    -- Show the exact thumb position immediately and commit one preference change after the drag.
    --@param event table Native trackbar change, including keyboard steps.
    --@return nil No return value.
    --@effect Updates only the live text preview while the user is dragging.
    kit.track(owner, size, "select", function(event)
        local scale = native.ui_index(size)
        native.ui_text(amount, scale .. "%")
        native.ui_zoom(preview, scale)
    end, changed)
    -- Show both endpoints immediately, including overnight intervals, but write only a settled pair.
    --@param event table Two packed eleven-bit local minute values.
    --@return nil No return value.
    --@effect Updates both clock labels without publishing intermediate settings.
    kit.track(owner, range, "interval", function(event)
        if kit.radio_index(mode) ~= 1 then return end
        morning, evening = event.number >> 11, event.number & 2047
        native.ui_text(start_label, t("light_start") .. "    " .. appearance.clock(morning, settings.clock12))
        native.ui_text(end_label, t("light_end") .. "    " .. appearance.clock(evening, settings.clock12))
    end, changed)
    for _, control in ipairs({ contrast, sans, mono, animate, viewer_check }) do kit.on(control, "click", changed) end
    reload()
    kit.show_modal(form, owner)
    motion.set(owner.mark, "welcome")
    native.ui_focus(mode[kit.radio_index(mode)])
    return form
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
    local dialog = kit.form(owner, { text = title, resize = true, min_width = 492, min_height = 182 })
    local empty = kit.create("label", dialog, { text = t("connection_empty"), heading = true })
    local first = kit.create("label", dialog, { text = t("connection_first"), muted = true })
    local hint = kit.create("label", dialog, { text = t("order_hint"), muted = true, small = true })
    local list = kit.create("list", dialog, { reorder = true, row_height = 35 })
    local note = kit.create("label", dialog, { text = t("connections_hint"), muted = true, small = true })
    local summary = kit.create("label", dialog, { strong = true, end_ellipsis = true })
    local limits = kit.create("label", dialog, { muted = true, small = true })
    local detail = kit.create("label", dialog, { muted = true, end_ellipsis = true })
    local check = kit.create("button", dialog, { text = t("test"), symbol = "light" })
    local key_state = kit.create("label", dialog, { muted = true, end_ellipsis = true })
    local lock = kit.create("button", dialog, { text = t("key_unlock") })
    local up = kit.create("button", dialog, { text = t("move_up") })
    local down = kit.create("button", dialog, { text = t("move_down") })
    local add = kit.create("button", dialog, { text = t("add_connection"), symbol = "plus", primary = true })
    local modify = kit.create("button", dialog, { text = t("edit_connection") })
    local remove = kit.create("button", dialog, { text = t("delete"), danger = true })
    local address = kit.create("label", dialog, { muted = true, small = true, end_ellipsis = true })
    local trial = kit.create("button", dialog, { text = t("trial"), symbol = "chat" })
    local cancel_probe, running, dots, selected
    local last_width, last_height, last_count
    -- Reserve a stable selection panel below the list and group row actions on one line.
    --@param w integer Logical page width.
    --@param h integer Logical page height.
    --@return nil No return value.
    --@effect Keeps the selection details and test actions reachable when the list grows.
    local function arrange(w, h)
        local count = #app.profiles
        last_width, last_height, last_count = w, h, count
        local minimum = count == 0 and 182 or count == 1 and 351 or 397
        native.ui_extent(dialog, minimum)
        h = math.max(h, minimum)
        local bottom = math.min(h - 193, 144 + count * 35)
        local x, y, span = kit.group(dialog, 1, title, 12, 6, w - 24, count == 0 and 151 or bottom - 16)
        for _, control in ipairs({ list, modify, remove, up, down, note, check, detail, summary, limits, key_state, address, trial }) do
            native.ui_show(control, count > 0)
        end
        native.ui_show(hint, count > 1)
        native.ui_show(empty, count == 0)
        native.ui_show(first, count == 0)
        if count == 0 then
            native.ui_group(dialog, 2, "", 0, 0, 0, 0)
            kit.place(empty, x, y + 5, span - 138, 33)
            kit.place(first, x, y + 48, span, 68)
            kit.place(add, x + span - 125, y + 4, 125, 34)
            return
        end
        local button = math.min(119, (span - 30) // 5)
        for i, id in ipairs({ add, modify, remove }) do
            kit.place(id, x + (i - 1) * (button + 6), y, button, 30)
        end
        kit.place(up, x + span - button * 2 - 6, y, button, 30)
        kit.place(down, x + span - button, y, button, 30)
        local wide = w >= (i18n.language == "zh" and 726 or 850)
        local row_top = y + 38
        local notice = (count > 1 and not wide) and 49 or 28
        local list_h = bottom - row_top - notice - 8
        kit.place(list, x, row_top, span, list_h)
        kit.place(note, x, row_top + list_h + 4, wide and count > 1 and span // 2 or span, 23)
        if count > 1 then
            local aside = wide and span // 2 or 0
            kit.place(hint, x + aside, row_top + list_h + (wide and 4 or 25), span - aside, 23)
        end
        x, y, span = kit.group(dialog, 2, t("selected_connection"), 12, bottom, w - 24, 184)
        local action = i18n.language == "zh" and 138 or 184
        kit.place(summary, x, y + 1, span - action - 12, 24)
        kit.place(trial, x + span - action, y, action, 31)
        kit.place(address, x, y + 29, span - action - 12, 22)
        kit.place(limits, x, y + 52, span, 34)
        kit.place(key_state, x, y + 88, span - 132, 24)
        kit.place(lock, x + span - 124, y + 83, 124, 30)
        kit.place(check, x, y + 119, action, 31)
        kit.place(detail, x + action + 12, y + 123, span - action - 12, 25)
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
        kit.enable(up, i > 1, list)
        kit.enable(down, i > 0 and i < #rows, list)
        native.ui_enable(add, #rows < 128)
        native.ui_enable(modify, selected ~= nil)
        native.ui_enable(remove, selected ~= nil)
        local state = selected and status(selected) or { text = t("test"), flag = 0 }
        probe.paint(check, state)
        local label = selected and ((selected.label or "") ~= "" and selected.label or service_name(catalog.rows[catalog.index(selected)]))
        local name = selected and (label .. "     " .. selected.model) or ""
        native.ui_text(summary, name)
        native.ui_tip(summary, name)
        local route = selected and (selected.protocol .. "    " .. catalog.endpoint(selected):gsub("[?#].*$", ""):gsub("://[^/]*@", "://")) or ""
        native.ui_text(address, route)
        native.ui_tip(address, route)
        native.ui_enable(trial, selected ~= nil)
        native.ui_text(limits, selected and (t("connection_summary", selected.context_window,
            catalog.effort_label(catalog.effort(selected)), selected.timeout) .. "    " ..
            t("profile_output", selected.max_tokens > 0 and tostring(selected.max_tokens) or t("profile_default"))) or "")
        native.ui_text(detail, state.detail or t("probe_hint"))
        native.ui_tip(detail, state.detail or t("probe_hint"))
        native.ui_enable(check, selected ~= nil and not running)
        -- Storage and, for a password record, whether this run has already unlocked it.
        local method = selected and secret.mode(selected) or "plain"
        local stored = selected and ((selected.protected_key or "") ~= "" or (selected.api_key or "") ~= "")
        local state_key = not selected and "" or not stored and "key_state_none" or method == "password"
            and (secret.locked(selected) and "key_state_locked" or "key_state_open") or "key_state_" .. method
        native.ui_text(key_state, state_key == "" and "" or t(state_key))
        native.ui_tip(key_state, state_key == "" and "" or t(state_key))
        native.ui_show(lock, method == "password" and #rows > 0)
        native.ui_text(lock, t(selected and secret.locked(selected) and "key_unlock" or "key_lock"))
        native.ui_enable(lock, method == "password" and not running)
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
            local label = ((item.label or "") ~= "" and item.label or service_name(catalog.rows[brand])) .. "     " .. catalog.label(brand, item.model)
            rows[i] = i .. "     " .. util.truncate(label, 320) .. "\t" .. (result.flag > 0 and result.text or "")
            if (app.saved_profile or selected) == item then index = i end
        end
        kit.items(list, rows, index, icons)
        app.saved_profile = nil
        selection()
    end
    -- Unlock a password-protected key on request, or lock it again so the next use asks for the password.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Opens the password prompt or drops the key from this process; never writes the record.
    kit.on(lock, "click", function(event)
        if running or not selected or secret.mode(selected) ~= "password" then return end
        if secret.locked(selected) then
            if keys.ready(owner.root, selected, selection) then selection() end
        else
            secret.forget(selected)
            selection()
        end
    end)
    -- Start an isolated temporary chat using exactly the highlighted profile.
    --@param event table Explicit click on the temporary chat action.
    --@return nil No return value.
    --@effect Unlocks the selected profile if needed and opens a separate text-only window.
    kit.on(trial, "click", function(event)
        local row = selected
        if not row then return end
        local missing = config.missing(row)
        if missing then native.ui_message(dialog, title, t(missing), "info") return end
        -- An unlock completion can open only the original selection.
        --@param none Uses the original profile and dialog.
        --@return nil No return value.
        --@effect Opens or refocuses the temporary chat.
        local function ready()
            if selected == row then require("yaca.ui.trial").open(app, row) end
        end
        if keys.ready(owner.root, row, ready) then ready() end
    end)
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
            owner.probing = running ~= nil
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
--@param navigate function Dispatches a named application command.
--@param restart_check function|nil Returns why a restart is impossible now, then any unsaved work it would discard.
--@return nil No return value.
--@effect Updates only general settings, leaving model and permission drafts untouched.
function M.options(owner, settings, saved, navigate, restart_check)
    local form = kit.form(owner, { text = t("general"), resize = true, min_width = 510, min_height = 459 })
    local languages = kit.radios(form, { t("language_auto"), "简体中文", "English" }, index_of(LANGUAGES, settings.language))
    local clock_label = kit.create("label", form, { text = t("time_format") })
    local clock = kit.radios(form, { t("hours_24"), t("hours_12") }, settings.clock12 and 2 or 1)
    local date_label = kit.create("label", form, { text = t("date_format") })
    local date = kit.create("combo", form)
    kit.items(date, { "yyyy-MM-dd", "yyyy/MM/dd", "dd/MM/yyyy", "MM/dd/yyyy" }, settings.date_style)
    local sample = kit.create("label", form, { muted = true, text = appearance.stamp(settings, os.time()) })
    local restart = kit.create("label", form, { text = "*  " .. t("restart_saved"), small = true, muted = true })
    local icon = kit.create("check", form, { text = t("system_tray"), tip = t("tray_tip") })
    native.ui_checked(icon, settings.tray)
    local behavior = kit.create("label", form, { text = t("close_action") })
    local tray = kit.radios(form, { t("close_exit"), t("tray") }, settings.close_to_tray and 2 or 1)
    local warning = kit.create("check", form, { text = t("confirm_exit") })
    native.ui_checked(warning, settings.confirm_exit)
    local sidebar = kit.create("check", form, { text = t("show_sidebar") })
    native.ui_checked(sidebar, settings.sidebar)
    local startup = kit.create("check", form, { text = t("update_auto") })
    native.ui_checked(startup, settings.automatic)
    local directory = kit.create("label", form, { text = settings.data_dir, ellipsis = true })
    local open_data = kit.create("button", form, { text = t("open_data"), flat = true })
    local open_config = kit.create("button", form, { text = t("open_config"), flat = true })
    native.ui_tip(open_config, settings.path)
    -- Use the same command as the Settings menu; never send the file to a model.
    --@param event table Activation of the configuration button.
    --@return nil No return value.
    --@effect Opens the portable INI in its dedicated local source editor.
    kit.on(open_config, "click", function(event) navigate("config") end)
    native.ui_tip(directory, settings.data_dir)
    -- Open only the local data directory of this running portable copy.
    --@param event table Button activation.
    --@return nil No return value.
    --@effect Asks Explorer to open the folder and reports any error in the active form.
    kit.on(open_data, "click", function(event)
        local ok, err = native.ui_file(owner.root, settings.data_dir, "folder")
        if not ok then native.ui_message(form, t("data_files"), tostring(err), "error") end
    end)
    -- Where the data lives: beside the program, for this Windows user or in a chosen folder.
    local datadir = require("yaca.datadir")
    local where = datadir.current or { mode = "portable", reason = "found", others = {} }
    local spots = { "portable", "device", "custom" }
    local spot = kit.radios(form, { t("data_portable"), t("data_device"), t("data_custom") }, index_of(spots, where.mode))
    local spot_path = kit.create("edit", form, { text = where.mode == "custom" and settings.data_dir or "", tip = t("data_custom_tip") })
    local spot_note = kit.create("label", form, { muted = true, small = true })
    local move = kit.create("button", form, { text = t("data_switch") })
    local reset = kit.create("button", form, { text = t("factory_reset"), danger = true })
    local lines = { t("data_where_" .. (where.reason == "argument" and "argument" or where.mode)) }
    for _, other in ipairs(where.others or {}) do lines[#lines + 1] = t("data_other", other.dir) end
    if datadir.unreachable then lines[#lines + 1] = t("data_unreachable", datadir.unreachable) end
    native.ui_text(spot_note, table.concat(lines, "\n"))
    native.ui_tip(spot_note, table.concat(lines, "\n"))
    local arrange
    -- Offer the switch only for a different place, and the path field only for a chosen folder.
    --@param event table|nil Radio click or path edit.
    --@return nil No return value.
    --@effect Shows the path row on demand and enables the switch only for a different location.
    local function spot_state(event)
        local mode = spots[kit.radio_index(spot)]
        native.ui_enable(spot_path, mode == "custom")
        local path = util.trim(native.ui_text(spot_path))
        local changed = mode == "custom" and path ~= "" and path:lower() ~= settings.data_dir:lower()
        native.ui_enable(move, changed or (mode ~= "custom" and mode ~= where.mode))
        if event and event.id ~= spot_path then
            local w, h = native.ui_size(form)
            local dpi = native.ui_scale(96)
            native.ui_layout(form, arrange, w * 96 // dpi, h * 96 // dpi)
        end
    end
    for _, radio in ipairs(spot) do kit.on(radio, "click", spot_state) end
    kit.on(spot_path, "change", spot_state)
    -- Copy the data to the chosen place, keep the old folder as a backup and restart there.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Moves the data folder for the next start and restarts after confirmation.
    kit.on(move, "click", function(event)
        local mode = spots[kit.radio_index(spot)]
        local path = mode == "custom" and util.trim(native.ui_text(spot_path)) or nil
        local shown = mode == "custom" and path or mode == "device" and where.candidates and where.candidates.device
            or where.candidates and where.candidates.portable or ""
        local blocked, pending
        if restart_check then blocked, pending = restart_check() end
        if blocked then native.ui_message(form, t("data_files"), blocked, "info") return end
        local text = t("data_switch_confirm", shown) .. (pending and "\n\n" .. pending or "")
        if native.ui_message(form, t("data_files"), text, "yesno") ~= "yes" then return end
        local target, outcome, detail = datadir.relocate(mode, path)
        if not target then
            local reason = t("move_" .. outcome) .. (detail and ("\n\n" .. detail) or "")
            native.ui_message(form, t("data_files"), t("data_switch_failed", reason), "error")
            return
        end
        settings.data_dir, settings.frozen = target, true
        navigate("restart_now")
    end)
    -- Set the configuration aside and restart with defaults, keeping every chat.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Renames config.ini and restarts after confirmation.
    kit.on(reset, "click", function(event)
        local blocked, pending
        if restart_check then blocked, pending = restart_check() end
        if blocked then native.ui_message(form, t("factory_reset"), blocked, "info") return end
        local text = t("factory_reset_confirm") .. (pending and "\n\n" .. pending or "")
        if native.ui_message(form, t("factory_reset"), text, "yesno") ~= "yes" then return end
        local ok, err = datadir.reset(settings)
        if not ok then native.ui_message(form, t("factory_reset"), t("factory_reset_failed", err), "error") return end
        navigate("restart_now")
    end)
    spot_state()
    local count_label = kit.create("label", form, { text = t("recent_limit") })
    local app_modes = require("yaca.agent.control").modes
    local access = kit.radios(form, { t("app_off"), t("app_read"), t("app_control") }, index_of(app_modes, settings.control_mode))
    local access_hint = kit.create("label", form, { text = t("app_access_note"), muted = true, small = true })
    local mode_switch = kit.create("check", form, { text = t("app_modes") })
    native.ui_checked(mode_switch, settings.control_modes == true)
    native.ui_enable(mode_switch, settings.control_mode == "control")
    local count = kit.create("edit", form, { text = tostring(settings.recent_limit) })
    kit.number(form, count, "recent_limit", t("recent_limit"), 12)
    local note = kit.create("label", form, { text = t("recent_hint"), small = true, muted = true })
    -- Arrange conventional property groups on a common left edge. Wrap options on small screens.
    --@param w integer Logical page width.
    --@param h integer Logical page height.
    --@return nil No return value.
    --@effect Keeps controls near their captions and preserves a readable width for long paths.
    arrange = function(w, h)
        local zh = i18n.language == "zh"
        local page = w - 24
        local column, second = kit.pair(w, zh and 347 or 351)
        local tight = not zh and column < 430
        local pending = settings.startup and settings.language ~= settings.startup.language
        local language_h = second and 91 or (pending and 83 or 56)
        local dates_top = second and 6 or language_h + 15
        local x, y, span = kit.group(form, 1, t("language") .. (pending and " *" or ""), 12, 6, column, language_h)
        if tight then
            kit.place(languages[1], x, y, 146, 25)
            kit.place(languages[2], x + 146, y, 97, 25)
            kit.place(languages[3], x + 243, y, span - 243, 25)
        else
            kit.radio_row(languages, x, y, span, 172)
        end
        native.ui_show(restart, not not (pending or second))
        native.ui_text(restart, pending and "*  " .. t("restart_saved") or t("language_notice"))
        kit.place(restart, x, y + 31, span, second and 34 or 24)
        -- The fonts differ between versions of Windows and scales, so the text itself decides about the widths.
        local col = tight and 0 or math.max(native.ui_natural(clock_label), native.ui_natural(date_label))
        local hours, noon = native.ui_natural(clock[1]), native.ui_natural(clock[2])
        local gap = math.max(2, math.min(10, (column - 24 - col - hours - noon) // 2))
        if not tight then col = col + gap end
        local format = native.ui_natural(date) + 10
        local shown = native.ui_natural(sample) + 6
        local below = col + format + 12 + shown > column - 24
        local dates_h = below and 110 or 91
        x, y, span = kit.group(form, 2, t("dates"), second or 12, dates_top, column, dates_h)
        local clock_w = hours + gap
        native.ui_show(clock_label, not tight)
        native.ui_show(date_label, not tight)
        if not tight then
            kit.place(clock_label, x, y + 4, col - 4, 22)
            kit.place(date_label, x, y + 36, col - 4, 23)
        end
        kit.place(clock[1], x + col, y, clock_w, 25)
        kit.place(clock[2], x + col + clock_w, y, span - col - clock_w, 25)
        kit.place(date, x + col, y + 29, format, 180)
        if below then kit.place(sample, x + col, y + 65, span - col, 20)
        else kit.place(sample, x + col + format + 12, y + 35, span - col - format - 12, 23) end

        local startup_top = dates_top + dates_h + 9
        local startup_h = (settings.tray or second) and 119 or 89
        x, y, span = kit.group(form, 3, t("window_options"), 12, startup_top, column, startup_h)
        kit.place(icon, x, y, span, 25)
        for _, id in ipairs({ behavior, tray[1], tray[2] }) do native.ui_show(id, settings.tray) end
        local first = zh and 82 or 74
        local action = zh and 96 or 91
        kit.place(behavior, x, y + 34, first, 23)
        kit.place(tray[1], x + first, y + 30, action, 25)
        kit.place(tray[2], x + first + action, y + 30, span - first - action, 25)
        local sy = y + (settings.tray and 60 or 30)
        local checks = tight and math.min(141, span - 198) or math.min(178, span * 44 // 100)
        kit.place(warning, x, sy, checks, 25)
        kit.place(startup, x + checks, sy, span - checks, 25)
        local nav_top = second and startup_top or startup_top + startup_h + 9
        local nav_h = second and 119 or 94
        x, y, span = kit.group(form, 4, t("navigation"), second or 12, nav_top, column, nav_h)
        local rx, ry = x + (second and 0 or span - 262), y + (second and 30 or 0)
        kit.place(sidebar, x, y, second and span or span - 268, 25)
        kit.place(count_label, rx, ry + 5, 126, 23)
        kit.place(count, rx + 130, ry, 128, 30)
        -- Reserve two full lines below the number editor before the next group.
        kit.place(note, x, ry + 33, span, 38)

        local custom = kit.radio_index(spot) == 3
        local data_top = nav_top + nav_h + 10
        local separate = w < (zh and 645 or 712)
        local buttons = separate and 31 or 0
        local path_h = custom and 36 or 0
        local text_h = 36 + (#lines - 1) * 31
        local data_h = 91 + buttons + path_h + text_h + (separate and 34 or 0)
        x, y, span = kit.group(form, 5, t("data_files"), 12, data_top, page, data_h)
        local links = zh and 256 or 384
        local bx = separate and x or x + span - links
        kit.place(directory, x, y + 4, separate and span or span - links - 6, 23)
        kit.place(open_config, bx, y + buttons - 2, links // 2, 29)
        kit.place(open_data, bx + links // 2 + 4, y + buttons - 2, links // 2 - 4, 29)
        kit.radio_row(spot, x, y + buttons + 30, span, 208)
        kit.show_field(spot_path, custom)
        if custom then kit.place(spot_path, x, y + buttons + 60, span, 30) end
        local footer = y + buttons + 62 + path_h
        local advance, danger = zh and 128 or 156, zh and 153 or 180
        kit.place(spot_note, x, footer + 2, separate and span or span - advance - danger - 20, text_h)
        if separate then footer = footer + text_h + 2 end
        kit.place(move, separate and x or x + span - advance - danger - 8, footer, advance, 31)
        kit.place(reset, x + span - danger, footer, danger, 31)

        local access_top = data_top + data_h + 10
        local together = w >= (zh and 674 or 734)
        local access_h = (together and 90 or 119)
        x, y, span = kit.group(form, 6, t("app_access"), 12, access_top, page, access_h)
        local choices = together and (zh and span // 2 or math.min(365, span - 370)) or span
        kit.radio_row(access, x, y, choices, 134)
        kit.place(mode_switch, together and x + choices or x, y + (together and 0 or 29), span - (together and choices or 0), 26)
        kit.place(access_hint, x, y + (together and 30 or 59), span, 34)
        native.ui_extent(form, access_top + access_h + 8)
    end
    kit.reflow(form, arrange)
    -- Persist independent general choices and reject an out-of-range recent count.
    --@param event table|nil Direct selection or completed typing.
    --@return nil No return value.
    --@effect Updates navigation visibility and tray behavior without changing the active chat.
    local function apply(event)
        local before, language, clock12 = settings.tray, settings.language, settings.clock12
        local n = config.number("recent_limit", native.ui_text(count))
        local ok, err = config.change(settings, { recent_limit = n, language = LANGUAGES[kit.radio_index(languages)],
            control_mode = app_modes[kit.radio_index(access)],
            control_modes = native.ui_checked(mode_switch),
            date_style = native.ui_index(date), clock12 = kit.radio_index(clock) == 2,
            tray = native.ui_checked(icon), close_to_tray = kit.radio_index(tray) == 2,
            confirm_exit = native.ui_checked(warning),
            automatic = native.ui_checked(startup), sidebar = native.ui_checked(sidebar) })
        native.ui_text(sample, appearance.stamp(settings, os.time()))
        owner.invalid = not ok or not n
        native.ui_text(note, ok and t(n and "recent_hint" or "bad_count") or tostring(err))
        if not ok then native.ui_checked(icon, settings.tray) end
        if before ~= settings.tray or language ~= settings.language or clock12 ~= settings.clock12 then
            local w, h = native.ui_size(form)
            local dpi = native.ui_scale(96)
            native.ui_layout(form, arrange, w * 96 // dpi, h * 96 // dpi)
        end
        native.ui_enable(mode_switch, settings.control_mode == "control")
        if ok then saved() end
    end
    kit.on(mode_switch, "click", apply)
    for _, choices in ipairs({ languages, clock, access, tray }) do
        for _, button in ipairs(choices) do kit.on(button, "click", apply) end
    end
    local stop_clock
    -- Show wall time only while the General section is visible.
    --@param none Uses the current formatting preferences and the local system clock.
    --@return nil No return value.
    --@effect Refreshes the sample and arms exactly one timer without saving any settings.
    local function update_clock()
        native.ui_text(sample, appearance.stamp(settings, os.time()))
        stop_clock = sched.after(1000, update_clock)
    end
    -- Manage the sample's timer when changing tabs, sections or window visibility.
    --@param shown boolean True for the active page of a visible settings tab.
    --@return nil No return value.
    --@effect Stops the prior timer and samples the clock immediately on activation.
    function owner.visibility(shown)
        if stop_clock then stop_clock() stop_clock = nil end
        if shown then update_clock() end
    end
    owner.visibility(true)
    kit.on(date, "select", apply)
    kit.on(warning, "click", apply)
    kit.on(icon, "click", apply)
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
        owner.visibility(true)
        native.ui_checked(sidebar, settings.sidebar)
        native.ui_checked(startup, settings.automatic)
        native.ui_checked(icon, settings.tray)
        for i, id in ipairs(tray) do native.ui_checked(id, i == (settings.close_to_tray and 2 or 1)) end
        local w, h = native.ui_size(form)
        local dpi = native.ui_scale(96)
        native.ui_layout(form, arrange, w * 96 // dpi, h * 96 // dpi)
    end)
    kit.show_modal(form, owner)
    native.ui_focus(languages[kit.radio_index(languages)])
end

-- Place one list of three send priorities, keyboard inversion and command prefix under Input.
--@param owner table Input section.
--@param settings table Portable preferences.
--@param saved function Updates current editors.
--@return nil No return value.
--@effect Applies input changes immediately without reordering permission modes.
function M.priorities(owner, settings, saved)
    local form = kit.form(owner, { text = t("send_options"), resize = true, min_width = 428, min_height = 286 })
    local hint = kit.create("label", form, { text = t("order_hint"), muted = true })
    local list = kit.create("list", form, { reorder = true, keycaps = true, row_height = 36 })
    local reverse = kit.create("check", form, { text = t("reverse") })
    local info = {}
    for i in ipairs(settings.order) do info[i] = kit.create("label", form, { muted = true, small = true }) end
    local label = kit.create("label", form, { text = t("prefix") })
    local prefix = kit.create("combo", form)
    local example = kit.create("label", form, { muted = true, small = true })
    kit.items(prefix, config.symbols, index_of(config.symbols, settings.prefix))
    -- Keep the three shortcut descriptions next to the list when space permits.
    --@param w integer Available width.
    --@param h integer Available height.
    --@return nil No return value.
    --@effect Reflows keyboard preferences.
    kit.reflow(form, function(w, h)
        local wide = w >= (i18n.language == "zh" and 702 or 839)
        local block = wide and 204 or 275
        local x, y, span = kit.group(form, 1, t("send_options"), 12, 6, w - 24, block)
        local list_w = wide and math.min(466, span * 46 // 100) or span
        kit.place(hint, x, y, span, 24)
        kit.place(list, x, y + 26, list_w, 108)
        kit.place(reverse, x, y + 141, span, 28)
        local offset = wide and list_w + 23 or 0
        for i, id in ipairs(info) do
            local line = wide and 35 + (i - 1) * 36 or 174 + (i - 1) * 24
            kit.place(id, x + offset, y + line, span - offset, 23)
        end
        x, y, span = kit.group(form, 2, t("command_settings"), 12, block + 16, w - 24, wide and 70 or 102)
        kit.place(label, x, y + 5, 130, 24)
        kit.place(prefix, x + 138, y, 105, 220)
        local inset = wide and 262 or 0
        kit.place(example, x + inset, y + (wide and 6 or 39), span - inset, 34)
        native.ui_extent(form, block + (wide and 94 or 126))
    end)
    -- Show the committed action for each shortcut.
    --@param selected integer Selected priority position.
    --@return nil No return value.
    --@effect Refreshes the list and current prefix example.
    local function display(selected)
        local keys = { settings.reverse and "Shift+Enter" or "Enter", "Ctrl+Enter", "Alt+Enter" }
        local rows = {}
        for i, key in ipairs(settings.order) do
            rows[i] = i .. "     " .. t("input_" .. key) .. "\t" .. keys[i]
            native.ui_text(info[i], t("input_" .. key) .. "    " .. t("order_" .. key))
        end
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

-- Group default mode, confirmation, mode order, User rules and the working style.
--@param owner table Permission preferences.
--@param settings table Portable preferences.
--@param saved function Publishes changes to idle pages and the running permission guard.
--@return nil No return value.
--@effect Keeps mode order independent of the default and active modes.
function M.modes(owner, settings, saved)
    local form = kit.form(owner, { text = t("permission_modes"), resize = true, min_width = 500, min_height = 445 })
    local label = kit.create("label", form, { text = t("default_mode") })
    local default = kit.create("combo", form)
    kit.items(default, permission.labels, index_of(permission.order, settings.default_mode))
    local confirm = kit.create("check", form, { text = t("confirm_yolo") })
    native.ui_checked(confirm, settings.confirm_yolo)
    local modes = kit.create("list", form, { reorder = true, row_height = 34 })
    local up = kit.create("button", form, { text = t("move_up") })
    local down = kit.create("button", form, { text = t("move_down") })
    local labels, fields = {}, {}
    for _, axis in ipairs(permission.axes) do
        labels[axis] = kit.create("label", form, { text = t("axis_" .. axis) })
        fields[axis] = kit.create("combo", form)
        kit.items(fields[axis], { t("permitted"), t("auto_review"), t("prompt_each"), t("blocked") },
            index_of(permission.choices, settings.user_rules[axis]))
    end
    local text = kit.create("multiline", form, { text = settings.user_prompt:gsub("\n", "\r\n") })
    local note = kit.create("label", form, { text = t("scope_note"), small = true, muted = true })
    local time_label = kit.create("label", form, { text = t("review_seconds"), tip = t("review_tip") })
    local seconds = kit.create("edit", form, { text = tostring(settings.review_seconds), tip = t("review_tip") })
    local range = kit.create("label", form, { text = t("review_range"), small = true, muted = true, tip = t("review_tip") })
    kit.number(form, seconds, "review_seconds", t("review_seconds"), config.REVIEW_SECONDS)
    -- Assign the flexible bottom area to the User instructions.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Keeps the rule matrix beside the mode order.
    kit.reflow(form, function(w, h)
        local zh = i18n.language == "zh"
        local narrow = w < (zh and 685 or 733)
        local second_row = narrow and 35 or 0
        local order_top = 104 + second_row
        h = math.max(h, order_top + 350)
        native.ui_extent(form, order_top + 350)
        local x, y, span = kit.group(form, 1, t("default_behavior"), 12, 6, w - 24, order_top - 15)
        local split = math.min(330, (w - 36) * 39 // 100)
        local col = zh and 130 or 144
        kit.place(label, x, y + 6, col - 4, 24)
        kit.place(default, x + col, y, 151, 178)
        local tx, ty = x + (narrow and 0 or math.max(col + 164, (span - 48) // 2)), y + second_row
        kit.place(time_label, tx, ty + 6, col - 4, 23)
        kit.place(seconds, tx + col, ty, 125, 30)
        kit.place(range, tx + col + 132, ty + 6, 74, 23)
        kit.place(confirm, x, ty + 34, span, 25)
        local mx, my, mw = kit.group(form, 2, t("mode_order"), 12, order_top, split, 212)
        local rx, ry, rw = kit.group(form, 3, t("user_rules"), split + 24, order_top, w - split - 36, 212)
        kit.place(modes, mx, my, mw, 136)
        kit.place(up, mx, my + 144, (mw - 6) // 2, 28)
        kit.place(down, mx + (mw + 6) // 2, my + 144, (mw - 6) // 2, 28)
        local caption = math.min(158, rw * 43 // 100)
        for i, axis in ipairs(permission.axes) do
            kit.place(labels[axis], rx, ry + 6 + (i - 1) * 35, caption - 3, 24)
            kit.place(fields[axis], rx + caption, ry + (i - 1) * 35, rw - caption, 160)
        end
        x, y, span = kit.group(form, 4, t("user_prompt"), 12, order_top + 221, w - 24, h - order_top - 233)
        local note_h = zh and 29 or 39
        kit.place(text, x, y, span, h - y - note_h - 22)
        kit.place(note, x, h - note_h - 14, span, note_h)
    end)
    -- Update movement availability from the current order.
    --@param event table|nil Selection notification.
    --@return nil No return value.
    --@effect Enables valid order changes only.
    local function selection(event)
        local i = native.ui_index(modes)
        kit.enable(up, i > 1, modes)
        kit.enable(down, i > 0 and i < 4, modes)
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
            review_seconds = config.number("review_seconds", native.ui_text(seconds)),
            confirm_yolo = native.ui_checked(confirm),
            user_prompt = util.lf(native.ui_text(text)) }
        if changes.confirm_yolo and changes.default_mode == "yolo" and settings.default_mode ~= "yolo"
            and native.ui_message(form, "Yolo", t("default_confirm"), "yesno") ~= "yes" then
            native.ui_index(default, index_of(permission.order, settings.default_mode))
            changes.default_mode = settings.default_mode
        end
        local rules_changed = false
        for axis, field in pairs(fields) do
            local value = permission.choices[native.ui_index(field)]
            changes.user_rules[axis] = value
            if value ~= settings.user_rules[axis] then rules_changed = true end
        end
        if not rules_changed then changes.user_rules = nil end
        local ok, err = config.change(settings, changes)
        owner.invalid = not ok or not changes.review_seconds
        native.ui_flag(range, changes.review_seconds and 0 or 1)
        native.ui_flag(note, owner.invalid and 1 or 0)
        native.ui_text(note, ok and t(changes.review_seconds and "scope_note" or "review_invalid") or tostring(err))
        if ok then saved() end
    end
    kit.on(up, "click", move)
    kit.on(down, "click", move)
    kit.on(modes, "select", selection)
    kit.on(modes, "reorder", move)
    kit.on(default, "select", apply)
    kit.on(confirm, "click", apply)
    for _, field in pairs(fields) do kit.on(field, "select", apply) end
    -- Persist only the settled prompt or the final edit on navigation.
    --@param event table Multiline edit.
    --@return nil No return value.
    --@effect Coalesces the current property page's text notifications.
    kit.on(text, "change", function(event) kit.edited(owner, apply) end)
    -- Validate a settled timeout independently of active reviews.
    --@param event table Seconds field change, including its step or reset buttons.
    --@return nil No return value.
    --@effect Writes a valid time limit for the next review through the property page transaction.
    kit.on(seconds, "change", function(event) kit.edited(owner, apply) end)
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
    local source = child(dialog, "label", { muted = true, end_ellipsis = true },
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
        local top = w < 690 and 162 or 144
        kit.place(versions, x, 116, span, top - 117)
        kit.place(list, x - 7, top, span + 14, h - top - 148)
        kit.place(automatic, x, h - 142, span, 27)
        kit.place(note, x, h - 108, span, 50)
        kit.place(page, w - 374, h - 44, 210, 34)
        kit.place(check, w - 153, h - 44, 135, 34)
    end)
    -- Format absolute package and release instants using the current Windows time zone.
    --@param event table|nil A clock notification, page activation or ordinary refresh.
    --@return nil No return value.
    --@effect Refreshes only local timestamps and the release list, preserving its selection.
    local function dates(event)
        local stamp = native.packed_at and t("update_built", native.sys_local_time(native.packed_at))
            or t("unpacked", native.lua_release)
        native.ui_text(source, stamp)
        native.ui_tip(source, stamp)
        local labels = {}
        for i, item in ipairs(state.versions or {}) do
            local date = item.time and native.sys_local_time(item.time) or item.date
            labels[i] = date .. "      " .. t(item.preview and "preview_version" or "stable_version") .. "      " .. item.tag
        end
        if state.list_busy then labels = { t("update_busy") }
        elseif #labels == 0 then labels[1] = t(state.list_error or "list_empty") end
        kit.items(list, labels, math.min(#labels, native.ui_index(list)))
    end
    kit.on(dialog, "time_change", dates)
    -- Draw stable check results separately from the list of published releases.
    --@param none Uses the shared update state.
    --@return nil No return value.
    --@effect Updates only this page and prevents overlapping checks.
    state.display = function()
        native.ui_checked(automatic, state.settings.automatic)
        local was = mark.activity
        mark.activity = (state.busy or state.list_busy) and "searching" or
            ((state.error and state.error ~= "update_empty") or state.list_error) and "offline" or
            updates.newer(state.settings.latest, state.current) and "found" or "current"
        motion.set(mark, mark.activity)
        if was ~= mark.activity and mark.activity == "offline" then motion.react(mark, 0, 3) end
        native.ui_text(status, updates.status(state))
        local comparison = updates.difference(not state.list_busy and state.versions or nil, native.packed_at)
        native.ui_text(versions, comparison)
        native.ui_tip(versions, comparison)
        native.ui_enable(check, not state.busy and not state.list_busy)
        dates()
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
    --@effect Updates the check mark and local times without triggering another update request.
    kit.on(dialog, "reload", function(event)
        native.ui_checked(automatic, state.settings.automatic)
        dates(event)
    end)
    state.display()
    kit.show_modal(dialog, owner)
    if not state.versions then
        if not state.error and (state.settings.latest or "") == "" then updates.check(state) end
        updates.list(state)
    end
    native.ui_focus(page)
    return dialog
end

-- Show product identity, portable location and release controls in a first-class page.
--@param owner table Tab descriptor.
--@param version string Application version.
--@param directory string Full portable data folder.
--@param navigate function Routes a named command through the shell.
--@param animate boolean Enable the continuous About orbit and pointer response.
--@return integer Embedded page content handle.
--@effect Displays the local path and allows explicit navigation to the folder or updates.
function M.about(owner, version, directory, navigate, animate)
    local form = kit.form(owner, { text = t("about_short"), resize = true, min_width = 432, min_height = 420 })
    local mark = kit.create("logo", form)
    owner.mark = { hero = mark, shown = true, reduced = not animate, activity = "about" }
    local title = kit.create("label", form, { text = "yaca " .. version, title = true, center = true })
    local name = kit.create("label", form, { text = "Yet Another Coding Agent", strong = true, center = true })
    -- One fact per row: a muted name on the left, the value beside it.
    local line, info = require("yaca.agent.prompt").system_line()
    local system = line:gsub(", %d+%-bit Windows$", "") .. "  ·  " .. t(info.wow64 and "about_os64" or "about_os32")
    local facts = {
        { t("about_version"), version },
        { t("about_build"), t("about_source") },
        { t("about_runtime"), native.lua_release .. "  ·  " .. t("about_x86") },
        { t("about_system"), system },
        { t("about_license_name"), "GNU GPL 3.0  ·  © 2026 WaterRun" },
        { t("about_data"), directory },
    }
    local rows = {}
    for i, fact in ipairs(facts) do
        rows[i] = { kit.create("label", form, { text = fact[1], muted = true, right = true }),
            kit.create("label", form, { text = fact[2], ellipsis = i == #facts, end_ellipsis = i ~= #facts, tip = fact[2] }) }
    end
    local installer, dot
    if native.packed_at then
        dot = kit.create("label", form, { text = "·", muted = true, center = true })
        installer = kit.create("button", form, { text = "luainstaller", tab = 4, symbol = "url",
            tip = "https://luarocks.org/modules/waterrun/luainstaller" })
        -- Let only an explicit button activation open the fixed package page.
        --@param event table Mouse or keyboard activation of the inline link.
        --@return nil No return value.
        --@effect Launches the registered browser or reports a Windows error on this page.
        kit.on(installer, "click", function(event)
            local ok, err = native.ui_open_releases(form, "luainstaller")
            if not ok then native.ui_message(form, t("about_short"), tostring(err), "error") end
        end)
    end
    -- Re-read the Windows zone when the page returns or the OS clock settings change.
    --@param event table|nil Activation or time-change event, nil during construction.
    --@return nil No return value.
    --@effect Replaces the package timestamp and its full tooltip without changing the embedded epoch.
    local function package_time(event)
        if not native.packed_at then return end
        local label = native.sys_local_time(native.packed_at)
        native.ui_text(rows[2][2], label)
        native.ui_tip(rows[2][2], label)
    end
    kit.on(form, "reload", package_time)
    kit.on(form, "time_change", package_time)
    package_time()
    local actions = { { "project", "github_link", "github" }, { "issues", "issues_link", "chat" },
        { "data", "open_data", "folder" }, { "config", "open_config", "file" },
        { "updates", "updates", "update" }, { "credits", "credits", "info" } }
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
        local span = math.min(620, w - 32)
        local key = math.min(150, span // 3)
        local value_w = span - key - 14
        local stamp_w = installer and native.ui_caption_width(rows[2][2]) + 4 or 0
        local link_w = installer and native.ui_caption_width(installer) + 9 or 0
        local extra = installer and value_w < stamp_w + 15 + link_w and 26 or 0
        local minimum = 435 + extra
        native.ui_extent(form, minimum)
        h = math.max(h, minimum)
        local diameter = math.max(56, math.min(150, (h - extra - 400) * 2 // 5))
        local gap = math.min(28, math.max(8, (h - extra - diameter - 380) // 5))
        local x, y = kit.block(w, h, 620, diameter + 64 + #rows * 26 + extra + 3 * 39 + gap * 3)
        kit.place(mark, (w - diameter) // 2, y, diameter, diameter)
        y = y + diameter + gap
        kit.place(title, x, y, span, 34)
        kit.place(name, x, y + 36, span, 24)
        y = y + 64 + gap
        for i, row in ipairs(rows) do
            local left = x + key + 14
            kit.place(row[1], x, y, key, 24)
            if i == 2 and installer then
                kit.place(row[2], left, y, math.min(stamp_w, value_w), 24)
                native.ui_show(dot, extra == 0)
                if extra == 0 then kit.place(dot, left + stamp_w, y, 14, 24) end
                kit.place(installer, extra == 0 and left + stamp_w + 15 or left - 3, y + extra - 1, link_w, 20)
                y = y + extra
            else kit.place(row[2], left, y, value_w, 24) end
            y = y + 26
        end
        y = y + gap
        local cell = math.min(280, (span - 8) // 2)
        for i, button in ipairs(buttons) do
            kit.place(button, w // 2 - cell - 4 + ((i - 1) % 2) * (cell + 8), y + ((i - 1) // 2) * 39, cell, 34)
        end
    end)
    kit.show_modal(form, owner)
    motion.set(owner.mark, owner.mark.activity)
    native.ui_focus(buttons[1])
    return form
end

-- Preview the actual Windows name, including normalization, before accepting a rename.
--@param root integer Main application window.
--@param title string Current or pending title.
--@param busy boolean|nil Whether publication is deferred until the active turn ends.
--@param apply function Receives only the accepted nonempty safe file stem.
--@return nil No return value.
--@effect Creates a short-lived modal editor and releases it before any disk access.
function M.rename(root, title, busy, apply)
    local dialog = kit.create("dialog", root, { text = t("rename_chat"), width = 474, height = 193 })
    child(dialog, "label", { text = t(busy and "rename_later" or "rename_chat"), strong = true }, 16, 13, 442, 23)
    local field = child(dialog, "edit", { text = title }, 16, 42, 442, 32)
    local preview = child(dialog, "label", { muted = true, end_ellipsis = true }, 16, 84, 442, 39)
    local cancel = child(dialog, "button", { text = t("cancel") }, 232, 139, 110, 33)
    local save = child(dialog, "button", { text = t("save"), primary = true }, 350, 139, 108, 33)
    -- Recompute the exact file preview without changing the user's caret.
    --@param event table|nil Edit notification or initial display.
    --@return string Normalized title.
    --@effect Enables saving only a valid stem.
    local function changed(event)
        local stem = sessions.stem(native.ui_text(field))
        native.ui_text(preview, stem == "" and t("invalid_title") or t("rename_preview", stem))
        native.ui_enable(save, stem ~= "")
        return stem
    end
    -- Retire the modal dialog before resolving the current address.
    --@param event table Save button or Enter notification.
    --@return nil No return value.
    --@effect Commits or defers the normalized value.
    local function submit(event)
        local stem = changed()
        if stem ~= "" then kit.close_modal(dialog) apply(stem) end
    end
    -- Dismiss without retaining any new name.
    --@param event table Cancel, Escape or close event.
    --@return nil No return value.
    --@effect Restores input to the original document.
    local function dismiss(event) kit.close_modal(dialog) end
    kit.on(field, "change", changed)
    kit.on(save, "click", submit)
    kit.on(cancel, "click", dismiss)
    kit.on(dialog, "ok", submit)
    kit.on(dialog, "close", dismiss)
    kit.on(dialog, "cancel", dismiss)
    changed()
    kit.show_modal(dialog, root)
    native.ui_focus(field)
end

return M
