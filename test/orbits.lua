--[[
Author: WaterRun
Date: 2026-12-14
File: orbits.lua
Description: Capture matching primary and side question poses with the real GDI renderer on a private desktop.
]]

package.path = "src/?.lua;" .. package.path
local driver = require("yaca.test")
driver.isolate(".", true)
local native = require("yaca.native")
local motion = require("yaca.ui.motion")
local sched = require("yaca.sched")
driver.observe_self()
native.ui_init()

local window = native.ui_create("window", 0, { width = 676, height = 292, text = "Yaca" })
local enabled
for row = 0, 1 do
    local side = row == 1
    for column = 0, 4 do
        local mark = native.ui_create("logo", window, {})
        native.ui_move(mark, 10 + column * 132, 12 + row * 136, 124, 124)
        native.ui_show(mark, true)
        local mode = column < 3 and "waiting" or column == 3 and "speaking" or "approval"
        local elapsed = column < 3 and 250 + column * (side and 650 or 800) or 140
        local turn, blink, wink, gaze, mouth, companion = motion.pose(mode, elapsed, 0, side)
        enabled = native.ui_orbit(mark, turn, blink, wink, gaze, mouth, companion, 0, side)
    end
end
native.ui_show(window, true)

-- Capture the test-owned controls after the first paint without changing system animation preferences.
--@param none Uses the isolated frame and the optional output filename.
--@return nil No return value.
--@effect Writes one PNG under build by default and exits the message loop.
--@error Raises if the owned frame cannot be captured or written.
local function snap()
    local frame = assert(driver.find(0, "YacaWindow"))
    local width, height, rgb = driver.capture(frame)
    require("tools.png").write(arg[1] or "build/orbits.png", width, height, rgb)
    print("GDI orbit samples", enabled and "animated poses" or "system static poses", width, height)
    native.ui_quit(0)
end

-- Report a rendering failure and end the private loop.
--@param trace string Error thrown by the rendering coroutine.
--@return nil No return value.
--@effect Writes the diagnostic and requests a nonzero exit code.
local function fail(trace)
    io.stderr:write(trace, "\n")
    native.ui_quit(1)
end

native.events_set_handler(sched.dispatch)
-- Let the message queue process layout before sampling.
--@param none Captures the paint and failure handlers.
--@return nil No return value.
--@effect Launches the capture coroutine on the UI thread.
sched.after(300, function() sched.spawn(snap, fail) end)
os.exit(native.ui_run())
