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
local backup = require("yaca.backup")
local log = require("yaca.log")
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

-- Resolve live task status before considering the last stored XML checkpoint.
--@param app table Application with active and background chats.
--@param item table Cached XML header.
--@return string Translation suffix for the activity state.
--@return integer Color signal for the native list.
function M.activity(app, item)
    for _, tab in ipairs(app.tabs.items) do
        local chat = tab.chat
        if chat and not chat.closed and chat.session.id == item.id then
            if chat.deferred or chat.pending_approval then return "wait", 2 end
            if chat.agent and chat.agent.running then return "running", 4 end
            if chat.failed then return "error", 3 end
            if native.ui_text(chat.window.input) ~= "" then return "draft", 4 end
        end
    end
    if item.state == "unreadable" then return item.state, 3 end
    if item.state == "done" then return item.state, 1 end
    if item.state == "paused" then return item.state, 2 end
    return "saved", 0
end

-- Format a compact status and exact time, retaining size before any optional path.
--@param app table Application.
--@param item table Header summary.
--@param compact boolean True for the dock.
--@return string Two lines of text for the owner-drawn list.
--@return integer Native signal color for the status label.
function M.row(app, item, compact)
    local state, color = M.activity(app, item)
    local today = os.date("%Y-%m-%d", item.updated) == os.date("%Y-%m-%d")
    local stamp = os.date(compact and (today and "%H:%M" or "%m-%d %H:%M") or "%Y-%m-%d %H:%M:%S", item.updated)
    local title = item.title ~= "" and item.title or t("untitled")
    local text = util.truncate(title:gsub("%c", " "), 330) .. "\n" .. t("status_" .. state) .. "\t"
        .. stamp .. "   " .. util.format_size(item.size)
    local status = backup.status(app, item)
    text = text .. "   " .. t((compact and "backup_short_" or "backup_") .. status)
    if not compact then text = text .. "    " .. util.truncate(item.workspace, 395) end
    return text, color
end

-- Repaint activity without rereading the file catalog on each streamed token.
--@param app table Application.
--@return nil No return value.
--@effect Refreshes live controls while keeping the selected document and current scroll position.
function M.paint(app)
    local rows, colors, marked_rows, marked_colors = {}, {}, {}, {}
    for i, item in ipairs(app.recent) do rows[i], colors[i] = M.row(app, item, true) end
    for i, item in ipairs(app.marked) do marked_rows[i], marked_colors[i] = M.row(app, item, true) end
    app.rows, app.colors = rows, colors
    if app.nav then
        native.ui_items(app.nav.list, rows, 0, colors)
        native.ui_items(app.nav.pins, marked_rows, 0, marked_colors)
    end
    for _, tab in ipairs(app.tabs.items) do
        if tab.chat and tab.chat.window.welcome then M.fill(app, tab.chat.window) end
        if tab.redraw and tab.selected then tab.redraw() end
    end
end

