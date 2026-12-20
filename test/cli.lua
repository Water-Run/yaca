--[[
Author: WaterRun
Date: 2026-12-21
File: cli.lua
Description: Verify redirected CLI discovery, local reference filtering and access modes against a disposable copy of the packaged application.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sched = require("yaca.sched")
local json = require("yaca.json")

-- Invoke one fixed command and capture its redirected stdout through the ordinary process worker.
--@param root string Absolute path of the disposable program directory.
--@param args string Fixed CLI arguments from this test.
--@return string Captured UTF-8 output.
--@return integer Process exit code.
--@effect Launches a child with no console and retires its timer and event handlers.
--@error Raises for a failed launch or a command that opened a GUI and never exited.
local function command(root, args)
    local id = assert(native.proc_start('"' .. root .. '\\yaca.exe" ' .. args, root))
    local key = "cli:" .. id
    local chunks = {}
    -- Keep test data in memory only and wake this coroutine on process exit.
    --@param event table Output or termination record of the specific CLI child.
    --@return nil No return value.
    --@effect Routes termination to the private test key.
    sched.on("proc", id, function(event)
        if event.type == "data" then chunks[#chunks + 1] = event.data
        elseif event.type == "exit" then sched.wake(key, event.number) end
    end)
    -- Stop only a timed-out test child rather than leaving a stranded window.
    --@param none Captures the test job handle.
    --@return nil No return value.
    --@effect Signals the owned worker and waits for its normal termination callback.
    local cancel = sched.after(16000, function() native.proc_kill(id) end)
    local code = sched.wait(key)
    cancel()
    sched.off("proc", id)
    return table.concat(chunks), code
end

-- Compare a public JSON summary with the three configured access levels.
--@param root string Temporary application directory.
--@param data string Portable settings containing only generated data.
--@return nil No return value.
--@effect Rewrites the private fixture preferences for each test mode, never contacting a network endpoint.
--@error Rejects a leaked marker, an unrestricted action or a malformed command reference.
local function check(root, data)
    local help, result = command(root, "--help")
    assert(result == 0 and help:find("--commands", 1, true) and help:find("notices", 1, true))
    local alt = root .. "\\read only"
    local flag = '--data "' .. alt .. '"'
    local _, missing = command(root, "--status " .. flag)
    assert(missing ~= 0 and not native.fs_stat(alt), "query created a data directory")
    assert(native.fs_mkdir(alt))
    local path = alt .. "\\config.ini"
    local raw = "[Yaca]\r\nFormat=1\r\n[Agent]\r\nApplicationAccess=readonly\r\n"
    assert(native.fs_write(path, raw, true))
    for _, args in ipairs({ flag .. " --status --json", "--status " .. flag .. " --json", "--status --json " .. flag }) do
        local text, code = command(root, args)
        assert(code == 0 and json.decode(text).access == "readonly")
    end
    local ref, rc = command(root, flag .. " --commands editor")
    assert(rc == 0 and ref:find("/editor", 1, true))
    assert(native.fs_read(path) == raw and #native.fs_list(alt) == 1, "query modified the profile")
    for _, mode in ipairs({ "control", "readonly", "off" }) do
        f.configure(data, 1, "openai", "en", "ApiKey=fixture-marker-only\r\n[Agent]\r\nApplicationAccess=" .. mode .. "\r\n")
        local output, status = command(root, "--status --json")
        local reference, code = command(root, "--commands rename")
        assert(not output:find("fixture-marker-only", 1, true) and not output:find("127.0.0.1", 1, true))
        if mode == "off" then
            assert(status ~= 0 and code ~= 0 and reference == "" and output == "")
        else
            assert(status == 0 and code == 0 and reference:find("/rename", 1, true) and not reference:find("/move", 1, true))
            local item = json.decode(output)
            assert(item.platform == "x86" and item.access == mode and item.style == "Codewhale")
            assert(item.connections == 1 and item.review_seconds == 36 and item.prefix == "/")
            assert((#item.pages > 0) == (mode == "control"))
            assert((table.concat(item.actions, ","):find("move_tab", 1, true) ~= nil) == (mode == "control"))
        end
    end
end

-- Run the command suite in a private host message loop.
--@param none Uses the staged executable from the test fixture.
--@return nil No return value.
--@effect Exits the message loop on success after the temporary directory is released.
--@error Propagates any assertion from the CLI case.
local function run()
    f.case("Redirected CLI discovery", check)
    native.ui_quit(0)
end

-- Report the test location without printing provider settings.
--@param message string Failure supplied by the scheduler.
--@return nil No return value.
--@effect Reports failure to the test runner.
local function failed(message)
    io.stderr:write(message, "\n")
    native.ui_quit(1)
end

native.ui_init()
native.events_set_handler(sched.dispatch)
sched.spawn(run, failed)
os.exit(native.ui_run())
