--[[
Author: WaterRun
Date: 2026-12-22
File: legacy_child.lua
Description: Send the full range of Lua tool inputs to the packaged child without a writable portable profile or PowerShell.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sched = require("yaca.sched")
local util = require("yaca.util")
native.ui_init()
native.events_set_handler(sched.dispatch)

-- Run bounded scripts in the matched program with the same native sender as the agent.
--@param root string Absolute scratch path owned by the fixture.
--@param data string Empty portable directory created for this case.
--@return nil No return value.
--@effect Removes only the empty fixture profile and launches private child processes.
--@error Rejects unexpected staging paths, missing EOF, truncation or writes next to the program.
local function exercise(root, data)
    assert(util.dirname(root) == native.fs_full_path("build") and util.basename(root):match("^qa%-%x+$"))
    assert(data == root .. "\\__yaca__" and not native.fs_stat(data).reparse and #native.fs_list(data) == 0)
    assert(native.fs_remove(data))
    -- Exercise the sender inside the packaged agent too. Its data folder is writable but
    -- there is deliberately no portable profile beside the program.
    local report = root .. "\\agent.txt"
    local endpoint = "http://127.0.0.1:" .. f.wire.listen() .. "/test"
    f.start(root, "--selftest-agent", endpoint, "openai", root, report)
    local peer = f.request()
    local prefix = "return 1234 --"
    local code = prefix .. string.rep("a", 65537 - #prefix)
    f.answer(peer, f.stream("openai", nil, { { "list", { depth = 1 } }, { "lua", { code = code } } }))
    local next_peer, request = f.request()
    local result = request.messages[#request.messages].content
    f.answer(next_peer, f.stream("openai", "verified"))
    f.exit(0)
    assert(result:find("1234", 1, true) and assert(native.fs_read(report)):find("result=PASS", 1, true), result)
    assert(not native.fs_stat(data))
    local command = '"' .. root .. '\\yaca.exe" --lua-stdio 20 standard'
    for _, size in ipairs({ 65535, 65536, 65537, 2097152 }) do
        local tail = "\nreturn 1234"
        local source = "--" .. string.rep("x", size - #tail - 2) .. tail
        local id = assert(native.proc_start(command, root, source))
        local output, key = "", "pipe:" .. id
        -- Collect every output block before testing the final exit status.
        --@param event table Native pipe data or exit indication.
        --@return nil No return value.
        --@effect Delivers the exit code to the suspended check.
        sched.on("proc", id, function(event)
            if event.type == "data" then output = output .. event.data end
            if event.type == "exit" then sched.wake(key, event.number) end
        end)
        -- Stop a hung private child without depending on the outer suite timeout.
        --@param none Uses the pending child id.
        --@return nil No result.
        --@effect Requests cancellation of this test process.
        local cancel = sched.after(12000, function() native.proc_kill(id) end)
        local status = sched.wait(key)
        cancel()
        sched.off("proc", id)
        assert(status == 0 and output:find("1234", 1, true), size .. " bytes: " .. output)
        assert(not native.fs_stat(data))
    end
end

-- Execute the fixture after the scheduler starts delivering process events.
--@param none Uses the packaged executable passed to the fixture.
--@return nil No result.
--@effect Signals normal completion to the private window loop.
--@error Propagates a failed boundary check to the scheduler.
local function run()
    f.case("Legacy Lua pipe", exercise)
    native.ui_quit(0)
end

-- Print the first failing operation and return failure to the desktop coordinator.
--@param reason string Lua diagnostic and traceback.
--@return nil No result.
--@effect Stops the test loop with a nonzero status.
local function failed(reason)
    print(reason)
    native.ui_quit(1)
end

sched.spawn(run, failed)
os.exit(native.ui_run())
