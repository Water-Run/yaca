--[[
Author: WaterRun
Date: 2026-12-13
File: operations.lua
Description: Execute typed Yaca actions on live documents and settings without simulating user input, bypassing approvals or exporting credentials.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local config = require("yaca.config")
local catalog = require("yaca.providers.catalog")
local control = require("yaca.agent.control")
local sessions = require("yaca.sessions")
local commands = require("yaca.commands")
local tabs = require("yaca.ui.tabs")
local kit = require("yaca.ui.kit")
local window = require("yaca.ui.window")
local appearance = require("yaca.ui.appearance")
local navigation = require("yaca.ui.navigation")
local preferences = require("yaca.ui.preferences")
local t = require("yaca.i18n").t
local sshd = require("yaca.sshd")
local M = {}

-- Run one temporary SSH server action for the yaca tool.
--@param host table Application with the shared settings.
--@param value string status, check, start, stop, port=N or user=NAME.
--@return string Compact result, including the generated password after a start.
--@return boolean True when the action failed or was refused.
--@effect May save Port or User, or start or stop the listener.
local function ssh_server(host, value)
    local settings = host.settings
    if settings.sshd_model == false then return "The user has not allowed the model to control the SSH server.", true end
    -- Summarize the server without its password.
    --@param first string Leading line.
    --@return string Several key=value lines.
    local function describe(first)
        local state = sshd.status()
        local rows = { first, "running=" .. tostring(state.running),
            "port=" .. (state.running and state.port or settings.sshd_port or sshd.DEFAULT_PORT),
            "user=" .. ((settings.sshd_user or "") ~= "" and settings.sshd_user or sshd.default_user()) }
        if state.running then rows[#rows + 1] = "sessions=" .. state.sessions end
        rows[#rows + 1] = "addresses=" .. table.concat(sshd.addresses(), ",")
        rows[#rows + 1] = "fingerprint=" .. (sshd.fingerprint(settings) or "created on the first start")
        if state.last_error ~= "" then rows[#rows + 1] = "last_error=" .. state.last_error end
        return table.concat(rows, "\n")
    end
    local state = sshd.status()
    if value == "status" then return describe("SSH server"), false end
    if value == "check" then
        if not state.running then return "The server is not running.", true end
        local banner, reason = sshd.check(state.port)
        if not banner then return "No answer on this computer: " .. tostring(reason), true end
        return "Answers on 127.0.0.1:" .. state.port .. " with " .. banner ..
            ". Other computers also need the Windows Firewall rule, which the user can add on the Remote connections page.", false
    end
    if value == "stop" then
        if state.running then sshd.stop() end
        return describe("Stopped."), false
    end
    if value == "start" then
        if state.running then return describe("Already running."), false end
        local port = settings.sshd_port or sshd.DEFAULT_PORT
        local user = (settings.sshd_user or "") ~= "" and settings.sshd_user or sshd.default_user()
        local password = sshd.password ~= "" and sshd.password or sshd.generate()
        local ok, err = sshd.start(settings, port, user, password)
        if not ok then return "Cannot start: " .. tostring(err), true end
        return describe("Started. password=" .. password .. " (valid until yaca exits; give it only to the user)"), false
    end
    if state.running then return "Stop the server before changing its port or user.", true end
    local port, user = tonumber(value:match("^port=(%d+)$")), value:match("^user=(.+)$")
    local ok, err = config.change(settings, port and { sshd_port = port } or { sshd_user = user })
    if not ok then return tostring(err), true end
    return describe("Saved."), false
end

-- Resolve positions to live objects without reading credentials, editable text or conversation bodies.
--@param host table Application holding the current tab order and public lists.
--@param action string Approved application verb.
--@param value string Application argument, empty for actions without values.
--@return table|nil Ordered list being addressed, or nil for a non-positional command.
--@return integer|nil One-based first position in the list.
--@return integer|nil Optional second position for a move.
local function targets(host, action, value)
    if action == "move_tab" then
        local a, b = value:match("^(%d+):(%d+)$")
        return host.tabs.items, tonumber(a), tonumber(b)
    elseif action == "reorder" then
        local name, a, b = value:match("^(%a+):(%d+):(%d+)$")
        local key = control.orders[name]
        local list = key == "marked" and host.marked or key == "profiles" and host.profiles or host.settings[key]
        return list, tonumber(a), tonumber(b)
    elseif action == "select_tab" or action == "close_tab" then return host.tabs.items, tonumber(value)
    elseif action == "select_model" then return host.profiles, tonumber(value)
    elseif action == "open_chat" then return host.recent, tonumber(value)
    elseif action == "open_marked" then return host.marked, tonumber(value)
    elseif action == "workspace" then return host.places, tonumber(value) end
end

-- Model and tab objects have reference identity. A refreshed history row keeps its stable conversation key.
--@param row table|string|nil Target list member.
--@return table|string|nil Comparable identity, or nil for an unavailable target.
local function identity(row)
    if type(row) == "table" and row.hash and row.id then return row.hash end
    return row
end

-- Bind the one-action approval to the exact page and row identities that existed before the wait.
--@param chat table Issuing chat, whose controller remembers its own last activated document.
--@param args table Parsed application command.
--@return function Single-use validator for the waiting agent. It never grants an action.
function M.prepare(chat, args)
    local host, action, value = chat.host, args.action, args.value or ""
    local deck = host.tabs
    local page = deck.active
    local section, query = page.current, page.filter_text
    local targeted = action == "topic" or action == "zoom" or action == "back" or action == "next"
        or action == "previous" or action == "filter"
    local related_tab = action == "back" and page.back or nil
    local next_at = (action == "next" or action == "previous") and tabs.position(page)
    local neighbor = next_at and deck.items[(next_at - 1 + (action == "next" and 1 or -1)) % #deck.items + 1]
    local related = page == chat.tab or page == chat.controlled
    local list, a, b = targets(host, action, value)
    local first = list and identity(list[a])
    local last = list and b and identity(list[b])
    local consumed = false
    -- Re-evaluate the live capability and positions before restoring an intentionally controlled utility.
    --@param none Captures references only for this pending approval.
    --@return boolean False for a closed, replaced or reordered target or a superseded authorization.
    --@effect Restores the same utility after the user switched to the issuer solely to answer this prompt.
    return function()
        if consumed or chat.closed or host.quitting or host.minimized or kit.modal()
            or not control.capability(chat.settings, action, value) then return false end
        consumed = true
        if list then
            local current = targets(host, action, value)
            if not first or not current or first ~= identity(current[a]) or b and
                (not last or last ~= identity(current[b])) then return false end
        end
        if targeted then
            if not related or not tabs.position(page) or page.current ~= section or page.filter_text ~= query then return false end
            if action == "back" and page.back ~= related_tab then return false end
            if next_at and (tabs.position(page) ~= next_at or
                deck.items[(next_at - 1 + (action == "next" and 1 or -1)) % #deck.items + 1] ~= neighbor) then return false end
            if page ~= deck.active then
                if deck.active ~= chat.tab or page ~= chat.controlled then return false end
                tabs.select(page)
            end
        end
        return true
    end
end

-- Report the active UI's public state without exposing drafts, form contents, filters or file paths.
--@param host table Main application with its current live document.
--@return string Visible document type, tab position and available navigation actions.
local function current_view(host)
    local tab = host.tabs.active
    local page = tab.current or tab
    local key = page.key
    if tab.chat then key = "chat"
    elseif type(key) == "table" then key = "connection_editor"
    elseif type(key) ~= "string" or not key:match("^[%a_]+$") then
        key = type(key) == "string" and (key:match("^commands:") and "commands" or key:match("^git:") and "git") or "document"
    end
    local rows = { "page=" .. key, "tab=" .. tabs.position(tab), "count=" .. #host.tabs.items }
    if page.search_field then rows[#rows + 1] = "filter=available" end
    if page.match_count then rows[#rows + 1] = "matches=" .. page.match_count end
    if tab.topic_index then rows[#rows + 1] = "topic=" .. tab.topic_index .. "/" .. tab.topic_count end
    if tab.zoom_value then rows[#rows + 1] = "zoom=" .. tab.zoom_value end
    if tab.chat then
        rows[#rows + 1] = "activity=" .. navigation.activity(host, tab.chat.session)
        rows[#rows + 1] = "following=" .. (tab.chat.window.detached and "off" or "on")
        rows[#rows + 1] = "transcript=" .. native.ui_painting(tab.chat.window.transcript)
    end
    -- Report everything a user would see on top of the frame, so nothing visible goes unnoticed.
    for i, item in ipairs(native.ui_dialogs(host.root)) do
        local text = item.text ~= "" and (": " .. util.truncate(item.text:gsub("%s+", " "), 300)) or ""
        rows[#rows + 1] = "dialog." .. i .. "=" .. item.kind .. " " .. item.title .. text
    end
    local issues = native.ui_audit(host.root)
    rows[#rows + 1] = "layout_issues=" .. #issues
    for i = 1, math.min(3, #issues) do
        rows[#rows + 1] = "layout." .. i .. "=" .. issues[i].kind .. " '" .. util.truncate(issues[i].text, 80) .. "'"
    end
    local errors = host.errors or {}
    rows[#rows + 1] = "errors=" .. #errors
    if #errors > 0 then
        local last = errors[#errors]
        rows[#rows + 1] = "last_error=" .. os.date("%H:%M:%S", last.at) .. " " .. util.truncate((last.text:match("^[^\n]*") or ""), 300)
    end
    return table.concat(rows, "\n")
end

-- Present only public settings, never the source INI or a profile's connection details.
--@param settings table Live preferences.
--@return string Stable, bounded list of names and effective values.
local function describe(settings)
    local fields = {}
    for _, group in ipairs({ control.switches, control.bounds, control.options, { light_start = true, light_end = true,
        mode_order = true, shell_order = true, order = true, collapsed = true } }) do
        for name in pairs(group) do
            local value = settings[name]
            if type(value) == "table" then value = table.concat(value, ",") end
            if type(value) == "boolean" then value = value and "on" or "off" end
            fields[#fields + 1] = name .. "=" .. tostring(value)
            if settings.startup and settings.startup[name] ~= nil and settings.startup[name] ~= settings[name] then
                fields[#fields + 1] = "restart_required." .. name .. "=on"
            end
        end
    end
    table.sort(fields)
    return table.concat(fields, "\n")
end

-- Enumerate labels using the same one-based positions as the desktop.
--@param chat table Originating conversation.
--@param action string Public list name.
--@param value string|nil Optional literal search value for public command names and chat titles.
--@return string|nil Selected list or nil for a non-query action.
local function listing(chat, action, value)
    local host, rows = chat.host, {}
    if action == "settings" then return describe(host.settings)
    elseif action == "view" then return current_view(host)
    elseif action == "commands" then return commands.reference(host.settings.prefix, value)
    elseif action == "find_chat" then
        local query = value:lower()
        for _, entry in ipairs(host.catalog) do
            if entry.title:lower():find(query, 1, true) or entry.hash:lower() == query then
                if #rows == 40 then rows[#rows + 1] = "(more matches, narrow the query)" break end
                rows[#rows + 1] = entry.hash .. "  " .. entry.title .. "  [" .. navigation.activity(host, entry) .. "]"
            end
        end
    elseif action == "tabs" then
        for i, item in ipairs(host.tabs.items) do
            rows[i] = i .. (item.selected and " * " or "   ") .. (item == chat.tab and "[origin] " or "") .. item.title
        end
    elseif action == "models" then
        for i, profile in ipairs(host.profiles) do
            rows[i] = i .. " " .. profile.model .. " (" .. table.concat(catalog.efforts(profile), ",") .. ")"
        end
    elseif action == "workspaces" then
        for i, path in ipairs(host.places or {}) do rows[i] = i .. " " .. path end
    elseif action == "recent" or action == "marked" then
        for i, entry in ipairs(host[action]) do
            rows[i] = i .. " " .. entry.title .. "  [" .. navigation.activity(host, entry) .. "]  " .. entry.hash
        end
    else return nil end
    return #rows == 0 and "(empty)" or table.concat(rows, "\n")
end

-- Return the settings page that owns a public option.
--@param name string Checked property.
--@return string Internal section key.
local function section(name)
    if name == "theme" or name == "text_scale" or name == "animate" or name == "high_contrast" or
        name:match("^prefer_") or name:match("^light_") then return "appearance" end
    if name == "prompt_style" or name == "mode_order" or name == "review_seconds" then return "modes" end
    if name == "order" or name == "prefix" or name == "reverse" then return "priorities" end
    if name == "shell_order" then return "shells" end
    if name == "profiles" then return "connections" end
    return "options"
end

-- Commit validated preferences through the same durable transaction as local changes.
--@param host table Application controller.
--@param key string Validated preference name, including profiles for an ordered set of existing records.
--@param value any Typed value or a permutation of existing profiles.
--@return boolean|nil True after a successful update.
--@return string|nil Failure if user edits are in progress or publication failed.
--@effect Rebuilds only a clean, affected property page and keeps in-flight model credentials unchanged.
local function change(host, key, value)
    local page_key = section(key)
    local page = preferences.find(host, page_key)
    if page and (page.running or page.probing or kit.changed(page)) then return nil, "Finish the current edit first." end
    if key == "light_start" and value == host.settings.light_end or key == "light_end" and value == host.settings.light_start then
        return nil, "Choose two different transition times."
    end
    local ok, err
    if key == "profiles" then
        ok, err = config.publish(host.settings, value)
        if ok then host.profiles = value end
    else ok, err = config.change(host.settings, { [key] = value }) end
    if not ok then return nil, err end
    if page and page_key ~= "connections" then
        local current = page.parent.current == page
        if page.mark then require("yaca.ui.motion").stop(page.mark) end
        if not kit.dispatch({ id = page.body, type = "close" }) then page.done() end
        if current then host.menu(window.MENU[page_key]) end
    elseif page then kit.dispatch({ id = page.body, type = "reload" }) end
    if page_key == "appearance" then appearance.apply(host) end
    host.updated(host)
    return true
end

-- Run a checked action with stable chat ownership even after another tab has been selected.
--@param chat table Conversation owning the request and approval.
--@param action string Validated action.
--@param value string|nil Command-specific data without native ids.
--@return string Compact public result.
--@return boolean True for an unavailable target, declined action or failed update.
--@effect Applies at most one logical desktop action and keeps the prompt in its own transcript.
function M.perform(chat, action, value)
    local host = chat.host
    local deck, menu = host.tabs, window.MENU
    local contents = listing(chat, action, value)
    if contents then return contents, false end
    if action == "ssh_server" then return ssh_server(host, value or "status") end
    if host.minimized or kit.modal() then return "A modal dialog or minimized window is waiting for the user.", true end
    if not chat.tab.selected and chat.controlled ~= deck.active then return "Select the originating chat first.", true end
    local pos, active = tonumber(value), deck.active
    local ok, err = true, nil
    if action == "mode" then
        local mode = control.permission_names[value]
        if not mode or not host.settings.control_modes then return "Switching permission modes is not allowed.", true end
        if mode == chat.settings.permission then return "Already " .. mode .. ".", false end
        if mode == "yolo" and host.settings.confirm_yolo and
            native.ui_message(host.root, "Yolo", t("mode_confirm"), "yesno") ~= "yes" then
            return "The user declined Yolo.", true
        end
        chat.settings.permission = mode
        if host.refresh_chat then host.refresh_chat(chat) end
        return "Permission mode is now " .. mode .. ". It applies from the next request.", false
    elseif action == "set" then
        local key, setting = control.preference(value)
        if not key then return "Unknown preference.", true end
        ok, err = change(host, key, setting)
    elseif action == "theme" then ok, err = change(host, "theme", value)
    elseif action == "navigation" then ok, err = change(host, "sidebar", value == "on")
    elseif action == "fold" then
        local name, state = value:match("^(%a+):(%a+)$")
        local bit = ({ marked = 3, recent = 3, tree = 4 })[name]
        if not bit or state ~= "on" and state ~= "off" then return "Expected marked, recent or tree and on/off.", true end
        local mask = host.settings.collapsed
        ok, err = change(host, "collapsed", state == "on" and mask | bit or mask & ~bit)
    elseif action == "reorder" then
        local name, a, b = value:match("^(%a+):(%d+):(%d+)$")
        local key = control.orders[name]
        local rows = key == "marked" and host.marked or { table.unpack(key == "profiles" and host.profiles or host.settings[key]) }
        a, b = tonumber(a), tonumber(b)
        if not rows[a] or not rows[b] then return "No such row.", true end
        if key == "marked" then ok = a == b or navigation.move_mark(host, rows, a, b)
        else
            table.insert(rows, b, table.remove(rows, a))
            ok, err = change(host, key, rows)
        end
    elseif action == "mark" then
        local hash = chat.session.hash or sessions.hash(chat.session.id)
        if (not not host.settings.marked[hash]) ~= (value == "on") then navigation.mark(host, chat.session) end
        ok = (not not host.settings.marked[hash]) == (value == "on")
    elseif action == "open" then
        local target = control.pages[value]
        host.menu(menu[target])
        local page = deck.active.current or deck.active
        local key = ({ open = "history", workspace = "folders", commands = "commands:" })[target] or target
        ok = page.key == key or key == "git" and type(page.key) == "string" and page.key:match("^git:") ~= nil
        if not ok then err = "The requested page did not open. Read view to inspect the current page." end
    elseif action == "filter" then
        local page = active.current or active
        if not page.search_field then return "This page has no available filter.", true end
        native.ui_text(page.search_field, value)
        ok = native.ui_text(page.search_field) == value
    elseif action == "rename" then
        local name = sessions.stem(value)
        if name == "" then return "This name is not usable for a conversation.", true end
        host.rename(chat.session, name)
        return "Scheduled chat name after this task: " .. name, false
    elseif action == "new_chat" then host.menu(menu.new) ok = deck.active ~= active
    elseif action == "previous" or action == "next" then tabs.cycle(deck, action == "previous" and -1 or 1)
    elseif action == "back" then
        if active.back_step and active.back_step() then
            chat.controlled = deck.active
            return "Returned one level.", false
        end
        if not active.back or not tabs.position(active.back) then return "No previous page.", true end
        tabs.select(active.back)
    elseif action == "move_tab" then
        local from, to = value:match("^(%d+):(%d+)$")
        ok = tabs.move(deck, tonumber(from), tonumber(to))
    elseif action == "select_tab" and deck.items[pos] then tabs.select(deck.items[pos])
    elseif action == "close_tab" and deck.items[pos] then
        local tab = deck.items[pos]
        local other = tab.chat
        if tab == chat.tab or kit.changed(tab) or other and
            (other.agent.running or other.question or other.window.images or native.ui_text(other.window.input) ~= "") then
            return "The page has work in progress or owns this request.", true
        end
        deck.close(tab)
        ok = not tabs.position(tab)
    elseif action == "workspace" and host.places[pos] then
        host.visit(host.places[pos])
        ok = deck.active.key == "folders"
    elseif action == "open_chat" or action == "open_marked" or action == "open_id" then
        local entry
        if action == "open_id" then
            for _, item in ipairs(host.catalog) do
                if item.hash == value:upper() then
                    if entry then return "Ambiguous conversation ID.", true end
                    entry = item
                end
            end
        else entry = (action == "open_chat" and host.recent or host.marked)[pos] end
        if not entry or entry.state == "unreadable" then return "Conversation unavailable.", true end
        host.open(entry.id, chat)
        ok = deck.active.chat and deck.active.chat.session.id == entry.id
        if not ok then err = "Conversation or workspace unavailable. Check the current view." end
    elseif action == "select_model" and host.profiles[pos] then
        chat.choice = host.profiles[pos]
        host.models(chat)
        return "Model selected for the next submission.", false
    elseif action == "reasoning" then
        local row = chat.choice or host.profiles[1]
        if not row or catalog.map_effort(row, value) ~= value then return "Unsupported reasoning level.", true end
        chat.session.effort = value
        host.models(chat)
        return "Reasoning level selected for the next submission.", false
    elseif action == "follow" then native.ui_chat(chat.window.transcript, "follow")
    elseif action == "test_model" and chat.tab.selected then host.menu(menu.check)
    elseif action == "preview" and chat.tab.selected and chat.window.copyable then host.menu(menu.preview)
    elseif action == "topic" and active.topic then ok = active.topic(pos)
    elseif action == "zoom" and active.zoom then ok = active.zoom(pos)
    else return "Action unavailable on this page or position out of range.", true end
    chat.controlled = deck.active
    if not ok then return tostring(err or "Action could not be applied."), true end
    return "Applied yaca " .. action .. " " .. (value or ""), false
end

return M
