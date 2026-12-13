--[[
Author: WaterRun
Date: 2026-12-14
File: sshd.lua
Description: Control of the optional temporary SSH server. Wraps the native listener, keeps the password only in memory for this run and stores the host key as sshd_host_key in the data folder.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")
local util = require("yaca.util")

local M = { DEFAULT_PORT = 2222, KEY_NAME = "sshd_host_key", password = "" }

-- Letters and digits without the easily confused 0, 1, I, O and l.
local ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"

-- Locate the host key in the portable data folder.
--@param settings table Loaded settings with data_dir.
--@return string Absolute path of the key file.
function M.key_path(settings)
    return util.join(settings.data_dir, M.KEY_NAME)
end

-- Suggest the Windows account name as the login name.
--@param none No arguments.
--@return string Current user name, or an empty string when Windows does not report one.
function M.default_user()
    return native.sys_info().user or ""
end

-- Create a random password from the unambiguous alphabet, sampling without modulo bias.
--@param length integer|nil Number of characters, 12 by default.
--@return string New password.
--@error Raises when the system random generator fails.
function M.generate(length)
    length = length or 12
    local size = #ALPHABET
    local limit = 256 - 256 % size
    local out = {}
    while #out < length do
        local bytes = assert(native.random_bytes(64))
        for i = 1, #bytes do
            local value = bytes:byte(i)
            if value < limit and #out < length then
                local index = value % size + 1
                out[#out + 1] = ALPHABET:sub(index, index)
            end
        end
    end
    return table.concat(out)
end

-- Start listening on all IPv4 addresses. The host key is created on the first start.
--@param settings table Loaded settings with data_dir.
--@param port integer TCP port from 1 to 65535.
--@param user string Login name, compared without ASCII case.
--@param password string Login password, kept in this module for the current run only.
--@param loopback boolean|nil True to accept only local connections, as the tests do.
--@return boolean|nil True when the listener runs.
--@return string|nil Failure message.
--@effect Starts native threads and may write the host key file.
function M.start(settings, port, user, password, loopback)
    M.password = password
    return native.sshd_start(port, user, password, M.key_path(settings), loopback == true)
end

-- Stop the listener, disconnect every client and end their processes.
--@param none No arguments.
--@return boolean True when all server threads ended in time.
--@effect Terminates SSH sessions and their child processes.
function M.stop()
    return native.sshd_stop()
end

-- Report the server state.
--@param none No arguments.
--@return table running, port, sessions, connections, fingerprint, last_error, note and peer.
function M.status()
    return native.sshd_status()
end

-- Return the host key fingerprint, preferring the running server and never creating a key.
--@param settings table Loaded settings with data_dir.
--@return string|nil OpenSSH style "SHA256:..." text, or nil before the first start.
function M.fingerprint(settings)
    local state = native.sshd_status()
    if state.running and state.fingerprint ~= "" then return state.fingerprint end
    return (native.sshd_fingerprint(M.key_path(settings)))
end

-- Stop the server at application exit after detaching the page listener, so no event reaches a destroyed window.
--@param none No arguments.
--@return nil No return value.
--@effect Removes the event sink, disconnects clients and ends their processes.
function M.shutdown()
    sched.off("sshd", 0)
    native.sshd_stop()
end

-- Deliver connect, login, reject and disconnect events to one listener, replacing any previous one.
--@param sink function|nil Called as sink(event); nil removes the listener.
--@return nil No return value.
--@effect Registers or removes the scheduler sink for the "sshd" source.
function M.watch(sink)
    if sink then sched.on("sshd", 0, sink) else sched.off("sshd", 0) end
end

return M
