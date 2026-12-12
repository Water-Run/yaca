--[[
Author: WaterRun
Date: 2026-12-12
File: commands.lua
Description: Local editor commands and completions. Prefix and command must form one complete, unambiguous token. Ordinary paths and prose remain normal messages.
]]

local util = require("yaca.util")
local M = {}
M.names = { "ask", "std", "readonly", "yolo", "user", "new", "recent", "workspace", "settings", "model",
    "help", "keys", "compact", "resume", "stop" }
M.target = { std = "standard", readonly = "readonly", yolo = "yolo", user = "user", new = "new",
    recent = "open", workspace = "workspace", settings = "options", model = "connections", help = "help",
    keys = "shortcuts", compact = "compact", resume = "resume", stop = "stop" }

-- Identify the selected command token, including a legacy side-question spelling.
--@param text string Draft submitted by the user.
--@param prefix string Active marker.
--@return string|nil Lowercase command, nil for ordinary text.
--@return string|nil Unmodified question body or nil for commands with no arguments.
function M.parse(text, prefix)
    local token, body = util.trim(text):match("^(%S+)%s*(.*)$")
    if not token then return nil end
    if token:lower() == "/btw" then return "ask", body end
    if token:sub(1, 1) ~= prefix then return nil end
    local name = token:sub(2):lower()
    if name == "ask" then return name, body end
    if body == "" and M.target[name] then return name end
end

-- Complete the initial token only. Never intercept a Windows path or a message containing whitespace.
--@param text string Complete editor text.
--@param prefix string Active marker.
--@return table Matching command names in stable order.
function M.match(text, prefix)
    local matches = {}
    if text:sub(1, 1) ~= prefix or not text:sub(2):match("^[a-zA-Z]*$") then return matches end
    local fragment = text:sub(2):lower()
    for _, command in ipairs(M.names) do
        if command:sub(1, #fragment) == fragment then matches[#matches + 1] = command end
    end
    return matches
end

return M
