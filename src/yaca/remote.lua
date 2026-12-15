--[[
Author: WaterRun
Date: 2026-12-15
File: remote.lua
Description: Typed remote profiles shared by Settings, the SSH tool and the interactive Remote Desktop launcher. Notes, endpoints and authentication data never become advertised tool descriptions.
]]

local ini = require("yaca.ini")
local native = require("yaca.native")
local util = require("yaca.util")
local ssh = require("yaca.agent.ssh")
local M = { limit = 128 }
-- These launch identities belong only to this process. Never write one to a profile or a model request.
local desktops = {}
local fields = { { "alias", "Alias" }, { "host", "Host" }, { "port", "Port" }, { "user", "User" },
    { "fingerprint", "HostKey" }, { "key", "PrivateKey" }, { "note", "Note" }, { "kind", "Type" },
    { "prompt", "Instructions" } }

-- Return an empty editable record without sharing any credentials.
--@param kind string|nil Either ssh or rdp.
--@return table Defaults for a new endpoint.
function M.blank(kind)
    return { kind = kind or "ssh", alias = "", host = "", port = kind == "rdp" and 3389 or 22,
        user = "", fingerprint = "", key = "", note = "", prompt = "", secret = "", auto_view = false }
end

-- Check dotted decimal before treating a numeric literal as a DNS name.
--@param value string Address without brackets or port.
--@return boolean True for four decimal octets in range.
local function ipv4(value)
    local n = 0
    for part in (value .. "."):gmatch("(.-)%.") do
        if not part:match("^%d%d?%d?$") or tonumber(part) > 255 then return false end
        n = n + 1
    end
    return n == 4
end

