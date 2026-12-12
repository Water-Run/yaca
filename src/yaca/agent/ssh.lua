--[[
Author: WaterRun
Date: 2026-12-12
File: ssh.lua
Description: Resolve configured SSH targets by unique alias. User notes, RDP records, host pins and local authentication material never become model arguments.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")
local util = require("yaca.util")
local M = {}

-- Decode an OpenSSH SHA256 fingerprint without accepting MD5 or a shortened hash.
--@param value string Public server fingerprint obtained independently by the user.
--@return string|nil Exact 32-byte pin or nil on invalid input.
function M.pin(value)
    local raw = value:match("^SHA256:([A-Za-z0-9+/]+)=?$")
    if not raw or #raw ~= 43 then return nil end
    local ok, bytes = pcall(native.base64, raw .. "=", true)
    if ok and #bytes == 32 and native.base64(bytes, false) == raw .. "=" then return bytes end
end

-- Validate all public endpoint properties independently from user authentication.
--@param target table|nil Local endpoint with alias, host, port, user, key path and fingerprint.
--@return boolean True for a configured, pinned endpoint.
function M.valid(target)
    return target ~= nil and (not target.kind or target.kind == "ssh") and target.alias ~= nil
        and #target.alias <= 48 and target.alias:match("^[%w_.%-]+$") ~= nil
        and target.host ~= "" and #target.host <= 255 and not target.host:find("[%s%c/\\@]")
        and target.user ~= "" and not target.user:find("[%c]") and target.port ~= nil
        and target.port > 0 and target.port <= 65535 and math.type(target.port) == "integer"
        and (target.key == "" or util.is_absolute(target.key)) and M.pin(target.fingerprint) ~= nil
end

-- Advertise SSH only for a fixed endpoint with a local authentication method.
--@param target table|nil User-managed endpoint.
--@return boolean True when a command can be proposed.
function M.ready(target)
    return M.valid(target) and (target.key ~= "" or (target.secret or "") ~= "")
end

-- Resolve a unique, ready SSH endpoint, refusing ambiguous aliases even in a hand-edited INI.
--@param rows table|nil Ordered remote records or a legacy SSH target.
--@param alias string Requested alias.
--@return table|nil Matching endpoint. RDP and unavailable records are never eligible.
function M.target(rows, alias)
    if not rows or not alias then return nil end
    if rows.alias then rows = { rows } end
    local found
    for _, row in ipairs(rows) do
        if row.alias:lower() == alias:lower() then
            if found then return nil end
            found = row
        end
    end
    if M.ready(found) then return found end
end

-- List only the ready, unambiguous aliases that may be presented to the model.
--@param rows table|nil Configured remote connection catalog.
--@return table Public SSH aliases, in configuration order.
function M.aliases(rows)
    if not rows then return {} end
    if rows.alias then rows = { rows } end
    local names = {}
    for _, row in ipairs(rows) do
        if M.target(rows, row.alias) == row then names[#names + 1] = row.alias end
    end
    return names
end

-- Let the model read the selected user's instructions before sending any remote command.
--@param context table Tool context for one turn, with an ephemeral set of acknowledged profiles.
--@param alias string Explicitly requested alias.
--@return string|nil Target-specific instructions on first use, nil when ready to authorize a command.
--@effect Marks only this profile in this turn. Does not open a socket or expose local notes.
function M.instructions(context, alias)
    local target = M.target(context.ssh, alias)
    if not target or not target.prompt or target.prompt == "" then return end
    context.introduced = context.introduced or {}
    if context.introduced[target] then return end
    context.introduced[target] = true
    return "No command has run. Read these user instructions for SSH target " .. target.alias ..
        " only. Check the intended command against them and request it again if appropriate.\n" .. target.prompt
end

-- Check the requested alias and start a single, noninteractive SSH exec channel.
--@param context table Current task, with SSH settings and a cancellation registrar.
--@param args table Alias, command and optional time limit validated against the tool schema.
--@return string Bounded UTF-8 output and exit status or an error without the authentication material.
--@return boolean True on error or nonzero remote exit.
--@effect Reads a local key if configured, opens one pinned connection and waits through the scheduler.
function M.run(context, args)
    local target = M.target(context.ssh, args.target)
    if not target then return "SSH target unavailable.", true end
    if not args.command:find("%S") or args.command:find("%z") then return "Invalid SSH command.", true end
    local key
    if target.key ~= "" then
        local truncated
        key, truncated = native.fs_read(target.key, 128 * 1024)
        if not key or truncated or #key == 0 then return "Cannot read configured SSH key.", true end
    end
    local seconds = math.min(1800, math.max(1, math.tointeger(args.timeout) or 120))
    local id, err = native.ssh_start({ host = target.host, port = target.port, user = target.user,
        pin = M.pin(target.fingerprint), key = key, secret = target.secret, request = args.command,
        timeout_ms = seconds * 1000 })
    key = nil
    if not id then return tostring(err), true end
    local channel, chunks, size = "ssh:" .. id, {}, 0
    -- Collect bounded output from the network job and release its event sink on completion.
    --@param event table Worker output, terminal status or network error.
    --@return nil No return value.
    --@effect Resumes only this SSH command, leaving model and update requests alone.
    sched.on("http", id, function(event)
        if event.type == "data" then
            if size < 128 * 1024 then chunks[#chunks + 1] = event.data end
            size = size + #event.data
        else
            sched.off("http", id)
            sched.wake(channel, event.type == "done" and event.number or nil, event.data)
        end
    end)
    -- Request cancellation of this connection without retrying the remote command.
    --@param none Uses the private worker id.
    --@return nil No return value.
    --@effect Signals the worker, which closes its channel and socket.
    context.set_canceller(function() native.http_cancel(id) end)
    local code, failure = sched.wait(channel)
    context.set_canceller(nil)
    if not code then return tostring(failure or "SSH connection failed"), true end
    local output = util.clip_middle(util.valid_utf8(table.concat(chunks)), 29500)
    if size > 128 * 1024 then output = output .. "\n[output truncated]" end
    return output .. "\n[exit code " .. code .. "]", code ~= 0
end

return M
