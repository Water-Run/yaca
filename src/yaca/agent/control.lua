--[[
Author: WaterRun
Date: 2026-12-13
File: control.lua
Description: Typed application actions combining the portable access preference with live conversation permissions. Model arguments cannot address Windows handles, approval dialogs or credentials.
]]

local permission = require("yaca.agent.permission")
local M = { modes = { "off", "readonly", "control" } }
M.pages = { general = "options", appearance = "appearance", models = "connections", permissions = "modes",
    input = "priorities", remote = "ssh", storage = "storage", shells = "shells", lua = "lua", editor = "editor",
    git = "git", help = "help", shortcuts = "shortcuts", credits = "credits", about = "about", history = "open",
    workspaces = "workspace", marked = "marked", updates = "updates", scope = "permissions", zip = "zip",
    commands = "commands", notices = "notices" }
local read = { "status", "help", "tabs", "settings", "models", "recent", "marked", "workspaces",
    "view", "commands", "find_chat" }
local write = { "open", "theme", "navigation", "mark", "new_chat", "select_tab", "move_tab", "close_tab",
    "previous", "next", "back", "set", "reorder", "fold", "select_model", "reasoning", "open_chat", "follow",
    "topic", "zoom", "preview", "test_model", "filter", "open_marked", "open_id", "rename", "workspace", "mode", "ssh_server" }
-- Permission modes the tool may select, by the names the user sees on the buttons and commands.
M.permission_names = { std = "standard", standard = "standard", readonly = "readonly", yolo = "yolo", user = "user" }
M.switches = { animate = true, high_contrast = true, prefer_sans = true, prefer_mono = true, clock12 = true,
    reverse = true, tray = true, close_to_tray = true, confirm_exit = true, automatic = true, sidebar = true }
M.bounds = { text_scale = { 80, 150 }, recent_limit = { 1, 100 }, date_style = { 1, 4 },
    nav_width = { 174, 580 }, nav_rows = { 0, 1000 }, review_seconds = { 3, 120 }, compact_percent = { 50, 95 } }
M.options = { language = { "auto", "zh", "en" }, theme = { "time", "light", "dark" },
    prompt_style = { "Codewhale", "DSH", "OpenCode", "Pi", "CodeX" }, prefix = { ".", "/", "?", ":", "!", "#" } }
M.orders = { marked = "marked", models = "profiles", modes = "mode_order", input = "order", shells = "shell_order" }

