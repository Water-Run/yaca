--[[
Author: WaterRun
Date: 2026-12-13
File: commands.lua
Description: Single typed registry for local chat commands, completion, argument hints and the offline reference. Only complete tokens can become commands.
]]

local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = { names = {}, target = {}, records = {} }
local sections = {
    { "menu_chat",
        { "ask", "btw", "cmd_ask", "question" }, { "new", "new", "new" }, { "stop", "stop", "stop" },
        { "resume", "resume", "cmd_resume" }, { "compact", "compact", "cmd_compact" },
        { "rename", "rename", "rename_chat", "title" }, { "mark", "mark", "key_mark" },
        { "copy", "copy", "copy" }, { "preview", "preview", "reader_reply" }, { "status", "status", "cmd_status" } },
    { "connections",
        { "model", "connections", "connections", "index" }, { "test", "check", "test" },
        { "effort", "effort", "effort", "level" }, { "remote", "ssh", "ssh_title" },
        { "shells", "shells", "shells_title" } },
    { "permission_modes",
        { "std", "standard", "cmd_std" }, { "readonly", "readonly", "cmd_readonly" },
        { "yolo", "yolo", "cmd_yolo" }, { "user", "user", "cmd_user" },
        { "permissions", "permissions", "permissions" }, { "modes", "modes", "permission_modes" } },
    { "navigation",
        { "recent", "open", "cmd_recent", "index" }, { "marked", "marked", "marked" },
        { "workspace", "workspace", "folders" }, { "addfolder", "add_workspace", "workspace_new" },
        { "sidebar", "toggle", "navigation" }, { "tab", "tab", "key_tab", "index" },
        { "next", "next", "next_tab" }, { "prev", "previous", "previous_tab" },
        { "move", "move", "cmd_move", "index" }, { "follow", "follow", "follow_latest" } },
    { "menu_tools",
        { "editor", "editor", "editor_title" }, { "markdown", "document", "reader" },
        { "lua", "lua", "lua_title" }, { "zip", "zip", "zip" }, { "git", "git", "git_title" },
        { "data", "data", "open_data" }, { "config", "config", "open_config" } },
    { "options",
        { "settings", "options", "general" }, { "appearance", "appearance", "appearance" },
        { "theme", "theme", "mode", "theme" }, { "input", "priorities", "send_options" },
        { "backup", "storage", "storage" }, { "updates", "updates", "updates" } },
    { "menu_help",
        { "commands", "commands", "cmd_reference", "filter" }, { "help", "help", "guide_title" },
        { "keys", "shortcuts", "shortcuts" }, { "about", "about", "about_short" }, { "credits", "credits", "credits" } },
}
for _, section in ipairs(sections) do
    for i = 2, #section do
        local item = section[i]
        M.names[#M.names + 1], M.records[item[1]], M.target[item[1]] = item[1], item, item[2]
    end
end

-- Return a localized action label and an optional argument hint.
--@param name string Registered command token without a prefix.
--@return string Plain text for completion and documentation.
function M.label(name)
    local item = M.records[name]
    return t(item[3]) .. (item[4] and "   " .. t("arg_" .. item[4]) or "")
end

-- Identify an exact command while leaving paths and prose alone.
--@param text string Submitted draft.
--@param prefix string Active marker.
--@return string|nil Lowercase command or nil for ordinary text.
--@return string|nil Optional arguments kept separate from the model prompt.
function M.parse(text, prefix)
    local token, body = util.trim(text):match("^(%S+)%s*(.*)$")
    if not token then return nil end
    if token:lower() == "/btw" then return "ask", body end
    if token:sub(1, 1) ~= prefix then return nil end
    local name = token:sub(2):lower()
    local item = M.records[name]
    if item and (item[4] or body == "") then return name, body end
end

-- Complete a partial token in registry order without touching free text or Windows paths.
--@param text string Complete editor text.
--@param prefix string Active marker.
--@return table Matching command names.
function M.match(text, prefix)
    local matches = {}
    if text:sub(1, 1) ~= prefix or not text:sub(2):match("^[a-zA-Z]*$") then return matches end
    local fragment = text:sub(2):lower()
    for _, command in ipairs(M.names) do
        if command:sub(1, #fragment) == fragment then matches[#matches + 1] = command end
    end
    return matches
end

-- Generate the same commands as searchable, plain Markdown.
--@param prefix string Configured marker.
--@param filter string|nil Optional literal search term.
--@return string Localized Markdown headings with inline code and descriptions.
function M.reference(prefix, filter)
    local query = util.trim(filter or ""):lower()
    local parts, tick = {}, string.char(96)
    for _, section in ipairs(sections) do
        local first = true
        for i = 2, #section do
            local name = section[i][1]
            local label = M.label(name)
            if (prefix .. name .. " " .. label):lower():find(query, 1, true) then
                if first then
                    local title = t(section[1]):gsub("%(&%a%)", ""):gsub("&", "")
                    parts[#parts + 1] = "## " .. title .. "\n"
                    first = false
                end
                parts[#parts + 1] = "- " .. tick .. prefix .. name .. tick .. "  " .. label
            end
        end
        if not first then parts[#parts + 1] = "" end
    end
    return #parts > 0 and table.concat(parts, "\n") or t("no_matches")
end

return M
