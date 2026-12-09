--[[
Author: WaterRun
Date: 2026-12-09
File: sessions.lua
Description: Stores conversations as JSON files in __yaca__/sessions so they travel with the executable, and lists them for the Open Conversation dialog.
]]

local native = require("yaca.native")
local json = require("yaca.json")
local util = require("yaca.util")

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
--@effect Replaces the session file.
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
        '"messages":' .. json.encode(json.array(session.messages)) .. "}",
    }
    return native.fs_write(path_of(data_dir, session.id), table.concat(fields, ","))
end

-- Load a session from disk.
--@param data_dir string Absolute data folder.
--@param id string Session id.
--@return table|nil Session record, or nil when missing or corrupt.
--@return string|nil Error message on failure.
function M.load(data_dir, id)
    local bytes, err = native.fs_read(path_of(data_dir, id))
    if not bytes then return nil, err end
    local record, decode_err = json.decode(bytes)
    if type(record) ~= "table" or type(record.messages) ~= "table" then return nil, decode_err or "not a yaca session" end
    record.usage = type(record.usage) == "table" and record.usage or { input = 0, output = 0 }
    for _, message in ipairs(record.messages) do
        message.content = json.value(message.content) or ""
        message.tool_calls = json.value(message.tool_calls)
    end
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
