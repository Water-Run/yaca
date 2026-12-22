--[[
Author: WaterRun
Date: 2026-12-22
File: instance.lua
Description: Present an existing profile's own identity and running conversations on a repeated interactive launch.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local sched = require("yaca.sched")
local t = require("yaca.i18n").t
local M = {}

-- Count each working chat once, including its side question, and each active temporary chat.
--@param app table Running application with all foreground and background tabs.
--@return integer Conversations with work in progress. Drafts and idle documents do not count.
function M.count(app)
    local count = 0
    for _, tab in ipairs(app.tabs.items) do
        local chat = tab.chat
        if chat and (chat.agent.running or (chat.question and chat.question.active)) then count = count + 1 end
    end
    for _, trial in pairs(app.trials or {}) do
        if trial.active then count = count + 1 end
    end
    return count
end

-- Bind repeat launches to the profile owner, never to data supplied by the second process.
--@param app table Owner of the main window, tab list and menu dispatcher.
--@param version string Running application version.
--@param started integer Local process start instant in Unix seconds.
--@param exit_command integer File > Exit command id, including the usual confirmation checks.
--@return nil No result.
--@effect Registers one dialog at a time and defers presentation while another prompt owns input.
function M.bind(app, version, started, exit_command)
    local waiting
    -- Present a separate top-level dialog so a minimized or hidden owner stays that way until requested.
    --@param event table|nil Launch notification or a retry after another modal prompt.
    --@return nil No result.
    --@effect Refreshes a live count while the notification is visible and routes only local button actions.
    local function show(event)
        if app.quitting or app.dismiss_instance or waiting then return end
        if kit.modal() then
            -- Retry only the pending notification, never a shutdown request.
            --@param none Uses this application's current modal state.
            --@return nil No result.
            --@effect Clears the single queued retry before checking the active prompt again.
            waiting = sched.after(300, function()
                waiting = nil
                show()
            end)
            return
        end
        local executable = assert(native.fs_exe_path())
        local tall = #executable > 46
        local form = kit.create("dialog", nil, { text = t("instance_title"), width = 486, height = tall and 218 or 192 })
        local logo = kit.create("logo", form)
        local title = kit.create("label", form, { text = "yaca " .. version, heading = true })
        local time = kit.create("label", form, { text = t("instance_started", os.date("%Y-%m-%d %H:%M:%S", started)), muted = true })
        local location = kit.create("label", form, { text = t("instance_path") })
        local path = kit.create(tall and "multiline" or "edit", form, { text = executable, readonly = true, tip = executable })
        local status = kit.create("label", form)
        local ok = kit.create("button", form, { text = t("key_ok"), primary = true })
        local raise = kit.create("button", form, { text = t("instance_raise") })
        local exit = kit.create("button", form, { text = t("instance_exit") })
        -- Keep a selectable path and three distinct actions at the current system DPI.
        --@param w integer Logical client width.
        --@param h integer Logical client height.
        --@return nil No result.
        --@effect Positions the controls within the desktop work area.
        kit.reflow(form, function(w, h)
            kit.place(logo, 16, 12, 46, 46)
            kit.place(title, 74, 12, w - 90, 22)
            kit.place(time, 74, 36, w - 90, 22)
            kit.place(location, 18, 73, 74, 22)
            kit.place(path, 94, 68, w - 112, h - 162)
            kit.place(status, 18, h - 83, w - 36, 24)
            local left = math.max(12, w - 410)
            local unit = (w - left - 32) // 9
            kit.place(ok, left, h - 48, 2 * unit, 34)
            kit.place(raise, left + 2 * unit + 8, h - 48, 3 * unit, 34)
            kit.place(exit, left + 5 * unit + 16, h - 48, w - left - 5 * unit - 32, 34)
        end)
        local cancel, previous
        -- Retire the reminder without changing the main window's tray or minimized state.
        --@param event table|nil Dismissal or a subsequent explicit file or page launch.
        --@return nil No result.
        --@effect Stops the counter and releases the modal lock on the owner.
        local function dismiss(event)
            if app.dismiss_instance ~= dismiss then return end
            app.dismiss_instance = nil
            if cancel then cancel() end
            kit.close_modal(form, true)
        end
        -- Restore the original frame before forwarding an explicit exit through its menu.
        --@param event table A local click on the foreground or exit button.
        --@return nil No result.
        --@effect Brings the existing window forward and may request a standard, cancellable exit.
        local function activate(event)
            if app.dismiss_instance ~= dismiss then return end
            dismiss()
            native.ui_show(app.root, true, true)
            if event.id == exit then app.menu(exit_command) end
        end
        -- A running agent may finish while the user is deciding whether to exit.
        --@param none Captures the live application and this specific notification.
        --@return nil No result.
        --@effect Updates the label only on a change and arms one cancellable refresh.
        local function refresh()
            if app.dismiss_instance ~= dismiss or app.quitting then return end
            local count = M.count(app)
            if count ~= previous then
                native.ui_text(status, count == 0 and t("instance_idle") or t("instance_running", count))
                previous = count
            end
            cancel = sched.after(500, refresh)
        end
        kit.on(form, "close", dismiss)
        kit.on(form, "cancel", dismiss)
        kit.on(form, "ok", dismiss)
        kit.on(ok, "click", dismiss)
        kit.on(raise, "click", activate)
        kit.on(exit, "click", activate)
        app.dismiss_instance = dismiss
        refresh()
        kit.show_modal(form, app.root)
        native.ui_focus(ok)
    end
    kit.on(app.root, "relaunch", show)
end

return M
