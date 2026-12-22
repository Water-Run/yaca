--[[
Author: WaterRun
Date: 2026-12-22
File: stop_job.lua
Description: Start the packaged Stop regression inside an extra process job to exercise pre-Windows 8 cancellation of nested PowerShell.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local sched = require("yaca.sched")
native.ui_init()
native.events_set_handler(sched.dispatch)
local program = arg[1] or "build/out/yaca.exe"
assert(program == "build/out/yaca.exe" or program == "build/candidate/yaca.exe")
local line = [[build\host\lua.exe -E -e "require('yaca.test').isolate('.',true)" test/stop.lua ]] .. program .. " outer"
local id = assert(native.proc_start(line, assert(native.fs_full_path("."))))

-- Relay the isolated test host's results and its exact exit status to the calling runner.
--@param event table Child output chunk or exit event from the process worker.
--@return nil No return value.
--@effect Writes only the fixture log to stdout and stops the message loop when the test exits.
sched.on("proc", id, function(event)
    if event.type == "data" then io.write(event.data)
    elseif event.type == "exit" then native.ui_quit(event.number) end
end)
os.exit(native.ui_run())
