--[[
Author: WaterRun
Date: 2026-12-12
File: remote.lua
Description: Typed remote profiles shared by Settings, the SSH tool and the interactive Remote Desktop launcher. Notes, endpoints and authentication data never become advertised tool descriptions.
]]

local ini = require("yaca.ini")
local util = require("yaca.util")
local ssh = require("yaca.agent.ssh")
local M = { limit = 128 }
local fields = { { "alias", "Alias" }, { "host", "Host" }, { "port", "Port" }, { "user", "User" },
    { "fingerprint", "HostKey" }, { "key", "PrivateKey" }, { "note", "Note" }, { "kind", "Type" },
    { "prompt", "Instructions" } }

-- Return an empty editable record without sharing any credentials.
--@param kind string|nil Either ssh or rdp.
--@return table Defaults for a new endpoint.
function M.blank(kind)
    return { kind = kind or "ssh", alias = "", host = "", port = kind == "rdp" and 3389 or 22,
        user = "", fingerprint = "", key = "", note = "", prompt = "", secret = "" }
end

-- Validate a host for the Windows client without accepting switches, URI syntax or shell expressions.
--@param host string Hostname, IPv4 address or IPv6 literal.
--@return boolean True for a single host, excluding ports and command arguments.
function M.host(host)
    if type(host) ~= "string" or #host > 255 then return false end
    if host:match("^[%w][%w%.%-_]*$") then return true end
    local value = host:match("^%[([%x:%.]+)%]$") or host
    return value:match("^[%x:%.]+$") ~= nil and value:find(":", 1, true) ~= nil
end

-- Validate an endpoint and reject an alias already used by another SSH or RDP entry.
--@param rows table Local profiles.
--@param index integer Edited row or zero while adding.
--@param row table Candidate values.
--@return string|nil Localizable error key, or nil for a usable profile.
function M.issue(rows, index, row)
    if not row.alias:match("^[%w_.%-]+$") or #row.alias > 48 then return "alias_bad" end
    if #(row.prompt or "") > 4096 then return "remote_prompt_long" end
    if not row.port or math.type(row.port) ~= "integer" or row.port < 1 or row.port > 65535 then return "port_bad" end
    if row.kind == "rdp" then
        if not M.host(row.host) then return "rdp_bad" end
    elseif row.kind ~= "ssh" or not ssh.valid(row) then return "ssh_invalid" end
    for i, target in ipairs(rows) do
        if i ~= index and target.alias:lower() == row.alias:lower() then return "alias_duplicate" end
    end
    if index == 0 and #rows >= M.limit then return "model_limit" end
end

-- Read numbered remote profiles. Unrecognized types cannot become SSH targets.
--@param document table Parsed portable INI.
--@return table Ordered records with no passwords.
function M.read(document)
    local count = math.min(M.limit, tonumber(ini.get(document, "Remote", "Count") or "") or 0)
    local result = {}
    for i = 1, count do
        local name = "Remote." .. i
        local row = M.blank(ini.get(document, name, "Type") or "invalid")
        for _, field in ipairs(fields) do row[field[1]] = ini.get(document, name, field[2]) or row[field[1]] end
        row.prompt = row.prompt:gsub("%%0A", "\n"):gsub("%%25", "%%")
        row.port = math.tointeger(tonumber(row.port) or 0) or 0
        result[#result + 1] = row
    end
    return result
end

-- Serialize only public properties and clear obsolete slots on deletion.
--@param doc table Private candidate INI.
--@param rows table Current remote profiles.
--@return nil No return value.
--@effect Updates the candidate without writing passwords or private key passphrases.
function M.write(doc, rows)
    local old = math.min(M.limit, tonumber(ini.get(doc, "Remote", "Count") or "") or 0)
    if #rows > 0 or ini.get(doc, "Remote", "Count") then ini.set(doc, "Remote", "Count", #rows) end
    for i = 1, math.max(old, #rows) do
        local name = "Remote." .. i
        for _, field in ipairs(fields) do
            local key = field[1]
            local value = rows[i] and rows[i][key] or ""
            if key == "prompt" then value = util.lf(value):gsub("%%", "%%25"):gsub("\n", "%%0A") end
            if rows[i] and rows[i].kind == "rdp" and (key == "fingerprint" or key == "key" or key == "user") then
                value = ""
            end
            ini.set(doc, name, field[2], util.trim(tostring(value)))
        end
    end
end

return M
