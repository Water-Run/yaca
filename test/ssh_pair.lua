--[[
Author: WaterRun
Date: 2026-12-15
File: ssh_pair.lua
Description: Exercise the bundled client and server together on an ephemeral loopback listener, without a system SSH client, firewall changes or user credentials.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local sched = require("yaca.sched")
local ssh = require("yaca.agent.ssh")
local server = require("yaca.sshd")
local f = require("test.fixture")

-- Let the bounded client manage its own timeout.
--@param cancel function|nil Client cancellation hook.
--@return nil No return value.
local function ignore(cancel) end

-- Start a test-only server and verify a single pinned, noninteractive command.
--@param root string Isolated installation, unused by the network test.
--@param data string Fresh host key directory.
--@return nil No return value.
--@effect Binds only IPv4 loopback, executes a fixed echo and stops all owned sessions.
--@error Rejects stale state, a missing fingerprint, failed command or a listener left running.
local function exercise(root, data)
    local settings = { data_dir = data }
    local user, password = "fixture", server.generate()
    local started, port
    assert(not server.fingerprint(settings))
    for _ = 1, 5 do
        port = 40000 + string.unpack("<I2", native.random_bytes(2)) % 20000
        started = server.start(settings, port, user, password, true)
        if started then break end
    end
    assert(started and server.status().running, "private listener failed")
    assert(not server.start(settings, port, user, server.generate(), true) and server.password == password)
    local pin = assert(server.fingerprint(settings))
    assert(server.check(port):match("^SSH%-2%.0%-yaca"))
    local target = { host = "127.0.0.1", alias = "private", port = port, kind = "ssh", user = user,
        key = "", fingerprint = pin, secret = password }
    local context = { ssh = { target }, set_canceller = ignore }
    assert(ssh.target(context.ssh, "PRIVATE") == target)
    target.fingerprint = "SHA256:" .. string.rep("A", 43)
    local denied, rejected = ssh.run(context, { target = "private", command = "echo UNEXPECTED", timeout = 12 })
    assert(rejected and denied:find("host key mismatch", 1, true), "mismatched host key not rejected")
    target.fingerprint = pin
    local response, failed = ssh.run(context, { target = "private", command = "echo YACA_LOCAL_OK", timeout = 12 })
    assert(not failed and response:find("YACA_LOCAL_OK", 1, true) and response:find("exit code 0", 1, true),
        failed and response or "unexpected loopback response")
    assert(server.stop() and not server.status().running)
    assert(server.fingerprint(settings) == pin and not server.check(port))
end

-- Run one private client/server pair in the normal native event loop.
--@param none Uses this test's program and scratch root.
--@return nil No return value.
--@effect Releases the private listener and exits the event loop after the test.
--@error Propagates the failed check to the scheduler.
local function run()
    f.case("Bundled SSH loopback", exercise)
    server.shutdown()
    native.ui_quit(0)
end

-- Always terminate the private server when a scheduled assertion fails.
--@param message string Test diagnostic without passwords or application data.
--@return nil No return value.
--@effect Tears down the owned job and reports failure.
local function failed(message)
    server.shutdown()
    io.stderr:write(tostring(message), "\n")
    native.ui_quit(1)
end

native.ui_init()
native.events_set_handler(sched.dispatch)
sched.spawn(run, failed)
os.exit(native.ui_run())
