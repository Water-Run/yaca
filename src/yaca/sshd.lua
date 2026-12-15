--[[
Author: WaterRun
Date: 2026-12-15
File: sshd.lua
Description: Control of the optional temporary SSH server. Wraps the native listener, keeps the password only in memory for this run and stores the host key as sshd_host_key in the data folder.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")
local util = require("yaca.util")
local sound = require("yaca.sound")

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

-- Publish a password only after the corresponding listener actually starts.
--@param settings table Loaded settings with data_dir.
--@param port integer TCP port from 1 to 65535.
--@param user string Login name, compared without ASCII case.
--@param password string Login password, kept in this module for the current run only.
--@param loopback boolean|nil True to accept only local connections, as the tests do.
--@return boolean|nil True when the listener runs.
--@return string|nil Failure message.
--@effect Starts native threads and may write the host key file.
function M.start(settings, port, user, password, loopback)
    local ok, err = native.sshd_start(port, user, password, M.key_path(settings), loopback == true)
    if ok then M.password = password end
    return ok, err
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
    M.password = ""
end

-- Connect to the listener from this computer and read its identification line.
--@param port integer Listening port.
--@return string|nil Identification line such as SSH-2.0-yaca.
--@return string|nil "refused", "no answer", "closed", "not ssh" or "network unavailable" on failure.
function M.check(port)
    return native.sshd_probe(port)
end

-- List the IPv4 addresses other computers can use to reach this one.
--@param none No arguments.
--@return table Dotted addresses, loopback excluded.
function M.addresses()
    return native.sshd_addresses()
end

-- Find out whether Windows Firewall has the inbound rule for this program, without administrator rights.
--@param port integer Port the rule should open.
--@param done function Receives "allowed", "other_port", "missing", "unsupported" or "unknown".
--@return nil No return value.
--@effect Runs netsh once in the background; Windows 2000 has no built-in firewall.
function M.firewall_state(port, done)
    local info = native.sys_info()
    local major, minor = info.major or 0, info.minor or 0
    if major < 5 or major == 5 and minor == 0 then done("unsupported") return end
    local system = (os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32"
    local modern = major >= 6
    local command = '"' .. system .. '\\netsh.exe" ' ..
        (modern and 'advfirewall firewall show rule name="yaca SSH" verbose' or "firewall show portopening")
    local id = native.proc_start(command, system)
    if not id then done("unknown") return end
    local output = {}
    -- Collect the listing and decide when netsh exits.
    --@param event table Native proc event ("data" or "exit").
    --@return nil No return value.
    --@effect Calls done exactly once.
    sched.on("proc", id, function(event)
        if event.type == "data" then
            if #output < 256 then output[#output + 1] = event.data end
        elseif event.type == "exit" then
            sched.off("proc", id)
            local text = table.concat(output)
            local listed = modern and event.number == 0 or not modern and text:find("yaca SSH", 1, true)
            if not listed then done("missing") return end
            done(text:find("%f[%d]" .. port .. "%f[%D]") and "allowed" or "other_port")
        end
    end)
end

-- Add or remove the inbound firewall rule through an elevated netsh run.
--@param action string "allow" or "remove".
--@param port integer Server port.
--@param done function Receives true when netsh reported success.
--@return boolean|nil True when the elevated run started.
--@return string|nil "cancelled", "unsupported" or a Windows error.
--@effect Shows the Windows elevation prompt.
function M.firewall(action, port, done)
    local id, err = native.sshd_firewall(action, port)
    if not id then return nil, err end
    -- Report the exit code of the elevated command.
    --@param event table Native "sshd_firewall" event with the exit code in number.
    --@return nil No return value.
    sched.on("sshd_firewall", id, function(event)
        sched.off("sshd_firewall", id)
        done(event.number == 0)
    end)
    return true
end

-- Deliver connect, login, reject and disconnect events to one listener, replacing any previous one.
--@param sink function|nil Called as sink(event); nil removes the listener.
--@return nil No return value.
--@effect Registers or removes the scheduler sink for the "sshd" source.
function M.watch(sink)
    M.sink = sink
    -- One permanent dispatcher: a sign-in sounds even when the settings page is closed.
    --@param event table Native "sshd" event.
    --@return nil No return value.
    --@effect Plays the sign-in cue and forwards the event to the page, if one listens.
    sched.on("sshd", 0, function(event)
        if event.type == "login" then sound.play("ssh_signin") end
        if M.sink then M.sink(event) end
    end)
end

return M
