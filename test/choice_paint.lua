--[[
Author: WaterRun
Date: 2026-12-16
File: choice_paint.lua
Description: Verify real checkbox repainting after toggling animation, without a cursor move or a screenshot masking stale native glyphs.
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

local menu = require("yaca.ui.window").MENU
local dpi = tonumber(arg[3]) or 96

-- Compare the custom graphic while ignoring the localized caption and optional restart marker.
--@param box integer A check box on the appearance form.
--@return string Packed RGB rows for the square at the left of the label.
--@error Rejects blank, clipped or unavailable control pixels.
local function glyph(box)
    local w, h, pixels = driver.capture(box)
    local edge = native.ui_scale(22)
    assert(w > edge)
    local rows = {}
    for y = 0, h - 1 do
        local first = y * (3 * w + 1) + 2
        rows[#rows + 1] = pixels:sub(first, first + edge * 3 - 1)
    end
    local rgb = table.concat(rows)
    assert(rgb ~= rgb:sub(1, 3):rep(#rgb // 3), "empty checkbox")
    return rgb
end

-- Observe both font labels through repeated enable/disable cycles and real caption changes.
--@param none Relies on a visible private desktop and a fresh appearance page.
--@return nil No return value.
--@effect Clicks the controls in this disposable application and exits the test host.
--@error Rejects a redundant caption write, missing paint or mismatched sibling graphic.
local function visit()
    wait(180)
    op(main, "scale_test", dpi, 1010, 710)
    app.menu(menu.appearance)
    wait(400)
    assert(native.ui_painting(app.root) == "painting", "BLOCKED: inactive window station")
    assert(native.ui_scale(96) == dpi, "BLOCKED: requested DPI was not applied")
    local toggle = assert(driver.find(main, "Button", t("animations")))
    local keys = { "prefer_sans", "prefer_mono", "viewer_auto" }
    local boxes, original = {}, {}
    for _, key in ipairs(keys) do
        local box = assert(driver.find(main, "Button", t(key)), key)
        assert(op(box, "checked") == 1, key)
        boxes[key], original[key] = box, glyph(box)
        op(box, "choice_watch")
    end
    for i = 1, 4 do
        assert(op(toggle, "point", 1) == 1, "animation checkbox inaccessible")
        wait(320)
        local on = i % 2 == 0
        assert(app.settings.animate == on and (op(toggle, "checked") == 1) == on)
        -- Check message history first. Printing a control can itself draw the correct pixels.
        for _, key in ipairs(keys) do
            local writes, paints, pending = op(boxes[key], "choice_watch")
            print("animation", on, key, "caption writes", writes, "paints", paints, "pending", pending)
            assert(writes == 0 and not pending, "redundant native caption redraw on " .. key)
        end
        for _, key in ipairs(keys) do
            assert(op(boxes[key], "checked") == 1 and glyph(boxes[key]) == original[key], key .. " changed without input")
        end
    end
    for _, key in ipairs({ "prefer_sans", "prefer_mono" }) do
        local box = boxes[key]
        for i = 1, 2 do
            local writes, paints = op(box, "choice_watch")
            assert(op(box, "point", 1) == 1)
            wait(380)
            local updates, frames, pending = op(box, "choice_watch")
            assert(updates == writes + 1 and frames > paints and not pending, key .. " not repainted after rename")
            assert(op(box, "text") == t(key) .. (i == 1 and " *" or ""), key .. " restart marker")
            assert((glyph(box) == original[key]) == (i == 2), key .. " wrong restored glyph")
        end
    end
    print("choice repaint PASS", lang, theme, dpi)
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
