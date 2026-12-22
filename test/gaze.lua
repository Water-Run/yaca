--[[
Author: WaterRun
Date: 2026-12-22
File: gaze.lua
Description: Check uninterrupted logo painting, orbital motion and two-axis gaze on the private Appearance, About and welcome pages.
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
local preferences = { language = lang, theme = theme, animate = true, automatic = false }
assert(config.change(settings, preferences))
local app = assert(require("yaca.app").start({ "--selftest", output }))
local main = assert(driver.find(0, "YacaWindow"))
local t = require("yaca.i18n").t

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

local deck, menu = app.tabs, require("yaca.ui.window").MENU
local tabs = require("yaca.ui.tabs")
local appearance = require("yaca.ui.appearance")
local motion = require("yaca.ui.motion")

-- Find a visible square owner-drawn static on a private page.
--@param parent integer Target frame or child window.
--@return integer|nil Mark window, or nil if the page has no sizeable logo.
local function logo(parent)
    for _, child in ipairs(op(parent, "children")) do
        local kind = op(child, "class")
        if kind == "Static" then
            local left, top, right, bottom = op(child, "bounds")
            if math.abs((right - left) - (bottom - top)) <= 1 and right - left >= 60 then return child end
        elseif kind == "YacaWindow" then
            local mark = logo(child)
            if mark then return mark end
        end
    end
end

-- Send a client movement without touching the physical pointer and inspect both pupils.
--@param mark integer Logo HWND on the private test desktop.
--@param x number Horizontal direction, negative for left.
--@param y number Vertical direction, negative for up.
--@param tag string Test image basename.
--@return number Horizontal offset of the main pupil.
--@return number Vertical offset of the main pupil.
--@effect Posts a mouse message and optionally saves just the synthetic logo control.
--@error Rejects a blank or clipped eye.
local function sample(mark, x, y, tag)
    local size = op(mark, "width")
    op(mark, "pointer", (x + 1) * (size - 1) // 2, (y + 1) * (size - 1) // 2)
    wait(120)
    local w, h, rgb = driver.capture(mark)
    if arg[3] == "shots" then require("tools.png").write(util.join(output, tag .. ".png"), w, h, rgb) end
    local cx, cy, radius = w * 188.8 / 304, w * 115.2 / 304, w * 26 / 304
    local sx, sy, count = 0, 0, 0
    for row = math.floor(cy - radius), math.ceil(cy + radius) do
        for col = math.floor(cx - radius), math.ceil(cx + radius) do
            local dx, dy = col + .5 - cx, row + .5 - cy
            if dx * dx + dy * dy < radius * radius then
                local at = (w * 3 + 1) * row + col * 3 + 2
                local red, green, blue = rgb:byte(at, at + 2)
                if blue > red + 55 and blue > green + 55 then
                    sx, sy, count = sx + dx, sy + dy, count + 1
                end
            end
        end
    end
    assert(count >= 3, "missing pupil " .. tag)
    print(tag, w, sx / count, sy / count)
    return sx / count, sy / count
end

-- Inspect the GDI writes of successive pointer-driven paints, including the interval before
-- the new bitmap reaches the destination. A finished screenshot would miss an earlier erase.
--@param mark integer Visible logo on the private desktop.
--@param page string Name of the page under test.
--@return nil No result.
--@effect Moves only the fixture pointer and records each synchronous client paint in memory.
--@error Rejects a missing, partial or multiple frame, or any separate background write.
local function sweep(mark, page)
    local edge = op(mark, "width")
    local total, extra = 0, 0
    for step = 0, 23 do
        local x = step * (edge - 1) // 23
        op(mark, "pointer", x, step % 2 == 0 and 1 or edge - 2)
        wait(20)
        local frames, writes = driver.mark_paint(mark)
        assert(frames == 1, page .. ": " .. frames .. " full frames, " .. writes .. " other writes")
        total, extra = total + frames, extra + writes
    end
    print("mark paints", page, edge, total, "extra writes", extra)
    assert(extra == 0, page .. ": " .. extra .. " intermediate GDI writes across " .. total .. " frames")
end

-- Record a full cycle from the real logo control, moving only the fixture's client coordinates.
--@param mark integer About logo in the test process.
--@return nil No return value.
--@effect Writes an APNG under the private test directory, with timestamps from the live animation.
--@error Rejects a stalled orbit, incomplete frame capture or an unavailable output directory.
local function record(mark)
    local w, h, rgb = driver.capture(mark)
    local recorder = require("tools.png").recorder(w, h)
    recorder.add(rgb)
    local start, last, changes = native.now_ms(), 0, 0
    while last < 12800 do
        local a = last * 4 * math.pi / 12800
        op(mark, "pointer", math.floor(w * (.5 + .47 * math.cos(a))), math.floor(h * (.5 - .47 * math.sin(a))))
        wait(38)
        local elapsed = (native.now_ms() - start) & 0xffffffff
        recorder.hold(elapsed - last)
        local _, _, pixels = driver.capture(mark)
        if recorder.add(pixels) then changes = changes + 1 end
        last = elapsed
    end
    assert(changes > 100, "About orbit stopped during recording")
    print("About frames", changes, "ms", last)
    recorder.hold(40)
    recorder.save(util.join(output, "orbit.png"))
end

-- Verify the actual window timer, pointer geometry, scene transitions and reduced-motion handling.
--@param none Uses a disposable profile, with optional shots or record output in the third script argument.
--@return nil No return value.
--@effect Switches local pages and stops only this fixture's GUI.
--@error Rejects frozen movement, a false resume or tracking on an approval.
local function visit()
    assert(driver.motion_policy(true, false, true, false))
    assert(not driver.motion_policy(false, false, true, true))
    assert(not driver.motion_policy(true, true, true, true))
    assert(not driver.motion_policy(true, false, false, false))
    assert(driver.motion_policy(true, false, false, true))
    wait(240)
    if arg[3] == "record" then
        op(main, "scale_test", 144, 1080, 900)
        wait(150)
    end
    local first = deck.active
    app.menu(menu.appearance)
    wait(320)
    local preview = assert(logo(main), "missing Appearance preview")
    sweep(preview, "Appearance")
    local model = assert(deck.active.mark)
    motion.stop(model)
    native.ui_orbit(model.hero, 0, 0, 0, 0, 1, 1)
    local left, up = sample(preview, -1, -1, "preview-left")
    local right, down = sample(preview, 1, 1, "preview-right")
    assert(left < -1 and up < -1 and right > 1 and down > 1, "Appearance tracking stalled")
    print("Appearance paint and gaze PASS")
    tabs.select(first)
    wait(140)
    app.menu(menu.about)
    wait(240)
    local tab = deck.active
    local view = assert(tab.mark)
    assert(view.motion == "about" and app.motion_enabled)
    local turn = view.pose[1]
    wait(310)
    assert(view.pose[1] ~= turn and view.stop_motion, "About orbit stalled")
    local mark = assert(logo(main), "missing about logo")
    sweep(mark, "About")
    if arg[3] == "record" then record(mark) end
    motion.stop(view)
    native.ui_orbit(view.hero, 0, 0, 0, 0, 1, 1)
    local ax, ay = sample(mark, -1, -1, "upper-left")
    local bx, by = sample(mark, 1, 1, "lower-right")
    assert(ax < -1 and ay < -1 and bx > 1 and by > 1, "pupil does not track both axes")
    motion.set(view, "approval")
    wait(90)
    local ax0, ay0 = sample(mark, -1, -1, "approval-left")
    local bx0, by0 = sample(mark, 1, 1, "approval-right")
    assert(ax0 == bx0 and ay0 == by0, "approval is not stationary")
    motion.set(view, "about")
    app.settings.animate = false
    appearance.apply(app)
    wait(140)
    assert(not view.stop_motion and not app.motion_enabled)
    local dx, dy = sample(mark, -1, -1, "reduced-left")
    local ex, ey = sample(mark, 1, 1, "reduced-right")
    assert(dx == ex and dy == ey)
    app.settings.animate = true
    appearance.apply(app)
    wait(140)
    assert(view.motion == "about" and view.stop_motion)
    tabs.select(first)
    wait(160)
    assert(not view.stop_motion and not view.shown)
    local welcome = assert(logo(main), "missing welcome mark")
    sweep(welcome, "Welcome")
    local wx = sample(welcome, -1, -1, "welcome")
    assert(wx < -1)
    tabs.select(tab)
    wait(180)
    assert(view.motion == "about" and view.stop_motion)
    app.settings.high_contrast = true
    appearance.apply(app)
    wait(120)
    assert(not view.stop_motion)
    app.settings.high_contrast = false
    appearance.apply(app)
    wait(120)
    assert(view.stop_motion)
    -- Exercise fractional-DPI edge rounding and the bounded raster on very large displays.
    motion.stop(view)
    for _, pair in ipairs({ { 97, 96 }, { 96, 97 }, { 540, 540 } }) do
        assert(op(mark, "resize", pair[1], pair[2]) == 1)
        local frames, writes = driver.mark_paint(mark)
        assert(frames == 1 and writes == 0, "incomplete scaled logo " .. pair[1] .. "x" .. pair[2])
    end
    print("About and welcome motion PASS")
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
