--[[
Author: WaterRun
Date: 2026-12-29
File: sliders.lua
Description: Drive the real settings sliders on an isolated desktop, including hit testing, cancellation and deferred commits.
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


local t = require("yaca.i18n").t
local menu = require("yaca.ui.window").MENU

-- Record the active track for direct comparison at the requested scale.
--@param slider integer Private native trackbar.
--@param name string Output basename.
--@return nil No return value.
--@effect Writes one lossless PNG of a generated fixture into the host's scratch directory.
--@error Rejects an invalid native capture.
local function snapshot(slider, name)
    local w, h, rgb = driver.capture(slider)
    require("tools.png").write(util.join(output, name .. ".png"), w, h, rgb)
end

-- Inspect the focus dots on all four sides, including between ticks and at both travel limits.
--@param bar integer Trackbar or active time interval in the private host.
--@param x integer Expected physical thumb center.
--@param held boolean True while the pointer owns the handle.
--@param day boolean|nil True for the two-ended time interval.
--@return nil No return value.
--@error Fails for a snapped thumb, an incomplete edge or a clipped top line.
local function check_focus(bar, x, held, day)
    local w, h, rgb = driver.capture(bar)
    local extent = native.ui_scale(held and 7 or 6) + native.ui_scale(2)
    local left, right = x - extent, x + extent - 1
    local mid = (h - (day and 0 or native.ui_scale(5))) // 2
    -- Count consecutive contrasting pixels along the requested edge of the captured native control.
    --@param a integer Horizontal start.
    --@param b integer Vertical start.
    --@param dx integer Horizontal increment.
    --@param dy integer Vertical increment.
    --@param length integer Edge length in pixels.
    --@return integer Number of transitions in the dotted stroke.
    local function changes(a, b, dx, dy, length)
        local previous, count = nil, 0
        for i = 0, length - 1 do
            local at = (b + i * dy) * (3 * w + 1) + 3 * (a + i * dx) + 2
            local pixel = rgb:sub(at, at + 2)
            if previous and previous ~= pixel then count = count + 1 end
            previous = pixel
        end
        return count
    end
    local top
    for y = 1, mid - native.ui_scale(8) do
        if changes(left, y, 1, 0, 2 * extent) >= 2 * extent - 3 then top = y break end
    end
    assert(top, "missing top focus line at " .. x .. " in " .. w .. "x" .. h)
    local bottom = mid * 2 - top - 1
    assert(changes(left, bottom, 1, 0, 2 * extent) >= 2 * extent - 3, "bottom focus line")
    assert(changes(left, top, 0, 1, bottom - top) > bottom - top - 6, "left focus line")
    assert(changes(right, top, 0, 1, bottom - top) > bottom - top - 6, "right focus line")
end

-- Verify pointer capture, live previews and persistence using the real property page.
--@param kind string Page command and screenshot basename.
--@param key string Stored settings key.
--@param low integer Smallest value.
--@param high integer Largest value.
--@param default integer Double-click destination.
--@return nil No return value.
--@effect Changes only the test's in-memory and disposable on-disk preferences.
--@error Rejects a lost drag, premature write, inexact release or broken reset.
local function exercise(kind, key, low, high, default)
    app.menu(menu[kind])
    wait(200)
    local bar = assert(driver.find(main, "msctls_trackbar32"))
    local w, pad = op(bar, "width"), native.ui_scale(12)
    local span = w - 2 * pad
    local start = pad + math.floor((default - low) * span / (high - low) + 0.5)
    local offset = native.ui_scale(5)
    local target = pad + span * 37 // 100
    local changed = math.floor((target - pad) * (high - low) / span + 0.5) + low
    assert(op(bar, "position") == default, "unexpected initial " .. key)
    snapshot(bar, kind)
    op(bar, "slide", start + offset, "down")
    assert(op(bar, "position") == default, "grabbing the edge changed the setting")
    op(bar, "slide", target + offset, "move")
    wait(385)
    check_focus(bar, target, true)
    assert(op(bar, "position") == changed and app.settings[key] == default, "incorrect preview " .. key)
    assert(config.load(data, true)[key] == default, "drag committed while held")
    snapshot(bar, kind .. "-drag")
    op(bar, "slide", w + 50, "up")
    assert(op(bar, "position") == high, "missed release at the right edge")
    wait(380)
    -- A busy disk may need longer than the pause after which the value is written.
    for _ = 1, 30 do if config.load(data, true)[key] == high then break end wait(100) end
    assert(config.load(data, true)[key] == high, "release not saved")
    snapshot(bar, kind .. "-right")
    check_focus(bar, w - pad, false)
    op(bar, "slide", w - pad, "down")
    for i = 1, 48 do op(bar, "slide", w - pad - i * span // 48, "move") end
    assert(op(bar, "position") == low)
    op(bar, "key", 27)
    wait(330)
    assert(op(bar, "position") == high and config.load(data, true)[key] == high, "Escape did not restore the origin")
    op(bar, "slide", pad, "down")
    assert(op(bar, "position") == low, "track click paged instead of jumping")
    check_focus(bar, pad, true)
    op(bar, "slide", pad, "cancel")
    assert(op(bar, "position") == high, "capture loss changed the value")
    op(bar, "slide", pad, "down")
    op(bar, "slide", -32, "up")
    assert(op(bar, "position") == low)
    check_focus(bar, pad, false)
    -- A return trip ends where the press started. Re-grabbing it at once must start another drag.
    op(bar, "slide", pad, "down")
    op(bar, "slide", w - pad, "move")
    op(bar, "slide", pad, "up")
    op(bar, "slide", pad, "down")
    op(bar, "slide", w - pad, "move")
    assert(op(bar, "position") == high, "a re-grab was treated as a double-click")
    op(bar, "slide", pad, "up")
    op(bar, "key", 39)
    wait(100)
    assert(op(bar, "position") == low + 1, "keyboard step")
    op(bar, "double")
    wait(375)
    assert(op(bar, "position") == default and config.load(data, true)[key] == default, "reset failed")
    snapshot(bar, kind .. "-focus")
    check_focus(bar, start, false)
    print(kind, w, default, changed, high, "PASS")
end

-- Verify both interval handles, including rollback and a deliberately delayed pointer release.
--@param none Uses a fresh Appearance page and the real time-mode selector.
--@return nil No return value.
--@effect Switches and adjusts the private host's light period.
--@error Rejects a changed opposite endpoint or an unexpected profile write.
local function interval()
    op(assert(driver.find(main, "Button", t("time"))), "click")
    wait(260)
    local axis = assert(driver.find(main, "Button", t("time_axis")))
    local w = op(axis, "width")
    local pad = native.ui_scale(12)
    local origin = pad + math.floor((w - 2 * pad) * 435 / 1439 + 0.5)
    op(axis, "slide", origin, "down")
    op(axis, "slide", 0, "move")
    wait(370)
    assert(config.load(data, true).light_start == "07:15", "interval committed during drag")
    check_focus(axis, pad, true, true)
    op(axis, "slide", 0, "up")
    wait(375)
    local state = config.load(data, true)
    assert(state.light_start == "00:00" and state.light_end == "18:45")
    op(axis, "slide", w, "down")
    op(axis, "slide", w, "up")
    wait(380)
    state = config.load(data, true)
    assert(state.light_start == "00:00" and state.light_end == "23:59")
    check_focus(axis, w - pad, false, true)
    op(axis, "slide", w - pad, "down")
    op(axis, "slide", w // 2, "move")
    op(axis, "key", 27)
    wait(340)
    assert(config.load(data, true).light_end == "23:59")
    op(axis, "double")
    wait(375)
    state = config.load(data, true)
    assert(state.light_start == "07:15" and state.light_end == "18:45")
    snapshot(axis, "day")
    print("interval PASS")
end

-- Run all three slider settings and the appearance interval at one simulated DPI.
--@param none Uses command-line theme, language and DPI in the private application.
--@return nil No return value.
--@effect Drives only private controls and terminates the test message loop.
--@error Rejects a failed scale change or a failed gesture.
local function visit()
    wait(180)
    local dpi = tonumber(arg[3]) or 96
    op(main, "scale_test", dpi, 1000, 680)
    wait(180)
    assert(native.ui_scale(96) == dpi)
    exercise("sounds", "sound_volume", 0, 100, 70)
    exercise("prompts", "compact_percent", 50, 95, config.COMPACT_PERCENT)
    exercise("appearance", "text_scale", 80, 150, 100)
    interval()
    native.ui_quit(0)
end

-- Stop this private run with a usable diagnostic on the first unexpected condition.
--@param message string Failure and stack trace from the scheduled test.
--@return nil No return value.
--@effect Prints the failure and exits only this test host.
local function fail(message)
    io.stderr:write(message, "\n")
    native.ui_quit(1)
end

sched.spawn(visit, fail)
os.exit(native.ui_run())
