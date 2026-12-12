--[[
Author: WaterRun
Date: 2026-12-12
File: navigation.lua
Description: Docked and full-page workspace browsing. Native workers enumerate one selected level, with generation checks before any delayed result touches the controls.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")
local kit = require("yaca.ui.kit")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local config = require("yaca.config")
local t = require("yaca.i18n").t
local M = {}

-- Return recent workspace names without probing removable disks or network shares.
--@param settings table Portable configuration.
--@param list table Cached conversation summaries.
--@return table Unique workspace paths, most recently visited first.
function M.paths(settings, list)
    local result, seen = {}, {}
    -- Append one valid unique path.
    --@param path string|nil Candidate directory.
    --@return nil No return value.
    --@effect Adds at most twelve distinct entries.
    local function add(path)
        if not path or not util.is_absolute(path) or seen[path:lower()] or #result >= 12 then return end
        seen[path:lower()] = true
        result[#result + 1] = path
    end
    add(settings.workspace)
    for _, path in ipairs(settings.folders or {}) do add(path) end
    for _, item in ipairs(list) do add(item.workspace) end
    return result
end

-- Render a small set of recent conversations and workspaces for a start page or navigation panel.
--@param app table Outer application.
--@return nil No return value.
--@effect Reads the cached XML catalog once and refreshes open start pages.
function M.refresh(app)
    local list = sessions.list(app.settings.data_dir, 24)
    local rows, folders, places = {}, M.paths(app.settings, list), {}
    if #folders == 0 and app.workspace then folders[1] = app.workspace end
    for i, item in ipairs(list) do rows[i] = kit.session_row(item, true) end
    for i, path in ipairs(folders) do places[i] = util.basename(path) .. "\n" .. path end
    app.recent, app.places, app.rows, app.paths = list, folders, rows, places
    if app.nav then
        native.ui_items(app.nav.list, rows, 0)
        app.nav.browser.roots()
        app.reflow()
    end
    for _, tab in ipairs(app.tabs.items) do
        if tab.chat and tab.chat.window.welcome then M.fill(app, tab.chat.window) end
    end
end

-- Populate the two start-page lists, retaining empty states as ordinary labels.
--@param app table Outer application.
--@param view table Welcome view.
--@return nil No return value.
--@effect Updates only the in-memory list controls.
function M.fill(app, view)
    view.has_chats, view.has_folders = #app.rows > 0, #app.paths > 0
    native.ui_items(view.recent_list, app.rows, 0)
    native.ui_items(view.folder_list, app.paths, 0)
    if view.reflow then view.reflow() end
end

-- Start one asynchronous folder query, detaching listeners before reporting a timeout.
--@param path string Absolute path selected by the user.
--@param callback function Receives an array of entries and an optional localized notice.
--@return function Cancellation callback, safe after completion.
--@effect Performs the filesystem call on a native thread and frees the listener on all exits.
function M.scan(path, callback)
    local id, err = native.fs_scan(path)
    local timer, done
    -- Retire this individual request without waiting for a delayed filesystem driver.
    --@param none Uses the worker id.
    --@return nil No return value.
    --@effect Detaches the event sink and cancels the worker.
    local function cancel()
        if done then return end
        done = true
        if timer then timer() end
        if id then sched.off("folder", id) native.fs_cancel_scan(id) end
    end
    if not id then callback(nil, tostring(err)) return cancel end
    -- A slow share must leave other tabs usable.
    --@param none Captures this search only.
    --@return nil No return value.
    --@effect Closes the request and reports a timeout.
    timer = sched.after(12000, function()
        cancel()
        callback(nil, t("folder_timeout"))
    end)
    -- Parse the worker's tagged, NUL-delimited UTF-8 names.
    --@param event table Folder completion or Windows error.
    --@return nil No return value.
    --@effect Delivers directories before files without enumerating their contents.
    sched.on("folder", id, function(event)
        if done then return end
        done = true
        timer()
        sched.off("folder", id)
        if event.type == "error" then callback(nil, t("folder_error", event.number)) return end
        local entries = {}
        for kind, name in (event.data or ""):gmatch("([df])([^%z]+)%z") do
            if name:lower() ~= "__yaca__" then
                entries[#entries + 1] = { name = name, dir = kind == "d", key = kind .. name:lower() }
            end
        end
        -- Preserve stable directory-first ordering without locale-dependent comparisons.
        --@param a table First entry.
        --@param b table Second entry.
        --@return boolean True if a sorts before b.
        table.sort(entries, function(a, b) return a.key < b.key end)
        callback(entries, event.number < 0 and t("folder_limit") or nil)
    end)
    return cancel
end

-- Install an independent native tree. Each node is expanded at most once per refresh.
--@param parent integer Page or embedded form handle.
--@param app table Shared navigation actions.
--@param report function Called with the selected path, entries or nil, and a display status.
--@return table Browser containing the native control and reset, load and close methods.
--@effect Creates logical drive and recent folder nodes. Only explicit selection starts I/O.
local function tree(parent, app, report)
    local browser = { id = kit.create("tree", parent), nodes = {}, serial = 0 }
    local id = browser.id
    -- Append one node with its own numeric identity, avoiding stale notifications after reset.
    --@param owner integer Parent node handle or zero for a root.
    --@param path string Absolute workspace.
    --@param title string Display name.
    --@return table New node reference.
    --@effect Adds a node to both the Lua index and native tree.
    local function add(owner, path, title)
        browser.serial = browser.serial + 1
        local node = { path = path, handle = native.ui_tree(id, "add", owner, title, browser.serial, true) }
        browser.nodes[browser.serial] = node
        return node
    end
    -- Leave no worker callback attached to destroyed or reset tree handles.
    --@param none Uses the current tree.
    --@return nil No return value.
    --@effect Cancels outstanding work and drops the tree's node index.
    function browser.close()
        if browser.cancel then browser.cancel() end
        browser.nodes, browser.current, browser.cancel = {}, nil, nil
    end
    -- Append new workspace roots without collapsing an expanded tree.
    --@param path string|nil Optional folder to focus after a reset.
    --@return nil No return value.
    --@effect Inserts each drive or workspace once per tree.
    function browser.roots(path)
        local seen = browser.seen
        for _, group in ipairs({ path and { path } or {}, app.places or {}, native.fs_drives() }) do
            for _, folder in ipairs(group) do
                local key = folder:lower()
                if not seen[key] then seen[key] = add(0, folder, folder) end
            end
        end
        if path then native.ui_tree(id, "select", seen[path:lower()].handle) end
    end
    -- Populate top-level shortcuts only, keeping unavailable network drives off the UI thread.
    --@param path string|nil Optional absolute path to visit immediately.
    --@return nil No return value.
    --@effect Clears the tree, inserts roots and optionally selects one.
    function browser.reset(path)
        browser.close()
        native.ui_tree(id, "clear")
        browser.seen = {}
        browser.roots(path)
    end
    -- Load the requested node, dropping obsolete completions before inserting any child.
    --@param event table Select or expand notification carrying the Lua node key.
    --@return nil No return value.
    --@effect Starts a cancellable directory scan and paints only its selected result.
    local function load(event)
        local node = browser.nodes[event.number]
        if not node then return end
        if event.type == "expand" and browser.current ~= node then native.ui_tree(id, "select", node.handle) end
        if browser.current == node and (node.entries or browser.cancel) then return end
        if browser.cancel then browser.cancel() browser.cancel = nil end
        browser.current = node
        if node.entries then report(node.path, node.entries, node.note) return end
        report(node.path, nil, t("loading_folder"))
        -- Populate native nodes in small batches so switching tabs remains responsive.
        --@param rows table|nil Sorted folder result.
        --@param reason string|nil Diagnostic or truncation warning.
        --@return nil No return value.
        --@effect Updates the current browser and posts continuations for large folders.
        local function received(rows, reason)
            if browser.current ~= node then return end
            browser.cancel = nil
            if not rows then report(node.path, nil, reason) return end
            node.entries, node.note = rows, reason
            report(node.path, rows, reason)
            local index = 1
            -- Add one chunk and yield between long runs of subfolders.
            --@param none Uses the current node and result cursor.
            --@return nil No return value.
            --@effect Adds child folders without following reparse points.
            local function batch()
                if browser.nodes[event.number] ~= node then return end
                local stop = math.min(index + 79, #rows)
                while index <= stop and rows[index].dir do
                    local item = rows[index]
                    item.node = add(node.handle, util.join(node.path, item.name), item.name)
                    index = index + 1
                end
                if index == 1 then native.ui_tree(id, "leaf", node.handle)
                elseif index <= #rows and rows[index].dir then sched.after(15, batch) end
                if browser.current == node and index > 1 then native.ui_tree(id, "expand", node.handle) end
            end
            batch()
        end
        browser.cancel = M.scan(node.path, received)
    end
    kit.on(id, "select", load)
    kit.on(id, "expand", load)
    browser.reset()
    return browser
end

-- Display the folder browser with a tree, address field and read-only directory contents.
--@param tab table Independent workspace document.
--@param app table Application containing the verified folder selection action.
--@param initial string Initial workspace.
--@return nil No return value.
--@effect Starts asynchronous navigation and creates a chat only after the user chooses a directory.
function M.open(tab, app, initial)
    local form = kit.form(tab, { text = t("folders"), resize = true })
    local address = kit.create("edit", form)
    local go = kit.create("button", form, { text = t("go") })
    local parent = kit.create("button", form, { text = t("up_folder") })
    local status = kit.create("label", form, { muted = true, end_ellipsis = true })
    local contents = kit.create("list", form, { row_height = 25 })
    local tree_label = kit.create("label", form, { text = "   " .. t("folders"), rail = true, strong = true })
    local files_label = kit.create("label", form, { text = "   " .. t("folder_items"), rail = true, strong = true })
    local choose = kit.create("button", form, { text = t("use_folder"), primary = true })
    local selected, entries
    -- Bind the result to the selected folder and display its immediate children only.
    --@param path string Requested path.
    --@param rows table|nil Entries, nil while loading or on failure.
    --@param note string|nil Status or diagnostic.
    --@return nil No return value.
    --@effect Updates the page without switching documents.
    local function report(path, rows, note)
        selected, entries = rows and path or nil, rows
        native.ui_text(address, path)
        local names, symbols = {}, {}
        for i, row in ipairs(rows or {}) do names[i], symbols[i] = row.name, row.dir and 1 or 2 end
        native.ui_items(contents, names, 0, symbols)
        native.ui_enable(choose, rows ~= nil)
        native.ui_text(status, note or t("folder_count", #names))
    end
    local browser = tree(form, app, report)
    tab.browser = browser
    -- Validate an explicit path syntactically without performing synchronous file I/O.
    --@param event table Go button or Enter notification.
    --@return nil No return value.
    --@effect Starts a new scan, or focuses the path when invalid.
    local function visit(event)
        local path = util.trim(native.ui_text(address))
        if not util.is_absolute(path) or path:find("[*?]") then
            native.ui_text(status, t("absolute_path"))
            native.ui_focus(address)
            return
        end
        browser.reset(util.canonical(path))
    end
    -- Navigate up one level.
    --@param event table Button notification.
    --@return nil No return value.
    --@effect Rebuilds the tree at the selected folder's parent.
    kit.on(parent, "click", function(event)
        local path = native.ui_text(address)
        if util.is_absolute(path) then browser.reset(util.dirname(path)) end
    end)
    -- Descend by double-clicking a directory in the contents pane.
    --@param event table Activation notification.
    --@return nil No return value.
    --@effect Selects a loaded child or starts a scan by path.
    kit.on(contents, "activate", function(event)
        local row = entries and entries[native.ui_index(contents)]
        if not row or not row.dir then return end
        if row.node then native.ui_tree(browser.id, "select", row.node.handle)
        else browser.reset(util.join(selected, row.name)) end
    end)
    -- Never apply a directory after the user has edited the address without visiting it.
    --@param event table Edit change notification.
    --@return nil No return value.
    --@effect Invalidates the selection if the visible address differs.
    kit.on(address, "change", function(event)
        native.ui_enable(choose, selected ~= nil and selected == native.ui_text(address))
    end)
    -- Create or rebind a fresh draft in the validated folder.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Applies the chosen path, preserving all open conversations.
    kit.on(choose, "click", function(event)
        if selected and selected == native.ui_text(address) then app.choose(selected, tab) end
    end)
    kit.on(go, "click", visit)
    kit.on(form, "ok", visit)
    -- Release the directory worker before its controls are destroyed.
    --@param event table Tab closure notification.
    --@return nil No return value.
    --@effect Invalidates pending scans.
    kit.on(form, "close", function(event) browser.close() kit.close_modal(form) end)
    -- Resize both panes inside the current document.
    --@param event table|nil Resize notification or initial placement.
    --@return nil No return value.
    --@effect Positions the tree, contents and action area.
    local function layout(event)
        local dpi = kit.px(96)
        local w, h = native.ui_size(form)
        w, h = w * 96 // dpi, h * 96 // dpi
        local split = math.max(176, math.min(344, w // 3))
        kit.place(address, 16, 12, w - 220, 32)
        kit.place(parent, w - 198, 12, 96, 32)
        kit.place(go, w - 96, 12, 80, 32)
        kit.place(tree_label, 16, 56, split, 24)
        kit.place(files_label, split + 26, 56, w - split - 42, 24)
        kit.place(browser.id, 16, 85, split, h - 153)
        kit.place(contents, split + 26, 85, w - split - 42, h - 153)
        kit.place(status, 16, h - 44, w - 206, 24)
        kit.place(choose, w - 178, h - 49, 162, 34)
    end
    kit.on(form, "resize", layout)
    layout()
    native.ui_enable(choose, false)
    kit.show_modal(form, tab)
    browser.reset(initial)
    native.ui_focus(address)
end

-- Calculate the stack without wasting space on unused rows in the recent list.
--@param height integer Logical height below the strip.
--@param count integer Number of available recent chats.
--@param preference integer Requested height in logical pixels, or zero for automatic.
--@return integer Height reserved for recent rows below their heading.
function M.recent_height(height, count, preference)
    if count == 0 then return 38 end
    local natural = math.min(count * 46, math.max(46, (height * 2 // 5) // 46 * 46))
    return math.min(count * 46, math.max(46, math.min(height - 182, preference > 0 and preference or natural)))
end

-- Build one explorer pane with stacked recent documents and directories.
--@param app table Shared frame with navigation and history actions.
--@param menu table Registered shell commands.
--@return table Handles and resize callback for the dock.
--@effect Creates the section links, directory tree and two splitters. No drive is scanned on creation.
function M.dock(app, menu)
    local panel = { page = kit.create("page", app.root, { text = t("navigation") }) }
    local settings = app.settings
    local recent = kit.create("button", panel.page, { text = t("recent"), section = true, symbol = "running" })
    local folders = kit.create("button", panel.page, { text = t("folders"), section = true, symbol = "folder" })
    local split = kit.create("button", app.root, { symbol = "split", flat = true })
    local divider = kit.create("button", panel.page, { symbol = "divider", flat = true })
    panel.list = kit.create("list", panel.page)
    panel.empty = kit.create("label", panel.page, { text = t("no_sessions"), muted = true })
    local status = kit.create("label", panel.page, { ellipsis = true, small = true, muted = true })
    -- Keep folder diagnostics local to the tree that requested them.
    --@param path string Directory being viewed.
    --@param rows table|nil Loaded entries or nil during a scan.
    --@param note string|nil Scan progress or diagnostic.
    --@return nil No return value.
    --@effect Updates a single status line.
    local function report(path, rows, note) native.ui_text(status, note or path) end
    local browser = tree(panel.page, app, report)
    panel.browser = browser
    -- Open the workspace browser at the indicated node, even while the dock is still reading it.
    --@param event table Section click or tree activation.
    --@return nil No return value.
    --@effect Focuses a workspace tab. The active conversation is unchanged.
    local function browse(event) app.visit(browser.current and browser.current.path) end
    kit.on(folders, "click", browse)
    kit.on(browser.id, "activate", browse)
    -- Show the full searchable catalog without disturbing the navigation tree.
    --@param event table Click on the recent section heading.
    --@return nil No return value.
    --@effect Opens or activates the history tab.
    kit.on(recent, "click", function(event) app.menu(menu.open) end)
    -- Open the selected XML or reuse its existing tab.
    --@param event table Recent list selection.
    --@return nil No return value.
    --@effect Routes one selected conversation through its normal checks.
    local function open(event)
        local item = app.recent[native.ui_index(panel.list)]
        if item then app.open(item.id) end
    end
    kit.on(panel.list, "select", open)
    kit.on(panel.list, "activate", open)
    -- Resize the pane or adjust its vertical split. Persist a completed drag only.
    --@param event table Pointer position in the relevant parent, in logical pixels.
    --@return nil No return value.
    --@effect Relayouts the active document and the shared navigation pane.
    local function drag(event)
        if event.id == split then settings.nav_width = math.min(580, math.max(174, event.number))
        else settings.nav_rows = math.min(1000, math.max(46, event.number - 32)) end
        app.reflow()
        if event.type == "drop" then app.save_nav() end
    end
    for _, id in ipairs({ split, divider }) do
        kit.on(id, "drag", drag)
        kit.on(id, "drop", drag)
    end
    -- Display the navigation pane while preserving a usable editor on small monitors.
    --@param width integer Logical frame width.
    --@param height integer Logical height below tabs.
    --@param top integer Tab strip height.
    --@return integer Occupied width, including the vertical splitter.
    --@effect Places the two sections and keeps the tree alive while collapsed.
    function panel.layout(width, height, top)
        local visible = settings.sidebar and width >= 740
        native.ui_show(panel.page, visible)
        native.ui_show(split, visible)
        if not visible then return 0 end
        local w = math.min(settings.nav_width, width - 520)
        local h = M.recent_height(height, #app.rows, settings.nav_rows)
        local y = 32 + h
        kit.place(panel.page, 0, top, w, height)
        kit.place(recent, 0, 0, w, 30)
        kit.place(panel.list, 0, 31, w, h)
        kit.place(panel.empty, 13, 40, w - 20, 24)
        native.ui_show(panel.list, #app.rows > 0)
        native.ui_show(panel.empty, #app.rows == 0)
        kit.place(divider, 0, y, w, 5)
        kit.place(folders, 0, y + 5, w, 30)
        kit.place(browser.id, 3, y + 39, w - 5, height - y - 66)
        kit.place(status, 9, height - 24, w - 16, 21)
        kit.place(split, w, top, 6, height)
        return w + 6
    end
    return panel
end

return M
