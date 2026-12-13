--[[
Author: WaterRun
Date: 2026-12-13
File: interactive.lua
Description: Run window checks on a private desktop in a logged-in session. Supply an absolute script path, a fresh run id and optionally verify to skip handbook capture on disconnected displays.
]]

local root = assert(arg[0]:match("^(.*)[\\/]test[\\/]interactive%.lua$"), "absolute script path required")
local id = assert(arg[1] and arg[1]:match("^[%w%-]+$"), "unique run id required")
local verify_only = arg[2] == "verify"
local out <close> = assert(io.open(root .. "\\visual-" .. id .. ".txt", "wb"))

-- Exercise the actual program and stage the manual illustrations without any interactive desktop input.
--@param none Uses the validated launcher arguments.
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
    local result
    for i = 1, 5 do
        result = driver.wait(60000)
        if result then break end
        local files = require("yaca.native").fs_list(directory) or {}
        out:write("Capture progress at ", i * 60, " seconds: ", #files, " files\r\n")
        out:flush()
    end
    driver.finish()
    assert(result, "capture process did not exit within five minutes")
    out:write("Visual process exit ", result, "\r\n")
    out:flush()
    local report <close> = assert(io.open(directory .. "\\report.txt", "rb"))
    out:write(report:read("a"))
    out:flush()
    assert(result == 0, "visual self-test failed")
    arg = { executable }
    dofile("test/protected.lua")
    out:write("Key defaults and restart: ", require("yaca.secret").windows_available() and "Windows + password" or "password", " PASS\r\n")
    out:flush()
    -- RichEdit on the legacy SSH service desktop may lay out text in a 10-pixel viewport.
    -- Require the real coordinates on the logged-in desktop as well as the service tests.
    dofile("test/timeline.lua")
    out:write("Transcript disclosure and message buttons PASS\r\n")
    out:flush()
    if verify_only then return end
    arg = { executable, "figures-" .. id, "C:\\YacaSample" }
    dofile("test/manual_screens.lua")
    out:write("Manual: 20 pictures per language PASS\r\n")
end

local ok, message = xpcall(run, debug.traceback)
if not ok then out:write(tostring(message), "\r\n") end
out:write("FINISHED\r\n")
out:flush()
if not ok then os.exit(1, true) end
