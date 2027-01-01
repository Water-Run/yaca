--[[
Author: WaterRun
Date: 2027-01-01
File: storage.lua
Description: Backup status, verified XML copy commands and append-only log rotation. Outside writes require an explicit manual command or the automatic backup preference.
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
    local form = kit.form(tab, { text = t("storage"), resize = true, min_width = 466, min_height = 445 })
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
    local list = field("list", nil, { multiple = true, history = true, tip = t("backup_multiple") })
    local empty = field("label", "no_sessions", { center = true, muted = true })
    local filter = field("edit")
    tab.search_field = filter
    local reset_filter = field("button", "clear_model_filter", { symbol = "close", tab = 3 })
    local search = field("label", "backup_search")
    local select_all = field("button", "select_matches")
    local clear = field("button", "clear_selection")
    native.ui_tip(filter, t("backup_search"))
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
    local selected, folder_issue, log_issue, rows = {}, nil, nil, {}
    local computer = native.sys_info().computer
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
        local narrow = w < 654
        local wrapped = w < 683
        local field_y = wrapped and 161 or 147
        local list_top = field_y + 36
        local log_h = (narrow and 37 or 0) + 139
        local actions = narrow and 36 or 0
        local minimum = list_top + 64 + 28 + 44 + actions + log_h
        native.ui_extent(form, minimum)
        h = math.max(h, minimum)
        local base = h - log_h
        local x, y, span = kit.group(form, 1, t("backup_title"), 12, 6, w - 24, base - 16)
        kit.place(enabled, x, y, span, 25)
        kit.place(folder, x, y + 36, 105, 23)
        kit.place(path, x + 109, y + 30, span - 225, 30)
        kit.place(browse, x + span - 110, y + 30, 110, 30)
        kit.place(destination, x, y + 64, span, 20)
        kit.place(hint, x, y + 86, span, field_y - y - 86)
        local row = base - 44 - actions
        local filter_x = x + 65
        kit.place(search, x, field_y + 6, 61, 24)
        kit.place(filter, filter_x, field_y, x + span - 249 - filter_x, 29)
        kit.place(reset_filter, x + span - 245, field_y, 29, 29)
        kit.place(select_all, x + span - 208, field_y, 102, 29)
        kit.place(clear, x + span - 100, field_y, 100, 29)
        local list_height = (row - list_top - 28) // 64 * 64
        kit.place(list, x, list_top, span, list_height)
        kit.place(empty, x + 8, list_top + (list_height - 26) // 2, span - 16, 26)
        kit.place(report, x, row - 25, span, 23)
        local unit = math.min(163, (span - (narrow and 6 or 18)) // (narrow and 2 or 4))
        kit.place(check, x, row, unit, 30)
        kit.place(explore, x + unit + 6, row, unit, 30)
        kit.place(one, x + (narrow and 0 or span - 2 * unit - 6), row + actions, unit, 30)
        kit.place(all, x + (narrow and unit + 6 or span - unit), row + actions, unit, 30)
        x, y, span = kit.group(form, 2, t("log_title"), 12, base, w - 24, log_h - 8)
        kit.place(logging, x, y, span - 176, 27)
        kit.place(open, x + span - 166, y, 166, 30)
        kit.place(rotation, x, y + 41, 106, 22)
        kit.place(mode, x + 109, y + 35, math.min(206, span - 109), 160)
        local rx, ry = narrow and x or x + span - 259, y + (narrow and 72 or 35)
        kit.place(limit, rx, ry + 5, 126, 23)
        kit.place(size, rx + 129, ry, 130, 30)
        kit.place(info, x, ry + 37, span, 35)
    end
    kit.reflow(form, arrange)
    -- Present the selected record's exact status and any recoverable errors.
    --@param event table|nil Selection change.
    --@return nil No return value.
    --@effect Rejects invalid paths and empty selections independently of the automatic preference.
    local function selection(event)
        selected = {}
        for _, index in ipairs(native.ui_selections(list)) do
            if rows[index] then selected[#selected + 1] = rows[index] end
        end
        local active = not folder_issue and backup.destination(settings.backup_dir, settings.data_dir) ~= nil
        local text = t("backup_count", #selected, #rows, #app.catalog)
        if #rows < #app.catalog then text = text .. "    " .. t("backup_hidden", #app.catalog - #rows) end
        if active and #selected == 1 then
            local status, code = backup.status(app, selected[1])
            text = text .. "    " .. (code and code > 0 and t("backup_error", code) or
                t("backup_" .. status) .. "    " .. selected[1].workspace)
        elseif active then
            -- After a backup of many conversations the rows below the edge would have to be looked through one by one.
            local tally = {}
            for _, item in ipairs(app.catalog) do
                local status = backup.status(app, item)
                tally[status] = (tally[status] or 0) + 1
            end
            for _, status in ipairs({ "busy", "failed", "stale", "missing", "synced" }) do
                if tally[status] then text = text .. "    " .. t("backup_" .. status) .. " " .. tally[status] end
            end
        end
        native.ui_enable(select_all, #rows > #selected)
        native.ui_enable(clear, #selected > 0)
        native.ui_text(report, folder_issue or text)
        native.ui_tip(report, folder_issue or text)
        local target = active and (app.backups and app.backups.root or backup.root(settings, computer))
        local location = target and t("backup_path", target) or t("backup_bad")
        native.ui_text(destination, location)
        native.ui_tip(destination, location)
        native.ui_flag(report, folder_issue and 1 or 0)
        native.ui_enable(check, active and #app.catalog > 0)
        native.ui_enable(one, active and #selected > 0)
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
    --@effect Restores only the same selected files and generations across reorders.
    local function redraw(event)
        local labels, colors, positions, wanted = {}, {}, {}, {}
        for _, item in ipairs(selected) do wanted[item.id] = item end
        rows = require("yaca.sessions").filter(app.catalog, native.ui_text(filter))
        tab.match_count = #rows
        native.ui_enable(reset_filter, native.ui_text(filter) ~= "")
        for i, item in ipairs(rows) do
            labels[i], colors[i] = navigation.row(app, item, false)
            local old = wanted[item.id]
            if old and old.identity == item.identity and old.hash == item.hash and old.generation == item.generation
                and old.stamp == item.stamp and old.size == item.size then
                positions[#positions + 1] = i
            end
        end
        kit.items(list, labels, 0, colors, rows)
        native.ui_selections(list, positions)
        native.ui_text(empty, t(app.indexing and "loading_chats" or #app.catalog == 0 and "no_sessions" or "no_matches"))
        native.ui_show(empty, #rows == 0)
        native.ui_show(list, #rows ~= 0)
        selection()
    end
    -- Select only the visible matches. Hidden rows never enter a partial backup.
    --@param event table Select-all or clear command.
    --@return nil No return value.
    --@effect Updates the native selection without activating a conversation.
    local function choose(event)
        local positions = {}
        if event.id == select_all then for i = 1, #rows do positions[i] = i end end
        native.ui_selections(list, positions)
        selection()
    end
    kit.on(select_all, "click", choose)
    kit.on(clear, "click", choose)
    kit.on(filter, "change", redraw)
    -- Return to the complete catalog before leaving settings with Escape.
    --@param none Uses the active search field.
    --@return boolean Whether a nonempty filter was dismissed.
    --@effect Refreshes the catalog using the field's standard change event.
    function tab.back_step() return kit.clear_search(filter) end
    -- Restore all rows without changing the selection command.
    --@param event table Clear-filter button event.
    --@return nil No return value.
    --@effect Returns the keyboard to the cleared filter.
    kit.on(reset_filter, "click", function(event)
        native.ui_text(filter, "")
        native.ui_focus(filter)
    end)
    -- Toggle the explicit hover target without losing the multiple selection.
    --@param event table One-based visible row.
    --@return nil No return value.
    --@effect Persists only the targeted mark.
    kit.on(list, "bookmark", function(event)
        local item = navigation.clicked(app, event)
        if item then navigation.mark(app, item) end
    end)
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
            folder_issue = t("setting_unsaved", require("yaca.failure").explain(t(tostring(err))))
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
        -- Refresh may repaint the list and replace selected. Queue only the original rows.
        local chosen = event.id == one and selected or nil
        kit.flush(tab)
        if folder_issue then return end
        backup.configure(app, true)
        if not app.backups then return end
        navigation.refresh(app)
        if chosen and #chosen == 0 then return end
        backup.request(app, chosen or app.catalog, event.id ~= check)
    end
    for _, button in ipairs({ one, all, check }) do kit.on(button, "click", run) end
    -- Open the chosen storage folder in Explorer.
    --@param event table Open button click.
    --@return nil No return value.
    --@effect Resolves the log or backup folder and shows a Windows error if launch fails.
    local function show_folder(event)
        local target, err
        kit.flush(tab)
        if event.id == open then target, err = log.folder(settings, true)
        elseif not folder_issue then target = backup.root(settings, computer)
        else err = folder_issue end
        if target then
            local ok
            ok, err = native.ui_file(app.root, target, "folder")
            if ok then return end
        end
        kit.failed(app.root, t("storage"), err)
    end
    kit.on(open, "click", show_folder)
    kit.on(explore, "click", show_folder)
    -- Use the same XML menu as the other conversation catalogs.
    --@param event table Hit-tested row.
    --@return nil No return value.
    --@effect Opens a menu without changing the active chat.
    kit.on(list, "context", function(event) navigation.context(app, navigation.clicked(app, event), event) end)
    tab.redraw = redraw
    kit.on(form, "reload", redraw)
    redraw()
    kit.show_modal(form, tab)
    native.ui_focus(enabled)
end

return M
