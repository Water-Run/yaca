--[[
Author: WaterRun
Date: 2026-12-15
File: ssh_sounds.lua
Description: Check notification routing with a private loopback SSH client and server, recording event names without opening an audio device.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local driver = require("yaca.test")
local sched = require("yaca.sched")
local config = require("yaca.config")
local fs = require("yaca.fsx")
local util = require("yaca.util")
local op = driver.op
local output = util.dirname(native.fs_exe_path())
assert(util.is_within(output, native.fs_full_path("build")) and util.basename(output):match("^display%-%x+$"))
local data = config.data_dir()
assert(not native.fs_stat(data) and fs.mkdirs(data), "fresh display fixture required")
driver.observe_self()
local lang = arg[1] == "en" and "en" or "zh"
local theme = arg[2] == "dark" and "dark" or "light"
local settings = assert(config.load(data))
local preferences = { language = lang, theme = theme, animate = false, automatic = false }
assert(config.change(settings, preferences))
local app = assert(require("yaca.app").start({ "--selftest", output }))
local main = assert(driver.find(0, "YacaWindow"))
local issues = 0

-- Resume only after pending layout and native paint messages have reached the host.
--@param delay integer Milliseconds before the next checkpoint.
--@return nil No return value.
--@effect Schedules one coroutine wakeup.
local function wait(delay)
    local key = "screen:" .. native.now_ms()
    -- Wake this scenario inside the usual application message pump.
    --@param none Captures the test wait key.
    --@return nil No return value.
    --@effect Resumes this test only.
    sched.after(delay, function() sched.wake(key) end)
    sched.wait(key)
end
local sound = require("yaca.sound")
local server = require("yaca.sshd")
local ssh = require("yaca.agent.ssh")
local played = {}

-- Track the cues passing both preference switches without depending on a sound card.
--@param name string Event name.
--@param volume integer Requested application volume.
--@return boolean True when a cue reached the test sink.
--@effect Adds the event to this private run's log.
local function record(name, volume)
    assert(volume > 0)
    played[#played + 1] = name
    return true
end

-- The test owns both endpoints, with a bounded local client timeout.
--@param cancel function|nil Unused client cancellation function.
--@return nil No return value.
local function ignore(cancel) end

-- Run one local loopback session and inspect the event sequence after the settings page closes.
--@param none Uses the fresh temporary profile and a generated password.
--@return nil No return value.
--@effect Starts a loopback-only listener and invokes an echo command using the built-in client.
--@error Rejects unknown cues, unsolicited check sounds, lost notifications or missing preference persistence.
local function visit()
    assert(#sound.groups == 4 and #sound.events == 24)
    for _, name in ipairs(sound.events) do assert(native.ui_sound(name, 0) == false) end
    native.ui_sound = record
    local s = app.settings
    local password = server.generate()
    local port
    for _ = 1, 6 do
        port = 40000 + string.unpack("<I2", native.random_bytes(2)) % 20000
        if server.start(s, port, "local-test", password, true) then break end
    end
    assert(server.status().running and played[#played] == "notice", "no startup cue")
    played = {}
    server.watch(nil)
    assert(server.check(port))
    wait(280)
    assert(#played == 0, "probe triggered a cue")
    local target = { host = "127.0.0.1", port = port, user = "local-test", alias = "sample", key = "",
        secret = password, fingerprint = server.status().fingerprint }
    local out, err = ssh.run({ ssh = { target }, set_canceller = ignore },
        { target = "sample", command = "echo YACA_CUE_OK", timeout = 15 })
    assert(not err and out:find("YACA_CUE_OK", 1, true), out)
    wait(300)
    print("SSH events", table.concat(played, ","))
    assert(table.concat(played, ",") == "ssh_connect,ssh_disconnect")
    assert(server.stop())
    assert(played[3] == "notice")
    assert(server.stop() and #played == 3)
    for _, event in ipairs({ "reject", "full", "stopped" }) do
        sched.dispatch({ source = "sshd", id = 0, type = event })
    end
    assert(table.concat(played, ",", 4) == "ssh_reject,ssh_reject,warning")
    assert(config.change(s, { sound_ssh_connect = false }))
    assert(not config.load(data).sound_ssh_connect)
    sched.dispatch({ source = "sshd", id = 0, type = "connect" })
    assert(#played == 6)
    server.shutdown()
    native.ui_quit(0)
end

-- Stop this private run with a usable diagnostic on the first unexpected condition.
--@param message string Failure and stack trace from the scheduled test.
--@return nil No return value.
--@effect Prints the failure and exits only this test host.
local function fail(message)
    server.shutdown()
    io.stderr:write(message, "\n")
    native.ui_quit(1)
end

sched.spawn(visit, fail)
os.exit(native.ui_run())
