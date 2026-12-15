--[[
Author: WaterRun
Date: 2026-12-15
File: ssh_clients.lua
Description: Exercise only disposable loopback sessions through the temporary server controls, with stale selection and listener checks.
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
local t = require("yaca.i18n").t

-- Resume only after pending layout and native paint messages have reached the host.
--@param delay integer Milliseconds before the next checkpoint.
--@return nil No return value.
--@effect Schedules one coroutine wakeup.
local function wait(delay)
    local key = {}
    -- Wake this scenario inside the usual application message pump.
    --@param none Captures the test wait key.
    --@return nil No return value.
    --@effect Resumes this test only.
    sched.after(delay, function() sched.wake(key) end)
    sched.wait(key)
end
local server = require("yaca.sshd")
local ssh = require("yaca.agent.ssh")
local finished, confirmations = 0, 0
local expected, decision
-- Confirm only the fixture's named local endpoints, never an unrelated message.
--@param owner integer Owning test form.
--@param title string Confirmation heading.
--@param message string Displayed endpoints.
--@param kind string Expected yes or no choice.
--@return string Test decision.
--@effect Records one prompt for an explicit test click.
--@error Rejects a prompt naming any other connection.
native.ui_message = function(owner, title, message, kind)
    assert(title == t("sshd_clients") and kind == "yesno")
    for _, row in ipairs(native.sshd_clients()) do
        assert((message:find(row.peer, 1, true) ~= nil) == (expected == "all" or expected == row.id))
    end
    confirmations = confirmations + 1
    return decision
end

-- Keep a job alive just long enough to test cancellation on this isolated host.
--@param target table Temporary, in-memory loopback profile.
--@return nil No return value.
--@effect Opens a private client and waits for the server to close it.
local function start_client(target)
    -- Accept the local client's cancellation hook, which this server-side test never uses.
    --@param cancel function|nil Client cancellation callback.
    --@return nil No return value.
    local function ignore(cancel) end
    -- Wait for this synthetic client only.
    --@param none Captures the temporary target.
    --@return nil No return value.
    --@effect Runs a finite loopback wait and counts the terminal event.
    local function run()
        ssh.run({ ssh = { target }, set_canceller = ignore },
            { target = "sample", command = "ping -n 25 127.0.0.1 >nul", timeout = 30 })
        finished = finished + 1
    end
    sched.spawn(run, error)
end

-- Wait for both the session count and the actual registry, including incomplete handshakes.
--@param n integer Required number of authenticated clients.
--@return table Snapshot of matching connections.
--@effect Yields to pending modeless UI and local socket notifications.
--@error Raises when a client remains unexpectedly open or a loopback login failed.
local function clients(n)
    for _ = 1, 120 do
        wait(70)
        local rows = native.sshd_clients()
        if #rows == n and server.status().sessions == n then return rows end
    end
    error("client count " .. n)
end

-- Verify cancellation, individual and bulk disconnection, and safe listener reuse.
--@param none Uses a clean, private Windows profile.
--@return nil No return value.
--@effect Runs a local server on a random loopback port and shuts it down before exit.
--@error Rejects unintended client termination, reuse of a stale identity or a listener shutdown.
local function visit()
    local password = server.generate()
    local port
    for _ = 1, 6 do
        port = 40000 + string.unpack("<I2", native.random_bytes(2)) % 20000
        if server.start(app.settings, port, "local-test", password, true) then break end
    end
    assert(server.status().running)
    app.menu(1215)
    wait(250)
    local target = { host = "127.0.0.1", port = port, user = "local-test", alias = "sample", key = "",
        secret = password, fingerprint = server.status().fingerprint }
    local one = assert(driver.find(main, "Button", t("sshd_disconnect")))
    local all = assert(driver.find(main, "Button", t("sshd_disconnect_all")))
    assert(op(one, "enabled") == 0 and op(all, "enabled") == 0)
    start_client(target)
    start_client(target)
    local pair = clients(2)
    local page = assert(driver.find(main, "YacaWindow", t("ssh_title")))
    local list = assert(driver.find(page, "ListBox"))
    assert(pair[1].id ~= pair[2].id and op(list, "count") == 2)
    assert(op(one, "enabled") == 0 and op(all, "enabled") == 1)
    op(list, "row", 2)
    wait(150)
    assert(op(one, "enabled") == 1)
    expected, decision = pair[2].id, "no"
    op(one, "click")
    wait(160)
    assert(confirmations == 1 and #native.sshd_clients() == 2)
    decision = "yes"
    op(one, "click")
    local survivor = clients(1)
    assert(survivor[1].id == pair[1].id and op(one, "enabled") == 0)
    start_client(target)
    local again = clients(2)
    assert(again[2].id ~= expected and not native.sshd_disconnect(expected))
    assert(#native.sshd_clients() == 2)
    expected = "all"
    op(all, "click")
    clients(0)
    assert(confirmations == 3 and server.status().running and server.check(port))
    for _ = 1, 80 do if finished == 3 then break end wait(100) end
    assert(finished == 3 and op(all, "enabled") == 0)
    assert(server.stop())
    print("client list, confirmation, targeted disconnect, slot reuse and disconnect all PASS")
    native.ui_quit(0)
end

-- Stop this private run with a usable diagnostic on the first unexpected condition.
--@param message string Failure and stack trace from the scheduled test.
--@return nil No return value.
--@effect Prints the failure and exits only this test host.
local function fail(message)
    io.stderr:write(message, "\n")
    server.shutdown()
    native.ui_quit(1)
end

sched.spawn(visit, fail)
os.exit(native.ui_run())
