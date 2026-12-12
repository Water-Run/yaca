--[[
Author: WaterRun
Date: 2026-12-12
File: control.lua
Description: Small allowlist of local application operations. Combines the application-wide control preference with the originating chat's live permissions. Never exposes secrets, raw window handles or command ids.
]]

local permission = require("yaca.agent.permission")
local M = { modes = { "off", "readonly", "control" } }
M.pages = { general = "options", appearance = "appearance", models = "connections", permissions = "modes",
    input = "priorities", remote = "ssh", storage = "storage", shells = "shells", lua = "lua", editor = "editor",
    git = "git", help = "help", shortcuts = "shortcuts", credits = "credits", about = "about", history = "open",
    workspaces = "workspace" }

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
    if action == "status" or action == "help" then
        if matrix.Read ~= "deny" then return "read" end
        return nil
    end
    if mode ~= "control" or matrix.Write == "deny" then return nil end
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
    if M.capability(settings, "status") then result = { "status", "help" } end
    if M.capability(settings, "new_chat") then
        for _, name in ipairs({ "open", "theme", "navigation", "mark", "new_chat" }) do result[#result + 1] = name end
    end
    return result
end

-- Describe the portable application's user-facing capabilities without copying user data.
--@param settings table Current chat preferences.
--@return string Compact, mode-specific usage text.
function M.help(settings)
    local info = "Yaca is a portable 32-bit Windows application. Each chat has a workspace, independent mode, draft and reasoning setting. Settings are immediate except language. Context is XML. Built-in Lua, code editing, Git history and named remote profiles are available. Use the yaca tool, not shell or file edits, to operate the application."
    if M.capability(settings, "new_chat") then
        info = info .. " Actions: open(value: general, appearance, models, permissions, input, remote, storage, shells, lua, editor, git, help, shortcuts, credits, about, history, workspaces), new_chat, theme(time/light/dark), navigation(on/off), mark(on/off)."
    end
    return info
end

return M
