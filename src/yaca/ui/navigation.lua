--[[
Author: WaterRun
Date: 2026-12-30
File: navigation.lua
Description: Docked and full-page workspace browsing. Native workers enumerate one selected level, with generation checks before any delayed result touches the controls.
]]

local native = require("yaca.native")
local media = require("yaca.media")
local sched = require("yaca.sched")
local kit = require("yaca.ui.kit")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local config = require("yaca.config")
local backup = require("yaca.backup")
local log = require("yaca.log")
local appearance = require("yaca.ui.appearance")
local motion = require("yaca.ui.motion")
local timeline = require("yaca.ui.timeline")
local t = require("yaca.i18n").t
local M = {}

-- Build the visible ancestors of a drive or share from the portable catalog alone.
--@param path string Canonical registered workspace path.
--@return table Ordered names and full paths, without inventing a registration for any ancestor.
function M.ancestry(path)
    if path:match("^<[A-Z~]>:\\") then return { { path = path, label = path } } end
    local root = path:match("^%a:\\") or path:match("^\\\\[^\\]+\\[^\\]+")
    if not root then return {} end
    local result = { { path = root, label = root:match("^%a:") or root } }
    local current = root
    for part in path:sub(#root + 1):gmatch("[^\\]+") do
        current = util.join(current, part)
        result[#result + 1] = { path = current, label = part }
    end
    return result
end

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
            if chat.reviewing then return "review", 2 end
            if chat.decision then return "wait", 2 end
            if chat.failed then return "error", 3 end
            if chat.agent and chat.agent.cancelled then return "stopped", 2 end
            if chat.agent and chat.agent.running then return "running", 4 end
            if chat.window.has_draft then return "draft", 4 end
        end
    end
    if item.transient then return "draft", 0 end
    if item.state == "unreadable" or item.state == "error" then return item.state, 3 end
    if item.state == "stopped" or item.state == "truncated" then return item.state, 2 end
    if item.state == "done" then return item.state, 1 end
    if item.state == "answered" then return item.state, 0 end
    if item.state == "paused" then return item.state, 2 end
    return "saved", 0
end

-- Attach a measured duration to a visible state without mistaking file age for execution time.
--@param app table Host and its open chats.
--@param item table Conversation header.
--@param state string Stable activity key.
--@return string Localized short status suitable for a list, tree or tooltip.
local function timed_status(app, item, state)
    local elapsed = item.elapsed
    if state == "running" or state == "review" or state == "wait" then
        for _, tab in ipairs(app.tabs.items) do
            local chat = tab.chat
            if chat and chat.session.id == item.id and chat.window.started then
                elapsed = (native.now_ms() - chat.window.started) & 0xffffffff
                break
            end
        end
    end
    return t("status_" .. state) .. (elapsed and state ~= "draft" and " · " .. timeline.length(elapsed) or "")
end

-- Format a conversation once per change of activity, stamp format or backup state.
--@param app table Application.
--@param item table Header summary.
--@param compact boolean True for the dock.
--@return string Title, status metadata and workspace on three lines.
--@return integer Status color with bit eight set for a bookmarked row.
--@effect Caches the detailed label on its catalog snapshot. Short dates are always updated at midnight.
function M.row(app, item, compact)
    local state, color = M.activity(app, item)
    local description = timed_status(app, item, state)
    local status = item.transient and "off" or backup.status(app, item)
    local signal = color | (app.settings.marked[item.hash] and 256 or 0)
    local memo = not compact and item.label_cache
    if memo and memo.state == description and memo.status == status and memo.clock == app.settings.clock12 and
        memo.format == app.settings.date_style and memo.title == item.title and memo.path == item.workspace and
        memo.updated == item.updated and memo.size == item.size then return memo.text, signal end
    local stamp = appearance.stamp(app.settings, item.updated, compact)
    local title = item.title ~= "" and item.title or t("untitled")
    -- The narrow dock keeps what identifies a chat at a glance. The size stays in the full list.
    local text = util.truncate(title:gsub("%c", " "), 330) .. "\n" .. description .. "\t" .. stamp
    if not compact then text = text .. "   " .. util.format_size(item.size) end
    -- Most users have no backups. A word about that in every row says nothing about the chat.
    if status ~= "off" then text = text .. "   " .. t((compact and "backup_short_" or "backup_") .. status) end
    text = text .. "\n" .. util.truncate(item.workspace:gsub("%c", " "), 395)
    if not compact then
        item.label_cache = { text = text, state = description, status = status, clock = app.settings.clock12,
            format = app.settings.date_style, title = item.title, path = item.workspace, updated = item.updated, size = item.size }
    end
    return text, signal
end

-- Repaint activity without rereading the file catalog on each streamed token.
--@param app table Application.
--@return nil No return value.
--@effect Refreshes live controls while keeping the selected document and current scroll position.
function M.paint(app)
    local rows, colors = {}, {}
    for i, item in ipairs(app.combined) do rows[i], colors[i] = M.row(app, item, true) end
    app.rows, app.colors = rows, colors
    if app.nav then
        local active = app.tabs.active and app.tabs.active.chat
        local id = active and (active.listed or #active.session.messages > 0) and active.session.id or nil
        local current = 0
        for i, item in ipairs(app.combined) do if item.id == id then current = i break end end
        kit.items(app.nav.list, rows, current, colors, app.combined)
        app.nav.browser.locate(id, active and active.session.workspace)
        app.nav.browser.activity()
    end
    for _, tab in ipairs(app.tabs.items) do
        if tab.chat and tab.chat.window.welcome then M.fill(app, tab.chat.window) end
        if tab.redraw and tab.selected then tab.redraw() end
    end
end

-- Publish a complete, sorted snapshot as a unit. No partially scanned list is ever selectable.
--@param app table Outer application.
--@param list table Sorted XML headers.
--@param mirrors table Validated workspace paths by canonical key.
--@param rebuild boolean Whether workspace items need to be reconciled.
--@return nil No return value.
--@effect Updates the two conversation groups, optional detail views and directory shortcuts.
local function publish(app, list, mirrors, rebuild)
    local settings = app.settings
    local groups, registered, folders, places = {}, {}, {}, {}
    for key, path in pairs(mirrors) do
        local group = { path = path, items = {} }
        groups[#groups + 1], registered[key] = group, group
    end
    -- Only the navigation view gets transient entries. History, backup and deletion use the disk catalog.
    local drafts = {}
    for i = #app.tabs.items, 1, -1 do
        local chat = app.tabs.items[i].chat
        if chat and chat.listed and not chat.closed and not chat.session.generation then
            local session = chat.session
            local item = { id = session.id, workspace = session.workspace, title = chat.start_title,
                updated = session.created, transient = true, size = 0 }
            drafts[#drafts + 1] = item
            local key = item.workspace:lower()
            if not registered[key] then
                registered[key] = { path = item.workspace, items = {} }
                groups[#groups + 1] = registered[key]
            end
            local items = registered[key].items
            items[#items + 1] = item
        end
    end
    -- Archived chats stay in the catalog, but only All chats lists them.
    local listed, archived = {}, 0
    for _, item in ipairs(list) do
        local group = registered[item.workspace:lower()]
        if settings.archived[item.hash] then
            archived, group.archived = archived + 1, (group.archived or 0) + 1
        else
            listed[#listed + 1], group.items[#group.items + 1] = item, item
        end
    end
    -- Prefer the most recently used Context folder, then order empty folders by path.
    --@param a table First registered workspace.
    --@param b table Second registered workspace.
    --@return boolean True when the first workspace should come first.
    table.sort(groups, function(a, b)
        local left, right = (a.items[1] or {}).updated or 0, (b.items[1] or {}).updated or 0
        if left == right then return a.path:lower() < b.path:lower() end
        return left > right
    end)
    app.groups, app.registered, app.mirrors = groups, registered, mirrors
    for i, group in ipairs(groups) do
        if i > settings.recent_limit then break end
        folders[i] = group.path
        places[i] = util.basename(group.path) .. "    " .. t("workspace_count", #group.items) .. "\n" .. group.path
    end
    app.recent, app.marked, app.places, app.paths, app.catalog = {}, {}, folders, places, list
    app.archived_count = archived
    for i, item in ipairs(listed) do
        if i <= settings.recent_limit then app.recent[i] = item end
        if settings.marked[item.hash] then app.marked[#app.marked + 1] = item end
    end
    -- Keep the manual bookmark order independent of last activity and visible filtering.
    --@param left table Earlier comparison candidate.
    --@param right table Later comparison candidate.
    --@return boolean Whether the first row has a lower rank.
    table.sort(app.marked, function(left, right)
        local a, b = tonumber(settings.marked[left.hash]) or math.huge, tonumber(settings.marked[right.hash]) or math.huge
        if a == b then return left.id < right.id end
        return a < b
    end)
    app.combined = {}
    for i, item in ipairs(app.marked) do app.combined[i] = item end
    for _, item in ipairs(drafts) do app.combined[#app.combined + 1] = item end
    for _, item in ipairs(listed) do
        if #app.combined >= #app.marked + #drafts + settings.recent_limit then break end
        if not settings.marked[item.hash] then app.combined[#app.combined + 1] = item end
    end
    if app.nav then
        if rebuild then app.nav.browser.roots() end
        app.reflow()
    end
    M.paint(app)
end

-- Publish new or retired unsaved tabs without rescanning files or invalidating an active startup scan.
--@param app table Frame owning the immutable disk snapshot and open chat tabs.
--@return nil No return value.
--@effect Rebuilds only the navigation projections and tree nodes.
function M.drafts(app)
    if not app.catalog then return end
    if app.nav then app.nav.browser.generation = nil end
    publish(app, app.catalog, app.mirrors, true)
end

-- Load the initial catalog in short intervals so first paint and input can proceed on large profiles.
--@param app table New application before the first tab has been shown.
--@return nil No return value.
--@effect Reads context headers cooperatively. A later explicit refresh supersedes the unfinished snapshot.
function M.initialize(app)
    local mirrors, began = {}, native.now_ms()
    local last = began
    -- Yield only between reads. Keep one small installation synchronous during startup.
    --@param count integer Number of conversation headers already inspected.
    --@return nil No return value.
    --@effect Gives the message pump an opportunity to dispatch input before the next group.
    local function slice(count)
        if ((native.now_ms() - began) & 0xffffffff) >= 8 then coroutine.yield(count) end
    end
    -- Produce the initial sorted headers without modifying controls during a partial scan.
    --@param none Captures the application's data root and a private directory table.
    --@return table Complete catalog.
    --@effect Reads XML headers and folder registrations.
    local function scan()
        return sessions.list(app.settings.data_dir, nil, mirrors, slice)
    end
    local job = coroutine.create(scan)
    app.indexing = job
    -- Resume only the current request. A new save or removal may already have refreshed the catalog.
    --@param none Captures this job, application and folder map.
    --@return nil No return value.
    --@effect Publishes the final result once and schedules checks for an already active backup queue.
    --@error Propagates a catalog parser error to the application's protected event boundary.
    local function advance()
        sched.off("catalog", app.root)
        if app.quitting or app.indexing ~= job then return end
        began = native.now_ms()
        local ok, result = coroutine.resume(job)
        if not ok then app.indexing = nil error(result) end
        if coroutine.status(job) == "dead" then
            app.indexing = nil
            publish(app, result, mirrors, true)
            if app.settings.backup and app.backups then backup.request(app, result, false) end
        else
            app.scanned = result
            if not app.catalog then publish(app, {}, {}, true) end
            if ((began - last) & 0xffffffff) >= 120 then
                last = began
                local current = app.tabs.active and app.tabs.active.chat
                if current and current.window.welcome then
                    native.ui_text(current.window.greeting, t("scanning_sessions", result))
                end
            end
            sched.on("catalog", app.root, advance)
            native.ui_catalog_idle(app.root)
        end
    end
    advance()
end

-- Refresh after a disk mutation or an explicit visit, retaining tree expansion when headers are unchanged.
--@param app table Outer application.
--@param cached boolean|nil Reuse the current snapshot for display-only changes.
--@return nil No return value.
--@effect Retires older disk scans before writing to the shared navigation state.
function M.refresh(app, cached)
    if app.catalog and not media.attached(app.settings.data_dir) then return M.paint(app) end
    if cached then return publish(app, app.catalog, app.mirrors, false) end
    app.indexing = nil
    local mirrors = {}
    local list = sessions.list(app.settings.data_dir, nil, mirrors)
    local same = app.catalog and #app.catalog == #list
    if same then
        for i, item in ipairs(list) do if app.catalog[i] ~= item then same = false break end end
    end
    if same then
        for key, path in pairs(mirrors) do if app.mirrors[key] ~= path then same = false break end end
        for key in pairs(app.mirrors) do if not mirrors[key] then same = false break end end
    end
    if same then M.paint(app) else publish(app, list, mirrors, true) end
end

-- Merge one committed generation without reopening every conversation directory at each tool boundary.
--@param app table Owning application with a sorted disk snapshot.
--@param session table Generation just written by this conversation.
--@return nil No return value.
--@effect Updates the visible catalog and tree. An unfinished scan or missing target falls back to a rescan.
function M.committed(app, session)
    if app.indexing or not app.catalog or not session.hash or not session.generation then return M.refresh(app) end
    local path = sessions.path(app.settings.data_dir, session.id)
    local info = path and native.fs_stat(path)
    if not info or info.reparse or info.dir then return M.refresh(app) end
    local row = { id = session.id, hash = session.hash, stable = true, workspace = session.workspace,
        identity = native.fs_identity(path), generation = session.generation, revision = session.revision,
        size = info.size, stamp = info.stamp, title = session.title, state = session.state,
        created = session.created, updated = session.updated, elapsed = session.elapsed, finished = session.finished }
    local next_list, inserted = {}, false
    for _, item in ipairs(app.catalog) do
        if item.id ~= row.id then
            if not inserted and sessions.newer(row, item) then
                next_list[#next_list + 1], inserted = row, true
            end
            next_list[#next_list + 1] = item
        end
    end
    if not inserted then next_list[#next_list + 1] = row end
    app.mirrors[session.workspace:lower()] = session.workspace
    publish(app, next_list, app.mirrors, true)
end

-- Update one mark by stable Context path hash without rewriting the original XML.
--@param app table Shared application.
--@param item table Selected summary or conversation with an id.
--@param remove boolean|nil Remove only when called after deletion.
--@return nil No return value.
--@effect Commits the mark and updates both groups, preserving the prior state on conflict. Removal also
-- forgets that a deleted conversation was archived.
function M.mark(app, item, remove)
    if item.transient then return end
    local hash = item.hash or sessions.hash(item.id)
    if remove then
        for _, remaining in ipairs(sessions.list(app.settings.data_dir)) do
            if remaining.hash == hash then return end
        end
    end
    local marks, first = {}, 1
    for key, rank in pairs(app.settings.marked) do
        marks[key] = tonumber(rank) or 1
        first = math.min(first, marks[key])
    end
    local archived
    if remove and app.settings.archived[hash] then
        archived = {}
        for key, rank in pairs(app.settings.archived) do if key ~= hash then archived[key] = rank end end
    end
    if marks[hash] then marks[hash] = nil
    elseif not remove then marks[hash] = first - 1
    elseif not archived then return end
    local ok, err = config.change(app.settings, { marked = marks, archived = archived })
    if not ok then kit.failed(app.root, t("marked"), err) return end
    if not remove or not archived then log.write(app.settings, marks[hash] and "marked" or "unmarked", item) end
    M.refresh(app, not remove)
end

-- Move one conversation between the everyday lists and the archive. Its XML, mark and backups stay as they are.
--@param app table Shared application.
--@param item table Selected summary or conversation with an id.
--@param state boolean True to archive, false to restore.
--@return boolean True when the settings hold the requested state.
--@effect Commits the change and updates all lists, preserving the prior state on conflict.
function M.archive(app, item, state)
    if item.transient then return false end
    local hash = item.hash or sessions.hash(item.id)
    if (app.settings.archived[hash] ~= nil) == state then return true end
    local archived, first = {}, 1
    for key, rank in pairs(app.settings.archived) do
        archived[key] = rank
        first = math.min(first, rank)
    end
    archived[hash] = state and first - 1 or nil
    local ok, err = config.change(app.settings, { archived = archived })
    if not ok then kit.failed(app.root, t("archive"), err) return false end
    log.write(app.settings, state and "archived" or "unarchived", item)
    -- A new list object makes every open tree rebuild its folders without rereading the files.
    if app.catalog then publish(app, table.move(app.catalog, 1, #app.catalog, 1, {}), app.mirrors, true) end
    return true
end

-- Reorder only visible bookmarks, keeping filtered-out and temporarily unavailable items in their slots.
--@param app table Current application and editable settings.
--@param visible table Exact ordered set in the list where the drag originated.
--@param from integer One-based source position.
--@param to integer One-based drop position.
--@return boolean Whether a changed ordering was committed.
--@effect Saves through the ordinary settings revision check and synchronizes visible bookmark lists.
function M.move_mark(app, visible, from, to)
    if from == to or not visible[from] or not visible[to] then return false end
    local marks, ordered, ranks = {}, {}, {}
    for key, rank in pairs(app.settings.marked) do marks[key] = rank end
    -- Restored generations with one conversation ID share one rank. Translate
    -- both hit rows to group positions before moving any rank.
    local positions = {}
    for _, item in ipairs(visible) do
        local rank = marks[item.hash]
        if not positions[item.hash] then
            if not rank or #ranks > 0 and rank <= ranks[#ranks] then return false end
            ordered[#ordered + 1], ranks[#ranks + 1] = item.hash, rank
            positions[item.hash] = #ordered
        end
    end
    local source, target = positions[visible[from].hash], positions[visible[to].hash]
    if source == target then return false end
    table.insert(ordered, target, table.remove(ordered, source))
    for i, hash in ipairs(ordered) do marks[hash] = ranks[i] end
    local ok, err = config.change(app.settings, { marked = marks })
    if not ok then kit.failed(app.root, t("marked"), err) return false end
    M.refresh(app, true)
    return true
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
    if item.detached then app.relocate(item.workspace, item.id) return end
    if item.transient then
        local choice = native.ui_popup(event.id, { t("open"), "", t("delete") }, event.data ~= "key")
        if choice == 1 then app.open(item.id) elseif choice == 3 then app.remove(item) end
        return
    end
    local archived = app.settings.archived[item.hash] ~= nil
    local labels = { t("open"), t(app.settings.marked[item.hash] and "unmark" or "mark"),
        t(archived and "unarchive" or "archive"), "",
        t("show_xml"), t("locate_xml"), t("visit_folder"), "", t("copy_title"), t("copy"),
        t("copy_path"), t("copy_folder"), t("copy_ref"), "", t("delete"), "",
        t(app.backups and "backup_now" or "storage"), t("rename_chat") .. "..." }
    local choice = native.ui_popup(event.id, labels, event.data ~= "key")
    if choice == 1 then app.open(item.id)
    elseif choice == 2 then M.mark(app, item)
    elseif choice == 3 then app.archive(item, not archived)
    elseif choice == 5 or choice == 6 or choice == 11 then
        local path, err = sessions.path(app.settings.data_dir, item.id)
        external(app, path, choice == 5 and "edit" or choice == 6 and "locate" or "copy", err)
    elseif choice == 7 then app.visit(item.workspace)
    elseif choice == 9 then external(app, item.title, "copy")
    elseif choice == 10 then app.copy_reply(item)
    elseif choice == 12 then external(app, item.workspace, "copy")
    elseif choice == 13 then external(app, item.hash, "copy")
    elseif choice == 15 then app.remove(item)
    elseif choice == 17 then
        if app.backups then backup.request(app, { item }, true) else app.storage() end
    elseif choice == 18 then app.rename(item)
    end
end

-- Show a directory menu without touching the selected drive until the user chooses an action.
--@param app table Outer application.
--@param path string|nil Folder corresponding to the tree node or recent workspace.
--@param event table Native context request.
--@param registered boolean|nil Show removal only for a registered Context workspace.
--@return nil No return value.
--@effect Offers a dedicated browser, Windows Explorer and a clipboard operation.
function M.folder_context(app, path, event, registered)
    if not path then return end
    if not util.is_absolute(path) then app.relocate(path) return end
    -- A new chat in this folder is the most frequent action, so it comes first.
    local labels = { t("new"), "", t("visit_folder"), t("show_folder"), t("copy_folder") }
    if registered and app.mirrors[path:lower()] then
        labels[6], labels[7], labels[8], labels[9] = "", t("workspace_new"), t("relocate"), t("workspace_delete")
    end
    local choice = native.ui_popup(event.id, labels, event.data ~= "key")
    if choice == 1 then app.new_folder(path)
    elseif choice == 3 then app.visit(path)
    elseif choice == 4 then external(app, path, "folder")
    elseif choice == 5 then external(app, path, "copy")
    elseif choice == 7 then app.add_workspace()
    elseif choice == 8 then app.relocate(path)
    elseif choice == 9 then app.remove_workspace(path) end
end

-- Find the conversation that a row showed when it was clicked. A message that arrives, or the first words of a draft, can
-- sort the rows anew before the program handles the click.
--@param app table Outer application.
--@param event table Event of a list of conversations.
--@return table|nil Conversation as the catalog has it now, or as it was shown if it has left the catalog.
function M.clicked(app, event)
    local item = kit.record(event)
    if not item then return nil end
    for _, row in ipairs(app.combined) do
        if row.id == item.id then return row end
    end
    return item
end

-- Find a task that stopped halfway and is the last thing that was worked on. An older one was left on purpose.
--@param app table Outer application with its combined list.
--@return string|nil Short title, or nil when the newest conversation came to an end or is open in a tab.
local function unfinished(app)
    local newest
    for _, item in ipairs(app.combined) do
        if not item.transient and (not newest or item.updated > newest.updated) then newest = item end
    end
    if not newest or newest.state ~= "paused" or M.activity(app, newest) ~= "paused" then return nil end
    for _, tab in ipairs(app.tabs.items) do
        if tab.chat and not tab.chat.closed and tab.chat.session.id == newest.id then return nil end
    end
    local title = (newest.title ~= "" and newest.title or t("untitled")):gsub("%c", " ")
    local short, cut = util.truncate(title, 60)
    return cut and short .. "…" or short
end

-- Populate the two start-page lists, retaining empty states as ordinary labels.
--@param app table Outer application.
--@param view table Welcome view.
--@return nil No return value.
--@effect Updates only the in-memory list controls.
function M.fill(app, view)
    if view.welcome and (app.indexing or view.indexing) then
        view.indexing = app.indexing ~= nil
        native.ui_text(view.greeting, view.indexing and t("scanning_sessions", app.scanned or 0)
            or t(view.needs_setup and "welcome_setup" or "welcome_title"))
        motion.set(view, view.indexing and "searching" or "welcome")
    end
    local count = math.max(#app.rows, #app.paths)
    local resize = view.recent_count ~= count or view.has_chats ~= (#app.rows > 0) or view.has_folders ~= (#app.paths > 0)
    view.recent_count = count
    view.has_chats, view.has_folders = #app.rows > 0, #app.paths > 0
    if view.welcome then
        local title = unfinished(app)
        if view.unfinished ~= title then
            view.unfinished = title
            require("yaca.ui.window").introduce(view)
        end
    end
    native.ui_text(view.recent_none, t(app.indexing and "loading_chats" or "no_sessions"))
    native.ui_text(view.folder_none, t(app.indexing and "loading_folder" or "no_folders"))
    kit.items(view.recent_list, app.rows, 0, app.colors, app.combined)
    kit.items(view.folder_list, app.paths, 0, nil, app.places)
    if resize and view.reflow then view.reflow() end
end

-- Start one asynchronous folder query, detaching listeners before reporting a timeout.
--@param path string Absolute path selected by the user.
--@param callback function Receives entries, a localized notice and an optional Windows error number.
--@param create boolean|nil Create the requested final component after explicit confirmation.
--@param limit integer|nil Milliseconds before a folder counts as unavailable, 12 seconds by default.
--@return function Cancellation callback, safe after completion.
--@effect Performs the filesystem call on a native thread and frees the listener on all exits. Starts the question whether
-- the server answers, so that later calls know the outcome.
function M.scan(path, callback, create, limit)
    native.fs_answers(path, 0)
    local id, err = native.fs_scan(path, create)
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
    timer = sched.after(limit or 12000, function()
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
        if event.type == "error" then callback(nil, t("folder_error", event.number), event.number) return end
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
                if util.is_absolute(folder) and not seen[key] then seen[key] = add(0, folder, folder) end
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
        if node.entries then report(node.path, node.entries, node.note, true) return end
        report(node.path, nil, t("loading_folder"), true)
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
--@param pick function|nil Destination handler. A false result leaves the picker available for another choice.
--@param title string|nil Override for workspace relocation.
--@return nil No return value.
--@effect Starts asynchronous navigation and creates a chat only after the user chooses a directory.
function M.open(tab, app, initial, pick, title)
    if not pick then
        require("yaca.ui.workspace").show(tab, app, initial, M.scan)
        return
    end
    local form = kit.form(tab, { text = title or t(pick and "backup_folder" or "workspace_new"), resize = true })
    local address = kit.create("edit", form)
    local go = kit.create("button", form, { text = t("go") })
    local parent = kit.create("button", form, { text = t("up_folder") })
    local status = kit.create("label", form, { muted = true, end_ellipsis = true })
    local contents = kit.create("list", form, { row_height = 25 })
    local tree_label = kit.create("label", form, { text = "   " .. t("folders"), rail = true, strong = true })
    local files_label = kit.create("label", form, { text = "   " .. t("folder_items"), rail = true, strong = true })
    local choose = kit.create("button", form, { text = t("use_folder"), primary = true })
    local selected
    -- Bind the result to the selected folder and display its immediate children only.
    --@param path string Requested path.
    --@param rows table|nil Entries, nil while loading or on failure.
    --@param note string|nil Status or diagnostic.
    --@param began boolean|nil True for the explicit selection rather than a later worker result.
    --@return nil No return value.
    --@effect Updates the page without switching documents.
    local function report(path, rows, note, began)
        selected = rows and path or nil
        if began then native.ui_text(address, path) end
        local names, symbols, shown = {}, {}, {}
        for i, row in ipairs(rows or {}) do
            names[i], symbols[i], shown[i] = row.name, row.dir and 1 or 2, { row = row, folder = path }
        end
        kit.items(contents, names, 0, symbols, shown)
        native.ui_enable(choose, rows ~= nil and native.ui_text(address) == path)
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
        local shown = kit.record(event)
        if not shown or not shown.row.dir then return end
        -- The node belongs to the tree only as long as this folder is the one on screen.
        if shown.row.node and shown.folder == selected then native.ui_tree(browser.id, "select", shown.row.node.handle)
        else browser.reset(util.join(shown.folder, shown.row.name)) end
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
            if pick(selected) == false then return end
            browser.close()
            kit.close_modal(form)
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

-- Shorten single-child directory chains in a narrow sidebar without merging unrelated names. The skipped folders stay in
-- the caption of the next row, so a folder never looks like a direct child of a distant ancestor.
--@param groups table Ordered workspace groups, each retaining its original absolute path.
--@param compact boolean|nil Keep only paths needed for branching, registration and identification.
--@return table Per-group lists of visible components with absolute keys and optional collapsed prefixes.
function M.tree_paths(groups, compact)
    local rows, present, children = {}, {}, {}
    for index, group in ipairs(groups) do
        local chain = M.ancestry(group.path)
        rows[index], present[group.path:lower()] = chain, true
        for i = 2, #chain do
            local parent, child = chain[i - 1].path:lower(), chain[i].path:lower()
            if children[parent] == nil then children[parent] = child
            elseif children[parent] ~= child then children[parent] = false end
        end
    end
    for index, chain in ipairs(rows) do
        local visible, skipped = {}, {}
        for i, part in ipairs(chain) do
            local key = part.path:lower()
            part.descendants = children[key] ~= nil
            if not compact or i == 1 or i == #chain or present[key] or children[key] == false
                or children[chain[i - 1].path:lower()] == false then
                -- Long chains keep the first folder and the last one. The tooltip has the full path.
                if #skipped > 2 then skipped = { skipped[1], "…" } end
                skipped[#skipped + 1] = part.label
                part.label, skipped = table.concat(skipped, "\\"), {}
                visible[#visible + 1] = part
            else skipped[#skipped + 1] = part.label end
        end
        rows[index] = visible
    end
    return rows
end

-- Describe a tree item using its cached identity rather than its compact display label.
--@param app table Live statuses, preferences and backup records.
--@param node table Directory or conversation node from the current generation.
--@return string Multiline tooltip with no message bodies, credentials or inferred paths.
function M.tree_hint(app, node)
    local item = node.item
    if not item then
        local group = node.group
        return node.path .. (group and "\n" .. t("workspace_count", #group.items)
            .. (group.archived and "  ·  " .. t("archived_count", group.archived) or "") or "")
    end
    local state = timed_status(app, item, M.activity(app, item))
    if item.transient then return item.title .. "\n" .. state .. "\n" .. item.workspace end
    local mark = app.settings.marked[item.hash] and "  ·  " .. t("marked") or ""
    return table.concat({ item.title ~= "" and item.title:gsub("%c", " ") or t("untitled"),
        state .. mark .. "  ·  " .. t("backup_" .. backup.status(app, item)),
        appearance.stamp(app.settings, item.updated, false) .. "  ·  " .. util.format_size(item.size),
        item.workspace, "ID  " .. item.hash }, "\n")
end

-- Show Context roots and their XML conversations. This tree never enumerates a real drive.
--@param parent integer Container for the native tree.
--@param app table Application catalog.
--@param selected function Receives a workspace and optional matching conversation on selection.
--@param compact boolean|nil Fold unregistered single-child ancestors only in the navigation rail.
--@return table Context tree controller.
--@effect Rebuilds registered roots only on catalog changes and adds conversation children lazily.
local function context_tree(parent, app, selected, compact)
    local browser = { id = kit.create("tree", parent, { workspace_tree = true, tip = "" }), nodes = {}, serial = 0 }
    local id = browser.id
    -- Insert a folder or conversation with an application-local key for late native notifications.
    --@param owner integer Parent item handle.
    --@param path string Registered workspace.
    --@param label string Display caption.
    --@param item table|nil Catalog entry for child leaves.
    --@param children boolean True for a nonempty workspace.
    --@param chats boolean|nil Only a folder with its own chats receives the fixed membership dot.
    --@return table Native and logical node information.
    --@effect Inserts one tree item and records the current catalog identity.
    local function add(owner, path, label, item, children, chats)
        browser.serial = browser.serial + 1
        local node = { path = path, item = item, handle = native.ui_tree(id, "add", owner,
            util.truncate(item and label or label:gsub("%c", " "), 420), browser.serial, children,
            item and 2 or path:match("^%a:\\$") and 0 or chats and 3 or 1) }
        browser.nodes[browser.serial] = node
        return node
    end
    -- Release the current generation when the section is destroyed.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Invalidates pending expand notifications.
    function browser.close()
        browser.hover = nil
        native.ui_tip(id, "")
        browser.nodes, browser.current, browser.generation = {}, nil, nil
        browser.pending, browser.workspace, browser.live = nil, nil, {}
        browser.breathing, browser.active_paths = nil, nil
    end
    -- Follow the foreground chat without moving keyboard focus away from its input.
    --@param key string|nil Context address or nil outside a chat.
    --@param workspace string|nil Current full working directory.
    --@return nil No return value.
    --@effect Expands the registered branch. A late batch selects its matching chat on insertion.
    function browser.locate(key, workspace)
        if browser.pending == key and browser.workspace == workspace then return end
        browser.pending, browser.workspace = key, workspace
        local node = workspace and browser.by_path[workspace:lower()]
        if not node then return end
        local leaf = browser.by_id[key]
        if key and not leaf then native.ui_tree(id, "expand", node.handle) end
        native.ui_tree(id, "select", (leaf or node).handle)
    end
    -- Resolve the same state used by the recent list without deriving it from translated text.
    --@param item table Catalog entry or the live chat's id and workspace.
    --@return integer Priority shared by the caption and icon. Activity takes precedence on common ancestors.
    local function tone(item)
        local state = M.activity(app, item)
        if state == "running" then return 3 end
        if state == "review" or state == "wait" then return 2 end
        if state == "error" or state == "unreadable" then return 1 end
        return 0
    end
    -- Decorate each conversation leaf using the same state as its list row.
    --@param item table Current catalog header.
    --@return string Concise caption.
    --@return string Stable activity key for incremental refreshes.
    local function caption(item)
        local state = timed_status(app, item, M.activity(app, item))
        local title = item.title ~= "" and item.title or t("untitled")
        return util.truncate(title:gsub("%c", " "), 330) .. "\t" .. state, state
    end
    -- Change only rows whose semantic status changed. Elapsed seconds do not reset the pulse.
    --@param node table One live native row.
    --@param value integer Idle, failure, approval or running.
    --@return nil No return value.
    --@effect Recolors a row without rebuilding the tree or changing its scroll position.
    local function recolor(node, value)
        if (node.tone or 0) ~= value then
            native.ui_tree(id, "tone", node.handle, value)
            node.tone = value
        end
    end
    -- Visit open conversations and their actual displayed ancestors, including collapsed paths.
    --@param none Captures this tree and the application's current tabs.
    --@return nil No return value.
    --@effect Refreshes labels, propagates color and enrolls only running rows in one timer.
    function browser.activity()
        local live, changed = {}, browser.live or {}
        local paths, handles = {}, {}
        for _, tab in ipairs(app.tabs.items) do
            local chat = tab.chat
            if chat and not chat.closed then
                local key = chat.session.id
                live[key], changed[key] = true, true
                local value = tone(chat.session)
                local parent = browser.by_path[chat.session.workspace:lower()]
                while value > 0 and parent and (paths[parent] or 0) < value do
                    paths[parent] = value
                    parent = parent.parent
                end
            end
        end
        for key in pairs(changed) do
            local node = browser.by_id[key]
            if node then
                local label, state = caption(node.item)
                if state ~= node.state then
                    native.ui_tree(id, "label", node.handle, label)
                    node.state = state
                end
                recolor(node, tone(node.item))
                if node.tone == 3 then handles[#handles + 1] = node.handle end
            end
        end
        for node in pairs(browser.active_paths or {}) do
            if not paths[node] then recolor(node, 0) end
        end
        for node, value in pairs(paths) do
            recolor(node, value)
            if value == 3 then handles[#handles + 1] = node.handle end
        end
        browser.live, browser.active_paths = live, paths
        if browser.hover then native.ui_tip(id, M.tree_hint(app, browser.hover)) end
        table.sort(handles)
        local key = table.concat(handles, ",")
        if key ~= browser.breathing then
            browser.breathing = key
            native.ui_tree(id, "live", handles)
        end
    end
    -- Refresh roots after registration, deletion or a completed conversation.
    --@param path string|nil Optional target for explicit navigation.
    --@return nil No return value.
    --@effect Keeps the last selected workspace when possible, preserving expanded groups.
    function browser.roots(path)
        local wanted = path or (browser.current and browser.current.path)
        if browser.generation ~= app.catalog then
            browser.close()
            native.ui_tree(id, "clear")
            browser.generation, browser.by_path, browser.by_id = app.catalog, {}, {}
            local branches = {}
            for _, group in ipairs(app.groups) do branches[group.path:lower()] = group end
            local paths = M.tree_paths(app.groups, compact)
            for index, group in ipairs(app.groups) do
                local owner, previous = 0, nil
                for _, part in ipairs(paths[index]) do
                    local key = part.path:lower()
                    local node = browser.by_path[key]
                    if not node then
                        local registered = branches[key]
                        local chats = registered ~= nil and #registered.items > 0
                        node = add(owner, part.path, part.label, nil, part.descendants or chats, chats)
                        node.group, node.parent = registered, previous
                        browser.by_path[key] = node
                    end
                    if previous then native.ui_tree(id, "expand", previous.handle) end
                    previous, owner = node, node.handle
                end
                if previous and browser.expanded and browser.expanded[group.path] then native.ui_tree(id, "expand", previous.handle) end
            end
        end
        local node = wanted and browser.by_path[wanted:lower()]
        if node and (path or not browser.current) then
            browser.current = node
            native.ui_tree(id, "select", node.handle)
            selected(node.path)
        end
        browser.activity()
    end
    browser.reset = browser.roots
    -- Resolve hover details from the catalog in memory. Never open the XML or touch a remote drive.
    --@param event table Serial of the hovered node, zero for an empty area or a dismissed tip.
    --@return nil No return value.
    --@effect Shows the complete path, count or chat state without changing the current selection.
    kit.on(id, "hover", function(event)
        local node = browser.nodes[event.number]
        browser.hover = node
        native.ui_tip(id, node and M.tree_hint(app, node) or "")
        -- Folder and drive rows offer a plus that starts a new chat there.
        native.ui_tree(id, "action", node and not node.item and event.number or 0)
    end)
    -- Start a new chat in the folder whose plus was clicked.
    --@param event table Serial of the row in number.
    --@return nil No return value.
    --@effect Opens a new chat tab in that folder.
    kit.on(id, "add_chat", function(event)
        local node = browser.nodes[event.number]
        if node and not node.item and node.path then app.new_folder(node.path) end
    end)
    -- Insert just the conversations belonging directly to the requested root.
    --@param event table Expansion notification.
    --@return nil No return value.
    --@effect Batches large branches without reading any XML bodies.
    kit.on(id, "expand", function(event)
        local node = browser.nodes[event.number]
        if not node or not node.group or node.loaded then return end
        node.loaded = true
        browser.expanded = browser.expanded or {}
        browser.expanded[node.path] = true
        local i = 1
        -- Append a bounded batch, abandoning it if the catalog or page has changed.
        --@param none Captures the current root and position.
        --@return nil No return value.
        --@effect Yields after eighty child nodes.
        local function batch()
            if browser.nodes[event.number] ~= node then return end
            local items = node.group.items
            for _ = 1, 80 do
                local item = items[i]
                if not item then break end
                local label, state = caption(item)
                local leaf = add(node.handle, node.path, label, item, false)
                leaf.state = state
                browser.by_id[item.id] = leaf
                recolor(leaf, tone(item))
                if browser.pending == item.id then native.ui_tree(id, "select", leaf.handle) end
                i = i + 1
            end
            browser.activity()
            if items[i] then sched.after(16, batch) end
        end
        batch()
        native.ui_tree(id, "expand", node.handle)
    end)
    -- Route a native selection to this tree's status or detail list.
    --@param event table Selection notification.
    --@return nil No return value.
    --@effect Remembers only live node identities.
    kit.on(id, "select", function(event)
        local node = browser.nodes[event.number]
        if not node then return end
        browser.current = node
        selected(node.path, node.item)
    end)
    -- Open a chat or the workspace page for the selected node.
    --@param event table Tree activation.
    --@return nil No return value.
    --@effect Reuses open views.
    kit.on(id, "activate", function(event)
        local node = browser.current
        if not node then return end
        if node.item then app.open(node.item.id) elseif node.group then app.visit(node.path) end
    end)
    -- Apply commands to the exact node under the pointer.
    --@param event table Right-click or keyboard menu request.
    --@return nil No return value.
    --@effect Opens the appropriate conversation or workspace menu.
    kit.on(id, "context", function(event)
        local node = browser.nodes[event.number]
        if node and node.item then M.context(app, node.item, event)
        elseif node then M.folder_context(app, node.path, event, node.group ~= nil) end
    end)
    browser.roots()
    return browser
end

-- Open the saved workspace catalog. Only Add workspace opens the physical drive picker.
--@param tab table Workspace document.
--@param app table Shared application.
--@param initial string|nil Preferred registered workspace.
--@return nil No return value.
--@effect Presents the private mirror and its chats, with guarded removal and explicit selection.
function M.workspaces(tab, app, initial)
    local form = kit.form(tab, { text = t("folders"), resize = true, min_width = 490, min_height = 325 })
    local title = kit.create("label", form, { text = t("folders"), heading = true })
    local add = kit.create("button", form, { text = t("workspace_new"), symbol = "plus", primary = true })
    local remove = kit.create("button", form, { text = t("workspace_delete"), danger = true })
    local relocate = kit.create("button", form, { text = t("relocate") })
    local folder = kit.create("label", form, { muted = true, ellipsis = true })
    local chats = kit.create("list", form, { history = true })
    local empty = kit.create("label", form, { muted = true, center = true })
    local use = kit.create("button", form, { text = t("workspace_use"), primary = true })
    local open = kit.create("button", form, { text = t("open") })
    local path, items
    -- Bind the right pane to exactly one registered directory.
    --@param workspace string|nil Current source directory.
    --@param item table|nil Optional desired conversation.
    --@return nil No return value.
    --@effect Updates the folder caption, activity list and available actions.
    local function select(workspace, item)
        local group = workspace and app.registered[workspace:lower()]
        path, items = group and group.path, group and group.items or {}
        native.ui_text(folder, workspace and workspace .. (group and group.archived
            and "    " .. t("archived_count", group.archived) or "") or t("workspace_subtitle"))
        local labels, signals, index = {}, {}, 1
        for i, row in ipairs(items) do
            labels[i], signals[i] = M.row(app, row, false)
            if item and row.id == item.id then index = i end
        end
        kit.items(chats, labels, index, signals, items)
        native.ui_text(empty, t(path and "workspace_none" or "workspace_empty"))
        native.ui_show(empty, #items == 0)
        native.ui_show(chats, #items > 0)
        native.ui_enable(open, #items > 0)
        local persisted = path ~= nil and app.mirrors[path:lower()] ~= nil
        native.ui_enable(remove, persisted and util.is_absolute(path))
        native.ui_enable(relocate, persisted)
        native.ui_enable(use, path ~= nil and util.is_absolute(path))
    end
    local browser = context_tree(form, app, select)
    tab.browser = browser
    -- Keep the selected root and visible rows synchronized with external mutations.
    --@param event table|nil Optional view activation.
    --@return nil No return value.
    --@effect Clears a removed workspace or selects the first available one.
    local function refresh(event)
        local current = path and app.registered[path:lower()] and path or initial
        local group = current and app.registered[current:lower()] or app.groups[1]
        browser.roots(group and group.path)
        local row = items and items[native.ui_index(chats)]
        select(group and group.path, row)
    end
    tab.redraw = refresh
    kit.on(form, "reload", refresh)
    -- Open the registered conversation without changing its original workspace.
    --@param event table Click or activation.
    --@return nil No return value.
    --@effect Opens or activates the selected conversation.
    local function visit(event)
        local item = M.clicked(app, event) or items[native.ui_index(chats)]
        if item then app.open(item.id) end
    end
    kit.on(open, "click", visit)
    kit.on(chats, "activate", visit)
    kit.on(form, "ok", visit)
    -- Dispatch the row's context menu to the shared history controller.
    --@param event table Context request.
    --@return nil No return value.
    --@effect Acts only on the selected XML.
    kit.on(chats, "context", function(event) M.context(app, M.clicked(app, event), event) end)
    -- Mark the pointed row without changing the current workspace or conversation.
    --@param event table One-based hit-tested row.
    --@return nil No return value.
    --@effect Toggles a saved mark if this workspace still owns the row.
    kit.on(chats, "bookmark", function(event)
        local item = M.clicked(app, event)
        if item then M.mark(app, item) end
    end)
    -- Start physical folder navigation only on explicit request.
    --@param event table Add button click.
    --@return nil No return value.
    --@effect Opens the directory picker.
    kit.on(add, "click", function(event) app.add_workspace(tab.launcher) end)
    -- Adopt the selected registered folder after a background availability check.
    --@param event table Use button click.
    --@return nil No return value.
    --@effect Changes the launching draft or starts another one.
    kit.on(use, "click", function(event) if path then app.use_workspace(path, tab) end end)
    -- Ask before deleting all conversations in this workspace.
    --@param event table Delete button click.
    --@return nil No return value.
    --@effect Invokes the shared removal guard.
    kit.on(remove, "click", function(event) if path then app.remove_workspace(path) end end)
    -- Rebind a moved project only after selecting its new folder.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Opens the relocation browser for this exact registered root.
    kit.on(relocate, "click", function(event) if path then app.relocate(path) end end)
    -- Detach late tree insertions before destruction.
    --@param event table Confirmed tab close.
    --@return nil No return value.
    --@effect Retires the private catalog viewport.
    kit.on(form, "close", function(event) browser.close() kit.close_modal(form) end)
    -- Fit tree and conversation rows above the action area.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Resizes the list while keeping all commands reachable.
    kit.reflow(form, function(w, h)
        local left = math.max(162, math.min(330, w // 3))
        -- Each command keeps the width its caption needs; on a narrow page they move below the title.
        local widths = { 176, 120, 156 }
        local total = widths[1] + widths[2] + widths[3] + 12
        local wrap = w - 32 - total < 170
        local x, top = wrap and 16 or w - 16 - total, wrap and 50 or 12
        local shift = wrap and 40 or 0
        kit.place(title, 16, 13, wrap and w - 32 or w - total - 44, 32)
        kit.place(add, x, top, widths[1], 31)
        kit.place(relocate, x + widths[1] + 6, top, widths[2], 31)
        kit.place(remove, x + widths[1] + widths[2] + 12, top, widths[3], 31)
        kit.place(folder, 16, 54 + shift, w - 32, 25)
        kit.place(browser.id, 12, 86 + shift, left - 14, h - 148 - shift)
        kit.place(chats, left + 9, 86 + shift, w - left - 23, h - 148 - shift)
        kit.place(empty, left + 10, h // 2, w - left - 26, 38)
        kit.place(open, w - 284, h - 47, 105, 32)
        kit.place(use, w - 170, h - 47, 154, 32)
    end)
    refresh()
    kit.show_modal(form, tab)
    native.ui_focus(path and browser.id or add)
end

-- Calculate the stack without wasting space on unused rows in the recent list.
--@param height integer Logical height below the strip.
--@param count integer Number of available recent chats.
--@param preference integer Requested height in logical pixels, or zero for automatic.
--@return integer Height reserved for recent rows below their heading.
function M.recent_height(height, count, preference)
    if count == 0 then return 38 end
    local natural = math.min(count * 64, math.max(64, (height * 2 // 5) // 64 * 64))
    return math.min(count * 64, math.max(64, math.min(height - 182, preference > 0 and preference or natural)))
end

-- Fit the combined chat list and workspace tree below two permanent headers and a divider.
--@param settings table Saved split height and collapsed section mask.
--@param height integer Logical height available beneath the tab strip.
--@param count integer Number of distinct visible conversations before clipping.
--@return table Content heights for chats and the tree. Old profiles keep chats visible if either old section was open.
function M.stack(settings, height, count)
    local room, mask = math.max(0, height - 67), settings.collapsed
    local tree = mask & 4 == 0
    local reserved = tree and math.min(140, room // 3) or 0
    local chats = mask & 3 == 3 and 0 or count == 0 and 32 or
        (tree and M.recent_height(height, count, settings.nav_rows) or count * 64)
    chats = math.min(chats, room - reserved)
    return { chats, tree and room - chats or 0 }
end

-- Build a single explorer with a shared marked/recent list and an independent workspace tree.
--@param app table Shared application frame.
--@param menu table Shell command ids.
--@return table Native handles, tree controller and resize callback.
--@effect Installs fold, resize, context menu and document activation handlers.
function M.dock(app, menu)
    local panel = { page = kit.create("page", app.root, { text = t("navigation") }) }
    local settings, sections = app.settings, {}
    -- Sample a fold on the shared native clock without rewriting preferences on every frame.
    --@param event table Current fraction from zero to 256.
    --@return nil No return value.
    --@effect Repositions only the navigation panel's children and settles at the exact requested sizes.
    kit.on(panel.page, "fold", function(event)
        if app.quitting or not panel.before then return end
        panel.fraction = event.number
        if event.number >= 256 then panel.before = nil end
        native.ui_layout(panel.page, panel.layout, panel.width, panel.height, panel.top, panel.hidden)
    end)
    for i, label in ipairs({ "recent_chats", "tree_title" }) do
        local section = { bit = i == 1 and 3 or 4 }
        section.title = kit.create("button", panel.page, { text = t(label), section = true, flat = true })
        local tip = t(i == 1 and "history" or "folders")
        section.more = kit.create("button", panel.page, { tab = 3, text = tip, symbol = "browse" })
        native.ui_tip(section.more, tip)
        sections[i] = section
        -- Toggle just this group, preserving selection, loaded nodes and the other groups.
        --@param event table Click on a section heading.
        --@return nil No return value.
        --@effect Records the visibility mask and reflows the shared pane.
        kit.on(section.title, "click", function(event)
            panel.before, panel.fraction = panel.sizes, 0
            local mask = settings.collapsed
            settings.collapsed = mask & section.bit == section.bit and mask & ~section.bit or mask | section.bit
            if not native.ui_fold(panel.page) then panel.before = nil end
            app.reflow()
            app.save_nav()
        end)
        -- Open the full page independently from the section's folded state.
        --@param event table Detail action click.
        --@return nil No return value.
        --@effect Opens the selected catalog or workspace.
        kit.on(section.more, "click", function(event)
            if i == 2 then app.visit(panel.browser.current and panel.browser.current.path)
            else app.menu(menu.open) end
        end)
    end
    local create = kit.create("button", panel.page, { tab = 3, text = t("workspace_new"), symbol = "plus" })
    native.ui_tip(create, t("workspace_new"))
    -- Invoke the physical picker independently of the collapsed tree.
    --@param event table Click on the new-workspace plus.
    --@return nil No return value.
    --@effect Opens the dedicated folder picker.
    kit.on(create, "click", function(event) app.add_workspace() end)
    local split = kit.create("button", app.root, { text = t("resize_navigation"), symbol = "split", flat = true })
    local divider = kit.create("button", panel.page, { symbol = "divider", flat = true })
    local chats = sections[1]
    local list = kit.create("list", panel.page, { history = true, pinned = true, tip = t("tip_combined") })
    panel.list, chats.list = list, list
    chats.empty = kit.create("label", panel.page, { text = t(app.indexing and "loading_chats" or "no_sessions"), muted = true })
    -- Persist only moves within the marked prefix.
    --@param event table Packed source and destination rows.
    --@return nil No return value.
    --@effect Saves the new order without opening a conversation.
    kit.on(list, "reorder", function(event)
        M.move_mark(app, app.marked, event.number // 65536, event.number % 65536)
    end)
    -- Open a listed conversation, reusing an existing tab when possible.
    --@param event table Native selection or activation.
    --@return nil No return value.
    --@effect Opens what the row showed when it was clicked.
    local function open(event)
        local item = M.clicked(app, event)
        if item then app.open(item.id) end
    end
    kit.on(list, "select", open)
    kit.on(list, "activate", open)
    -- Keep a right-click attached to its original row.
    --@param event table Hit-tested context request.
    --@return nil No return value.
    --@effect Opens the conversation menu.
    kit.on(list, "context", function(event) M.context(app, M.clicked(app, event), event) end)
    -- Mark or unmark a row without stealing the active conversation.
    --@param event table Bookmark command with the visible one-based row number.
    --@return nil No return value.
    --@effect Updates the saved marked list and shared history order.
    kit.on(list, "bookmark", function(event)
        local item = M.clicked(app, event)
        if item then M.mark(app, item) end
    end)
    local status = kit.create("label", panel.page, { ellipsis = true, small = true, muted = true })
    local empty_tree = kit.create("button", panel.page, { text = t("workspace_new"), flat = true, symbol = "plus", left = true })
    -- Offer a first workspace directly when there is no catalog yet.
    --@param event table Empty state action.
    --@return nil No return value.
    --@effect Opens the same independent folder picker.
    kit.on(empty_tree, "click", function(event) app.add_workspace() end)
    -- Show the full path of the selected Context root below the tree.
    --@param path string Absolute workspace.
    --@param item table|nil Selected conversation, when present.
    --@return nil No return value.
    --@effect Displays the original Windows path without scanning it.
    local function report(path, item) native.ui_text(status, path) end
    local browser = context_tree(panel.page, app, report, true)
    panel.browser = browser
    -- Resize the navigation pane or the recent section.
    --@param event table Pointer position relative to its parent.
    --@return nil No return value.
    --@effect Commits the size once at drag end.
    local function drag(event)
        local field = event.id == split and "nav_width" or "nav_rows"
        local value = event.id == split and math.min(580, math.max(190, event.number))
            or math.min(1000, math.max(64, event.number - panel.start))
        if settings[field] == value then return end
        settings[field] = value
        app.reflow()
        app.save_nav()
    end
    for _, id in ipairs({ split, divider }) do
        kit.on(id, "drop", drag)
    end
    -- Position the folding groups and preserve the document's minimum usable width.
    --@param width integer Logical frame width.
    --@param height integer Available logical height.
    --@param top integer Tab strip height.
    --@param settings_page boolean Hide conversation navigation for the duration of a Settings visit.
    --@return integer Reserved width including the splitter.
    --@effect Resizes existing controls without recreating tree nodes or initiating I/O.
    function panel.layout(width, height, top, settings_page)
        panel.width, panel.height, panel.top, panel.hidden = width, height, top, settings_page
        local available = not settings_page and width >= 740
        local visible = available and settings.sidebar == true
        if panel.available ~= available then native.ui_menu_enable(app.root, menu.toggle, available) end
        if panel.visible ~= visible then native.ui_menu_check(app.root, menu.toggle, visible) end
        panel.available, panel.visible = available, visible
        native.ui_show(panel.page, visible)
        native.ui_show(split, visible)
        if not visible then return 0 end
        local w = math.min(settings.nav_width, width - 520)
        local sizes = M.stack(settings, height, #app.combined)
        if panel.before then
            for i = 1, 2 do
                sizes[i] = (panel.before[i] * (256 - panel.fraction) + sizes[i] * panel.fraction + 128) // 256
            end
        end
        panel.sizes = sizes
        kit.place(panel.page, 0, top, w, height)
        local y = 0
        for i, section in ipairs(sections) do
            local h = sizes[i]
            kit.place(section.title, 0, y, w - (i == 2 and 62 or 32), 30)
            if i == 2 then kit.place(create, w - 62, y, 30, 30) end
            native.ui_flag(section.title, settings.collapsed & section.bit == section.bit and 2 or 1)
            kit.place(section.more, w - 32, y, 32, 30)
            y = y + 31
            if i == 1 then
                local empty = #app.combined == 0
                if empty then native.ui_text(section.empty, t(app.indexing and "loading_chats" or "no_sessions")) end
                native.ui_show(section.list, h > 0 and not empty)
                native.ui_show(section.empty, h >= 25 and empty)
                if h > 0 then
                    kit.place(section.list, 0, y, w, h)
                    kit.place(section.empty, 13, y + 6, w - 18, 23)
                end
                panel.start = y
                native.ui_show(divider, h > 0 and not empty and settings.collapsed & 4 == 0)
                kit.place(divider, 0, y + h, w, 5)
                y = y + 5
            else
                native.ui_show(browser.id, h > 0 and #app.groups > 0)
                native.ui_show(empty_tree, h > 34 and #app.groups == 0)
                kit.place(empty_tree, 6, y + 6, w - 12, 30)
                native.ui_show(status, h > 60 and #app.groups > 0)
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
