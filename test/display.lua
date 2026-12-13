--[[
Author: WaterRun
Date: 2026-12-13
File: display.lua
Description: Drive the actual property pages in a fresh private development host through synthetic per-monitor DPI messages. Inspect exposed sibling rectangles and capture only generated profiles.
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
if arg[4] == "configured" then
    preferences.protocol = "openai"
    preferences.endpoint = "http://127.0.0.1:1/v1/chat/completions"
    preferences.model = "offline-layout"
end
assert(config.change(settings, preferences))
local app = assert(require("yaca.app").start({ "--selftest" }))
local main = assert(driver.find(0, "YacaWindow"))
local issues, reported = 0, {}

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

-- Produce an identification label without reading editable values.
--@param hwnd integer Host-owned child.
--@param class string Native class name.
--@return string Short diagnostic name.
local function describe(hwnd, class)
    if class == "Static" or class == "Button" then return class .. " " .. util.truncate(op(hwnd, "text"), 44) end
    return class
end

-- Detect intersecting sibling rectangles. Some intentionally overlaid controls are checked visually.
--@param parent integer Private frame, page or panel.
--@param label string Display mode and selected category.
--@param dpi integer Simulated pixels per 96 design units.
--@return nil No return value.
--@effect Writes the first occurrence of each overlap for review, without collecting field values.
local function inspect(parent, label, dpi)
    local siblings = {}
    for _, child in ipairs(op(parent, "children")) do
        local class = op(child, "class")
        local x, y, r, b = op(child, "bounds")
        if class == "YacaWindow" then inspect(child, label, dpi)
        elseif r > x and b > y then
            local name = describe(child, class)
            if class == "Edit" and (b - y) * 96 < 26 * dpi then
                local pad = (4 * dpi) // 96
                y, b = y - pad, b + pad
            end
            for _, peer in ipairs(siblings) do
                local dx, dy = math.min(peer.r, r) - math.max(peer.x, x), math.min(peer.b, b) - math.max(peer.y, y)
                local key = label .. "/" .. name .. "/" .. peer.name
                if dx > 2 and dy > 2 and not reported[key] then
                    print("overlap", dpi, label, name, peer.name, dx, dy)
                    reported[key], issues = true, issues + 1
                end
            end
            siblings[#siblings + 1] = { name = name, x = x, y = y, r = r, b = b }
        end
    end
end

-- Inspect real layouts at common scale factors and return to the original monitor.
--@param none Uses the generated application frame and settings.
--@return nil No return value.
--@effect Opens property pages, delivers monitor-change events, writes selected screenshots and exits the private loop.
--@error Rejects ignored DPI changes, missing settings content, unbounded GDI growth and accumulated geometry drift.
local function visit()
    wait(150)
    local first, base
    local sequence = { 96, 120, 144, 168, 192, 240, 192, 144, 120, 96 }
    for pass, dpi in ipairs(sequence) do
        local width = pass <= 6 and 990 or pass == 10 and 990 or 685
        op(main, "scale_test", dpi, width, 690)
        wait(150)
        assert(native.ui_scale(96) == dpi)
        for _, menu in ipairs({ 1206, 1205, 1209, 1011, 1012, 1210, 1019, 1211, 1212 }) do
            app.menu(menu)
            wait(75)
            assert(app.tabs.active.key == "options" and app.tabs.active.current)
            inspect(main, tostring(menu), dpi)
            if menu == 1206 and width == 990 then
                local control = assert(driver.find(main, "msctls_updown32"))
                local _, y, _, bottom = op(control, "bounds")
                local actual = bottom - y
                print("DPI", dpi, "stepper", actual, "GDI", op(main, "gdi"))
                if not first then first = actual end
                if pass == #sequence then assert(math.abs(actual - first) <= 1, "monitor round-trip drift") end
            end
            if arg[3] == "shots" and ((menu == 1206 and pass <= 6) or (pass == 5 or pass == 8)) then
                local w, h, rgb = driver.capture(main)
                require("tools.png").write(util.join(output, menu .. "-" .. pass .. ".png"), w, h, rgb)
            end
        end
        local current = op(main, "gdi")
        base = base or current
        assert(current < base + 48, "GDI resources grew after monitor swap")
        io.stdout:flush()
    end
    if arg[3] == "small" then
        app.menu(1001)
        local view = app.tabs.active.chat.window
        local picture = assert(native.fs_read("docs/images/zh/start.png"))
        local photos = require("yaca.ui.attachments")
        for _, dimensions in ipairs({ { 96, 800, 560 }, { 96, 640, 440 }, { 120, 640, 445 }, { 96, 530, 408 } }) do
            local dpi, width, height = table.unpack(dimensions)
            local label = "screen-" .. width .. "-" .. dpi
            op(main, "scale_test", dpi, width, height)
            wait(240)
            if not view.images then
                for i = 1, 4 do assert(photos.add(view, picture)) end
            end
            wait(160)
            local w, h, rgb = driver.capture(main)
            require("tools.png").write(util.join(output, label .. ".png"), w, h, rgb)
            assert(op(driver.find(main, "Button", require("yaca.i18n").t("send")), "point", 0) == 1)
            local names = require("yaca.i18n")
            for _, key in ipairs({ "file_path_add" }) do
                local target = assert(driver.find(main, "Button", names.t(key)))
                assert(op(target, "point", 0) == 1, key .. " clipped")
            end
            for i = 1, 4 do
                assert(op(driver.find(main, "Button", names.t("image_remove") .. " " .. i), "point", 0) == 1)
            end
        end
        photos.set(view, nil)
    end
    print("geometry exceptions", issues)
    assert(issues == 0, "overlapping property controls")
    native.ui_quit(0)
end

-- Leave the test host on any application or assertion error instead of blocking the real desktop.
--@param message string Diagnostic emitted by the test coroutine.
--@return nil No return value.
--@effect Writes the diagnostic and sets a failing process exit code.
local function fail(message)
    io.stderr:write(tostring(message), "\n")
    native.ui_quit(1)
end

sched.spawn(visit, fail)
os.exit(native.ui_run())
