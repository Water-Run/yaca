--[[
Author: WaterRun
Date: 2026-12-12
File: storage.lua
Description: Backup status, verified XML copy commands and append-only log rotation on a single live property page. Only explicitly enabled backups can write outside the portable data folder.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local navigation = require("yaca.ui.navigation")
local config = require("yaca.config")
local backup = require("yaca.backup")
local log = require("yaca.log")
local t = require("yaca.i18n").t
local M = {}

-- Open a combined monitoring and configuration page without starting any external writes.
--@param tab table Active storage tab.
--@param app table Shared preferences, conversation catalog and optional backup queue.
--@param pick function Activates a directory picker for the backup field.
--@return nil No return value.
--@effect Installs live settings, read-only status reporting and explicit backup actions.
function M.show(tab, app, pick)
    local settings = app.settings
    local form = kit.form(tab, { text = t("storage"), resize = true, min_width = 466, min_height = 554 })
    -- Create one control using a localized caption.
    --@param kind string Native control type.
    --@param label string|nil Caption key.
    --@param options table|nil Additional role and rendering flags.
    --@return integer Native handle.
    --@effect Adds the control to this document.
    local function field(kind, label, options)
        options = options or {}
        if label then options.text = t(label) end
        return kit.create(kind, form, options)
    end
    local enabled = field("check", "enable_backup")
    local folder = field("label", "backup_folder")
    local path = field("edit", nil, { text = settings.backup_dir })
    local browse = field("button", "browse", { symbol = "folder" })
    local destination = field("label", nil, { small = true, muted = true, ellipsis = true })
    local hint = field("label", "backup_note", { small = true, muted = true })
    local list = field("list")
    local check = field("button", "backup_check")
    local one = field("button", "backup_one")
    local all = field("button", "backup_all", { primary = true })
    local explore = field("button", "backup_open")
    local report = field("label", nil, { small = true, muted = true, end_ellipsis = true })
    local logging = field("check", "log_enabled")
    local rotation = field("label", "log_mode")
    local mode = field("combo")
    local limit = field("label", "log_size")
    local size = field("edit", nil, { text = tostring(settings.log_size) })
    kit.number(form, size, "log_size", t("log_size"), 4)
    local open = field("button", "log_open")
    local info = field("label", "log_note", { small = true, muted = true })
    local selected, folder_issue, log_issue, rows
    native.ui_checked(enabled, settings.backup)
    native.ui_checked(logging, settings.logging)
    local index = settings.log_mode == "daily" and 1 or settings.log_mode == "hourly" and 2 or 3
    kit.items(mode, { t("log_daily"), t("log_hourly"), t("log_bytes") }, index)
    -- Keep both option groups visible and devote the remaining height to the conversation list.
    --@param w integer Logical form width.
    --@param h integer Logical form height.
    --@return nil No return value.
    --@effect Keeps the backup list flexible and wraps the action buttons on older small displays.
    local function arrange(w, h)
        local narrow = w < 707
        tab.view_width, tab.view_height, tab.row_count = w, h, #app.catalog
        h = math.min(h, (narrow and 503 or 426) + math.min(10, #app.catalog) * 46)
        local base = h - (narrow and 202 or 162)
        local x, y, span = kit.group(form, 1, t("backup_title"), 12, 6, w - 24, base - 16)
        kit.place(enabled, x, y, span, 25)
        kit.place(folder, x, y + 38, 105, 23)
        kit.place(path, x + 109, y + 32, span - 225, 30)
        kit.place(browse, x + span - 110, y + 32, 110, 30)
        kit.place(destination, x, y + 69, span, 22)
        kit.place(hint, x, y + 94, span, 42)
        local row = base - (narrow and 91 or 54)
        native.ui_show(list, #app.catalog > 0)
        kit.place(list, x, y + 136, span, math.max(1, row - y - 167))
        kit.place(report, x, row - 25, span, 23)
        local unit = math.min(163, (span - (narrow and 6 or 18)) // (narrow and 2 or 4))
        kit.place(check, x, row, unit, 30)
        kit.place(explore, x + unit + 6, row, unit, 30)
        kit.place(one, x + span - 2 * unit - 6, base - 54, unit, 30)
        kit.place(all, x + span - unit, base - 54, unit, 30)
        x, y, span = kit.group(form, 2, t("log_title"), 12, base, w - 24, h - base - 11)
        kit.place(logging, x, y, span - 176, 27)
        kit.place(open, x + span - 166, y - 3, 166, 30)
        kit.place(rotation, x, y + 43, 117, 22)
        kit.place(mode, x + 122, y + 37, math.min(210, span - 130), 160)
        local rx, ry = narrow and x or x + span - 275, y + (narrow and 73 or 37)
        kit.place(limit, rx, ry + 5, 139, 23)
        kit.place(size, rx + 145, ry, 130, 30)
        kit.place(info, x, ry + 38, span, 42)
    end
    kit.reflow(form, arrange)
    -- Present the selected record's exact status and any recoverable errors.
    --@param event table|nil Selection change.
    --@return nil No return value.
    --@effect Keeps backup actions unavailable while disabled or during an invalid edit.
    local function selection(event)
        selected = rows and rows[native.ui_index(list)]
        local active = app.backups ~= nil and not folder_issue
        local text = t("backup_hint")
        if active and selected then
            local status, code = backup.status(app, selected)
            text = code and code > 0 and t("backup_error", code) or
                selected.hash .. "     " .. t("backup_" .. status) .. "     " .. selected.workspace
        elseif active then text = t("no_sessions") end
        native.ui_text(report, folder_issue or text)
        native.ui_text(destination, app.backups and t("backup_path", app.backups.root) or t("backup_off"))
        native.ui_enable(check, active and #app.catalog > 0)
        native.ui_enable(one, active and selected ~= nil)
        native.ui_enable(all, active and #app.catalog > 0)
        native.ui_enable(explore, active)
        native.ui_enable(mode, settings.logging)
        kit.enable(size, settings.logging and settings.log_mode == "size")
        native.ui_text(info, log_issue or settings.log_error or t("log_note"))
        tab.invalid = not not (folder_issue or log_issue)
    end
    -- Repaint only the catalog rows when asynchronous verification finishes.
    --@param event table|nil Document activation event.
    --@return nil No return value.
    --@effect Preserves the selected conversation across reorders.
    local function redraw(event)
        local labels, colors, active = {}, {}, 1
        rows = app.catalog
        if tab.row_count ~= #rows then native.ui_layout(form, arrange, tab.view_width, tab.view_height) end
        for i, item in ipairs(rows) do
            labels[i], colors[i] = navigation.row(app, item, false)
            if selected and selected.id == item.id then active = i end
        end
        kit.items(list, labels, active, colors)
        selection()
    end
    -- Validate directory and log settings independently before changing the corresponding workers.
    --@param event table|nil Direct selection or completion of a text edit.
    --@return nil No return value.
    --@effect Preserves the last usable path and log size if the new entry is incomplete.
    local function apply(event)
        local target = backup.destination(native.ui_text(path), settings.data_dir)
        local threshold = config.number("log_size", native.ui_text(size))
        local rotation_mode = log.modes[native.ui_index(mode)]
        local was_logging = settings.logging
        local values = { logging = native.ui_checked(logging), log_mode = rotation_mode, log_size = threshold }
        if not native.ui_checked(enabled) then values.backup = false
        elseif target then values.backup = true end
        values.backup_dir = target
        folder_issue = not target and t("backup_bad") or nil
        log_issue = values.logging and rotation_mode == "size" and not threshold and t("log_limit") or nil
        local ok, err = config.change(settings, values)
        if ok then
            if not was_logging and settings.logging then log.write(settings, "enabled") end
            backup.configure(app)
        else
            folder_issue = tostring(err)
            native.ui_checked(enabled, settings.backup)
            native.ui_checked(logging, settings.logging)
        end
        selection()
    end
    -- Coalesce consecutive keystrokes before inspecting the destination.
    --@param event table Edit notification.
    --@return nil No return value.
    --@effect Applies a complete input after a typing pause or on leaving the page.
    local function typing(event) kit.edited(tab, apply) end
    kit.on(path, "change", typing)
    kit.on(size, "change", typing)
    kit.on(enabled, "click", apply)
    kit.on(logging, "click", apply)
    kit.on(mode, "select", apply)
    kit.on(list, "select", selection)
    -- Return a directory chosen in the independent browser.
    --@param value string Verified directory path.
    --@return nil No return value.
    --@effect Changes only the backup destination field.
    tab.destination = function(value) native.ui_text(path, value) end
    -- Open the folder browser without changing any chat's working directory.
    --@param event table Browse button click.
    --@return nil No return value.
    --@effect Uses the same background tree as the workspace picker.
    kit.on(browse, "click", function(event) pick() end)
    -- Compare the current catalog or synchronize the explicitly requested rows.
    --@param event table Backup action.
    --@return nil No return value.
    --@effect Re-reads XML headers and schedules the requested background operation.
    local function run(event)
        kit.flush(tab)
        if not app.backups or folder_issue then return end
        navigation.refresh(app)
        backup.request(app, event.id == one and { selected } or app.catalog, event.id ~= check)
    end
    for _, button in ipairs({ one, all, check }) do kit.on(button, "click", run) end
    -- Open the chosen storage folder in Explorer.
    --@param event table Open button click.
    --@return nil No return value.
    --@effect Resolves the log or backup folder and shows a Windows error if launch fails.
    local function show_folder(event)
        local target, err
        if event.id == open then target, err = log.folder(settings, true)
        elseif app.backups then target = app.backups.root end
        if target then
            local ok
            ok, err = native.ui_file(app.root, target, "folder")
            if ok then return end
        end
        native.ui_message(app.root, t("storage"), tostring(err), "error")
    end
    kit.on(open, "click", show_folder)
    kit.on(explore, "click", show_folder)
    -- Use the same XML menu as the other conversation catalogs.
    --@param event table Hit-tested row.
    --@return nil No return value.
    --@effect Opens a menu without changing the active chat.
    kit.on(list, "context", function(event) navigation.context(app, rows[event.number], event) end)
    tab.redraw = redraw
    kit.on(form, "reload", redraw)
    redraw()
    kit.show_modal(form, tab)
    native.ui_focus(enabled)
end

return M
