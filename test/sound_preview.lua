--[[
Author: WaterRun
Date: 2026-12-16
File: sound_preview.lua
Description: Exercise preview presses, output progress, rapid replacement, idle reopening and Lua module hints on a private settings page.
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
local preferences = { language = lang, theme = theme, animate = false, automatic = false, sound_enabled = false, sound_volume = 1 }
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

-- Verify native button timing at the minimum test volume without changing any device setting.
--@param none Uses a private desktop. Pass audio to require output or render to require shared-engine progress.
--@return nil No return value.
--@effect Plays very quiet previews only when explicitly requested, then closes the property page.
--@error Rejects an incorrect hint, release-only playback, duplicate activation or ignored keyboard command.
local function visit()
    wait(175)
    local measure = arg[3] == "render"
    local real = arg[3] == "audio" or measure
    local original = native.ui_sound_preview
    local tips, calls, start, latency, received = {}, 0, 0, 0, {}
    local set_tip = native.ui_tip
    -- Collect the same strings installed on the controls.
    --@param id integer Native control id.
    --@param value string Text for the Windows tooltip.
    --@return nil No return value.
    --@effect Updates only test-owned controls.
    native.ui_tip = function(id, value)
        tips[id] = value
        set_tip(id, value)
    end
    -- Observe the actual press callback before any scheduled test wakeup.
    --@param name boolean|string Page visibility or a sound name.
    --@param volume integer|nil Level for playback, absent during page preparation.
    --@param button integer|nil Destination for playback progress.
    --@param tick integer|nil Native timestamp of the button press.
    --@return boolean Whether the output worker accepted the command.
    --@effect Measures elapsed callback time and optionally submits the cue.
    native.ui_sound_preview = function(name, volume, button, tick)
        if type(name) == "string" then
            assert(volume == 1)
            received[name] = true
            calls = calls + 1
            latency = math.max(latency, (native.now_ms() - start) & 0xffffffff)
        end
        return not real or original(name, volume, button, tick)
    end
    app.menu(menu.sounds)
    wait(240)
    local play = assert(driver.find(main, "Button", t("sound_preview")))
    local before = driver.preview_writes()
    -- Verify actual consumption separately from the return of the submission call.
    --@param label string Name of the timing sample.
    --@return nil No return value.
    --@error Rejects a missing render progress observation or an engine delay exceeding 150 ms.
    local function consumed(label)
        if not measure then return end
        local submitted, drained, us = driver.preview_writes()
        print("first shared render", label, submitted, drained, us, "us")
        assert(submitted == drained and submitted > before and us > 0 and us < 150000, label)
    end
    start = native.now_ms()
    op(play, "slide", 12, "down")
    wait(120)
    assert(calls == 1, "no preview while held")
    if real then assert(driver.preview_writes() > before, "no driver submission during hold") end
    consumed("held")
    if measure then
        local _, _, us = driver.preview_writes()
        local expected = t("sound_latency", (us + 500) // 1000)
        local found = false
        for _, value in pairs(tips) do if value:find(expected, 1, true) then found = true end end
        assert(found, "missing playback timing tooltip")
    end
    op(play, "slide", 12, "up")
    wait(90)
    assert(calls == 1, "duplicate preview after release")
    start = native.now_ms()
    op(play, "double")
    op(play, "slide", 12, "up")
    wait(90)
    assert(calls == 2, "double click lost")
    consumed("double")
    start = native.now_ms()
    op(play, "click")
    wait(90)
    assert(calls == 3, "accessibility activation")
    consumed("button command")
    for i = 1, 8 do
        local target = assert(driver.find(main, "Button", t("sound_preview"), i + 1))
        start = native.now_ms()
        op(target, "slide", 12, "down")
        op(target, "slide", 12, "up")
        wait(50)
        assert(calls == 3 + i, "rapid preview count")
    end
    local distinct = 0
    for _ in pairs(received) do distinct = distinct + 1 end
    assert(distinct == 9, "preview did not switch cues")
    print("presses", calls, "worst UI ms", latency, "writes", driver.preview_writes() - before)
    assert(latency < 110, "UI thread stalled")
    if real then assert(driver.preview_writes() - before >= 10, "previews stalled") end
    wait(140)
    consumed("burst")
    app.menu(menu.lua)
    wait(160)
    local catalog = require("yaca.agent.scriptlib")
    local names = catalog.names()
    local hint
    for _, value in pairs(tips) do
        if value:find("require", 1, true) and value:find("base64", 1, true) then hint = value end
    end
    assert(hint and #names >= 27 and hint:find(tostring(#names), 1, true))
    local load_module = catalog.loader(util.canonical, print)
    for _, name in ipairs(names) do
        assert(hint:find("%f[%w]" .. name .. "%f[%W]") and load_module(name), name)
    end
    print("Lua hints and loaders", #names, "PASS")
    app.menu(menu.sounds)
    wait(150)
    start = native.now_ms()
    op(assert(driver.find(main, "Button", t("sound_preview"))), "click")
    wait(150)
    assert(calls == 12, "return to settings")
    consumed("return")
    if measure then
        wait(12400)
        start = native.now_ms()
        op(assert(driver.find(main, "Button", t("sound_preview"))), "click")
        wait(240)
        assert(calls == 13 and driver.preview_writes() - before == 13, "idle restart lost the preview")
        consumed("after idle")
    end
    app.menu(menu.lua)
    wait(100)
    print("preview and hints PASS")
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
