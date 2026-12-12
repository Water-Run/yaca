--[[
Author: WaterRun
Date: 2026-12-12
File: keys.lua
Description: Modal creation and on-demand unlocking of one password-protected connection. A cancelled or failed decryption never resumes a queued request.
]]

local kit = require("yaca.ui.kit")
local native = require("yaca.native")
local secret = require("yaca.secret")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = {}

-- Ask for a password only for the connection about to be used.
--@param owner integer Root window or embedded control owner.
--@param row table Immutable locked profile or private candidate to seal.
--@param key string|nil API key for creation, nil to unlock an existing envelope.
--@param complete function Called after the dialog has closed, only on successful authentication.
--@return nil No return value.
--@effect Opens a modal editor, runs the key derivation in the background and cancels the listener on dismissal.
function M.dialog(owner, row, key, complete)
    local root = kit.root(owner)
    local height = key and 322 or 245
    local dialog = kit.create("dialog", root, { text = t(key and "key_set" or "key_unlock"), width = 474, height = height })
    -- Place a control within this private dialog.
    --@param kind string Win32 control class key.
    --@param options table Caption and style.
    --@param x integer Logical left edge.
    --@param y integer Logical top edge.
    --@param width integer Logical width.
    --@param h integer Logical height.
    --@return integer Registered control handle.
    --@effect Creates and moves the control.
    local function field(kind, options, x, y, width, h)
        local id = kit.create(kind, dialog, options)
        kit.place(id, x, y, width, h)
        return id
    end
    field("label", { text = row.model, strong = true, end_ellipsis = true }, 18, 15, 438, 24)
    field("label", { text = t("key_label") }, 18, 53, 125, 22)
    local password = field("edit", { password = true }, 154, 47, 300, 32)
    local confirmation, hint
    if key then
        field("label", { text = t("key_repeat") }, 18, 92, 130, 23)
        confirmation = field("edit", { password = true }, 154, 86, 300, 32)
        field("label", { text = t("key_hint") }, 18, 131, 132, 24)
        hint = field("edit", { text = row.key_hint or "" }, 154, 125, 300, 32)
        field("label", { text = t("key_hint_note"), small = true, muted = true }, 18, 169, 438, 46)
    else
        local note = row.key_hint and row.key_hint ~= "" and t("key_hint_show", row.key_hint) or t("key_hint_none")
        field("label", { text = note, muted = true }, 18, 91, 438, 46)
    end
    local status = field("label", { danger = true }, 18, height - 99, 438, 43)
    local submit = field("button", { text = t("key_ok"), primary = true }, 346, height - 46, 108, 33)
    local cancel = field("button", { text = t("key_cancel") }, 230, height - 46, 108, 33)
    local detach, closed
    -- Clear masked controls and detach the job before closing the window.
    --@param event table|nil Cancel, Escape or completed operation.
    --@return nil No return value.
    --@effect Restores the owner without ever submitting automatically on cancel.
    local function close(event)
        if closed then return end
        closed = true
        if detach then detach() end
        native.ui_text(password, "")
        if confirmation then native.ui_text(confirmation, "") end
        kit.close_modal(dialog)
    end
    -- Keep a failed unlock open so the user can retry or cancel.
    --@param success boolean Whether authentication and key derivation succeeded.
    --@return nil No return value.
    --@effect Restores entry controls on failure or resumes the exact pending operation.
    local function finished(success)
        detach = nil
        if closed then return end
        if success then close() complete() return end
        for _, id in ipairs({ submit, password, confirmation, hint }) do native.ui_enable(id, true) end
        native.ui_text(status, t(key and "key_failed" or "key_wrong"))
        native.ui_focus(password)
    end
    -- Verify repeated entry and rule out placing a credential in a plain hint.
    --@param event table Enter or button notification.
    --@return nil No return value.
    --@effect Clears password fields before waiting on the native worker.
    local function apply(event)
        if closed or detach then return end
        local pass = native.ui_text(password)
        if pass == "" or #pass > 1024 then native.ui_text(status, t("key_empty")) return end
        if key then
            if pass ~= native.ui_text(confirmation) then native.ui_text(status, t("key_mismatch")) return end
            local value = util.trim(native.ui_text(hint))
            if value:find(pass, 1, true) or value:find(key, 1, true) then native.ui_text(status, t("key_bad_hint")) return end
            row.key_hint = value
            native.ui_text(confirmation, "")
        end
        native.ui_text(password, "")
        native.ui_text(status, t("key_wait"))
        for _, id in ipairs({ submit, password, confirmation, hint }) do native.ui_enable(id, false) end
        native.ui_focus(cancel)
        detach = secret.password(row, pass, key, finished)
        if not detach then finished(false) end
    end
    kit.on(submit, "click", apply)
    kit.on(dialog, "ok", apply)
    kit.on(dialog, "cancel", close)
    kit.on(dialog, "close", close)
    kit.on(cancel, "click", close)
    kit.show_modal(dialog, root)
    native.ui_focus(password)
end

-- Gate a single pending model or probe action on authentication.
--@param owner integer Application window handle.
--@param row table Current connection snapshot.
--@param resume function Continuation for an asynchronous successful unlock.
--@return boolean True if already authorized synchronously. False when deferred, unavailable or invalid.
--@effect May invoke DPAPI or display an unlock prompt. Failed authorization does not reach the network.
function M.ready(owner, row, resume)
    if secret.peek(row) ~= nil then return true end
    local mode = secret.mode(row)
    if mode == "password" then M.dialog(owner, row, nil, resume)
    elseif mode == "windows" then
        if secret.windows(row) then return true end
        native.ui_message(owner, t("key_unlock"), t("key_unavailable"), "error")
    else native.ui_message(owner, t("key_unlock"), t("key_invalid"), "error") end
    return false
end

return M
