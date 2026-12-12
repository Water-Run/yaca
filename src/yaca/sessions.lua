--[[
Author: WaterRun
Date: 2026-12-12
File: sessions.lua
Description: Stores conversations as JSON files in __yaca__/sessions so they travel with the executable, and lists them for the Open Conversation dialog.
]]

local native = require("yaca.native")
local json = require("yaca.json")
local util = require("yaca.util")
local history = require("yaca.agent.history")

local M = {}

-- Create a new empty conversation record.
--@param workspace string Absolute workspace folder.
--@return table Session with id, title, workspace, created, updated and messages.
--@effect Reads random bytes for the id.
function M.new(workspace)
    local random = native.random_bytes(4) or tostring(os.time())
    local now = os.time()
    return {
        id = os.date("%Y%m%d-%H%M%S", now) .. "-" .. util.hex(random),
        title = "",
        workspace = workspace,
        created = now,
        updated = now,
        messages = {},
        usage = { input = 0, output = 0 },
    }
end

-- Return the file path of a session.
--@param data_dir string Absolute data folder.
--@param id string Session id.
--@return string Absolute JSON path.
local function path_of(data_dir, id)
    return util.join(data_dir, "sessions\\" .. id .. ".json")
end

-- Write a session to disk.
--@param data_dir string Absolute data folder.
--@param session table Session record.
--@return boolean|nil True on success, nil on failure.
--@return string|nil Error message on failure.
--@effect Updates session.updated and attempts an atomic replacement of the session file.
--@error JSON encoding raises if the caller supplies values that cannot be serialized.
function M.save(data_dir, session)
    session.updated = os.time()
    -- Metadata goes first, in a fixed order, so list() can read titles from the file head.
    local fields = {
        '{"version":1',
        '"id":' .. json.encode(session.id),
        '"title":' .. json.encode(session.title or ""),
        '"workspace":' .. json.encode(session.workspace or ""),
        '"created":' .. json.encode(session.created),
        '"updated":' .. json.encode(session.updated),
        '"usage":' .. json.encode(json.object(session.usage)),
        '"last_input":' .. json.encode(session.last_input or json.null),
        '"messages":' .. json.encode(json.array(session.messages)) .. "}",
    }
    return native.fs_write(path_of(data_dir, session.id), table.concat(fields, ","))
end

-- Accept JSON arrays and the empty tables written for empty lists by older builds.
--@param value any Value returned by the JSON decoder.
--@return boolean True for a list, excluding the shared JSON null sentinel.
local function is_list(value)
    return type(value) == "table" and value ~= json.null and (value[1] ~= nil or next(value) == nil)
end

-- Validate a stored message and normalize optional Chat Completions fields.
--@param message any Decoded message from the private, newly read session record.
--@return boolean True when the basic fields are ready for history.restore to check tool pairings.
--@effect Maps absent or null content to empty text and null tool calls to nil on success.
local function prepare_message(message)
    if type(message) ~= "table" then return false end
    if message.role ~= "user" and message.role ~= "assistant" and message.role ~= "tool" then return false end
    local content = json.value(message.content)
    if content ~= nil and type(content) ~= "string" then return false end
    if message.role == "tool" then
        if type(message.tool_call_id) ~= "string" then return false end
        if message.is_error ~= nil and type(message.is_error) ~= "boolean" then return false end
    end
    local calls = json.value(message.tool_calls)
    if calls ~= nil and (message.role ~= "assistant" or not is_list(calls)) then return false end
    message.content = content or ""
    message.tool_calls = calls
    return true
end

-- Load a session by filename and repair missing tool outcomes without executing any action.
--@param data_dir string Absolute data folder.
--@param id string Session id.
--@return table|nil Session record, or nil when missing or corrupt.
--@return string|nil Error message on failure.
function M.load(data_dir, id)
    local bytes, err = native.fs_read(path_of(data_dir, id))
    if not bytes then return nil, err end
    local record, decode_err = json.decode(bytes)
    if type(record) ~= "table" or not is_list(record.messages) then return nil, decode_err or "not a yaca session" end
    for index, message in ipairs(record.messages) do
        if not prepare_message(message) then return nil, "invalid session message " .. index end
    end
    local messages, history_error = history.restore(record.messages)
    if not messages then return nil, history_error end
    record.messages = messages
    record.id = id
    record.title = type(record.title) == "string" and record.title or ""
    record.workspace = type(record.workspace) == "string" and record.workspace or ""
    local usage = type(record.usage) == "table" and record.usage or {}
    record.usage = { input = math.tointeger(usage.input) or 0, output = math.tointeger(usage.output) or 0 }
    record.last_input = math.tointeger(record.last_input)
    return record
end

-- Read a string field from the start of a session file without decoding the whole file.
--@param head string First bytes of a session file.
--@param key string Field name written by save().
--@return string Decoded field value, or an empty string when absent.
function M.head_string(head, key)
    local marker = '"' .. key .. '":"'
    local start = head:find(marker, 1, true)
    if not start then return "" end
    local position = start + #marker
    while position <= #head do
        local character = head:sub(position, position)
        if character == "\\" then
            position = position + 2
        elseif character == '"' then
            return json.decode(head:sub(start + #marker - 1, position)) or ""
        else
            position = position + 1
        end
    end
    return ""
end

-- List saved sessions, newest first.
--@param data_dir string Absolute data folder.
--@return table Array of {id, title, updated, workspace} summaries.
function M.list(data_dir)
    local result = {}
    for _, entry in ipairs(native.fs_list(util.join(data_dir, "sessions")) or {}) do
        local id = entry.name:match("^(.+)%.json$")
        if id and not entry.dir then
            local head = native.fs_read(path_of(data_dir, id), 4096) or ""
            local title = M.head_string(head, "title")
            local workspace = M.head_string(head, "workspace")
            result[#result + 1] = { id = id, title = title, updated = entry.mtime, workspace = workspace }
        end
    end
    table.sort(result, M.newer)
    return result
end

-- Order session summaries newest first.
--@param left table First summary.
--@param right table Second summary.
--@return boolean True when left was updated later.
function M.newer(left, right)
    return left.updated > right.updated
end

-- Delete a saved session.
--@param data_dir string Absolute data folder.
--@param id string Session id.
--@return boolean|nil True on success, nil on failure.
--@return string|nil Error message on failure.
--@effect Removes the session file.
function M.delete(data_dir, id)
    return native.fs_remove(path_of(data_dir, id))
end

return M
