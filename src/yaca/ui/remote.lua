--[[
Author: WaterRun
Date: 2026-12-15
File: remote.lua
Description: The Remote connections settings page. One tab edits named SSH and Remote Desktop profiles, keeps local credentials independent and validates the saved destination before an interactive launch; the other holds the temporary SSH server.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local remote = require("yaca.remote")
local ssh = require("yaca.agent.ssh")
local sshserver = require("yaca.ui.sshserver")
local kit = require("yaca.ui.kit")
local util = require("yaca.util")
local i18n = require("yaca.i18n")
local t = i18n.t
local M = {}
local fields = { "alias", "host", "port", "user", "fingerprint", "key", "secret", "note", "prompt" }
local targets = { alias_bad = "alias", alias_duplicate = "alias", port_bad = "port", ssh_host_bad = "host",
    ssh_user_bad = "user", ssh_pin_bad = "fingerprint", ssh_key_bad = "key", rdp_bad = "host",
    remote_prompt_long = "prompt" }

-- Open the Remote connections page: a profile editor with a shared list and protocol-specific fields, and a second tab for the temporary SSH server.
--@param owner table Settings section.
--@param app table Application owning the remote profiles and the destination chat.
--@param saved function Callback notifying the active tool contract after an accepted change.
--@return nil No return value.
--@effect Updates public connection properties and per-connection credentials without opening any outgoing connection. Starts or stops the local SSH listener only on an explicit click.
function M.show(owner, app, saved)
    local settings = app.settings
    local form, frame, viewport = kit.action_form(owner, { text = t("ssh_title"), resize = true,
        min_width = 510, min_height = 396 })
    -- Two views share the page; the tab strip at the top switches between them.
    local switcher = kit.create("book", form)
    local view, labeled = 1, false
    local list = kit.create("list", form, { row_height = 30 })
    local empty = kit.create("label", form, { text = t("remote_empty"), muted = true, small = true })
    local add = kit.create("button", form, { text = t("add_connection") })
    local remove = kit.create("button", form, { text = t("delete"), danger = true })
    local protocol = kit.create("combo", form)
    local kind_label = kit.create("label", form, { text = t("remote_type") })
    local connect = kit.create("button", form, { text = t("remote_rdp") })
    local picture = kit.create("button", form, { text = t("rdp_preview"), symbol = "photo" })
    local automatic = kit.create("check", form, { text = t("rdp_auto"), tip = t("rdp_info") })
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
    local server = sshserver.create(form, settings, 1)
    local profile_note
    -- Lay out the selected tab: the profile list beside the detail and authentication groups, or the server view.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Hides the other tab's controls and, for RDP, the unused credential fields.
    local function layout(w, h)
        width, height = w, h
        local oy = native.ui_book(switcher, w, not labeled and { t("remote_profiles_tab"), t("sshd_group") } or nil, view) + 4
        labeled = true
        local profiles = view == 1
        native.ui_show(automatic, profiles and kind == "rdp")
        for _, id in ipairs({ add, remove, protocol, kind_label, connect, picture, hint }) do native.ui_show(id, profiles) end
        for _, field in ipairs(fields) do
            native.ui_show(labels[field], profiles)
            kit.show_field(edits[field], profiles)
        end
        if not profiles then
            native.ui_show(list, false)
            native.ui_show(empty, false)
            for i = 1, 3 do native.ui_group(form, i, "", 0, 0, 0, 0) end
            local used = server.place(12, oy, w - 24)
            native.ui_extent(form, oy + used + 3)
            return
        end
        server.hide()
        local zh = i18n.language == "zh"
        local shell = kind == "ssh"
        local side = math.min(320, math.max(174, w * 27 // 100))
        local body = w - side - 60
        local pair = body >= (zh and 429 or 474)
        local server_h = pair and 135 or 205
        local auth_h = shell and (body >= 472 and 203 or zh and 204 or 220) or (body < 405 and 192 or 162)
        local bottom = oy + server_h + auth_h + 26
        local minimum = math.max(oy + 343, bottom)
        native.ui_extent(form, minimum)
        h = math.max(h, minimum)
        native.ui_show(empty, #settings.remotes == 0)
        native.ui_show(list, #settings.remotes ~= 0)
        local x, y, span = kit.group(form, 1, t("remote_profiles"), 12, oy + 6, side, h - oy - 15)
        local note_h = math.max(76, math.min(162, (h - oy) // 3))
        local label_h = zh and 23 or 39
        local prompt_y = h - 16 - note_h
        local list_h = prompt_y - label_h - 9 - y - 36
        kit.place(add, x, y, (span - 6) // 2, 29)
        kit.place(remove, x + (span + 6) // 2, y, (span - 6) // 2, 29)
        kit.place(list, x, y + 36, span, list_h)
        kit.place(empty, x, y + 42, span, list_h - 6)
        kit.place(labels.prompt, x, prompt_y - label_h, span, label_h)
        kit.place(edits.prompt, x, prompt_y, span, note_h)

        x, y, span = kit.group(form, 2, t("server_settings"), side + 24, oy + 6, w - side - 36, server_h)
        local col = pair and (zh and 78 or 90) or 108
        local offset = pair and math.min(260, span // 2 - 23) or 0
        local alias_y = pair and y or y + 35
        kit.place(kind_label, x, y + 6, col - 2, 23)
        kit.place(protocol, x + col, y, pair and offset - col - 13 or math.min(span - col, 176), 115)
        kit.place(labels.alias, x + offset, alias_y + 6, col - 2, 23)
        kit.place(edits.alias, x + offset + col, alias_y, span - offset - col, 30)
        local host_y = alias_y + 35
        local port_y = pair and host_y or host_y + 35
        local port_x = pair and x + span - 178 or x
        kit.place(labels.host, x, host_y + 5, col - 3, 24)
        kit.place(edits.host, x + col, host_y, span - col - (pair and 191 or 0), 30)
        kit.place(labels.port, port_x, port_y + 5, pair and 41 or col - 3, 24)
        kit.place(edits.port, port_x + (pair and 44 or col), port_y, 134, 30)
        kit.number_default(edits.port, shell and 22 or 3389)
        kit.place(labels.note, x, port_y + 40, col - 3, 24)
        kit.place(edits.note, x + col, port_y + 35, span - col, 30)

        x, y, span = kit.group(form, 3, shell and t("authentication") or "RDP", side + 24, oy + server_h + 15,
            w - side - 36, auth_h)
        col = zh and 119 or 145
        for i, field in ipairs({ "user", "fingerprint", "key", "secret" }) do
            local yy = y + (i - 1) * 35
            native.ui_show(labels[field], shell)
            kit.show_field(edits[field], shell)
            if shell then
                kit.place(labels[field], x, yy + 5, col - 4, 23)
                kit.place(edits[field], x + col, yy, span - col, 30)
            end
        end
        native.ui_show(connect, not shell)
        native.ui_show(picture, not shell)
        if not shell then
            local unit = math.min(202, (span - 6) // 2)
            kit.place(automatic, x, y, span, 26)
            kit.place(connect, x, y + auth_h - 66, unit, 30)
            kit.place(picture, x + unit + 6, y + auth_h - 66, unit, 30)
        end
        kit.place(hint, x, y + (shell and 141 or 30), span, shell and auth_h - 166 or auth_h - 102)
        native.ui_text(hint, t(shell and "ssh_hint" or "rdp_info"))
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
        native.ui_enable(picture, index > 0 and kind == "rdp" and not owner.dirty and not owner.invalid)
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
        native.ui_checked(automatic, kind == "rdp" and row.auto_view == true)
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
            row.auto_view = native.ui_checked(automatic)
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
    -- Ctrl+S saves the profile draft only while its tab is shown.
    --@param event table|nil Keyboard save.
    --@return nil No return value.
    owner.save = function(event) if view == 1 then apply(event) end end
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
                if field == "alias" or field == "host" or field == "port" then native.ui_checked(automatic, false) end
                if field ~= "secret" and field ~= "alias" and field ~= "note" and field ~= "prompt" then
                    kit.mask(edits.secret, false)
                    snapshot.secret = ""
                    native.ui_text(edits.secret, "")
                end
            end
        end
        native.ui_enable(connect, false)
        native.ui_enable(picture, false)
        native.ui_enable(remove, false)
        native.ui_flag(status, 0)
        owner.dirty = true
        native.ui_text(status, t("code_dirty"))
    end
    for _, id in pairs(edits) do kit.on(id, "change", changed) end
    kit.on(automatic, "click", changed)
    -- Switch protocol without copying credentials from SSH to the RDP client.
    --@param event table Protocol dropdown selection.
    --@return nil No return value.
    --@effect Chooses the standard port and clears all authentication text.
    kit.on(protocol, "select", function(event)
        local next_kind = native.ui_index(protocol) == 2 and "rdp" or "ssh"
        if next_kind == kind then return end
        kind = next_kind
        native.ui_checked(automatic, false)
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
    -- Let the user review a single image before placing it in the last chat's draft.
    --@param event table Preview button activation.
    --@return nil No return value.
    --@effect Opens a local preview without sending any messages.
    kit.on(picture, "click", function(event)
        kit.flush(owner)
        local row = settings.remotes[index]
        if not row or owner.dirty or owner.invalid or row.kind ~= "rdp" or remote.issue(settings.remotes, index, row) then return end
        require("yaca.ui.desktop").draft(app, row)
    end)
    -- Switch between the profile editor and the server. A profile draft stays as it is.
    --@param event table Tab selection with the one-based index in number.
    --@return nil No return value.
    --@effect Shows Save and Cancel only for profiles and re-reads the server state when its tab opens.
    local function select_view(event)
        if event.number == view or (event.number ~= 1 and event.number ~= 2) then return end
        if view == 1 then profile_note = native.ui_text(status) end
        view = event.number
        native.ui_show(save, view == 1)
        native.ui_show(cancel, view == 1)
        native.ui_flag(status, 0)
        native.ui_text(status, view == 1 and (profile_note or "") or t("sshd_bar"))
        native.ui_layout(form, layout, width, height)
        if view == 2 then server.refresh(true) end
    end
    kit.on(switcher, "select", select_view)
    -- Open a given tab from a menu command, for example Tools > Temporary SSH server.
    --@param number integer|nil 1 for profiles, 2 for the server; nil keeps the current tab.
    --@return nil No return value.
    --@effect Switches the tab strip and the page.
    function owner.select_view(number)
        if number and number ~= view then select_view({ number = number }) end
    end
    -- Refresh the server state when the section is shown again.
    --@param event table Section activation.
    --@return nil No return value.
    --@effect Updates the status line.
    kit.on(form, "reload", function(event)
        server.visible(view == 2)
        server.refresh(view == 2)
    end)
    -- Stop hidden server feedback while keeping a pending query alive.
    --@param shown boolean True on returning to this settings document.
    --@return nil No return value.
    --@effect Manages only the visible query animation.
    function owner.visibility(shown) server.visible(shown and view == 2) end
    -- Detach the server listener before the page is destroyed. The server keeps running.
    --@param event table Confirmed settings close.
    --@return nil No return value.
    --@effect Removes the event sink and closes this section.
    kit.on(form, "close", function(event)
        server.close()
        kit.close_modal(form)
    end)
    bind(#settings.remotes > 0 and 1 or 0)
    server.refresh()
    kit.show_modal(form, owner)
    native.ui_focus(edits.alias)
end

return M
