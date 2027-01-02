--[[
Author: WaterRun
Date: 2027-01-02
File: webkey.lua
Description: Edit one web provider API key: store it with a password, under the current Windows account, or in plain text; unlock, replace and clear it without ever saving a lock as an empty key.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local kit = require("yaca.ui.kit")
local keys = require("yaca.ui.keys")
local secret = require("yaca.secret")
local util = require("yaca.util")
local web = require("yaca.web")
local t = require("yaca.i18n").t
local M = {}

local LABELS = { anysearch = "web_engine_anysearch", tavily = "web_engine_tavily", jina = "web_remote_jina" }

-- Return the position of a storage method in its ordered list, defaulting to the first entry.
--@param list table Ordered method identifiers.
--@param value string Selected identifier.
--@return integer One-based index.
local function position(list, value)
    for index, item in ipairs(list) do if item == value then return index end end
    return 1
end

-- Open the settings dialog for one provider API key.
--@param owner table Settings section or window that owns the page.
--@param settings table Live preferences updated only after a successful save.
--@param id string Provider name from web.KEYS.
--@param saved function Called after a successful configuration change.
--@return nil No return value.
--@effect Opens a modal dialog; saving writes [Web] keys into config.ini and may start an asynchronous password encryption.
function M.open(owner, settings, id, saved)
    local item = web.KEYS[id]
    local label = t(LABELS[id])
    local root = kit.root(owner)
    local width, height = 540, 520
    local dialog = kit.create("dialog", root, { text = t("web_key_dialog", label), width = width, height = height })
    local available = secret.windows_available()
    local row = web.secret_row(settings, id)
    local original = secret.mode(row)
    local method
    if original == "windows" then method = "windows"
    elseif original == "password" then method = "password"
    elseif original == "plain" and row.api_key ~= "" then method = "plain"
    elseif original == "invalid" then method = "password"
    else method = available and "windows" or "password" end
    local values, methods = {}, {}
    if available or method == "windows" then values[#values + 1], methods[#methods + 1] = "windows", t("key_windows") end
    values[#values + 1], methods[#methods + 1] = "password", t("key_password")
    values[#values + 1], methods[#methods + 1] = "plain", t("key_plain")
    local initial = secret.peek(row)
    if initial == nil and original == "windows" and secret.windows(row) then initial = secret.peek(row) end
    -- Place a control within this private dialog.
    --@param kind string Win32 control class key.
    --@param options table Caption and style.
    --@param x integer Logical left edge.
    --@param y integer Logical top edge.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return integer Registered control handle.
    --@effect Creates and positions the control.
    local function field(kind, options, x, y, w, h)
        local control = kit.create(kind, dialog, options)
        kit.place(control, x, y, w, h)
        return control
    end
    field("label", { text = label .. " API Key", strong = true, end_ellipsis = true }, 18, 14, width - 36, 24)
    field("label", { text = t("web_key_mode") }, 18, 52, 130, 22)
    local mode_combo = field("combo", {}, 154, 46, width - 172, 30)
    local mode_tip = field("label", { text = "", small = true, muted = true }, 18, 84, width - 36, 46)
    field("label", { text = t("api_key") }, 18, 138, 120, 22)
    local key_edit = field("edit", { text = initial or "", password = true, eye = true }, 142, 132, width - 160, 32)
    local state_label = field("label", { text = "", small = true, muted = true }, 18, 170, width - 36, 24)
    native.ui_tip(state_label, t("web_key_protected_tip"))
    local unlock_btn = field("button", { text = t("key_unlock") }, 18, 200, 120, 30)
    field("label", { text = t("key_label") }, 18, 242, 130, 22)
    local pass_edit = field("edit", { password = true, eye = true }, 154, 236, width - 172, 32)
    field("label", { text = t("key_repeat") }, 18, 280, 130, 22)
    local confirm_edit = field("edit", { password = true, eye = true }, 154, 274, width - 172, 32)
    field("label", { text = t("key_hint") }, 18, 318, 130, 22)
    local hint_edit = field("edit", { text = row.key_hint or "" }, 154, 312, width - 172, 32)
    local hint_note = field("label", { text = t("key_hint_note"), small = true, muted = true }, 18, 350, width - 36, 36)
    local status = field("label", { text = "", danger = true }, 18, height - 98, width - 36, 42)
    local clear_btn = field("button", { text = t("web_key_clear") }, 18, height - 46, 108, 33)
    local cancel_btn = field("button", { text = t("cancel") }, width - 18 - 108 - 12 - 108, height - 46, 108, 33)
    local save_btn = field("button", { text = t("save"), primary = true }, width - 18 - 108, height - 46, 108, 33)
    local closed, busy, detach = false, false, nil
    local pending_row, pending_old = nil, nil
    kit.items(mode_combo, methods, position(values, method))
    -- Clears the password fields and detaches any background job before closing the dialog.
    --@param event table|nil Cancel, Escape or completed operation.
    --@return nil No return value.
    --@effect Restores the owner without submitting on cancel.
    local function close(event)
        if closed then return end
        closed = true
        if detach then detach() detach = nil end
        native.ui_text(key_edit, "")
        native.ui_text(pass_edit, "")
        native.ui_text(confirm_edit, "")
        native.ui_text(hint_edit, "")
        kit.close_modal(dialog)
    end
    -- Enable or disable every editable control while a password derivation is running.
    --@param enabled boolean True to restore editing.
    --@return nil No return value.
    --@effect Leaves the cancel button usable so the dialog and worker can be dismissed.
    local function editing(enabled)
        for _, control in ipairs({ mode_combo, key_edit, pass_edit, confirm_edit, hint_edit, clear_btn, save_btn }) do
            kit.enable(control, enabled)
        end
    end
    -- Synchronize fields, state and hints with the selected storage method and stored record.
    --@param none Reads method, row and busy state.
    --@return nil No return value.
    --@effect Shows only the password fields when needed and the unlock button for a locked record.
    local function refresh()
        native.ui_text(mode_tip, method == "password" and t("key_portable") or method == "windows" and t("key_local") or t("key_warning"))
        local current = web.key_state(settings, id)
        native.ui_text(state_label, t("web_key_state_" .. current))
        native.ui_show(unlock_btn, secret.locked(row) and not busy)
        local password = method == "password"
        for _, control in ipairs({ pass_edit, confirm_edit, hint_edit, hint_note }) do native.ui_show(control, password) end
    end
    -- Persist one already-encrypted or plain key record and close on success.
    --@param next_row table New endpoint-bound key record.
    --@param old_row table Record before this edit, used to forget an obsolete unlocked copy.
    --@return boolean True when the configuration was saved.
    --@effect Updates shared settings, calls saved and may clear the old cache entry.
    local function commit_row(next_row, old_row)
        local changes = { [item.key] = next_row.api_key or "", [item.protected] = next_row.protected_key or "",
            [item.hint] = next_row.key_hint or "" }
        local ok, err = config.change(settings, changes)
        if not ok then
            kit.verdict(status, "", err)
            if (next_row.protected_key or "") ~= (old_row.protected_key or "") then secret.forget(next_row) end
            return false
        end
        if (old_row.protected_key or "") ~= (next_row.protected_key or "") then secret.forget(old_row) end
        saved()
        close()
        return true
    end
    -- Re-enable entry controls after a failed password encryption.
    --@param message string Localized failure text.
    --@return nil No return value.
    --@effect Restores editing and focuses the password field.
    local function failed_encrypt(message)
        busy = false
        detach = nil
        editing(true)
        refresh()
        native.ui_text(status, message)
        native.ui_focus(pass_edit)
    end
    -- Handle the asynchronous password encryption result.
    --@param success boolean Whether encryption succeeded.
    --@param reason string|nil Native failure category.
    --@return nil No return value.
    --@effect Commits the new record on success; otherwise restores the editor with an explanation.
    local function finished(success, reason)
        if closed then detach = nil return end
        if success then
            detach = nil
            -- The record was built by secret.password; pending_old is captured in save.
            if pending_row then commit_row(pending_row, pending_old) end
            return
        end
        pending_row, pending_old = nil, nil
        failed_encrypt(reason == "password" and t("key_wrong_password") or reason == "damaged" and t("key_damaged") or t("key_failed"))
    end
    -- Validate and save the current fields using the selected storage method.
    --@param event table|nil Save button or Enter notification.
    --@return nil No return value.
    --@effect Writes plain or Windows-protected keys synchronously, or starts password encryption.
    local function save(event)
        if closed or busy then return end
        local api = util.trim(native.ui_text(key_edit))
        if api == "" then native.ui_text(status, t("web_key_fill")) native.ui_focus(key_edit) return end
        local old_row = web.secret_row(settings, id)
        local next_row = { endpoint = item.endpoint, protected_key = "", api_key = "", key_hint = "", model = item.label .. " API key" }
        if method == "plain" then
            next_row.api_key = api
            commit_row(next_row, old_row)
            return
        end
        if method == "windows" then
            if not secret.windows(next_row, api) then native.ui_text(status, t("key_unavailable")) return end
            commit_row(next_row, old_row)
            return
        end
        local pass = native.ui_text(pass_edit)
        local repeated = native.ui_text(confirm_edit)
        local count = utf8.len(pass) or 0
        if count < 3 or count > 36 then native.ui_text(status, t("key_empty")) native.ui_focus(pass_edit) return end
        if pass ~= repeated then native.ui_text(status, t("key_mismatch")) native.ui_focus(confirm_edit) return end
        if #api > native.secret_capacity then native.ui_text(status, t("key_too_long", native.secret_capacity)) return end
        local reminder = util.trim(native.ui_text(hint_edit))
        if reminder ~= "" and (reminder:find(pass, 1, true) or reminder:find(api, 1, true)) then
            native.ui_text(status, t("key_bad_hint"))
            native.ui_focus(hint_edit)
            return
        end
        next_row.key_hint = reminder
        native.ui_text(pass_edit, "")
        native.ui_text(confirm_edit, "")
        native.ui_text(status, t("key_wait"))
        busy = true
        editing(false)
        refresh()
        native.ui_focus(cancel_btn)
        pending_row, pending_old = next_row, old_row
        detach = secret.password(next_row, pass, api, finished)
        if not detach and busy then failed_encrypt(t("key_failed")) end
    end
    -- Clear the stored provider key after confirmation.
    --@param event table|nil Clear button notification.
    --@return nil No return value.
    --@effect Removes the key, protected envelope and hint from config.ini and forgets the old cache entry.
    local function clear_key(event)
        if closed or busy then return end
        if native.ui_message(root, t("web_key_clear"), t("web_key_clear_confirm", label), "yesno") ~= "yes" then return end
        local old_row = web.secret_row(settings, id)
        local ok, err = config.change(settings, { [item.key] = "", [item.protected] = "", [item.hint] = "" })
        if not ok then kit.verdict(status, "", err) return end
        if old_row.protected_key ~= "" then secret.forget(old_row) end
        row = web.secret_row(settings, id)
        native.ui_text(key_edit, "")
        native.ui_text(pass_edit, "")
        native.ui_text(confirm_edit, "")
        native.ui_text(hint_edit, "")
        native.ui_text(status, "")
        saved()
        refresh()
    end
    -- Fill the key field after a successful unlock.
    --@param none Reads the process-local unlocked key cache.
    --@return nil No return value.
    --@effect Puts the plaintext only into the masked edit; state labels refresh.
    local function unlocked()
        if closed then return end
        local value = secret.peek(row)
        if value ~= nil then
            native.ui_text(key_edit, value)
            native.ui_text(status, "")
            refresh()
        end
    end
    -- Unlock the current protected record on demand.
    --@param event table|nil Unlock button notification.
    --@return nil No return value.
    --@effect May open the password prompt for this record.
    local function unlock_key(event)
        if closed or busy then return end
        if keys.ready(root, row, unlocked) then unlocked() end
    end
    -- React to a storage method selection; switching a protected key to plain text needs confirmation.
    --@param event table|nil Combo selection notification.
    --@return nil No return value.
    --@effect Changes the visible fields or reverts the selection when plain text is declined.
    local function storage_changed(event)
        if closed or busy then return end
        local chosen = values[native.ui_index(mode_combo)] or method
        if chosen == method then return end
        if chosen == "plain" and secret.mode(row) ~= "plain" then
            if native.ui_message(root, t("key_storage"), t("key_confirm_plain"), "yesno") ~= "yes" then
                kit.items(mode_combo, methods, position(values, method))
                return
            end
        end
        method = chosen
        refresh()
    end
    kit.on(mode_combo, "select", storage_changed)
    kit.on(unlock_btn, "click", unlock_key)
    kit.on(clear_btn, "click", clear_key)
    kit.on(save_btn, "click", save)
    kit.on(dialog, "ok", save)
    kit.on(cancel_btn, "click", close)
    kit.on(dialog, "cancel", close)
    kit.on(dialog, "close", close)
    refresh()
    kit.show_modal(dialog, root)
    native.ui_focus(key_edit)
end

return M
