--[[
Author: WaterRun
Date: 2026-12-21
File: symbols.lua
Description: Check the boundaries and contrast of tab strip symbols at several desktop scales.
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

-- Read a pixel relative to the button's centered symbol, ignoring the focus frame and baseline.
--@param button integer HWND of the private test button.
--@param key string Name of the painted symbol.
--@param dpi integer Simulated monitor scale.
--@return nil No return value.
--@effect Counts symbols that extend beyond the button artwork. Optionally saves the original button.
--@error Rejects missing ink, a blank image or a button smaller than its symbol.
local function inspect(button, key, dpi)
    local w, h, pixels = driver.capture(button)
    local side = native.ui_scale(16)
    local left, top = (w - side) // 2, (h - side) // 2
    assert(left > 2 and top > 2)
    local pitch = 3 * w + 1
    local base = (top - 1) * pitch + (left - 1) * 3 + 2
    local br, bg, bb = pixels:byte(base, base + 2)
    -- Quantify foreground coverage relative to this control's own background.
    --@param x integer Horizontal offset from the symbol origin.
    --@param y integer Vertical offset from the symbol origin.
    --@return integer Maximum absolute channel difference.
    local function ink(x, y)
        local at = (top + y) * pitch + (left + x) * 3 + 2
        local r, g, b = pixels:byte(at, at + 2)
        return math.max(math.abs(r - br), math.abs(g - bg), math.abs(b - bb))
    end
    local peak, outside = 0, 0
    for y = -1, side do
        for x = -1, side do
            local value = ink(x, y)
            peak = math.max(peak, value)
            if x < 0 or y < 0 or x >= side or y >= side then outside = math.max(outside, value) end
        end
    end
    assert(peak > 30, "missing " .. key)
    if outside > 15 then print("outside", dpi, key) issues = issues + 1 end
    if arg[3] == "shots" and dpi == 192 then
        require("tools.png").write(util.join(output, key .. dpi .. ".png"), w, h, pixels)
    end
end

-- Inspect the live strip and exercise other 16-DIP symbols in its reusable icon button.
--@param none Uses only the disposable application's main window.
--@return nil No return value.
--@effect Changes DPI and the test button's symbol before exiting.
--@error Fails if any symbol is missing or extends outside the box.
local function visit()
    local t = require("yaca.i18n").t
    wait(140)
    local button = assert(driver.find(main, "Button", t("options")))
    for _, dpi in ipairs({ 96, 120, 144, 168, 192, 240 }) do
        op(main, "scale_test", dpi, 888, 640)
        wait(180)
        assert(native.ui_scale(96) == dpi)
        for label, symbol in pairs({ navigation = "panel", new_page = "down", options = "settings" }) do
            inspect(assert(driver.find(main, "Button", t(label))), symbol, dpi)
        end
        for _, name in ipairs({ "plus", "prev", "next", "file", "copy", "eye", "hidden", "monitor", "keyboard" }) do
            native.ui_tab(app.tabs.settings, false, name)
            inspect(button, name, dpi)
        end
        native.ui_tab(app.tabs.settings, false, "settings")
    end
    assert(issues == 0, "symbol exceptions: " .. issues)
    print("symbol coverage PASS")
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
