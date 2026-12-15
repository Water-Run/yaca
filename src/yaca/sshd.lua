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
    if ok then
        M.password = password
        M.watch(M.sink)
    end
    sound.play(ok and "ssh_start" or "ssh_error")
    return ok, err
end

-- Stop the listener, disconnect every client and end their processes.
--@param none No arguments.
--@return boolean True when all server threads ended in time.
--@effect Terminates SSH sessions and their child processes.
function M.stop()
    local running = native.sshd_status().running
    local stopped = native.sshd_stop()
    if running then sound.play(stopped and "ssh_stop" or "ssh_error") end
    return stopped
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

-- Read only local port fields. An address, a remote port or a number in a program path is not evidence.
--@param output string Complete netsh listing decoded from the system console code page.
--@param port integer Current local listener port.
--@param modern boolean True for the advanced firewall rule listing.
--@param code integer Process exit status.
--@return string matched, other_port, missing or unknown. Rule presence cannot prove network reachability.
function M.rule_state(output, port, modern, code)
    local seen = false
    for raw in output:gmatch("[^\r\n]+") do
        local line = raw:lower():gsub("：", ":")
        local value
        if modern then
            value = line:match("^%s*local%s*port%s*:%s*(%d+)%s*$") or line:match("^%s*本地端口%s*:%s*(%d+)%s*$")
        elseif line:find("yaca ssh", 1, true) then
            value = line:match("^%s*(%d+)%s+tcp%s")
        end
        if value then
            seen = true
            if tonumber(value) == port and code == 0 then return "matched" end
        end
    end
    if seen and code == 0 then return "other_port" end
    local lower = output:lower()
    if lower:find("no rules match", 1, true) or lower:find("没有与指定标准相匹配的规则", 1, true)
        or (not modern and code == 0 and not lower:find("yaca ssh", 1, true)) then return "missing" end
    return "unknown"
end

-- Query the local rule without elevation or leaving a stalled read-only process alive.
--@param port integer Port the rule should open.
--@param done function Receives a rule status, unsupported, unknown or timeout.
--@return function|nil Cancel function when the query started, nil on immediate completion.
--@effect Runs a bounded netsh lookup in the background. Cancellation detaches the observer.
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
    local output, active, timer = {}, true, nil
    -- Retire this query before cancellation can deliver a late native event.
    --@param none Captures only the query's worker and timer.
    --@return nil No return value.
    --@effect Stops the owned lookup and unregisters both callbacks.
    local function cancel()
        if not active then return end
        active = false
        sched.off("proc", id)
        if timer then timer() end
        native.proc_kill(id)
    end
    -- An unavailable firewall service must not indefinitely block a fresh check.
    --@param none Uses this query's callback.
    --@return nil No return value.
    --@effect Cancels only the read-only query and reports its timeout once.
    local function expired()
        if active then cancel() done("timeout") end
    end
    local armed, handle = pcall(sched.after, 30000, expired)
    if not armed then cancel() done("unknown") return end
    timer = handle
    -- Collect the listing and decide when netsh exits.
    --@param event table Native proc event ("data" or "exit").
    --@return nil No return value.
    --@effect Stops the timer and reports only the still-current result.
    sched.on("proc", id, function(event)
        if not active then return end
        if event.type == "data" then
            if #output < 256 then output[#output + 1] = event.data end
        elseif event.type == "exit" then
            active = false
            sched.off("proc", id)
            timer()
            local text = table.concat(output)
            if not utf8.len(text) then text = native.text_decode(text, "oem") or "" end
            done(M.rule_state(text, port, modern, event.number))
        end
    end)
    return cancel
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

local cues = { connect = "ssh_connect", login = "ssh_signin", reject = "ssh_reject",
    disconnect = "ssh_disconnect", full = "ssh_full", stopped = "ssh_error" }

-- Route server events whether started from the model or the settings page.
--@param sink function|nil Called as sink(event); nil removes the listener.
--@return nil No return value.
--@effect Registers or removes the scheduler sink for the "sshd" source.
function M.watch(sink)
    M.sink = sink
    -- Keep server notifications active when the page no longer listens.
    --@param event table Native "sshd" event.
    --@return nil No return value.
    --@effect Plays the corresponding cue and forwards changes to the open page.
    sched.on("sshd", 0, function(event)
        local cue = cues[event.type]
        if cue then sound.play(cue) end
        if M.sink then M.sink(event) end
    end)
end

return M
