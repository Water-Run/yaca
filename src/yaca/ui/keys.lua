--[[
Author: WaterRun
Date: 2026-12-12
File: keys.lua
Description: On-demand unlocking of one password-protected connection. A cancelled or failed decryption never resumes a queued request.
]]

local kit = require("yaca.ui.kit")
local native = require("yaca.native")
local secret = require("yaca.secret")
local sched = require("yaca.sched")
local t = require("yaca.i18n").t
local M = {}

-- Ask for a password only for the connection about to be used.
--@param owner integer Root window or embedded control owner.
--@param row table Immutable locked profile.
--@param complete function Called after the dialog has closed, only on successful authentication.
--@param dismissed function|nil Called when the user closes the dialog without unlocking.
--@return nil No return value.
--@effect Opens a modal editor, runs the key derivation in the background and cancels the listener on dismissal.
local function unlock(owner, row, complete, dismissed)
    local root = kit.root(owner)
    local height = 245
    local dialog = kit.create("dialog", root, { text = t("key_unlock"), width = 474, height = height })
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
    local password = field("edit", { password = true, eye = true }, 154, 47, 300, 32)
    local note = row.key_hint and row.key_hint ~= "" and t("key_hint_show", row.key_hint) or t("key_hint_none")
    field("label", { text = note, muted = true }, 18, 91, 438, 46)
    local status = field("label", { danger = true }, 18, height - 99, 438, 43)
    local submit = field("button", { text = t("key_ok"), primary = true }, 346, height - 46, 108, 33)
    local cancel = field("button", { text = t("key_cancel") }, 230, height - 46, 108, 33)
    local detach, closed, succeeded
    -- Clear masked controls and detach the job before closing the window.
    --@param event table|nil Cancel, Escape or completed operation.
    --@return nil No return value.
    --@effect Restores the owner without ever submitting automatically on cancel.
    local function close(event)
        if closed then return end
        closed = true
        if detach then detach() end
        native.ui_text(password, "")
        kit.close_modal(dialog)
        if not succeeded and dismissed then dismissed() end
    end
    -- Keep a failed unlock open so the user can retry or cancel.
    --@param success boolean Whether authentication and key derivation succeeded.
    --@param reason string|nil "password" or "damaged" when the record can tell the cause apart.
    --@return nil No return value.
    --@effect Restores entry controls on failure or resumes the exact pending operation.
    local function finished(success, reason)
        detach = nil
        if closed then return end
        if success then succeeded = true close() complete() return end
        for _, id in ipairs({ submit, password }) do kit.enable(id, true) end
        native.ui_text(status, t(reason == "password" and "key_wrong_password" or reason == "damaged" and "key_damaged" or "key_wrong"))
        native.ui_focus(password)
    end
    -- Verify repeated entry and rule out placing a credential in a plain hint.
    --@param event table Enter or button notification.
    --@return nil No return value.
    --@effect Clears password fields before waiting on the native worker.
    local function apply(event)
        if closed or detach then return end
        local pass = native.ui_text(password)
        local count = utf8.len(pass) or 0
        if count < 3 or count > 36 then native.ui_text(status, t("key_empty")) return end
        native.ui_text(password, "")
        native.ui_text(status, t("key_wait"))
        kit.mask(password, false)
        for _, id in ipairs({ submit, password }) do kit.enable(id, false) end
        native.ui_focus(cancel)
        detach = secret.password(row, pass, nil, finished)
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
    if mode == "password" then unlock(owner, row, resume)
    elseif mode == "windows" then
        if secret.windows(row) then return true end
        native.ui_message(owner, t("key_unlock"), t("key_unavailable"), "error")
    else native.ui_message(owner, t("key_unlock"), t("key_invalid"), "error") end
    return false
end

-- Let a tool wait for a locked password record, opening the same prompt as model requests.
--@param owner integer Root window or embedded control owner.
--@param row table Immutable locked record.
--@return boolean True once the key is available, or false when it stays locked or the dialog is dismissed.
--@effect May open a modal dialog and suspend the calling scheduled coroutine until it closes.
function M.await(owner, row)
    if secret.peek(row) ~= nil then return true end
    -- Accept a successful immediate unlock without a continuation.
    --@param none No arguments are used.
    --@return nil No return value.
    local function nothing() end
    if secret.mode(row) ~= "password" then return M.ready(owner, row, nothing) end
    if not owner or not coroutine.isyieldable() then return M.ready(owner, row, nothing) end
    local gate, settled, outcome = {}, false, false
    -- Resume the waiting tool after the dialog reports success or dismissal.
    --@param ok boolean True when the key was unlocked.
    --@return nil No return value.
    --@effect Wakes the suspended tool coroutine.
    local function finish(ok)
        settled, outcome = true, ok
        sched.wake(gate)
    end
    -- Resume the waiting tool after a successful unlock.
    --@param none No arguments are used.
    --@return nil No return value.
    --@effect Finishes the wait with success.
    local function unlocked() finish(true) end
    -- Resume the waiting tool when the prompt is dismissed without unlocking.
    --@param none No arguments are used.
    --@return nil No return value.
    --@effect Finishes the wait without a key.
    local function dismissed() finish(false) end
    unlock(owner, row, unlocked, dismissed)
    if not settled then sched.wait(gate) end
    return outcome
end

return M
