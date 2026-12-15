--[[
Author: WaterRun
Date: 2026-12-15
File: ssh.lua
Description: Verify the native client against a private loopback fixture. No user profile, external address or actual command interpreter is involved.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local sched = require("yaca.sched")
local ssh = require("yaca.agent.ssh")
local tools = require("yaca.agent.tools")
local target = { host = "127.0.0.1", alias = "fixture", port = assert(tonumber(arg[1])),
    user = "fixture", fingerprint = arg[2], key = "", secret = "fixture-only" }

-- The loopback fixture has a fixed timeout and does not expose a stop button.
--@param cancel function|nil Cancellation hook registered during the request.
--@return nil No return value.
local function ignore(cancel) end

-- Test wrong-host rejection before authentication, then command output and exit status.
--@param none Uses the loopback port and expected server key supplied by the isolated libssh fixture.
--@return nil No return value.
--@effect Opens only local test sessions. Never invokes a remote command interpreter.
--@error Raises on accidental exposure, pin bypass or lost output.
local function exercise()
    local context = { ssh = { target }, set_canceller = ignore }
    assert(ssh.ready(target))
    local definitions = tools.definitions("standard", nil, {}, context.ssh)
    assert(#definitions == 10 and definitions[10].name == "ssh")
    assert(not require("yaca.json").encode(definitions):find("fixture-only", 1, true))
    assert(#tools.definitions("readonly", nil, {}, context.ssh) == 3)
    local args = { command = "fixture-message", target = "fixture", timeout = 10 }
    target.fingerprint = "SHA256:" .. string.rep("A", 43)
    local message, denied = ssh.run(context, args)
    assert(denied and message:find("host key mismatch"), message)
    target.fingerprint = arg[2]
    local output, error_status = ssh.run(context, args)
    assert(not error_status and output:find("fixture response") and output:find("exit code 0"), output)
    if arg[3] then
        target.key, target.secret = arg[3], nil
        output, error_status = ssh.run(context, args)
        assert(not error_status and output:find("fixture response"), output)
    end
    print("SSH: host pin, tool filtering, authentication, output and exit status PASS")
    native.ui_quit(0)
end

-- Surface any failed expectation to the test driver.
--@param message string Scheduler traceback.
--@return nil No return value.
--@effect Exits the private event loop with a failure status.
local function failed(message)
    print(message)
    native.ui_quit(1)
end

native.ui_init()
native.events_set_handler(sched.dispatch)
sched.spawn(exercise, failed)
os.exit(native.ui_run())
