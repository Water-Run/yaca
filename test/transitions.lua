--[[
Author: WaterRun
Date: 2026-12-30
File: transitions.lua
Description: Stress the shared effect clock under pointer movement. Run on an isolated desktop in the interactive station so Windows reports visible controls.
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
local preferences = { language = lang, theme = theme, animate = true, confirm_yolo = false, automatic = false }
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
local policy = require("yaca.agent.permission")

local accent = theme == "dark" and string.char(165,184,255) or string.char(25,49,154)
-- A desktop with 16 bits per pixel keeps five, six and five bits of each channel and repeats the leading
-- ones when read back. Controls painted through a compatible bitmap then show this nearest color.
local r, g, b = accent:byte(1, 3)
local r5, g6, b5 = (r * 31 + 127) // 255, (g * 63 + 127) // 255, (b * 31 + 127) // 255
local reduced = string.char(r5 << 3 | r5 >> 2, g6 << 2 | g6 >> 4, b5 << 3 | b5 >> 2)
local truncated = string.char(r >> 3 << 3 | r >> 5, g >> 2 << 2 | g >> 6, b >> 3 << 3 | b >> 5)
local inks = { [accent] = true, [reduced] = true, [truncated] = true }

-- Return a complete strip button by its accessible caption.
--@param title string Expected localized caption.
--@return integer Window handle owned by the isolated fixture.
--@error Raises for a missing or hidden tab or permission control.
local function button(title)
    return assert(driver.find(main, "Button", title), title)
end

-- Measure contiguous ink across the title and close control at the top of a tab.
--@param tab table Visible tab descriptor.
--@param settled boolean True once the final width must be reached.
--@param late integer|nil Tenths of a second already waited for the final width.
--@return integer Length of the shared accent line in physical pixels.
--@error Rejects any gap, premature accent over the close button, or incomplete final line.
local function stripe(tab, settled, late)
    local count, gap, total = 0, false, 0
    local close = button(t("close_tab") .. "  " .. tab.title)
    local left, top = op(close, "bounds")
    local title
    for _, child in ipairs(op(main, "children")) do
        local _, y, right = op(child, "bounds")
        if y == top and right == left and op(child, "class") == "Button"
            and op(child, "text") == tab.title then title = child break end
    end
    assert(title, "missing paired title")
    for _, part in ipairs({ title, close }) do
        local w, _, rgb = driver.capture(part)
        total = total + w
        for x = 0, w - 1 do
            local p = 3 * x + 2
            if inks[rgb:sub(p, p + 2)] then
                assert(not gap, "gap in selected stripe at " .. op(part, "text") .. " " .. x)
                count = count + 1
            else gap = true end
        end
    end
    if settled and count < total and (late or 0) < 15 then
        -- A busy computer finishes the movement later. One that has stopped halfway still fails.
        wait(100)
        return stripe(tab, settled, (late or 0) + 1)
    end
    if settled then assert(count == total, "unfinished stripe " .. count .. "/" .. total) end
    return count
end

-- Simulate repeated client movement during an active transition, without moving the real cursor.
--@param ms integer Minimum duration of the pointer sequence.
--@return nil No return value.
--@effect Sends messages to this test's own main window and yields to native timers.
local function sweep(ms)
    local start, i = native.now_ms(), 0
    repeat
        i = i + 1
        op(main, "pointer", 60 + i % 370, 135)
        op(main, "pointer", 70 + i % 370, 169)
        wait(12)
    until (native.now_ms() - start) & 0xffffffff >= ms
end

-- Check that the selected caption fits and every inactive slot has given back its width.
--@param mode string Expected mode in the active chat.
--@return nil No return value.
--@error Rejects an incomplete layout, an old wide label or a clipped active name.
local function settled_mode(mode)
    local view = deck.active.chat.window
    for _ = 1, 15 do
        if view.current_mode == mode and not view.mode_from then break end
        wait(100)
    end
    assert(view.current_mode == mode and not view.mode_from, "unfinished mode " .. mode)
    for i, name in ipairs(policy.order) do
        local width = op(button(policy.labels[i]), "width")
        local expected = native.ui_scale(view.mode_unit + (mode == name and view.mode_extra or 0))
        assert(math.abs(width - expected) <= 1, name .. " width " .. width .. "/" .. expected)
        local w, h, rgb = driver.capture(button(policy.labels[i]))
        if name == mode then
            assert(width >= native.ui_scale(native.ui_caption_width(view.modes[name]) + 6), "clipped " .. name)
            local first = (h - 1) * (3 * w + 1) + 2
            local pixel = rgb:sub(first, first + 2)
            assert(rgb:sub(first, first + w * 3 - 1) == pixel:rep(w) and pixel ~= rgb:sub(2, 4),
                "missing or partial mode underline " .. name)
        end
        local left, right = w, 0
        for y = h // 6, h * 5 // 6 do
            local row = y * (3 * w + 1) + 2
            local background = rgb:sub(row, row + 2)
            for x = 1, w - 2 do
                local offset = row + x * 3
                if rgb:sub(offset, offset + 2) ~= background then
                    left, right = math.min(left, x), math.max(right, x)
                end
            end
        end
        assert(right > left and (right - left > native.ui_scale(13)) == (name == mode),
            "incorrect visible label for " .. name .. " in " .. mode .. " (" .. (right - left) .. " px)")
    end
end

-- Exercise normal and reversed activation while the gaze timer is repeatedly armed and retired.
--@param none Uses an empty chat with no model. Disabling Yolo confirmation is local to this fixture.
--@return nil No return value.
--@effect Switches tabs and modes, folds the tree and closes this test process.
--@error Raises on an invalid frame or a stalled animation.
local function visit()
    wait(190)
    local dpi = tonumber(arg[3]) or 96
    op(main, "scale_test", dpi, tonumber(arg[4]) or 930, 650)
    wait(230)
    local first = deck.active
    assert(native.ui_painting(app.root) == "painting", "BLOCKED: use a visible desktop in the interactive station")
    assert(app.motion_enabled and not first.chat.window.reduced, "BLOCKED: animation policy disabled")
    assert(native.ui_scale(96) == dpi, "BLOCKED: requested DPI was not applied")
    print("CHECK tab stripe: switch, move pointer, then reverse")
    local full = stripe(first, true)
    app.menu(menu.new)
    local second = deck.active
    -- A chat without any text closes when another one is opened.
    for _, tab in ipairs({ first, second }) do native.ui_text(tab.chat.window.input, "draft") end
    wait(250)
    tabs.select(first)
    assert(stripe(first, false) < full, "expected an active tab transition")
    sweep(260)
    stripe(first, true)
    for i = 1, 8 do
        tabs.select(i % 2 == 1 and second or first)
        sweep(20)
        stripe(deck.active, false)
    end
    wait(250)
    stripe(first, true)
    assert(stripe(second, false) == 0)
    for _, index in ipairs({ 2, 3, 4, 1 }) do
        print("CHECK active caption, underline and three initials", policy.labels[index])
        assert(op(button(policy.labels[index]), "point", 1) == 1, "unreachable mode " .. policy.labels[index])
        sweep(300)
        settled_mode(policy.order[index])
        native.ui_focus(deck.active.chat.window.input)
        wait(60)
        settled_mode(policy.order[index])
    end
    for _, mode in ipairs({ "readonly", "user", "standard", "yolo", "readonly" }) do
        app.menu(menu[mode])
        sweep(32)
    end
    wait(300)
    settled_mode("readonly")
    app.menu(menu.yolo)
    sweep(32)
    tabs.select(second)
    sweep(260)
    stripe(second, true)
    tabs.select(first)
    sweep(260)
    stripe(first, true)
    settled_mode("yolo")
    print("CHECK navigation fold and disable motion during a switch")
    if not app.nav.visible then
        op(main, "scale_test", 96, 1050, 700)
        wait(350)
    end
    assert(app.nav.visible and native.ui_painting(app.nav.page) == "painting", "navigation unavailable")
    local header = button(t("tree_title"))
    for _ = 1, 2 do
        local prior = app.settings.collapsed
        assert(op(header, "click") == 1)
        -- BM_CLICK is posted. Measure the fold after the app receives it, even on a busy desktop.
        for _ = 1, 30 do
            if app.settings.collapsed ~= prior then break end
            wait(15)
        end
        sweep(300)
        if app.nav.before then wait(250) end
        assert(app.settings.collapsed ~= prior and not app.nav.before and app.nav.fraction == 256,
            "unfinished navigation fold at " .. tostring(app.nav.fraction))
    end
    app.menu(menu.user)
    sweep(24)
    app.settings.animate = false
    appearance.apply(app)
    wait(110)
    settled_mode("user")
    tabs.select(second)
    stripe(second, true)
    print("transition endpoints PASS", lang, theme, dpi)
    native.ui_quit(0)
end

-- Stop this private run with a usable diagnostic on the first unexpected condition.
--@param message string Failure and stack trace from the scheduled test.
--@return nil No return value.
--@effect Prints the failure, attempts to save the private frame and exits only this test host.
local function fail(message)
    io.stderr:write(message, "\n")
    local ok, w, h, pixels = pcall(driver.capture, main)
    if ok then pcall(require("tools.png").write, util.join(output, "failure.png"), w, h, pixels) end
    native.ui_quit(1)
end

sched.spawn(visit, fail)
os.exit(native.ui_run())
