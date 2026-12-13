--[[
Author: WaterRun
Date: 2026-12-14
File: remote.lua
Description: Native property editor for named SSH and Remote Desktop profiles, plus the controls of the temporary SSH server. Keeps local credentials independent and validates the saved destination before an interactive launch.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local remote = require("yaca.remote")
local ssh = require("yaca.agent.ssh")
local sshd = require("yaca.sshd")
local kit = require("yaca.ui.kit")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = {}
local fields = { "alias", "host", "port", "user", "fingerprint", "key", "secret", "note", "prompt" }
local targets = { alias_bad = "alias", alias_duplicate = "alias", port_bad = "port", ssh_host_bad = "host",
    ssh_user_bad = "user", ssh_pin_bad = "fingerprint", ssh_key_bad = "key", rdp_bad = "host",
    remote_prompt_long = "prompt" }
-- Logical height reserved below the profile editor for the temporary SSH server group.
local SERVER_HEIGHT = 272

-- Open one remote profile editor with a shared list and separate protocol-specific fields, and the temporary SSH server group.
--@param owner table Settings section.
--@param settings table Portable configuration and process-local secrets.
--@param saved function Callback notifying the active tool contract after an accepted change.
--@return nil No return value.
--@effect Updates public connection properties and per-connection credentials without opening any outgoing connection. Starts or stops the local SSH listener only on an explicit click.
function M.show(owner, settings, saved)
    local form, frame, viewport = kit.action_form(owner, { text = t("ssh_title"), resize = true,
        min_width = 606, min_height = 580 + SERVER_HEIGHT })
    local list = kit.create("list", form, { row_height = 30 })
    local empty = kit.create("label", form, { text = t("remote_empty"), muted = true, small = true })
    local add = kit.create("button", form, { text = t("add_connection") })
    local remove = kit.create("button", form, { text = t("delete"), danger = true })
    local protocol = kit.create("combo", form)
    local kind_label = kit.create("label", form, { text = t("remote_type") })
    local connect = kit.create("button", form, { text = t("remote_rdp") })
    local save = kit.create("button", frame, { text = t("save"), primary = true })
    local cancel = kit.create("button", frame, { text = t("cancel") })
    native.ui_tip(save, t("save") .. "  Ctrl+S")
    local hint = kit.create("label", form, { small = true, muted = true })
    local status = kit.create("label", frame, { small = true, muted = true, rail = true })
    kit.action_bar(frame, viewport, status, cancel, save)
    local edits, labels, snapshot = {}, {}, {}
    local index, kind, width, height = 0, "ssh"
    for _, field in ipairs(fields) do
        local key = field == "fingerprint" and "ssh_pin" or field == "note" and "remote_note" or
            field == "prompt" and "remote_prompt" or "ssh_" .. field
        labels[field] = kit.create("label", form, { text = t(key) })
        edits[field] = kit.create(field == "prompt" and "multiline" or "edit", form,
            { password = field == "secret", eye = field == "secret", tip = t(key) })
    end
    kit.items(protocol, { "SSH", "RDP" }, 1)
    kit.number(form, edits.port, "port", t("ssh_port"), 22)
    local server, server_labels = {}, {}
    for _, field in ipairs({ "port", "user", "password", "fingerprint" }) do
        local key = field == "password" and "sshd_password" or field == "fingerprint" and "sshd_fingerprint" or "ssh_" .. field
        server_labels[field] = kit.create("label", form, { text = t(key) })
        server[field] = kit.create("edit", form, { password = field == "password", eye = field == "password",
            readonly = field == "fingerprint", mono = field == "fingerprint", tip = t(key) })
    end
    local generate = kit.create("button", form, { text = t("sshd_generate"), tip = t("sshd_generate_tip") })
    local toggle = kit.create("button", form, { text = t("sshd_start") })
    local lamp = kit.create("button", form, { symbol = "light", text = t("sshd_stopped") })
    local server_note = kit.create("label", form, { text = t("sshd_note"), small = true, muted = true })
    native.ui_text(server.port, tostring(settings.sshd_port or sshd.DEFAULT_PORT))
    native.ui_text(server.user, (settings.sshd_user or "") ~= "" and settings.sshd_user or sshd.default_user())
    native.ui_text(server.password, sshd.password)
    kit.number(form, server.port, "port", t("ssh_port"), sshd.DEFAULT_PORT)
    -- Keep a compact target list visible beside the detail and authentication groups, with the server group below.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Hides unused credential fields completely for RDP.
    local function layout(w, h)
        width, height = w, h
        local base = h - SERVER_HEIGHT
        h = base + 4
        local side = math.max(164, math.min(326, w * 30 // 100))
        local x, y, span = kit.group(form, 1, t("remote_profiles"), 12, 6, side, h - 18)
        kit.place(add, x, y, (span - 6) // 2, 29)
        kit.place(remove, x + (span + 6) // 2, y, (span - 6) // 2, 29)
        kit.place(list, x, y + 40, span, h - y - 66)
        kit.place(empty, x + 4, y + 46, span - 8, 124)
        x, y, span = kit.group(form, 2, t("server_settings"), side + 24, 6, w - side - 36, 218)
        local col = math.min(150, span * 36 // 100)
        kit.place(kind_label, x, y + 6, col, 22)
        kit.place(protocol, x + col, y, math.min(span - col, 171), 115)
        for i, field in ipairs({ "alias", "host", "port", "note" }) do
            local yy = y + i * 36
            kit.place(labels[field], x, yy + 5, col - 4, 24)
            kit.place(edits[field], x + col, yy, field == "port" and 148 or span - col, 29)
        end
        local shell = kind == "ssh"
        kit.number_default(edits.port, shell and 22 or 3389)
        x, y, span = kit.group(form, 3, shell and t("authentication") or "RDP", side + 24, 232,
            w - side - 36, shell and 231 or 135)
        for i, field in ipairs({ "user", "fingerprint", "key", "secret" }) do
            local yy = y + (i - 1) * 36
            native.ui_show(labels[field], shell)
            kit.show_field(edits[field], shell)
            if shell then
                kit.place(labels[field], x, yy + 5, col - 4, 23)
                kit.place(edits[field], x + col, yy, span - col, 29)
            end
        end
        native.ui_show(connect, not shell)
        kit.place(connect, x, y + 58, 181, 30)
        kit.place(hint, x, y + (shell and 147 or 0), span, 52)
        local top = shell and 472 or 376
        kit.place(labels.prompt, x, top, span, 23)
        kit.place(edits.prompt, x, top + 25, span, h - top - 38)
        native.ui_text(hint, t(shell and "ssh_hint" or "rdp_info"))
        x, y, span = kit.group(form, 4, t("sshd_group"), 12, base, w - 24, SERVER_HEIGHT - 12)
        col = math.min(150, span * 27 // 100)
        local field_width = math.min(span - col, 320)
        local secret_width = math.min(span - col - 104, 320)
        for i, field in ipairs({ "port", "user", "password" }) do
            kit.place(server_labels[field], x, y + (i - 1) * 36 + 5, col - 4, 24)
        end
        kit.place(server.port, x + col, y, 148, 29)
        kit.place(server.user, x + col, y + 36, field_width, 29)
        kit.place(server.password, x + col, y + 72, secret_width, 29)
        kit.place(generate, x + col + secret_width + 8, y + 72, 96, 29)
        kit.place(toggle, x, y + 110, col - 12, 30)
        kit.place(lamp, x + col, y + 110, math.min(span - col, 420), 30)
        kit.place(server_labels.fingerprint, x, y + 151, col - 4, 24)
        kit.place(server.fingerprint, x + col, y + 146, span - col, 29)
        kit.place(server_note, x, y + 184, span, 44)
    end
    kit.reflow(form, layout)
    -- Present only names and notes in the list. Never materialize a password in the captions.
    --@param none Uses the active row.
    --@return nil No return value.
    --@effect Updates availability after a create or delete.
    local function refresh()
        local rows = {}
        for i, row in ipairs(settings.remotes) do
            rows[i] = row.kind:upper() .. "   " .. row.alias .. (row.note ~= "" and "  ·  " .. row.note or "")
        end
        kit.items(list, rows, index)
        native.ui_show(empty, #rows == 0)
        native.ui_show(list, #rows ~= 0)
        native.ui_enable(add, #rows < remote.limit)
        native.ui_enable(remove, index > 0 and not owner.dirty)
        native.ui_enable(connect, index > 0 and kind == "rdp" and not owner.dirty and not owner.invalid)
    end
    -- Bind an existing entry or a blank SSH draft, remembering programmatic values for change filtering.
    --@param i integer Saved index or zero to start a new profile.
    --@return nil No return value.
    --@effect Resets stale status and populates masked fields only for the selected endpoint.
    local function bind(i)
        local row = settings.remotes[i] or remote.blank()
        kit.mask(edits.secret, false)
        native.ui_flag(status, 0)
        index, kind, owner.invalid = i, row.kind, false
        owner.dirty = false
        native.ui_index(protocol, kind == "rdp" and 2 or 1)
        for _, field in ipairs(fields) do
            snapshot[field] = tostring(row[field] or "")
            if field == "prompt" then snapshot[field] = util.lf(snapshot[field]):gsub("\n", "\r\n") end
            native.ui_text(edits[field], snapshot[field])
        end
        native.ui_text(status, i == 0 and t("remote_new") or kind == "ssh" and
            t(ssh.ready(row) and "remote_active" or "remote_password") or "")
        native.ui_layout(form, layout, width, height)
        refresh()
    end
    -- Commit a complete validated state, keeping the previous list intact on failure.
    --@param rows table Replacement remote profiles.
    --@return boolean True after successful disk publication.
    --@effect Notifies live conversations without silently reconnecting to a changed target.
    local function publish(rows)
        local ok, err = config.change(settings, { remotes = rows })
        owner.invalid = not ok
        if ok then saved() else native.ui_text(status, tostring(err)) end
        return not not ok
    end
    -- Save a valid alias, host and protocol with no credentials inherited across service changes.
    --@param event table|nil Save button or Ctrl+S.
    --@return nil No return value.
    --@effect Publishes one entry atomically or leaves an invalid edit visible for correction.
    local function apply(event)
        local row = remote.blank(kind)
        for _, field in ipairs(fields) do row[field] = util.trim(native.ui_text(edits[field])) end
        row.prompt = util.lf(row.prompt)
        if kind == "rdp" then
            row.user, row.fingerprint, row.key, row.secret = "", "", "", ""
        else row.secret = native.ui_text(edits.secret) end
        row.port = config.number("port", row.port)
        local problem = remote.issue(settings.remotes, index, row)
        if problem then
            owner.invalid = true
            native.ui_text(status, t(problem))
            native.ui_flag(status, 1)
            native.ui_enable(connect, false)
            if targets[problem] then native.ui_focus(edits[targets[problem]]) end
            return
        end
        local rows = { table.unpack(settings.remotes) }
        local target = index == 0 and #rows + 1 or index
        rows[target] = row
        if publish(rows) then
            bind(target)
            native.ui_text(status, kind == "ssh" and not ssh.ready(row) and t("remote_password") or t("code_saved"))
        end
    end
    owner.save = apply
    kit.on(save, "click", apply)
    -- Revert only the current draft, retaining all other profiles and their session credentials.
    --@param event table Explicit cancel click.
    --@return nil No return value.
    --@effect Restores the last saved state and recalculates credential visibility.
    kit.on(cancel, "click", function(event) bind(index) end)
    -- Discard any old password when a server identity changes.
    --@param event table Notification for a single field.
    --@return nil No return value.
    --@effect Leaves the saved alias unchanged and disables launch and deletion until Save or Cancel.
    local function changed(event)
        for _, field in ipairs(fields) do
            if edits[field] == event.id then
                local text = native.ui_text(event.id)
                if text == snapshot[field] then return end
                snapshot[field] = text
                if field ~= "secret" and field ~= "alias" and field ~= "note" and field ~= "prompt" then
                    kit.mask(edits.secret, false)
                    snapshot.secret = ""
                    native.ui_text(edits.secret, "")
                end
            end
        end
        native.ui_enable(connect, false)
        native.ui_enable(remove, false)
        native.ui_flag(status, 0)
        owner.dirty = true
        native.ui_text(status, t("code_dirty"))
    end
    for _, id in pairs(edits) do kit.on(id, "change", changed) end
    -- Switch protocol without copying credentials from SSH to the RDP client.
    --@param event table Protocol dropdown selection.
    --@return nil No return value.
    --@effect Chooses the standard port and clears all authentication text.
    kit.on(protocol, "select", function(event)
        local next_kind = native.ui_index(protocol) == 2 and "rdp" or "ssh"
        if next_kind == kind then return end
        kind = next_kind
        for _, field in ipairs({ "user", "key", "secret", "fingerprint" }) do
            snapshot[field] = ""
            native.ui_text(edits[field], "")
        end
        snapshot.port = kind == "rdp" and "3389" or "22"
        native.ui_text(edits.port, snapshot.port)
        native.ui_layout(form, layout, width, height)
        changed(event)
    end)
    -- Change the selected record, asking before abandoning a partially entered one.
    --@param event table Add action or list selection.
    --@return nil No return value.
    --@effect Flushes pending edits and loads the destination entry.
    local function choose(event)
        local next_index = event.id == add and 0 or native.ui_index(list)
        kit.flush(owner)
        if owner.dirty and native.ui_message(owner.root, t("ssh_title"), t("code_discard"), "yesno") ~= "yes" then
            native.ui_index(list, index)
            return
        end
        bind(next_index)
        native.ui_focus(edits.alias)
    end
    kit.on(list, "select", choose)
    kit.on(add, "click", choose)
    -- Delete one local profile without acting on the remote system.
    --@param event table Removal click.
    --@return nil No return value.
    --@effect Confirms the original alias before publishing a shorter list.
    kit.on(remove, "click", function(event)
        kit.flush(owner)
        if not settings.remotes[index] then return end
        local rows = { table.unpack(settings.remotes) }
        local old = table.remove(rows, index)
        if native.ui_message(owner.root, t("ssh_title"), t("remote_delete", old.alias), "yesno") ~= "yes" then return end
        if publish(rows) then bind(math.min(index, #rows)) end
    end)
    -- Delegate only an explicit interactive launch to the Windows client.
    --@param event table RDP button click.
    --@return nil No return value.
    --@effect Opens the local Remote Desktop client with a validated destination and no stored credentials.
    kit.on(connect, "click", function(event)
        kit.flush(owner)
        local row = settings.remotes[index]
        if not row or owner.dirty or owner.invalid or row.kind ~= "rdp" or remote.issue(settings.remotes, index, row) then return end
        if row.prompt ~= "" and native.ui_message(owner.root, row.alias, row.prompt, "okcancel") ~= "ok" then return end
        if not remote.connect(row) then native.ui_message(owner.root, t("ssh_title"), t("rdp_missing"), "error") end
    end)
    local failure
    -- Show the listener state with its lamp, lock the server fields while it runs and show the host key fingerprint.
    --@param none Uses the native server status and the last start failure.
    --@return nil No return value.
    --@effect Updates captions, enabled states and the fingerprint without changing the server.
    local function server_refresh()
        local state = sshd.status()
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
        native.ui_text(server.fingerprint, sshd.fingerprint(settings) or t("sshd_key_pending"))
    end
    -- Report an invalid server field next to the lamp and move the caret there.
    --@param text string Localized problem.
    --@param field integer Edit control to correct.
    --@return nil No return value.
    --@effect Leaves the server stopped.
    local function refuse(text, field)
        failure = text
        server_refresh()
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
            server_refresh()
            return
        end
        local port = config.number("port", native.ui_text(server.port))
        local user = util.trim(native.ui_text(server.user))
        local password = native.ui_text(server.password)
        if not port then
            refuse(t("port_bad"), server.port)
            return
        end
        if user == "" or user:find("%c") then
            refuse(t("sshd_user_bad"), server.user)
            return
        end
        if password == "" then
            password = sshd.generate()
            native.ui_text(server.password, password)
            kit.mask(server.password, true)
        end
        if port ~= settings.sshd_port or user ~= settings.sshd_user then
            config.change(settings, { sshd_port = port, sshd_user = user })
        end
        local ok, err = sshd.start(settings, port, user, password)
        if not ok then failure = t("sshd_failed", tostring(err)) end
        server_refresh()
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
    kit.on(lamp, "click", function(event) server_refresh() end)
    -- Refresh after a connection, sign-in, rejected password or disconnect.
    --@param event table Native "sshd" event.
    --@return nil No return value.
    --@effect Updates the status line while this page exists.
    sshd.watch(function(event) server_refresh() end)
    -- Refresh the server state when the section is shown again.
    --@param event table Section activation.
    --@return nil No return value.
    --@effect Updates the status line.
    kit.on(form, "reload", function(event) server_refresh() end)
    -- Detach the server listener before the page is destroyed. The server keeps running.
    --@param event table Confirmed settings close.
    --@return nil No return value.
    --@effect Removes the event sink and closes this section.
    kit.on(form, "close", function(event)
        sshd.watch(nil)
        kit.close_modal(form)
    end)
    bind(#settings.remotes > 0 and 1 or 0)
    server_refresh()
    kit.show_modal(form, owner)
    native.ui_focus(edits.alias)
end

return M
