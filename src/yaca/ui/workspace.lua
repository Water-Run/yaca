--[[
Author: WaterRun
Date: 2026-12-14
File: workspace.lua
Description: An Explorer-style workspace picker. Drives, common places and existing workspaces on the left; the folders of the current location on the right; back, forward and up above them. Browsing never registers anything, and results from superseded requests are ignored.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local util = require("yaca.util")
local sessions = require("yaca.sessions")
local t = require("yaca.i18n").t
local M = {}

-- Row icons understood by the native list painter.
local ICON = { folder = 1, drive = 3, drive_chats = 4, folder_chats = 5, network = 6, disc = 7 }

-- Accept paths copied from Explorer, including a quoted name or a drive letter alone.
--@param value string User-entered address.
--@return string|nil Canonical directory suitable for a Context mirror, or nil before any disk operation.
function M.address(value)
    local path = util.trim(value)
    path = path:match('^"(.-)"$') or path
    if path:match("^%a:$") then path = path .. "\\" end
    if not util.is_absolute(path) or path:find("[*?%c]") then return nil end
    path = util.canonical(path)
    if sessions.mirror(path) then return path end
end

-- Describe each drive the way Explorer names it, without probing floppies or network shares.
--@param app table Application with registered workspaces.
--@return table Rows of {path, text, icon} for the left pane.
function M.drives(app)
    local rows = {}
    for _, root in ipairs(native.fs_drives()) do
        local info = native.fs_drive_info(root)
        local letter = root:sub(1, 2)
        local name = info.label and info.label ~= "" and info.label or t("drive_" .. info.kind)
        local group = app.registered and app.registered[root:lower()]
        local icon = info.kind == "remote" and ICON.network or info.kind == "cdrom" and ICON.disc
            or group and #group.items > 0 and ICON.drive_chats or ICON.drive
        rows[#rows + 1] = { path = root, text = name .. " (" .. letter .. ")", icon = icon }
    end
    return rows
end

-- Common starting points: the desktop, documents and the folder holding yaca itself.
--@param none Reads the user folders and the program path.
--@return table Rows of {path, text, icon}, skipping places Windows cannot name.
function M.places()
    local rows = {}
    for _, item in ipairs({ { native.fs_known("desktop"), "place_desktop" }, { native.fs_known("documents"), "place_documents" },
        { util.dirname(native.fs_exe_path() or ""), "place_yaca" } }) do
        if item[1] and M.address(item[1]) then rows[#rows + 1] = { path = util.canonical(item[1]), text = t(item[2]), icon = ICON.folder } end
    end
    return rows
end

-- Offer drives and places beside the folders of the current location, with Explorer-like history.
--@param tab table Workspace document, linked to its original blank chat or to a new one.
--@param app table Application controller.
--@param initial string Initial absolute directory.
--@param scan function Asynchronous folder reader and optional one-level creator.
--@return nil No return value.
--@effect Only a completed selection can register a workspace. Creation requires a distinct button action.
function M.show(tab, app, initial, scan)
    local form = kit.form(tab, { text = t("workspace_new"), resize = true, min_width = 520, min_height = 320 })
    local back = kit.create("button", form, { text = t("picker_back"), symbol = "prev", tab = 3 })
    local forward = kit.create("button", form, { text = t("picker_forward"), symbol = "next", tab = 3 })
    local parent = kit.create("button", form, { text = t("up_folder"), symbol = "up", tab = 3 })
    local address = kit.create("edit", form, { tip = t("workspace_path") })
    local side = kit.create("list", form, { row_height = 30 })
    local folders = kit.create("list", form, { row_height = 30, clearable = true })
    local empty = kit.create("label", form, { text = t("workspace_empty_folder"), center = true, muted = true })
    local note = kit.create("label", form, { text = t("workspace_tip"), small = true, muted = true })
    local dismiss = kit.create("button", form, { text = t("cancel") })
    local choose = kit.create("button", form, { text = t("workspace_added"), primary = true })
    for _, pair in ipairs({ { back, "picker_back" }, { forward, "picker_forward" }, { parent, "up_folder" } }) do
        native.ui_tip(pair[1], t(pair[2]))
    end
    local browser = {}
    tab.browser = browser
    local current, children, missing, pending, cancel_scan, previous
    local history, ahead, side_rows = {}, {}, {}
    local closed = false

    -- Stop listening to an old location before a navigation, edit or close.
    --@param none Captures the live scan and its identity.
    --@return nil No return value.
    --@effect Detaches the worker and invalidates its pending selection.
    local function cancel()
        pending = nil
        if cancel_scan then cancel_scan() cancel_scan = nil end
    end

    -- Forget this picker after completion or when its tab is discarded.
    --@param none Captures the active picker.
    --@return nil No return value.
    --@effect Prevents late results from changing another tab.
    function browser.close()
        closed = true
        cancel()
    end

    -- Fill the left pane: drives, common places and the workspaces already holding chats.
    --@param none Reads drives, known folders and the registered workspaces.
    --@return nil No return value.
    --@effect Rebuilds the left list with section headings.
    local function fill_side()
        local labels, flags = {}, {}
        side_rows = {}
        -- Append one section with its heading.
        --@param title string Localized heading.
        --@param rows table Rows of {path, text, icon}.
        --@return nil No return value.
        --@effect Extends the label, flag and row arrays.
        local function section(title, rows)
            if #rows == 0 then return end
            labels[#labels + 1], flags[#flags + 1], side_rows[#labels + 1] = title, -2, false
            for _, row in ipairs(rows) do
                labels[#labels + 1], flags[#flags + 1] = row.text, row.icon
                side_rows[#labels] = row
            end
        end
        section(t("side_drives"), M.drives(app))
        section(t("side_places"), M.places())
        local spaces = {}
        -- One line per registered workspace: its full path, with the chat count in the trailing column.
        for _, group in ipairs(app.groups or {}) do
            spaces[#spaces + 1] = { path = group.path, text = group.path .. "\t" .. t("workspace_count", #group.items),
                icon = #group.items > 0 and ICON.folder_chats or ICON.folder }
        end
        section(t("side_workspaces"), spaces)
        kit.items(side, labels, 0, flags)
    end

    -- Highlight the drive or place that contains the current location.
    --@param path string Canonical current directory.
    --@return nil No return value.
    --@effect Selects at most one row of the left pane without navigating.
    local function mark_side(path)
        local best, length = 0, 0
        local key = path:lower()
        for index, row in pairs(side_rows) do
            if row then
                local root = row.path:lower()
                local inside = key == root or key:sub(1, #root + (root:sub(-1) == "\\" and 0 or 1)) ==
                    (root:sub(-1) == "\\" and root or root .. "\\")
                if inside and #root > length then best, length = index, #root end
            end
        end
        native.ui_index(side, best)
    end

    -- Display an instruction or failure without taking focus from a partial path.
    --@param text string Localized explanation.
    --@param error_state boolean|nil True when the current address needs correction.
    --@return nil No return value.
    --@effect Updates feedback and available commands.
    local function status(text, error_state)
        local path = M.address(native.ui_text(address))
        native.ui_text(note, text)
        native.ui_flag(note, error_state and 1 or 0)
        native.ui_flag(address, error_state and 1 or 0)
        native.ui_text(choose, t(missing and "workspace_create" or
            path and app.registered[path:lower()] and "use_folder" or "workspace_added"))
        native.ui_enable(choose, not pending and util.trim(native.ui_text(address)) ~= "")
        native.ui_enable(parent, current and current ~= util.dirname(current) and M.address(util.dirname(current)) ~= nil or false)
        native.ui_enable(back, #history > 0)
        native.ui_enable(forward, #ahead > 0)
    end

    -- Set the path programmatically without letting the posted edit event cancel a new scan.
    --@param path string Canonical directory.
    --@return nil No return value.
    --@effect Synchronizes the edit text and pending creation state.
    local function display(path)
        previous, missing = path, nil
        native.ui_text(address, path)
    end

    -- Browse a directory or validate an explicit choice in a single asynchronous operation.
    --@param value string User-entered address or directory from the current list.
    --@param finish boolean True for Add and use or a matching Enter key.
    --@param create boolean|nil True only for a click on Create and use for the verified missing path.
    --@param travel string|nil "back" or "forward" for history moves; other visits record the place left behind.
    --@return nil No return value.
    --@effect Updates the folder list, offers explicit creation or hands the validated destination to the chat.
    local function visit(value, finish, create, travel)
        cancel()
        local path = M.address(value)
        if not path then
            missing = nil
            status(t("absolute_path"), true)
            native.ui_focus(address, "all")
            return
        end
        local from = current
        display(path)
        local job = {}
        pending = job
        status(t("loading_folder"))
        native.ui_enable(folders, false)
        -- Deliver results only to the still-open picker at the same address.
        --@param rows table|nil Enumerated children or nil on failure.
        --@param reason string|nil Localized failure or bounded enumeration notice.
        --@param code integer|nil System error number for an unavailable path.
        --@return nil No return value.
        --@effect Restores navigation on failure. Background results never select a different tab.
        local function received(rows, reason, code)
            if closed or pending ~= job then return end
            pending, cancel_scan = nil, nil
            native.ui_enable(folders, true)
            if native.ui_text(address) ~= path then return end
            if not rows then
                if not create and (code == 2 or code == 3) and sessions.mirror(util.dirname(path)) then missing = path end
                status(missing and t("workspace_missing") or reason or t("absolute_path"), true)
                return
            end
            if finish and app.tabs.active == tab then
                status(t("workspace_tip"))
                app.register(path, tab)
                return
            end
            if from and from ~= path then
                if travel == "back" then ahead[#ahead + 1] = from
                elseif travel == "forward" then history[#history + 1] = from
                else history[#history + 1], ahead = from, {} end
            end
            current, children = path, {}
            local names, flags = {}, {}
            for _, row in ipairs(rows) do
                if row.dir then
                    local child = util.join(path, row.name)
                    local group = app.registered and app.registered[child:lower()]
                    children[#children + 1] = child
                    names[#names + 1] = row.name
                    flags[#flags + 1] = group and #group.items > 0 and ICON.folder_chats or ICON.folder
                end
            end
            kit.items(folders, names, 0, flags)
            native.ui_show(folders, #children > 0)
            native.ui_show(empty, #children == 0)
            mark_side(path)
            status(reason or t("workspace_tip"))
        end
        cancel_scan = scan(path, received, create)
    end

    -- Use a pasted path directly. Enter alone must never create a directory after a typo.
    --@param event table Button activation or keyboard confirmation.
    --@return nil No return value.
    --@effect Starts one check and refuses repeat submissions until it completes.
    local function accept(event)
        if pending or closed then return end
        local value = native.ui_text(address)
        if missing and event.id ~= choose then native.ui_focus(choose) return end
        visit(value, true, missing ~= nil and value == missing and event.id == choose)
    end
    kit.on(choose, "click", accept)
    kit.on(form, "ok", accept)
    -- Let a user replace the proposed path even if the first location is on a slow drive.
    --@param event table Edit change notification.
    --@return nil No return value.
    --@effect Re-enables direct use and drops stale folder selections.
    kit.on(address, "change", function(event)
        local value = native.ui_text(address)
        if value == previous then return end
        previous, missing = value, nil
        cancel()
        native.ui_enable(folders, true)
        native.ui_index(folders, 0)
        status(t("workspace_tip"))
    end)
    -- Choose a child as the destination, keeping the current level on screen.
    --@param event table Selection notification.
    --@return nil No return value.
    --@effect Updates the destination without issuing another disk read.
    kit.on(folders, "select", function(event)
        local child = children and children[native.ui_index(folders)]
        if child then display(child) status(t("workspace_target", child)) return end
        -- A click on the empty area clears the selection; the destination returns to the folder on screen.
        if current then display(current) status(t("workspace_target", current)) end
    end)
    -- Open a folder, as Explorer does on a double-click.
    --@param event table Child activation.
    --@return nil No return value.
    --@effect Changes the browsing level only.
    kit.on(folders, "activate", function(event)
        local child = children and children[native.ui_index(folders)]
        if child then visit(child, false) end
    end)
    -- Jump to a drive, place or workspace from the left pane.
    --@param event table Selection notification.
    --@return nil No return value.
    --@effect Browses the chosen location.
    kit.on(side, "select", function(event)
        local row = side_rows[native.ui_index(side)]
        if row and row.path:lower() ~= (current or ""):lower() then visit(row.path, false) end
    end)
    -- Step back through the places visited in this picker.
    --@param event table Back button click.
    --@return nil No return value.
    --@effect Browses the previous location.
    kit.on(back, "click", function(event)
        local path = table.remove(history)
        if path then visit(path, false, nil, "back") end
    end)
    -- Return to a location left with Back.
    --@param event table Forward button click.
    --@return nil No return value.
    --@effect Browses the next location.
    kit.on(forward, "click", function(event)
        local path = table.remove(ahead)
        if path then visit(path, false, nil, "forward") end
    end)
    -- Move up one actual browsing level, even with a highlighted child.
    --@param event table Parent button click.
    --@return nil No return value.
    --@effect Loads the parent and clears the selection.
    kit.on(parent, "click", function(event)
        if current then visit(util.dirname(current), false) end
    end)
    -- Return to the launching page without changing any workspace or draft.
    --@param event table Explicit cancellation or document close.
    --@return nil No return value.
    --@effect Releases this picker and its outstanding request.
    local function close(event)
        browser.close()
        kit.close_modal(form)
    end
    kit.on(dismiss, "click", close)
    kit.on(form, "close", close)
    -- Navigation row on top, the two panes in the middle, the destination and actions at the bottom.
    --@param w integer Logical page width.
    --@param h integer Logical page height.
    --@return nil No return value.
    --@effect Reflows both panes; the left one keeps a readable width on small screens.
    kit.reflow(form, function(w, h)
        local x, width = 14, w - 28
        local bottom = h - 50
        local split = math.max(170, math.min(280, width // 3))
        kit.place(back, x, 14, 34, 32)
        kit.place(forward, x + 38, 14, 34, 32)
        kit.place(parent, x + 76, 14, 34, 32)
        kit.place(address, x + 118, 14, width - 118, 32)
        kit.place(side, x, 56, split, bottom - 66)
        kit.place(folders, x + split + 10, 56, width - split - 10, bottom - 66)
        kit.place(empty, x + split + 10, (56 + bottom) // 2 - 14, width - split - 10, 28)
        kit.place(note, x, bottom + 2, width - 275, 34)
        kit.place(dismiss, x + width - 265, bottom, 95, 34)
        kit.place(choose, x + width - 160, bottom, 160, 34)
    end)
    native.ui_show(empty, false)
    fill_side()
    kit.show_modal(form, tab)
    visit(initial, false)
    native.ui_focus(address, "all")
end

return M
