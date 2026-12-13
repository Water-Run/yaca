--[[
Author: WaterRun
Date: 2026-12-13
File: workspace.lua
Description: A path-first workspace picker. Display folders only, keep browsing separate from registration and ignore results from superseded requests.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local util = require("yaca.util")
local sessions = require("yaca.sessions")
local t = require("yaca.i18n").t
local M = {}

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

-- Offer a single address field, shortcuts to drives and recent locations, and one list of subfolders.
--@param tab table Workspace document, linked to its original blank chat or to a new one.
--@param app table Application controller.
--@param initial string Initial absolute directory.
--@param scan function Asynchronous folder reader and optional one-level creator.
--@return nil No return value.
--@effect Only a completed selection can register a workspace. Creation requires a distinct button action.
function M.show(tab, app, initial, scan)
    local form = kit.form(tab, { text = t("workspace_new"), resize = true, min_width = 400, min_height = 236 })
    local parent = kit.create("button", form, { text = t("up_folder"), symbol = "up", tab = 3 })
    local address = kit.create("edit", form, { tip = t("workspace_path") })
    local places = kit.create("button", form, { text = t("workspace_places"), symbol = "down", flat = true })
    local folders = kit.create("list", form, { row_height = 30 })
    local empty = kit.create("label", form, { text = t("workspace_empty_folder"), center = true, muted = true })
    local note = kit.create("label", form, { text = t("workspace_tip"), small = true, muted = true })
    local dismiss = kit.create("button", form, { text = t("cancel") })
    local choose = kit.create("button", form, { text = t("workspace_added"), primary = true })
    local browser = {}
    tab.browser = browser
    local current, children, missing, pending, cancel_scan, previous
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
    --@return nil No return value.
    --@effect Updates the folder list, offers explicit creation or hands the validated destination to the chat.
    local function visit(value, finish, create)
        cancel()
        local path = M.address(value)
        if not path then
            missing = nil
            status(t("absolute_path"), true)
            native.ui_focus(address, "all")
            return
        end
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
            current, children = path, {}
            local names, flags = {}, {}
            for _, row in ipairs(rows) do
                if row.dir then
                    children[#children + 1] = util.join(path, row.name)
                    names[#names + 1], flags[#flags + 1] = row.name, 1
                end
            end
            kit.items(folders, names, 0, flags)
            native.ui_show(folders, #children > 0)
            native.ui_show(empty, #children == 0)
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
    -- Select a child for immediate use, keeping the current level available.
    --@param event table Selection notification.
    --@return nil No return value.
    --@effect Updates the destination without issuing another disk read.
    kit.on(folders, "select", function(event)
        local child = children and children[native.ui_index(folders)]
        if child then display(child) status(t("workspace_tip")) end
    end)
    -- Drill into a folder without registering it.
    --@param event table Child activation.
    --@return nil No return value.
    --@effect Changes the browsing level only.
    kit.on(folders, "activate", function(event)
        local child = children and children[native.ui_index(folders)]
        if child then visit(child, false) end
    end)
    -- Move up one actual browsing level, even with a highlighted child.
    --@param event table Parent button click.
    --@return nil No return value.
    --@effect Loads the parent and clears the selection.
    kit.on(parent, "click", function(event)
        if current then visit(util.dirname(current), false) end
    end)
    -- Offer local drives and recently registered directories without probing any of them.
    --@param event table Locations button click.
    --@return nil No return value.
    --@effect Reads only the location selected from the popup.
    kit.on(places, "click", function(event)
        local paths, labels, seen = {}, {}, {}
        for _, group in ipairs({ native.fs_drives(), app.places }) do
            for _, path in ipairs(group) do
                if not seen[path:lower()] then
                    paths[#paths + 1] = path
                    labels[#labels + 1] = path:gsub("&", "&&")
                    seen[path:lower()] = true
                end
            end
        end
        local choice = native.ui_popup(places, labels, false)
        if paths[choice] then visit(paths[choice], false) end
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
    -- Keep the address and confirmation controls visible on a short display.
    --@param w integer Logical page width.
    --@param h integer Logical page height.
    --@return nil No return value.
    --@effect Reflows a single directory list between two fixed rows.
    kit.reflow(form, function(w, h)
        local width = math.min(840, w - 28)
        local x = (w - width) // 2
        local bottom = h - 50
        kit.place(parent, x, 14, 34, 32)
        kit.place(address, x + 40, 14, width - 165, 32)
        kit.place(places, x + width - 119, 14, 119, 32)
        kit.place(note, x, 53, width, 37)
        kit.place(folders, x, 91, width, bottom - 102)
        kit.place(empty, x, (h - 28) // 2, width, 28)
        kit.place(dismiss, x + width - 265, bottom, 95, 34)
        kit.place(choose, x + width - 160, bottom, 160, 34)
    end)
    native.ui_show(empty, false)
    kit.show_modal(form, tab)
    visit(initial, false)
    native.ui_focus(address, "all")
end

return M