-- Refresh the catalog after a completed write, a deletion or a setting change.
--@param app table Outer application.
--@param cached boolean|nil Reuse the previous header list for a presentation-only change.
--@return nil No return value.
--@effect Updates the two conversation groups, optional detail views and directory shortcuts.
function M.refresh(app, cached)
    local settings = app.settings
    local list = cached and app.catalog or sessions.list(settings.data_dir)
    local folders, places = M.paths(settings, list), {}
    if #folders == 0 and app.workspace then folders[1] = app.workspace end
    for i, path in ipairs(folders) do places[i] = util.basename(path) .. "\n" .. path end
    app.recent, app.marked, app.places, app.paths, app.catalog = {}, {}, folders, places, list
    for i, item in ipairs(list) do
        if i <= settings.recent_limit then app.recent[i] = item end
        if settings.marked[item.hash] then app.marked[#app.marked + 1] = item end
    end
    if app.nav then
        app.nav.browser.roots()
        app.reflow()
    end
    M.paint(app)
end

-- Update one mark by stable Context path hash without rewriting the original XML.
--@param app table Shared application.
--@param item table Selected summary or conversation with an id.
--@param remove boolean|nil Remove only when called after deletion.
--@return nil No return value.
--@effect Commits the mark and updates both groups, preserving the prior state on conflict.
function M.mark(app, item, remove)
    local hash = sessions.hash(item.id)
    local marks = {}
    for key in pairs(app.settings.marked) do marks[key] = true end
    if marks[hash] then marks[hash] = nil
    elseif not remove then marks[hash] = true
    else return end
    local ok, err = config.change(app.settings, { marked = marks })
    if not ok then native.ui_message(app.root, t("marked"), tostring(err), "error") return end
    log.write(app.settings, marks[hash] and "marked" or "unmarked", item.id)
    M.refresh(app, not remove)
end

-- Perform an explicit desktop action with a checked target and surface failures.
--@param app table Main application.
--@param path string|nil Absolute folder or conversation file.
--@param action string Native destination or copy.
--@param err string|nil Reason the target could not be resolved.
--@return nil No return value.
--@effect Copies text or launches a known Windows program only after a user choice.
local function external(app, path, action, err)
    local ok
    if action == "copy" and path then ok = native.ui_copy(app.root, path)
    elseif path then ok, err = native.ui_file(app.root, path, action) end
    if not ok then native.ui_message(app.root, "yaca", err or t("copy_failed"), "error") end
end

-- Open a context menu for the hit-tested conversation, independent of the foreground document.
--@param app table Main application.
--@param item table|nil Exact catalog entry that was clicked.
--@param event table Source control and keyboard flag.
--@return nil No return value.
--@effect Routes explicit actions and uses the same guarded deletion path as the catalog.
function M.context(app, item, event)
    if not item then return end
    local labels = { t("open"), t(app.settings.marked[item.hash] and "unmark" or "mark"), "",
        t("show_xml"), t("locate_xml"), t("visit_folder"), "", t("copy_title"), t("copy"),
        t("copy_path"), t("copy_folder"), t("copy_ref"), "", t("delete"), "",
        t(app.backups and "backup_now" or "storage") }
    local choice = native.ui_popup(event.id, labels, event.data ~= "key")
    if choice == 1 then app.open(item.id)
    elseif choice == 2 then M.mark(app, item)
    elseif choice == 4 or choice == 5 or choice == 10 then
        local path, err = sessions.path(app.settings.data_dir, item.id)
        external(app, path, choice == 4 and "edit" or choice == 5 and "locate" or "copy", err)
    elseif choice == 6 then app.visit(item.workspace)
    elseif choice == 8 then external(app, item.title, "copy")
    elseif choice == 9 then app.copy_reply(item)
    elseif choice == 11 then external(app, item.workspace, "copy")
    elseif choice == 12 then external(app, item.hash, "copy")
    elseif choice == 14 then app.remove(item)
    elseif choice == 16 then
        if app.backups then backup.request(app, { item }, true) else app.storage() end
    end
end

-- Show a directory menu without touching the selected drive until the user chooses an action.
--@param app table Outer application.
--@param path string|nil Folder corresponding to the tree node or recent workspace.
--@param event table Native context request.
--@return nil No return value.
--@effect Offers a dedicated browser, Windows Explorer and a clipboard operation.
function M.folder_context(app, path, event)
    if not path then return end
    local choice = native.ui_popup(event.id, { t("visit_folder"), t("show_folder"), t("copy_folder"), t("new") },
        event.data ~= "key")
    if choice == 1 then app.visit(path)
    elseif choice == 2 then external(app, path, "folder")
    elseif choice == 3 then external(app, path, "copy")
    elseif choice == 4 then app.new_folder(path) end
end

-- Populate the two start-page lists, retaining empty states as ordinary labels.
--@param app table Outer application.
--@param view table Welcome view.
--@return nil No return value.
--@effect Updates only the in-memory list controls.
function M.fill(app, view)
    view.recent_count = math.max(#app.rows, #app.paths)
    view.has_chats, view.has_folders = #app.rows > 0, #app.paths > 0
    native.ui_items(view.recent_list, app.rows, 0, app.colors)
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
    -- Route a right-click by node key without changing the selection.
    --@param event table Native pointer or keyboard context request.
    --@return nil No return value.
    --@effect Opens the workspace context menu.
    kit.on(id, "context", function(event)
        local node = browser.nodes[event.number]
        if node then M.folder_context(app, node.path, event) end
    end)
    kit.on(id, "select", load)
    kit.on(id, "expand", load)
    browser.reset()
    return browser
end

-- Display the folder browser with a tree, address field and read-only directory contents.
--@param tab table Independent workspace document.
--@param app table Application containing the verified folder selection action.
--@param initial string Initial workspace.
--@param pick function|nil Optional destination handler for a private directory picker.
--@return nil No return value.
--@effect Starts asynchronous navigation and creates a chat only after the user chooses a directory.
function M.open(tab, app, initial, pick)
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
        if selected and selected == native.ui_text(address) then
            if pick then browser.close() pick(selected) kit.close_modal(form) else app.choose(selected, tab) end
        end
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

-- Fit three independently collapsible sections while leaving the directory tree usable.
--@param settings table Navigation counts, split preference and collapsed section mask.
--@param height integer Logical height below the strip.
--@param pinned integer Number of available marked items.
--@param recent integer Number of recent items.
--@return table Three content heights, excluding the permanent section links.
function M.stack(settings, height, pinned, recent)
    local room, mask = math.max(0, height - 98), settings.collapsed
    local tree_min = mask & 4 == 0 and math.min(140, room // 3) or 0
    local first = mask & 1 ~= 0 and 0 or pinned == 0 and 32 or math.min(pinned * 46, math.max(46, room // 4 // 46 * 46))
    local second = mask & 2 ~= 0 and 0 or recent == 0 and 32 or M.recent_height(height, recent, settings.nav_rows)
    second = math.min(second, math.max(0, room - first - tree_min))
    if mask & 4 ~= 0 then
        if recent > 0 and second > 0 then second = math.min(recent * 46, room - first) end
        if pinned > 0 and first > 0 then first = math.min(pinned * 46, room - second) end
    end
    return { first, second, mask & 4 == 0 and math.max(0, room - first - second) or 0 }
end

-- Build a single explorer with three folding sections and independent detail pages.
--@param app table Shared application frame.
--@param menu table Shell command ids.
--@return table Native handles, tree controller and resize callback.
--@effect Installs fold, resize, context menu and document activation handlers.
function M.dock(app, menu)
    local panel = { page = kit.create("page", app.root, { text = t("navigation") }) }
    local settings, sections = app.settings, {}
    for i, label in ipairs({ "marked", "recent_chats", "tree_title" }) do
        local section = { bit = 1 << (i - 1) }
        section.title = kit.create("button", panel.page, { text = t(label), section = true, flat = true })
        section.more = kit.create("button", panel.page, { text = t(i == 3 and "browse" or "details"), flat = true, rail = true })
        sections[i] = section
        -- Toggle just this group, preserving selection, loaded nodes and the other groups.
        --@param event table Click on a section heading.
        --@return nil No return value.
        --@effect Records the visibility mask and reflows the shared pane.
        kit.on(section.title, "click", function(event)
            settings.collapsed = settings.collapsed ~ section.bit
            app.reflow()
            app.save_nav()
        end)
        -- Open the full page independently from the section's folded state.
        --@param event table Detail action click.
        --@return nil No return value.
        --@effect Opens the selected catalog or workspace.
        kit.on(section.more, "click", function(event)
            if i == 3 then app.visit(panel.browser.current and panel.browser.current.path)
            else app.menu(i == 1 and menu.marked or menu.open) end
        end)
    end
    local split = kit.create("button", app.root, { symbol = "split", flat = true })
    local divider = kit.create("button", panel.page, { symbol = "divider", flat = true })
    for i, key in ipairs({ "marked", "recent" }) do
        local section = sections[i]
        section.list = kit.create("list", panel.page)
        section.empty = kit.create("label", panel.page, { text = t(i == 1 and "no_marks" or "no_sessions"), muted = true })
        -- Open a listed conversation, reusing an existing tab if present.
        --@param event table List click or activation.
        --@return nil No return value.
        --@effect Loads the selected XML without touching the current editor.
        local function open(event)
            local item = app[key][native.ui_index(section.list)]
            if item then app.open(item.id) end
        end
        kit.on(section.list, "select", open)
        kit.on(section.list, "activate", open)
        -- Target a right-click by row rather than opening it first.
        --@param event table Hit-tested list notification.
        --@return nil No return value.
        --@effect Opens the conversation context menu.
        kit.on(section.list, "context", function(event) M.context(app, app[key][event.number], event) end)
    end
    panel.pins, panel.list = sections[1].list, sections[2].list
    local status = kit.create("label", panel.page, { ellipsis = true, small = true, muted = true })
    -- Keep directory progress and errors in the browser footer.
    --@param path string Current folder.
    --@param rows table|nil Files or nil during a scan.
    --@param note string|nil Status or error.
    --@return nil No return value.
    --@effect Updates only the dock footer.
    local function report(path, rows, note) native.ui_text(status, note or path) end
    local browser = tree(panel.page, app, report)
    panel.browser = browser
    -- Inspect the selected directory in the full workspace tab.
    --@param event table Tree activation.
    --@return nil No return value.
    --@effect Opens a workspace document.
    kit.on(browser.id, "activate", function(event) if browser.current then app.visit(browser.current.path) end end)
    -- Resize the navigation pane or the recent section.
    --@param event table Pointer position relative to its parent.
    --@return nil No return value.
    --@effect Commits the size once at drag end.
    local function drag(event)
        if event.id == split then settings.nav_width = math.min(580, math.max(190, event.number))
        else settings.nav_rows = math.min(1000, math.max(46, event.number - panel.start)) end
        app.reflow()
        if event.type == "drop" then app.save_nav() end
    end
    for _, id in ipairs({ split, divider }) do
        kit.on(id, "drag", drag)
        kit.on(id, "drop", drag)
    end
    -- Position the folding groups and preserve the document's minimum usable width.
    --@param width integer Logical frame width.
    --@param height integer Available logical height.
    --@param top integer Tab strip height.
    --@return integer Reserved width including the splitter.
    --@effect Resizes existing controls without recreating tree nodes or initiating I/O.
    function panel.layout(width, height, top)
        local visible = settings.sidebar and width >= 740
        native.ui_show(panel.page, visible)
        native.ui_show(split, visible)
        if not visible then return 0 end
        local w = math.min(settings.nav_width, width - 520)
        local sizes = M.stack(settings, height, #app.marked, #app.recent)
        kit.place(panel.page, 0, top, w, height)
        local y = 0
        for i, section in ipairs(sections) do
            local h = sizes[i]
            kit.place(section.title, 0, y, w - 56, 30)
            native.ui_flag(section.title, settings.collapsed & section.bit == 0 and 1 or 2)
            kit.place(section.more, w - 56, y, 56, 30)
            y = y + 31
            if i < 3 then
                local empty = #(i == 1 and app.marked or app.recent) == 0
                native.ui_show(section.list, h > 0 and not empty)
                native.ui_show(section.empty, h > 0 and empty)
                if h > 0 then
                    kit.place(section.list, 0, y, w, h)
                    kit.place(section.empty, 13, y + 6, w - 18, 23)
                end
                if i == 2 then
                    panel.start = y
                    native.ui_show(divider, h > 0 and not empty)
                    kit.place(divider, 0, y + h, w, 5)
                    y = y + 5
                end
            else
                native.ui_show(browser.id, h > 0)
                native.ui_show(status, h > 60)
                kit.place(browser.id, 3, y + 2, w - 5, math.max(1, h - (h > 60 and 26 or 2)))
                kit.place(status, 9, height - 23, w - 16, 21)
            end
            y = y + h
        end
        kit.place(split, w, top, 6, height)
        return w + 6
    end
    return panel
end

return M
