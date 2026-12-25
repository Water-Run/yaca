--[[
Author: WaterRun
Date: 2026-12-25
File: commands.lua
Description: Single typed registry for local chat commands, completion, argument hints and the offline reference. Only complete tokens can become commands.
]]

local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = { names = {}, target = {}, records = {} }
local aliases = { ask = "btw", view = "editor" }
local sections = {
    { "menu_chat",
        { "ask", "btw", "cmd_ask", "question" },
        { "new", "new", "new" }, { "stop", "stop", "stop" },
        { "resume", "resume", "cmd_resume" }, { "compact", "compact", "cmd_compact" },
        { "rename", "rename", "rename_chat", "title" }, { "mark", "mark", "key_mark" },
        { "archive", "archive", "key_archive" },
        { "copy", "copy", "copy" }, { "preview", "preview", "reader_reply" }, { "status", "status", "cmd_status" } },
    { "connections",
        { "model", "connections", "connections", "index" }, { "test", "check", "test" },
        { "effort", "effort", "effort", "level" },
    },
    { "permission_modes",
        { "std", "standard", "cmd_std" }, { "readonly", "readonly", "cmd_readonly" },
        { "yolo", "yolo", "cmd_yolo" }, { "user", "user", "cmd_user" },
        { "permissions", "permissions", "permissions" }, { "modes", "modes", "permission_modes" } },
    { "navigation",
        { "recent", "open", "cmd_recent", "index" }, { "history", "open", "history", "filter" },
        { "marked", "marked", "marked", "filter" }, { "archived", "archived", "archived_chats", "filter" },
        { "workspace", "workspace", "folders" }, { "addfolder", "add_workspace", "workspace_new" },
        { "sidebar", "toggle", "navigation" }, { "tab", "tab", "key_tab", "index" },
        { "next", "next", "next_tab" }, { "prev", "previous", "previous_tab" },
        { "move", "move", "cmd_move", "index" }, { "follow", "follow", "follow_latest" } },
    { "menu_tools",
        { "shells", "shells", "shells_title" },
        { "view", "editor", "viewer_title" }, { "markdown", "document", "reader" },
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
        local alias = aliases[item[1]]
        if alias then M.records[alias] = item end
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
    if text:sub(1, 1) ~= prefix and text:sub(1, 1) ~= "/" and not text:find("^%s") then return nil end
    local token, body = util.trim(text):match("^(%S+)%s*(.*)$")
    if not token then return nil end
    if token:lower() == "/btw" then return "ask", body end
    if token:sub(1, 1) ~= prefix then return nil end
    local name = token:sub(2):lower()
    local item = M.records[name]
    if item and (item[4] or body == "") then return item[1], body end
end

-- Keep a failed command local, including common typing errors such as /model-2 and /read_only.
--@param text string Trimmed draft not recognized by parse.
--@param prefix string Active command marker.
--@return boolean True for a command-shaped token, false for paths, quoted literals and ordinary text.
function M.reserved(text, prefix)
    if text:sub(1, 1) ~= prefix then return false end
    local name = text:match("^.([%a][%w_%-]*)%s") or text:match("^.([%a][%w_%-]*)$")
    return name ~= nil and (prefix == "/" or M.records[name:lower()] ~= nil)
end

-- Strip one quoting prefix from a literal command, preserving UNC paths and non-command prose.
--@param text string Trimmed user input after local dispatch and credential checks.
--@param prefix string Active command marker.
--@return string Exact model message for this submission.
function M.literal(text, prefix)
    local double = prefix .. prefix
    if text:sub(1, #double) ~= double then return text end
    local quoted = text:sub(#prefix + 1)
    if M.parse(quoted, prefix) or M.reserved(quoted, prefix) then return quoted end
    return text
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
    -- Keep the unfiltered list concise and order aliases consistently after canonical names.
    for _, command in ipairs(M.names) do
        local alias = aliases[command]
        if alias and #fragment > 0 and alias:sub(1, #fragment) == fragment then matches[#matches + 1] = alias end
    end
    return matches
end

-- Suggest local command names and arguments, without reading the file system or any credentials.
--@param text string Current single-line editor draft, including any trailing space.
--@param prefix string Active marker.
--@param chat table|nil Issuing conversation with public model labels and its host's visible lists.
--@return table Suggested replacements and matching labels in display order.
function M.suggest(text, prefix, chat)
    local rows = {}
    if text:sub(1, 1) ~= prefix then return rows end
    local command, query = text:match("^.([%a]+)[ \t]+([^%s]*)$")
    if not command then
        local name, phrase = text:match("^.([%a]+)[ \t]+([^\r\n]*)$")
        if name and name:lower() == "model" then command, query = name, phrase end
    end
    if not command then
        for _, name in ipairs(M.match(text, prefix)) do
            rows[#rows + 1] = { value = prefix .. name, label = M.label(name) }
        end
        return rows
    end
    command, query = command:lower(), query:lower()
    local base = prefix .. command .. " "
    -- Keep stable positions in filtered lists. Searching by label never changes the actual number inserted.
    --@param value string|integer Stored argument or one-based source position.
    --@param label string Public caption for this item.
    --@return nil No return value.
    --@effect Appends one matching label and its canonical editor value.
    local function offer(value, label)
        local token = tostring(value)
        if token:sub(1, #query) == query or not query:match("^%d+$") and label:lower():find(query, 1, true) then
            rows[#rows + 1] = { value = base .. token, label = label:gsub("%c", " ") }
        end
    end
    if command == "theme" then
        for _, key in ipairs({ "time", "light", "dark" }) do offer(key, t(key)) end
    elseif chat then
        if command == "tab" or command == "move" then
            for i, tab in ipairs(chat.host.tabs.items) do offer(i, tab.title) end
        elseif command == "recent" then
            for i, item in ipairs(chat.host.recent or {}) do offer(i, item.title) end
        elseif command == "model" then
            for i, connection in ipairs(chat.connections or {}) do
                local label = connection.label or ""
                offer(i, label ~= "" and label .. "  ·  " .. connection.model or connection.model)
            end
        elseif command == "effort" and not chat.agent.running and chat.connections[chat.choice_index] then
            for _, level in ipairs(chat.window.levels) do offer(level, require("yaca.providers.catalog").effort_label(level)) end
        end
    end
    return rows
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
            local alias = aliases[name]
            local lookup = prefix .. name .. " " .. label .. (alias and " " .. prefix .. alias or "")
            if lookup:lower():find(query, 1, true) then
                if first then
                    local title = t(section[1]):gsub("%(&%a%)", ""):gsub("&", "")
                    parts[#parts + 1] = "## " .. title .. "\n"
                    first = false
                end
                local token = tick .. prefix .. name .. tick
                if alias then token = token .. " / " .. tick .. prefix .. alias .. tick end
                parts[#parts + 1] = "- " .. token .. "  " .. label
            end
        end
        if not first then parts[#parts + 1] = "" end
    end
    return #parts > 0 and table.concat(parts, "\n") or t("no_matches")
end

return M
