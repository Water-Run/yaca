--[[
Author: WaterRun
Date: 2026-12-15
File: settings_layout.lua
Description: Measure settings viewports and optionally capture the twelve categories and nested editors in a fresh private host. Uses synthetic connections and never connects to a service.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local driver = require("yaca.test")
local sched = require("yaca.sched")
local config = require("yaca.config")
local fs = require("yaca.fsx")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local op = driver.op
local output = util.dirname(native.fs_exe_path())
assert(util.is_within(output, native.fs_full_path("build")) and util.basename(output):match("^display%-%x+$"))
local data = config.data_dir()
assert(not native.fs_stat(data) and fs.mkdirs(data), "fresh settings host required")
driver.observe_self()
local language = arg[1] == "en" and "en" or "zh"
local settings = assert(config.load(data))
assert(config.change(settings, { language = language, theme = arg[2] == "dark" and "dark" or "light",
    animate = false, automatic = false, sound_enabled = false, label = "Desktop",
    protocol = "openai", model = "sample-chat", endpoint = "http://127.0.0.1:1/v1", variant = "custom",
    effort_levels = "low,medium,high", effort = "medium" }))
local app = assert(require("yaca.app").start({ "--selftest" }))
local main = assert(driver.find(0, "YacaWindow"))
local issues = 0

-- Wait for the next private message pump tick after layout and focus events.
--@param delay integer Milliseconds before resuming the measurement.
--@return nil No return value.
--@effect Resumes only the current test coroutine after the requested interval.
local function wait(delay)
    local key = "layout:" .. native.now_ms()
    -- Release the pending measurement.
    --@param none Captures the scheduler key.
    --@return nil No return value.
    --@effect Resumes the suspended test.
    sched.after(delay, function() sched.wake(key) end)
    sched.wait(key)
end

-- Measure scrolling on form viewports, excluding intentionally scrollable lists and document controls.
--@param parent integer Window handle in this isolated process.
--@return integer Largest horizontal range in physical pixels.
--@return integer Largest vertical range in physical pixels.
local function ranges(parent)
    local x, y = 0, 0
    for _, child in ipairs(op(parent, "children")) do
        if op(child, "class") == "YacaWindow" then
            local _, right = op(child, "viewport", 1)
            local _, bottom = op(child, "viewport", 0)
            local cx, cy = ranges(child)
            x, y = math.max(x, right or 0, cx), math.max(y, bottom or 0, cy)
        end
    end
    return x, y
end

-- Capture one fully settled page and collect the form's scroll budget.
--@param name string Stable name independent of the selected language.
--@param command integer|nil Menu selection, or nil for a nested editor.
--@return nil No return value.
--@effect Reports layout exceptions and optionally writes a bitmap of this private application.
--@error Raises when the selected page, its viewport or its diagnostic image is unavailable.
local function inspect(name, command)
    if command then app.menu(command) end
    wait(190)
    local tab = app.tabs.active
    assert(tab.key == "options" and tab.current and tab.current.body, name)
    local x, y = ranges(main)
    local width, height = native.ui_size(tab.current.body)
    print(name, width, height, x, y)
    for _, issue in ipairs(native.ui_audit(app.root)) do
        print("layout", name, issue.kind, util.truncate(issue.text, 54))
        issues = issues + 1
    end
    if arg[3] ~= "check" then
        local ok = native.ui_capture(app.root, util.join(output, name .. ".bmp"))
        if not ok then
            local w, h, rgb = driver.capture(main)
            require("tools.png").write(util.join(output, name .. ".png"), w, h, rgb)
            print("native print fallback", name)
        end
    end
    io.stdout:flush()
end

-- Activate an action on the visible settings form.
--@param key string Localization key for the button caption.
--@return nil No return value.
--@effect Posts a click to the private window without moving the desktop cursor.
--@error Rejects inaccessible disabled actions.
local function click(key)
    local button = assert(driver.find(main, "Button", t(key)), key)
    assert(op(button, "enabled") == 1)
    op(button, "click")
    wait(190)
end

-- Visit each top-level settings page and both types of connection editor.
--@param none Uses this test's private process and generated data.
--@return nil No return value.
--@effect Measures each page, then exits the test message loop.
--@error Fails on unexpected content or a clipped caption in strict mode.
local function visit()
    wait(180)
    local w, h, dpi = (arg[3] or ""):match("(%d+)x(%d+)x(%d+)")
    op(main, "scale_test", tonumber(dpi) or 96, tonumber(w) or 1090, tonumber(h) or 760)
    wait(180)
    print("frame", op(main, "client"))
    for _, category in ipairs(require("yaca.ui.preferences").categories) do
        inspect(category[1], require("yaca.ui.window").MENU[category[1]])
    end
    inspect("server", 1215)
    app.tabs.active.current.select_view(1)
    wait(160)
    local remote = assert(driver.find(main, "YacaWindow", t("ssh_title")))
    local combo = assert(driver.find(remote, "ComboBox"))
    op(combo, "choose", 2)
    inspect("rdp")
    app.menu(1209)
    wait(160)
    click("edit_connection")
    inspect("edit")
    click("cancel")
    click("add_connection")
    inspect("choose")
    print("exceptions", issues)
    if arg[3] == "check" then assert(issues == 0) end
    native.ui_quit(0)
end

-- Exit with a bounded diagnostic when an expected private control is missing.
--@param message string Traceback of the fixture failure.
--@return nil No return value.
--@effect Records the failure and stops the event loop.
local function failed(message)
    io.stderr:write(message, "\n")
    native.ui_quit(1)
end

sched.spawn(visit, failed)
os.exit(native.ui_run())
