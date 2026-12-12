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
    workspaces = "workspace", marked = "marked", updates = "updates", scope = "permissions", zip = "zip" }
local read = { "status", "help", "tabs", "settings", "models", "recent", "marked", "workspaces" }
local write = { "open", "theme", "navigation", "mark", "new_chat", "select_tab", "move_tab", "close_tab",
    "previous", "next", "back", "set", "reorder", "fold", "select_model", "reasoning", "open_chat", "follow",
    "topic", "zoom", "preview", "test_model" }
M.switches = { animate = true, high_contrast = true, prefer_sans = true, prefer_mono = true, clock12 = true,
    reverse = true, tray = true, confirm_exit = true, automatic = true, sidebar = true }
M.bounds = { text_scale = { 80, 150 }, recent_limit = { 1, 100 }, date_style = { 1, 4 },
    nav_width = { 174, 580 }, nav_rows = { 0, 1000 }, review_seconds = { 3, 120 } }
M.options = { language = { "auto", "zh", "en" }, theme = { "time", "light", "dark" },
    prompt_style = { "Codewhale", "DSH", "OpenCode" }, prefix = { ".", "/", "?", ":", "!", "#" } }
M.orders = { marked = "marked", models = "profiles", modes = "mode_order", input = "order", shells = "shell_order" }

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
    if mode == "off" then return nil end
    local matrix = permission.matrix(settings.permission, settings.user_rules)
    if matrix.Read ~= "deny" then
        for _, key in ipairs(read) do if key == action then return "read" end end
    end
    if mode ~= "control" or matrix.Write == "deny" then return nil end
    local arg = value or ""
    if action == "set" and M.preference(arg) then return "write" end
    if action == "move_tab" and arg:match("^%d+:%d+$") then return "write" end
    if action == "reorder" and M.orders[arg:match("^(%a+):%d+:%d+$")] then return "write" end
    if action == "fold" and arg:match("^(%a+):%a+$") then return "write" end
    if (action == "select_tab" or action == "close_tab" or action == "select_model" or action == "open_chat"
        or action == "topic" or action == "zoom") and arg:match("^%d+$") then return "write" end
    if action == "reasoning" and arg:match("^%a+$") then return "write" end
    if action == "previous" or action == "next" or action == "back" or action == "follow"
        or action == "preview" or action == "test_model" then return "write" end
    if action == "open" and M.pages[value] then return "write" end
    if action == "theme" and (value == "light" or value == "dark" or value == "time") then return "write" end
    if (action == "navigation" or action == "mark") and (value == "on" or value == "off") then return "write" end
    if action == "new_chat" then return "write" end
end

-- List only the operations available in this session.
--@param settings table Current chat snapshot.
--@return table Permitted action names in stable order.
function M.actions(settings)
    local result = {}
    if not settings or not settings.control_mode then return result end
    if M.capability(settings, "status") then result = { table.unpack(read) } end
    if M.capability(settings, "new_chat") then
        for _, name in ipairs(write) do result[#result + 1] = name end
    end
    return result
end

-- Describe the portable application's user-facing capabilities without copying user data.
--@param settings table Current chat preferences.
--@return string Compact, mode-specific usage text.
function M.help(settings)
    local info = "Yaca is a portable 32-bit Windows application. Each chat has a workspace, independent mode, draft and reasoning setting. Language takes effect on restart. Connection editors require Save. Context is XML. Built-in Lua, code editing, Git history and named remote profiles are available. Use the yaca tool, not shell or file edits, to operate the application."
    if M.capability(settings, "new_chat") then
        info = info .. " Use action and optional string value. Read tabs, models, settings, recent or marked before changing them. Positions start at 1. select_tab/close_tab/select_model/open_chat/topic use a position. move_tab uses from:to. reorder uses models|modes|input|shells|marked followed by :from:to. open accepts general, appearance, models, permissions, input, remote, storage, shells, lua, editor, git, zip, help, shortcuts, credits, about, history, workspaces, marked, scope, updates. theme(time/light/dark), navigation(on/off), mark(on/off), fold(marked|recent|tree followed by :on or :off), reasoning(level), zoom(80 to 150). set uses key=value from settings; booleans use on/off. No action grants permissions, returns keys or approves tools."
    end
    return info
end

return M
