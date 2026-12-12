--[[
Author: WaterRun
Date: 2026-12-12
File: interactive.lua
Description: Run window captures on a private, never-activated Windows desktop in a logged-in test session. The command takes the absolute script path and a fresh run id.
]]

local root = assert(arg[0]:match("^(.*)[\\/]test[\\/]interactive%.lua$"), "absolute script path required")
local id = assert(arg[1] and arg[1]:match("^[%w%-]+$"), "unique run id required")
local out <close> = assert(io.open(root .. "\\visual-" .. id .. ".txt", "wb"))

-- Exercise the actual program and stage the manual illustrations without any interactive desktop input.
--@param none Uses the two validated launcher arguments.
--@return nil No return value.
--@effect Switches this test thread to an isolated desktop and launches only its private test binary.
--@error Reports network fixture, resource, control or image failures to the scheduler log.
local function run()
    local driver = require("yaca.test")
    driver.isolate(root)
    package.path = "src/?.lua;" .. package.path
    local executable = root .. "\\yaca.exe"
    local directory = "visual-check-" .. id
    driver.start(executable, root, "--selftest-ui " .. directory)
    local result = driver.wait(60000)
    driver.finish()
    local report <close> = assert(io.open(directory .. "\\report.txt", "rb"))
    out:write(report:read("a"))
    out:flush()
    assert(result == 0, "visual self-test failed")
    arg = { executable }
    dofile("test/protected.lua")
    out:write("Key defaults and restart: ", require("yaca.secret").windows_available() and "Windows + password" or "password", " PASS\r\n")
    out:flush()
    arg = { executable, "figures-" .. id, "C:\\YacaSample" }
    dofile("test/manual_screens.lua")
    out:write("Manual: 20 pictures per language PASS\r\n")
end

local ok, message = xpcall(run, debug.traceback)
if not ok then out:write(tostring(message), "\r\n") end
out:write("FINISHED\r\n")
out:flush()
if not ok then os.exit(1, true) end