-- Count hexadecimal groups and the optional final IPv4 pair in an IPv6 literal.
--@param value string Unbracketed address, without scope names or a separate port.
--@return boolean True for eight groups or a single valid compression gap.
local function ipv6(value)
    if not value:match("^[%x:%.]+$") or value:find(":::", 1, true) then return false end
    if value:find(".", 1, true) then
        local tail = value:match(":([%d%.]+)$")
        if not tail or not ipv4(tail) then return false end
        value = value:sub(1, -#tail - 1) .. "0:0"
    end
    if value:match("^:[^:]") or value:match("[^:]:$") then return false end
    local _, gaps = value:gsub("::", "")
    local count = 0
    for part in value:gmatch("[^:]+") do
        if #part > 4 then return false end
        count = count + 1
    end
    return gaps == 0 and count == 8 or gaps == 1 and count < 8
end

-- Validate a host for the Windows client without accepting switches, URI syntax or shell expressions.
--@param host string Hostname, IPv4 address or IPv6 literal.
--@return boolean True for a single host, excluding ports and command arguments.
function M.host(host)
    if type(host) ~= "string" or host == "" or #host > 255 then return false end
    if host:find(":", 1, true) then return ipv6(host:match("^%[(.+)%]$") or host) end
    if host:find(".", 1, true) and host:match("^[%d%.]+$") then return ipv4(host) end
    local name = host:gsub("%.$", "")
    if not name:match("^[%w][%w%.%-_]*$") or name:find("..", 1, true) then return false end
    for part in name:gmatch("[^.]+") do
        if #part > 63 or part:match("^%-") or part:match("%-$") then return false end
    end
    return true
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
    elseif row.kind == "ssh" then
        if row.host == "" or #row.host > 255 or row.host:find("[%s%c/\\@]") or
            (row.host:find(":", 1, true) and not ipv6(row.host)) then return "ssh_host_bad" end
        if row.user == "" or row.user:find("%c") then return "ssh_user_bad" end
        if not ssh.pin(row.fingerprint) then return "ssh_pin_bad" end
        if row.key ~= "" and not util.is_absolute(row.key) then return "ssh_key_bad" end
        if not ssh.valid(row) then return "ssh_invalid" end
    else return "ssh_invalid" end
    for i, target in ipairs(rows) do
        if i ~= index and target.alias:lower() == row.alias:lower() then return "alias_duplicate" end
    end
    if index == 0 and #rows >= M.limit then return "remote_limit" end
end

-- Resolve an unambiguous RDP alias, checking the actual record again at the dispatch boundary.
--@param rows table|nil Named remote profiles shared by the application.
--@param alias string|nil Alias requested by the user or model.
--@return table|nil Validated RDP record, never an SSH profile or substituted host.
function M.desktop(rows, alias)
    if type(alias) ~= "string" then return nil end
    for index, row in ipairs(rows or {}) do
        if row.kind == "rdp" and row.alias:lower() == alias:lower() and not M.issue(rows, index, row) then return row end
    end
end

-- Return only public aliases for usable desktop connections.
--@param rows table|nil Saved profiles with possible duplicate names.
--@return table Names in profile order, empty when the Windows client is unavailable.
--@effect Checks the fixed system path without launching anything or performing a network lookup.
function M.desktops(rows)
    local aliases = {}
    for _, row in ipairs(rows or {}) do
        if row.kind == "rdp" and M.desktop(rows, row.alias) == row then aliases[#aliases + 1] = row.alias end
    end
    if #aliases > 0 and not native.ui_rdp() then return {} end
    return aliases
end

-- Start the interactive Windows client for a checked target, without passing authentication data.
--@param row table Named RDP profile resolved immediately before dispatch.
--@return boolean|nil True after process creation, nil for invalid inputs or Windows errors.
--@return string|nil Diagnostic without any credentials.
--@effect Launches mstsc.exe with the host and port only. Does not establish or verify a login.
function M.connect(row)
    if not row or row.kind ~= "rdp" or M.issue({ row }, 1, row) then return nil, "Invalid RDP connection" end
    local host = row.host
    if host:find(":", 1, true) and host:sub(1, 1) ~= "[" then host = "[" .. host .. "]" end
    local ok, identity = native.ui_rdp(host, row.port)
    if not ok then return nil, identity end
    desktops[row.alias:lower()] = identity and { host = row.host, port = row.port, identity = identity } or nil
    return true
end

-- Print the last client launched for this exact saved destination.
--@param row table Saved RDP profile selected for preview.
--@return string|nil Bounded PNG, or nil for a stale alias, closed window or unsupported client.
--@return string|nil Optional local failure detail that never enters a model request.
--@effect Asks the matching remote presentation window for one in-memory frame.
function M.snapshot(row)
    if not row or row.kind ~= "rdp" then return nil end
    local entry = desktops[row.alias:lower()]
    if not entry or entry.host ~= row.host or entry.port ~= row.port then return nil end
    return native.ui_rdp_snapshot(entry.identity)
end

-- Read numbered remote profiles. Unrecognized types cannot become SSH targets.
--@param document table Parsed portable INI.
--@return table Ordered records with no passwords.
function M.read(document)
    local count = ini.count(document, "Remote.", M.limit) or 0
    local result = {}
    for i = 1, count do
        local name = "Remote." .. i
        local row = M.blank(ini.get(document, name, "Type") or "invalid")
        for _, field in ipairs(fields) do row[field[1]] = ini.get(document, name, field[2]) or row[field[1]] end
        row.prompt = row.prompt:gsub("%%0A", "\n"):gsub("%%25", "%%")
        row.port = math.tointeger(tonumber(row.port) or 0) or 0
        row.auto_view = row.kind == "rdp" and ini.get(document, name, "AutoView") == "1"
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
    ini.prune(doc, "Remote.", #rows)
    for i, row in ipairs(rows) do
        local name = "Remote." .. i
        ini.set(doc, name, "AutoView", row.kind == "rdp" and row.auto_view == true and "1" or nil)
        for _, field in ipairs(fields) do
            local key = field[1]
            local value = row[key] or ""
            if key == "prompt" then value = util.lf(value):gsub("%%", "%%25"):gsub("\n", "%%0A") end
            if row.kind == "rdp" and (key == "fingerprint" or key == "key" or key == "user") then
                value = ""
            end
            value = util.trim(tostring(value))
            ini.set(doc, name, field[2], value ~= "" and value or nil)
        end
    end
end

return M
