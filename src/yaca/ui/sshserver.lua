--[[
Author: WaterRun
Date: 2026-12-15
File: sshserver.lua
Description: The temporary SSH server view of the Remote connections page: account and password, start and stop
with a status lamp, client list and disconnect actions, local addresses, availability, the Windows Firewall rule and
whether the model may configure and start the server.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local sshd = require("yaca.sshd")
local kit = require("yaca.ui.kit")
local util = require("yaca.util")
local motion = require("yaca.ui.motion")
local sched = require("yaca.sched")
local i18n = require("yaca.i18n")
local t = i18n.t
local M = {}

-- Readable reasons for a failed loopback check.
local REASONS = { refused = "sshd_reason_refused", ["no answer"] = "sshd_reason_silent", closed = "sshd_reason_closed",
    ["not ssh"] = "sshd_reason_other", ["network unavailable"] = "sshd_reason_network" }

-- Create the server controls on a settings form. The Remote connections page places, shows and hides them.
--@param form integer Scrolling settings form.
--@param settings table Shared preferences with the [SSHServer] values.
--@param group integer First of the four group-box numbers used by this server page.
--@return table View with place(x, y, w), hide(), refresh(full) and close().
--@effect Creates controls and registers their handlers. Never starts the server by itself.
function M.create(form, settings, group)
    local server, labels = {}, {}
    for _, field in ipairs({ "port", "user", "password", "fingerprint", "addresses" }) do
        local key = field == "password" and "sshd_password" or field == "fingerprint" and "sshd_fingerprint"
            or field == "addresses" and "sshd_addresses" or "ssh_" .. field
        labels[field] = kit.create("label", form, { text = t(key) })
        server[field] = kit.create("edit", form, { password = field == "password", eye = field == "password",
            readonly = field == "fingerprint" or field == "addresses", tip = t(key) })
    end
    kit.number(form, server.port, "port", t("ssh_port"), sshd.DEFAULT_PORT)
    local generate = kit.create("button", form, { text = t("sshd_generate"), tip = t("sshd_generate_tip") })
    local toggle = kit.create("button", form, { text = t("sshd_start"), primary = true })
    local lamp = kit.create("button", form, { symbol = "light", text = t("sshd_stopped"), tab = 4, left = true })
    local note = kit.create("label", form, { text = t("sshd_note"), small = true, muted = true })
    local check = kit.create("button", form, { text = t("sshd_check") })
    local check_result = kit.create("label", form, { muted = true, end_ellipsis = true })
    local wall_label = kit.create("label", form, { text = t("sshd_firewall") })
    local wall_state = kit.create("label", form, { muted = true, end_ellipsis = true })
    local allow = kit.create("button", form, { text = t("sshd_allow"), tip = t("sshd_allow_tip") })
    local revoke = kit.create("button", form, { text = t("sshd_revoke"), tip = t("sshd_allow_tip") })
    local model = kit.create("check", form, { text = t("sshd_model") })
    local model_note = kit.create("label", form, { text = t("sshd_model_note"), small = true, muted = true })
    native.ui_text(server.port, tostring(settings.sshd_port or sshd.DEFAULT_PORT))
    native.ui_text(server.user, (settings.sshd_user or "") ~= "" and settings.sshd_user or sshd.default_user())
    native.ui_text(server.password, sshd.password)
    native.ui_checked(model, settings.sshd_model ~= false)
    local plain = { generate, toggle, lamp, note, check, check_result, wall_label, wall_state, allow, revoke, model, model_note }
    for _, id in pairs(labels) do plain[#plain + 1] = id end
    local view, failure, closed, busy = {}, nil, false, false
    local beacon = { hero = kit.create("logo", form), shown = false }
    native.ui_show(beacon.hero, false)
    local serial, waiting, timer, running_port = 0
    local cancel_query
    local clients, selected = {}, nil
    local list = kit.create("list", form, { row_height = 30 })
    local empty = kit.create("label", form, { muted = true, small = true, text = t("sshd_empty") })
    local disconnect = kit.create("button", form, { text = t("sshd_disconnect"), danger = true })
    local all = kit.create("button", form, { text = t("sshd_disconnect_all"), danger = true })

    -- Keep the actions bound to the identity selected on screen, even after another client leaves.
    --@param none Reads the local snapshot and current list selection.
    --@return nil No return value.
    --@effect Updates the target and the two action buttons.
    local function selection()
        local client = clients[native.ui_index(list)]
        selected = client and client.id
        native.ui_enable(disconnect, client ~= nil and not client.closing)
        local any = false
        for _, row in ipairs(clients) do if not row.closing then any = true break end end
        native.ui_enable(all, any)
    end
    kit.on(list, "select", selection)

    -- Refresh connection metadata without performing a network or firewall query.
    --@param none Uses only the server's non-secret native snapshot.
    --@return nil No return value.
    --@effect Retains selection by identity and removes stale rows without selecting a replacement.
    local function refresh_clients()
        if not view.shown or closed then return end
        local labels, index = {}, 0
        clients = native.sshd_clients()
        for i, row in ipairs(clients) do
            if row.id == selected then index = i end
            labels[i] = row.peer .. "    " .. t(row.closing and "sshd_closing" or
                row.authenticated and "sshd_signed_in" or "sshd_signing_in")
        end
        kit.items(list, labels, index)
        native.ui_show(list, #clients > 0)
        native.ui_show(empty, #clients == 0)
        selection()
    end

    -- Confirm the displayed endpoints before disconnecting their exact session identities.
    --@param event table Selected or all action.
    --@return nil No return value.
    --@effect Stops only clients listed in the confirmation. Later arrivals remain connected.
    local function drop(event)
        local targets, names = {}, {}
        for _, row in ipairs(clients) do
            if not row.closing and (event.id == all or row.id == selected) then
                targets[#targets + 1], names[#names + 1] = row.id, row.peer
            end
        end
        if #targets == 0 or closed or not view.shown then return end
        if native.ui_message(form, t("sshd_clients"), t("sshd_drop_confirm", table.concat(names, "\n")), "yesno") == "yes" then
            for _, id in ipairs(targets) do native.sshd_disconnect(id) end
        end
        refresh_clients()
    end
    kit.on(disconnect, "click", drop)
    kit.on(all, "click", drop)
    -- Keep the independent query animation and timer scoped to this visible server page.
    --@param visible boolean Whether the server group is currently shown.
    --@return nil No return value.
    --@effect Cancels stale progress callbacks and resumes elapsed time when the page returns.
    function view.visible(visible)
        view.shown = visible
        if timer then timer() timer = nil end
        motion.stop(beacon)
        beacon.shown = visible and waiting ~= nil and not closed
        beacon.reduced = not settings.animate or settings.high_contrast
        if visible then refresh_clients() end
        native.ui_show(beacon.hero, beacon.shown)
        if not beacon.shown then return end
        motion.set(beacon, "searching")
        -- Time the rule lookup without repeatedly launching netsh or changing a firewall rule.
        --@param none Uses this page's outstanding request.
        --@return nil No return value.
        --@effect Updates a bounded status label and the accessible full explanation once per second.
        local function tick()
            if not waiting or not beacon.shown or closed then return end
            local elapsed = ((native.now_ms() - waiting) & 0xffffffff) // 1000
            local text = t(busy and "fw_applying" or elapsed > 3 and "fw_slow" or "fw_query", elapsed)
            native.ui_text(wall_state, text)
            native.ui_tip(wall_state, text)
            timer = sched.after(1000, tick)
        end
        tick()
    end

    -- Port the checks and the firewall rule refer to: the running one, else the entered one.
    --@param none Reads the server state and the port field.
    --@return integer Port number.
    local function current_port()
        local state = sshd.status()
        if state.running then return state.port end
        return config.number("port", native.ui_text(server.port)) or settings.sshd_port or sshd.DEFAULT_PORT
    end

    -- Show what Windows Firewall does with this program's rule.
    --@param none Uses the current port.
    --@return nil No return value.
    --@effect Runs netsh without administrator rights and updates the firewall line when it answers.
    local function firewall_refresh()
        if busy then return end
        local port = current_port()
        if waiting and view.query_port == port then return end
        if cancel_query then cancel_query() cancel_query = nil end
        serial = serial + 1
        local token = serial
        waiting, view.query_port = native.now_ms(), port
        native.ui_enable(allow, false)
        native.ui_enable(revoke, false)
        view.visible(view.shown == true)
        -- Show the answer unless the page has closed meanwhile.
        --@param state string Matching rule, other port, absent, unsupported, timeout or unknown.
        --@return nil No return value.
        --@effect Updates the firewall line and the two rule buttons.
        cancel_query = sshd.firewall_state(port, function(state)
            if closed or token ~= serial then return end
            waiting, view.query_port, cancel_query = nil, nil, nil
            view.visible(view.shown == true)
            if port ~= current_port() then firewall_refresh() return end
            view.checked_at, view.last_port = native.now_ms(), port
            native.ui_text(wall_state, t("sshd_fw_" .. state, port))
            native.ui_tip(wall_state, t("sshd_fw_" .. state, port))
            native.ui_enable(allow, state ~= "unsupported" and not busy)
            native.ui_enable(revoke, (state == "matched" or state == "other_port") and not busy)
        end)
    end

    -- Show the listener state with its lamp, lock the fields while it runs and show fingerprint and addresses.
    --@param full boolean|nil True to also re-read the firewall rule, which starts a short netsh run.
    --@return nil No return value.
    --@effect Updates captions and enabled states without changing the server.
    function view.refresh(full)
        if closed then return end
        local state = sshd.status()
        refresh_clients()
        local port = state.running and state.port or 0
        if port ~= running_port then
            running_port = port
            local hint = t(port == 0 and "sshd_check_stopped" or "check_listener", port)
            native.ui_text(check_result, hint)
            native.ui_tip(check_result, hint)
        end
        local flag, text = 0, t("sshd_stopped")
        if state.running then
            flag = state.sessions > 0 and 4 or 1
            text = state.sessions > 0 and t("sshd_sessions", state.sessions, state.port) or t("sshd_listening", state.port)
        elseif failure or state.last_error ~= "" then
            flag, text = 3, failure or t("sshd_failed", state.last_error)
        end
        native.ui_flag(lamp, flag)
        native.ui_text(lamp, text)
        native.ui_tip(lamp, state.note ~= "" and text .. "  ·  " .. state.note or text)
        native.ui_text(toggle, t(state.running and "sshd_stop" or "sshd_start"))
        -- The running password stays revealable so it can be read out; editing waits for Stop.
        for _, id in ipairs({ server.port, server.user, server.password, generate }) do
            kit.enable(id, not state.running, toggle, id == server.password)
        end
        local fingerprint = sshd.fingerprint(settings) or t("sshd_key_pending")
        local addresses = sshd.addresses()
        local hosts = #addresses > 0 and table.concat(addresses, ", ") or t("sshd_no_address")
        native.ui_text(server.fingerprint, fingerprint)
        native.ui_text(server.addresses, hosts)
        native.ui_tip(server.fingerprint, fingerprint)
        native.ui_tip(server.addresses, hosts)
        native.ui_checked(model, settings.sshd_model ~= false)
        if full and (not view.checked_at or view.last_port ~= current_port() or ((native.now_ms() - view.checked_at) & 0xffffffff) > 10000) then firewall_refresh() end
    end

    -- Report an invalid server field next to the lamp and move the caret there.
    --@param text string Localized problem.
    --@param field integer Edit control to correct.
    --@return nil No return value.
    --@effect Leaves the server stopped.
    local function refuse(text, field)
        failure = text
        view.refresh()
        native.ui_focus(field)
    end

    -- Start with the entered port and account, or stop and disconnect every client.
    --@param event table Start or Stop click.
    --@return nil No return value.
    --@effect Saves Port and User in [SSHServer], never the password, then starts or stops the native listener.
    kit.on(toggle, "click", function(event)
        failure = nil
        if sshd.status().running then
            sshd.stop()
            view.refresh()
            return
        end
        local port = config.number("port", native.ui_text(server.port))
        local user = util.trim(native.ui_text(server.user))
        local password = native.ui_text(server.password)
        if not port then refuse(t("port_bad"), server.port) return end
        if user == "" or user:find("%c") then refuse(t("sshd_user_bad"), server.user) return end
        if password == "" then
            password = sshd.generate()
            native.ui_text(server.password, password)
            kit.mask(server.password, true)
        end
        if port ~= settings.sshd_port or user ~= settings.sshd_user then
            local saved, issue = config.change(settings, { sshd_port = port, sshd_user = user })
            if not saved then refuse(tostring(issue), server.port) return end
        end
        local ok, err = sshd.start(settings, port, user, password)
        if not ok then failure = t("sshd_failed", tostring(err)) end
        view.refresh(true)
    end)

    -- Replace the password with a random one and reveal it so it can be passed on.
    --@param event table Generate click.
    --@return nil No return value.
    --@effect Changes only the password field.
    kit.on(generate, "click", function(event)
        native.ui_text(server.password, sshd.generate())
        kit.mask(server.password, true)
        native.ui_focus(server.password)
    end)

    -- Re-read the server state on request.
    --@param event table Lamp click.
    --@return nil No return value.
    --@effect Updates the status line.
    kit.on(lamp, "click", function(event) view.refresh() end)

    -- Connect to the listener from this computer and read the firewall rule.
    --@param event table Check click.
    --@return nil No return value.
    --@effect Opens one loopback connection when the server runs, then refreshes the firewall line.
    kit.on(check, "click", function(event)
        local state = sshd.status()
        if not state.running then
            native.ui_text(check_result, t("sshd_check_stopped"))
        else
            local banner, reason = sshd.check(state.port)
            local text = banner and t("sshd_check_ok", banner, state.port)
                or t("sshd_check_fail", t(REASONS[reason] or "sshd_reason_network"))
            native.ui_text(check_result, text)
            native.ui_tip(check_result, text)
        end
        firewall_refresh()
    end)

    -- Add or remove the inbound rule through an elevated netsh run.
    --@param action string "allow" or "remove".
    --@return nil No return value.
    --@effect Shows the Windows elevation prompt, then re-reads the rule when netsh exits.
    local function change_firewall(action)
        if busy then return end
        -- Re-read the rule once the elevated command has finished.
        --@param ok boolean True when netsh reported success.
        --@return nil No return value.
        --@effect Clears the busy state and refreshes the firewall line.
        local started, err = sshd.firewall(action, current_port(), function(ok)
            busy = false
            if closed then return end
            if not ok then native.ui_text(wall_state, t("sshd_fw_failed")) end
            firewall_refresh()
        end)
        if not started then
            native.ui_text(wall_state, t(err == "cancelled" and "sshd_fw_cancelled" or err == "unsupported"
                and "sshd_fw_unsupported" or "sshd_fw_failed"))
            return
        end
        busy, serial, waiting, view.query_port = true, serial + 1, native.now_ms(), nil
        view.visible(view.shown == true)
        native.ui_enable(allow, false)
        native.ui_enable(revoke, false)
    end
    -- Allow inbound connections to the server port.
    --@param event table Allow click.
    --@return nil No return value.
    --@effect Starts the elevated netsh run.
    kit.on(allow, "click", function(event) change_firewall("allow") end)
    -- Remove the rule added by Allow.
    --@param event table Remove click.
    --@return nil No return value.
    --@effect Starts the elevated netsh run.
    kit.on(revoke, "click", function(event) change_firewall("remove") end)

    -- Save whether the model may use the yaca tool to configure and start the server.
    --@param event table Checkbox click.
    --@return nil No return value.
    --@effect Writes [SSHServer] ModelControl; open chats pick it up with their next request.
    kit.on(model, "click", function(event)
        local ok, err = config.change(settings, { sshd_model = native.ui_checked(model) })
        if not ok then native.ui_checked(model, settings.sshd_model ~= false) native.ui_text(check_result, tostring(err)) end
    end)

    -- Refresh after a connection, sign-in, rejected password or disconnect.
    --@param event table Native "sshd" event.
    --@return nil No return value.
    --@effect Updates the status line while this page exists.
    sshd.watch(function(event)
        if not view.shown or closed then return end
        if event.type == "clients" or event.type == "connect" or event.type == "reject" then refresh_clients()
        else view.refresh() end
    end)

    -- Position listener, availability, connections and model controls.
    --@param x integer Left edge in logical pixels.
    --@param y integer Top edge in logical pixels.
    --@param w integer Available width.
    --@return integer Logical height of the view.
    --@effect Shows every server control.
    function view.place(x, y, w)
        if not view.shown then view.visible(true) end
        for _, id in ipairs(plain) do native.ui_show(id, true) end
        for _, id in pairs(server) do kit.show_field(id, true) end
        local zh = i18n.language == "zh"
        local pair = w >= (zh and 668 or 708)
        local first_h = pair and 160 or (zh and 273 or 290)
        local gx, gy, span = kit.group(form, group, t("sshd_group"), x, y, w, first_h)
        local left = pair and math.min(445, span // 2 - 14) or span
        local col = pair and (zh and 80 or 96) or 141
        local action = zh and 74 or 103
        local secret = left - col - action - 6
        kit.place(labels.port, gx, gy + 5, col - 4, 24)
        kit.place(server.port, gx + col, gy, 137, 29)
        kit.place(labels.user, gx, gy + 40, col - 4, 24)
        kit.place(server.user, gx + col, gy + 35, left - col, 29)
        kit.place(labels.password, gx, gy + 75, col - 4, 24)
        kit.place(server.password, gx + col, gy + 70, secret, 29)
        kit.place(generate, gx + col + secret + 6, gy + 70, action, 29)
        kit.place(toggle, gx, gy + 105, col - 6, 30)
        kit.place(lamp, gx + col, gy + 108, left - col, 24)

        local rx, ry = gx + (pair and left + 26 or 0), gy + (pair and 0 or 140)
        local rest = gx + span - rx
        local label = zh and 78 or 121
        kit.place(labels.fingerprint, rx, ry + 5, label - 4, 24)
        kit.place(server.fingerprint, rx + label, ry, rest - label, 29)
        kit.place(labels.addresses, rx, ry + 40, label - 4, 24)
        kit.place(server.addresses, rx + label, ry + 35, rest - label, 29)
        kit.place(note, rx, ry + 70, rest, first_h - 96 - (pair and 0 or 140))

        local top = y + first_h + 7
        local wrap = span < (zh and 584 or 663)
        local reach_h = wrap and 130 or 90
        gx, gy, span = kit.group(form, group + 1, t("sshd_reach"), x, top, w, reach_h)
        col = zh and 133 or 166
        kit.place(check, gx, gy, col - 12, 30)
        kit.place(check_result, gx + col, gy + 4, span - col, 24)
        kit.place(wall_label, gx, gy + 40, col - 4, 24)
        local buttons = zh and 193 or 226
        kit.place(beacon.hero, gx + col, gy + 34, 33, 33)
        kit.place(wall_state, gx + col + 38, gy + 40, span - col - 46 - (wrap and 0 or buttons), 24)
        local bx, by = wrap and gx + col or gx + span - buttons, gy + (wrap and 70 or 35)
        kit.place(allow, bx, by, buttons - 121, 30)
        kit.place(revoke, bx + buttons - 115, by, 115, 30)
        top = top + reach_h + 7
        local split = pair
        local area = split and (w - 12) * 55 // 100 or w
        local stack = not split and area < (zh and 395 or 470)
        local client_h = stack and 137 or 100
        local model_h = split and 108 or ((zh or pair) and 92 or 110)
        gx, gy, span = kit.group(form, group + 2, t("sshd_clients"), x, top, area, client_h)
        local unit = zh and 103 or 134
        local size = stack and span or span - unit - 8
        kit.place(list, gx, gy, size, 62)
        kit.place(empty, gx, gy + 18, size, 26)
        local right = stack and gx or gx + size + 8
        kit.place(disconnect, right, stack and gy + 68 or gy, unit, 29)
        kit.place(all, right + (stack and unit + 8 or 0), gy + (stack and 68 or 33), unit, 29)
        native.ui_show(disconnect, true)
        native.ui_show(all, true)
        refresh_clients()
        local dx = split and area + 12 or 0
        if not split then top = top + client_h + 7 end
        gx, gy, span = kit.group(form, group + 3, t("sshd_model_group"), x + dx, top, w - dx, model_h)
        kit.place(model, gx, gy, span, 26)
        kit.place(model_note, gx, gy + 29, span, model_h - 55)
        return top + model_h - y
    end

    -- Hide every server control and its group boxes.
    --@param none Uses the controls created above.
    --@return nil No return value.
    --@effect Leaves the server running if it was started.
    function view.hide()
        view.visible(false)
        for _, id in ipairs(plain) do native.ui_show(id, false) end
        for _, id in pairs(server) do kit.show_field(id, false) end
        for _, id in ipairs({ list, empty, disconnect, all }) do native.ui_show(id, false) end
        for i = group, group + 3 do native.ui_group(form, i, "", 0, 0, 0, 0) end
    end

    -- Stop receiving events before the page is destroyed. The server keeps running.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Removes the event sink and ignores late firewall results.
    function view.close()
        closed = true
        if cancel_query then cancel_query() cancel_query = nil end
        view.visible(false)
        sshd.watch(nil)
    end
    return view
end

return M
