--[[
Author: WaterRun
Date: 2026-12-13
File: operations.lua
Description: Execute typed Yaca actions on live documents and settings without simulating user input, bypassing approvals or exporting credentials.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local catalog = require("yaca.providers.catalog")
local control = require("yaca.agent.control")
local sessions = require("yaca.sessions")
local tabs = require("yaca.ui.tabs")
local kit = require("yaca.ui.kit")
local window = require("yaca.ui.window")
local appearance = require("yaca.ui.appearance")
local navigation = require("yaca.ui.navigation")
local preferences = require("yaca.ui.preferences")
local M = {}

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
        end
    end
    table.sort(fields)
    return table.concat(fields, "\n")
end

-- Enumerate labels using the same one-based positions as the desktop.
--@param chat table Originating conversation.
--@param action string Public list name.
--@return string|nil Selected list or nil for a non-query action.
local function listing(chat, action)
    local host, rows = chat.host, {}
    if action == "settings" then return describe(host.settings)
    elseif action == "tabs" then
        for i, item in ipairs(host.tabs.items) do
            rows[i] = i .. (item.selected and " * " or "   ") .. (item == chat.tab and "[origin] " or "") .. item.title
        end
    elseif action == "models" then
        for i, profile in ipairs(host.profiles) do
            rows[i] = i .. " " .. profile.model .. " (" .. table.concat(catalog.efforts(profile), ",") .. ")"
        end
    elseif action == "workspaces" then
        for i, entry in ipairs(host.places or {}) do rows[i] = i .. " " .. entry.path end
    elseif action == "recent" or action == "marked" then
        for i, entry in ipairs(host[action]) do rows[i] = i .. " " .. entry.title end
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
    local contents = listing(chat, action)
    if contents then return contents, false end
    if host.minimized or kit.modal() then return "A modal dialog or minimized window is waiting for the user.", true end
    if not chat.tab.selected and chat.controlled ~= deck.active then return "Select the originating chat first.", true end
    local pos, active = tonumber(value), deck.active
    local ok, err = true, nil
    if action == "set" then
        local key, setting = control.preference(value)
        if not key then return "Unknown preference.", true end
        ok, err = change(host, key, setting)
    elseif action == "theme" then ok, err = change(host, "theme", value)
    elseif action == "navigation" then ok, err = change(host, "sidebar", value == "on")
    elseif action == "fold" then
        local name, state = value:match("^(%a+):(%a+)$")
        local bit = ({ marked = 1, recent = 2, tree = 4 })[name]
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
    elseif action == "open" then host.menu(menu[control.pages[value]])
    elseif action == "new_chat" then host.menu(menu.new) ok = deck.active ~= active
    elseif action == "previous" or action == "next" then tabs.cycle(deck, action == "previous" and -1 or 1)
    elseif action == "back" then
        if active.back_step and active.back_step() then return "Returned one level.", false end
        if not active.back then return "No previous page.", true end
        tabs.select(active.back)
    elseif action == "move_tab" then
        local from, to = value:match("^(%d+):(%d+)$")
        ok = tabs.move(deck, tonumber(from), tonumber(to))
    elseif action == "select_tab" and deck.items[pos] then tabs.select(deck.items[pos])
    elseif action == "close_tab" and deck.items[pos] then
        local tab = deck.items[pos]
        local other = tab.chat
        if tab == chat.tab or kit.changed(tab) or other and
            (other.agent.running or other.question or native.ui_text(other.window.input) ~= "") then
            return "The page has work in progress or owns this request.", true
        end
        deck.close(tab)
        ok = not tabs.position(tab)
    elseif action == "open_chat" and host.recent[pos] then host.open(host.recent[pos].id)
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
    elseif action == "preview" and chat.tab.selected then host.menu(menu.preview)
    elseif action == "topic" and active.topic then ok = active.topic(pos)
    elseif action == "zoom" and active.zoom then ok = active.zoom(pos)
    else return "Action unavailable on this page or position out of range.", true end
    chat.controlled = deck.active
    if not ok then return tostring(err or "Action could not be applied."), true end
    return "Applied yaca " .. action .. " " .. (value or ""), false
end

return M