-- Keep startup help, application discovery and tool routing on the same list of public pages.
--@param none Reads the fixed command mapping.
--@return table Fresh list of supported page names in stable alphabetical order.
function M.page_names()
    local result = {}
    for name in pairs(M.pages) do result[#result + 1] = name end
    table.sort(result)
    return result
end

-- Decode a preference without allowing arbitrary INI names or changes to the authorization rules.
--@param value string One key=value pair using the public action vocabulary.
--@return string|nil Valid setting name, or nil for an unknown preference or value.
--@return any Typed value, including false for an off switch.
function M.preference(value)
    local key, text = (value or ""):match("^([%w_]+)=(.+)$")
    if not key then return end
    if M.switches[key] and (text == "on" or text == "off") then return key, text == "on" end
    if M.bounds[key] and text:match("^%d+$") then
        local n, range = tonumber(text), M.bounds[key]
        if n >= range[1] and n <= range[2] then return key, n end
    end
    for _, name in ipairs(M.options[key] or {}) do if name == text then return key, name end end
    if (key == "light_start" or key == "light_end") and text:match("^%d%d:%d%d$") and
        tonumber(text:sub(1, 2)) < 24 and tonumber(text:sub(4, 5)) < 60 then return key, text end
end

-- Coerce corrupt preferences to disabled without lowering the permissions of an explicit choice.
--@param value string|nil INI value.
--@return string Effective application access.
function M.mode(value)
    if value == nil then return "control" end
    for _, name in ipairs(M.modes) do if value == name then return name end end
    return "off"
end

-- Identify a supported operation and its applicable capability.
--@param settings table Live application and chat preferences.
--@param action string Requested action, never a native message number.
--@param value string|nil One allowlisted argument.
--@return string|nil Read or write capability, or nil when unsupported or blocked.
function M.capability(settings, action, value)
    local mode = M.mode(settings.control_mode)
    if mode == "off" or type(action) ~= "string" or
        value ~= nil and (type(value) ~= "string" or #value > 512 or value:find("%c")) then return nil end
    local matrix = permission.matrix(settings.permission, settings.user_rules)
    local arg = value or ""
    if matrix.Read ~= "deny" then
        for _, key in ipairs(read) do
            if key == action then
                if key == "find_chat" and not arg:find("%S") then return nil end
                return "read"
            end
        end
    end
    if mode ~= "control" or matrix.Write == "deny" then return nil end
    if action == "set" and M.preference(arg) then return "write" end
    if action == "rename" and arg:find("%S") then return "write" end
    if action == "filter" and value ~= nil then return "write" end
    if action == "open_id" and #arg == 16 and arg:match("^%x+$") then return "write" end
    if action == "move_tab" and arg:match("^[1-9]%d*:[1-9]%d*$") then return "write" end
    if action == "reorder" and M.orders[arg:match("^(%a+):[1-9]%d*:[1-9]%d*$")] then return "write" end
    if action == "fold" then
        local name, state = arg:match("^(%a+):(%a+)$")
        if (name == "marked" or name == "recent" or name == "tree") and (state == "on" or state == "off") then return "write" end
    end
    if (action == "select_tab" or action == "close_tab" or action == "select_model" or action == "open_chat"
        or action == "open_marked" or action == "workspace" or action == "topic" or action == "zoom")
        and arg:match("^[1-9]%d*$") and tonumber(arg) <= 1000000 then return "write" end
    if action == "reasoning" and arg:match("^%a+$") then return "write" end
    if action == "previous" or action == "next" or action == "back" or action == "follow"
        or action == "preview" or action == "test_model" then return "write" end
    if action == "open" and M.pages[value] then return "write" end
    if action == "theme" and (value == "light" or value == "dark" or value == "time") then return "write" end
    if (action == "navigation" or action == "mark") and (value == "on" or value == "off") then return "write" end
    if action == "new_chat" then return "write" end
    -- Switching the permission mode is a separate opt-in, off by default, so the model cannot widen its
    -- own tool rights through this tool unless the user has allowed it.
    if action == "mode" and settings.control_modes and M.permission_names[arg] then return "write" end
    -- The temporary SSH server: allowed by default, switched off on its settings tab. Starting it opens a
    -- command prompt to the network, so it also needs the command permission.
    if action == "ssh_server" and settings.sshd_model ~= false then
        if arg == "status" or arg == "check" or arg == "stop" then return "write" end
        if arg == "start" and matrix.Shell ~= "deny" then return "write" end
        local port = tonumber(arg:match("^port=(%d+)$"))
        if port and port >= 1 and port <= 65535 then return "write" end
        if #arg <= 69 and arg:match("^user=[%w%._%-]+$") then return "write" end
    end
end

-- List only the operations available in this session.
--@param settings table Current chat snapshot.
--@return table Permitted action names in stable order.
function M.actions(settings)
    local result = {}
    if not settings or not settings.control_mode then return result end
    if M.capability(settings, "status") then result = { table.unpack(read) } end
    if M.capability(settings, "new_chat") then
        for _, name in ipairs(write) do
            if (name ~= "mode" or settings.control_modes) and (name ~= "ssh_server" or settings.sshd_model ~= false) then
                result[#result + 1] = name
            end
        end
    end
    return result
end

-- Describe the portable application's user-facing capabilities without copying user data.
--@param settings table Current chat preferences.
--@return string Compact, mode-specific usage text.
function M.help(settings)
    local info = {
        "Operate the portable Windows application Yaca with this tool. Use action and optional string value.",
        "Chats have independent workspaces, drafts, permissions and reasoning. Never approve tools, change permission rules or request credentials.",
    }
    if settings and settings.control_modes and M.capability(settings, "mode", "std") then
        info[#info + 1] = "mode(std|readonly|yolo|user) switches the requesting chat's permission mode. Use it only when the user asks for that mode. Yolo may need the user's confirmation."
    end
    if settings and settings.sshd_model ~= false and M.capability(settings, "ssh_server", "status") then
        info[#info + 1] = "ssh_server(status|check|start|stop|port=N|user=NAME) controls the temporary SSH server on this computer, which gives a command prompt as the current Windows user to anyone with the password. Start it only when the user asks for remote access. start returns the password for this run; pass it only to the user. Change port or user while it is stopped."
    end
    if M.capability(settings, "status") then
        info[#info + 1] = "Read status for the requesting chat, view for the displayed page and tabs for tab positions. view also lists open dialogs and message boxes, the transcript's painting state and recent interface errors; check it after any action. Use commands for local shortcuts or find_chat with a title fragment for IDs."
    end
    if M.capability(settings, "new_chat") then
        info[#info + 1] = "Read the relevant list first. Positions start at 1. select_tab/close_tab use tabs, select_model uses models, open_chat uses recent, open_marked uses marked, workspace uses workspaces. open_id accepts an ID from find_chat."
        info[#info + 1] = "move_tab uses from:to. reorder uses models|modes|input|shells|marked then :from:to. rename schedules an origin chat title when the task ends."
        info[#info + 1] = "open accepts " .. table.concat(M.page_names(), ", ") .. ". filter applies to visible help, model, storage or history search fields. Use an empty string to clear. topic uses the filtered chapter number."
        info[#info + 1] = "Use theme(time/light/dark), navigation(on/off), mark(on/off), fold(marked|recent|tree then :on or :off), reasoning(level) and zoom(80 to 150). set takes key=value from settings. Use on/off for switches. Verify changes using view or the relevant list."
    end
    return table.concat(info, " ")
end

return M
