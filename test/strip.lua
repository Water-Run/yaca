--[[
Author: WaterRun
Date: 2026-12-16
File: strip.lua
Description: Exercise the three permanent tab strip commands, compact approvals and package time refresh in a private host without network access.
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
local preferences = { language = lang, theme = theme, animate = false, automatic = false, subagents = true }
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
local kit = require("yaca.ui.kit")

-- Activate the fixed edge control rather than the tab with the same accessible name.
--@param key string Localization key for the permanent button.
--@return nil No return value.
--@effect Dispatches a hit-tested click within the private frame.
--@error Rejects a missing, disabled or clipped button.
local function press(key)
    local button = assert(driver.find(main, "Button", t(key)), key)
    assert(op(button, "enabled") == 1 and op(button, "point", 1) == 1, "cannot press " .. key)
    wait(180)
end

-- Verify actual visibility, persisted intent, and the distinction between disabled and pressed.
--@param available boolean Current page has space for the dock.
--@param shown boolean Expected visible state.
--@return nil No return value.
--@error Rejects stale tint, stale action state or a hidden preference change.
local function navigation(available, shown)
    local button = assert(driver.find(main, "Button", t("navigation")))
    assert((op(button, "enabled") == 1) == available, "navigation availability")
    assert((driver.find(main, "YacaWindow", t("navigation")) ~= nil) == shown, "navigation visibility")
    assert(deck.actions[deck.toggle].active == shown, "navigation highlight")
    if not available then
        local prior = app.settings.sidebar
        app.menu(menu.toggle)
        assert(app.settings.sidebar == prior, "invisible toggle changed preference")
    end
end

-- Exercise both package time displays without changing the test machine's clock or time zone.
--@param none Uses a stable instant and one generated release. No network request is needed.
--@return nil No return value.
--@effect Simulates the Windows change notification after substituting a different local display value.
--@error Rejects stale labels or changes to the absolute timestamp.
local function clock()
    local instant = 1797312549
    native.packed_at = instant
    app.updates.versions = { { tag = "v1.0", time = instant, preview = false } }
    app.menu(menu.about)
    wait(190)
    local actual = native.sys_local_time(instant)
    local about = assert(driver.find(main, "Static", actual), "package label")
    assert(driver.find(main, "Static", "yaca " .. require("yaca.app").VERSION))
    local launch, request = native.ui_open_releases
    -- Observe the real button route without opening a browser in the test session.
    --@param form integer About form handle.
    --@param page string Fixed destination selector.
    --@return boolean True after recording the launch request.
    --@effect Replaces only the in-process browser call for this assertion.
    native.ui_open_releases = function(form, page) request = page return true end
    local installer = assert(driver.find(main, "Button", "luainstaller"))
    assert(not request and op(installer, "point", 1) == 1)
    wait(160)
    assert(request == "luainstaller", "incorrect link destination")
    native.ui_open_releases = launch
    if arg[3] == "shots" then
        local page = assert(driver.find(main, "YacaWindow", t("about_short")))
        local w, h, pixels = driver.capture(page)
        require("tools.png").write(util.join(output, "about.png"), w, h, pixels)
        op(main, "scale_test", 96, 763, 620)
        wait(280)
        local _, _, r, bottom = op(about, "bounds")
        local x, y, right = op(installer, "bounds")
        assert((x >= r or y >= bottom - 1) and op(installer, "point", 0) == 1)
        local _, _, edge = op(page, "bounds")
        assert(right <= edge)
        w, h, pixels = driver.capture(page)
        require("tools.png").write(util.join(output, "compact.png"), w, h, pixels)
        op(main, "scale_test", 96, 1090, 760)
        wait(270)
    end
    app.menu(menu.updates)
    wait(180)
    local built = assert(driver.find(main, "Static", t("update_built", actual)))
    local page = assert(driver.find(main, "YacaWindow", t("updates")))
    local versions = assert(driver.find(page, "ListBox"))
    assert(op(versions, "option", 1):find(actual, 1, true))
    local convert = native.sys_local_time
    local alternate = "2026-12-15 11:14:09 UTC+05:45"
    -- Represent another active Windows time zone for this instant only.
    --@param time integer Original epoch from the app or release record.
    --@return string Alternative wall time with a fractional-hour offset.
    --@error Rejects an attempt to convert an already shifted instant.
    native.sys_local_time = function(time) assert(time == instant) return alternate end
    kit.dispatch({ id = app.root, type = "time_change" })
    assert(op(about, "text") == alternate and op(built, "text") == t("update_built", alternate))
    assert(op(versions, "option", 1):find(alternate, 1, true) and native.packed_at == instant)
    native.sys_local_time = convert
    kit.dispatch({ id = app.root, type = "time_change" })
    assert(op(about, "text") == actual and op(built, "text") == t("update_built", actual))
    if arg[3] == "shots" then
        app.updates.error = "update_empty"
        app.updates.versions = require("yaca.updates").parse_list({ status = 200,
            body = '[{"tag_name":"v1.0-preview.1","published_at":"2026-12-12T16:44:00Z","prerelease":true,"draft":false}]' })
        app.updates.display()
        wait(150)
        local w, h, bytes = driver.capture(page)
        local png = require("tools.png")
        png.write(util.join(output, "updates.png"), w, h, png.reduce(w, h, bytes))
    end
    print("package and releases", actual, alternate)
end

-- Visit utility, chat, settings and compact layouts with two independent conversations.
--@param none Uses the generated application and its private configuration.
--@return nil No return value.
--@effect Exercises tab switching, resizing and closing, then exits this isolated run.
--@error Fails if an action edits an invisible preference, opens another chat or drops a settings section.
local function visit()
    wait(200)
    local first = deck.active
    navigation(true, true)
    press("navigation")
    navigation(true, false)
    press("navigation")
    navigation(true, true)
    app.menu(menu.new)
    local second = deck.active
    assert(second ~= first and second.chat)
    for _, key in ipairs({ "open", "marked", "workspace", "help", "shortcuts", "credits", "notices", "permissions" }) do
        app.menu(menu[key])
        wait(120)
        assert(not deck.active.chat and deck.active.key ~= "options", key)
        navigation(true, true)
        assert(deck.actions[deck.children].tip == t("workers_return", second.title))
    end
    clock()
    navigation(true, true)
    local updates = deck.active
    press("options")
    local settings = deck.active
    assert(settings.key == "options" and settings.current.key == "options")
    navigation(false, false)
    app.menu(menu.sounds)
    local section = settings.current
    press("options")
    assert(deck.active == updates, "return from settings")
    press("options")
    assert(deck.active == settings and settings.current == section, "lost settings section")
    press("multi_panel")
    assert(deck.active == second and second.chat.children_open and not first.chat.children_open)
    assert(deck.actions[deck.children].active)
    press("multi_panel")
    assert(not second.chat.children_open)
    tabs.select(first)
    app.menu(menu.help)
    wait(190)
    navigation(true, true)
    press("multi_panel")
    assert(deck.active == first and first.chat.children_open, "utility did not follow visit order")
    op(main, "scale_test", 96, 900, 620)
    wait(300)
    navigation(false, false)
    press("multi_panel")
    navigation(true, true)
    op(main, "scale_test", 96, 705, 560)
    wait(250)
    navigation(false, false)
    press("multi_panel")
    assert(deck.workers.full)
    app.menu(menu.focus)
    assert(not deck.workers.full and native.ui_focus_id() == first.chat.window.input)
    first.chat.pending_approval = {}
    app.reflow()
    assert(not deck.actions[deck.children].enabled)
    first.chat.pending_approval = nil
    op(main, "scale_test", 96, 1090, 720)
    wait(270)
    navigation(true, true)
    app.menu(menu.about)
    deck.close(first)
    assert(app.last == second.chat and deck.actions[deck.children].enabled)
    press("multi_panel")
    assert(deck.active == second and second.chat.children_open)
    app.menu(menu.subagents)
    deck.close(second)
    wait(180)
    assert(not app.last and not deck.actions[deck.children].enabled)
    assert(op(assert(driver.find(main, "Button", t("workers_open"))), "enabled") == 0)
    for i = #deck.items, 1, -1 do
        if deck.items[i] ~= settings then deck.close(deck.items[i]) end
    end
    assert(deck.active == settings and #deck.items == 1 and not deck.actions[deck.settings].enabled)
    app.menu(menu.settings_toggle)
    assert(deck.active == settings)
    app.menu(menu.new)
    assert(deck.active.chat and deck.actions[deck.children].enabled and deck.actions[deck.settings].enabled)
    print("strip navigation, settings return, subagents and close fallback PASS", lang)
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
