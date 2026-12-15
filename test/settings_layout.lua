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
local guide = arg[4] == "guide"
local illustrations = { options = "general", modes = "settings", connections = "connections", ssh = "ssh",
    shells = "shells", lua = "lua", priorities = "priorities", choose = "providers", preset = "connection",
    appearance = "appearance" }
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
if guide then
    local local_row, lab = config.connection(settings), config.connection(settings)
    local_row.label, local_row.model = "", "local-chat"
    lab.label, lab.model, lab.endpoint = "", "lab-chat", "https://lab.example/v1/chat/completions"
    assert(config.publish(settings, { local_row, lab }))
    assert(config.change(settings, { user_prompt = language == "zh" and "修改前说明原因。" or "Explain changes first." }))
end
local app = assert(require("yaca.app").start({ "--selftest", output }))
local main = assert(driver.find(0, "YacaWindow"))
local measure = require("test.form_bounds")
local w, h, dpi = (arg[3] or "1090x760x96"):match("^(%d+)x(%d+)x(%d+)$")
assert(w, "expected width x height x DPI, e.g. 790x620x96")
w, h, dpi = tonumber(w), tonumber(h), tonumber(dpi)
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

-- Show the manual's examples in real controls. Do not run the sample or contact a service.
--@param name string Current settings section.
--@return nil No return value.
--@effect Selects a row or syntax-checks a short editor sample in the disposable profile.
--@error Fails if a required child is missing or input cannot be delivered.
local function example(name)
    if name == "connections" then
        local list = assert(driver.find(main, "ListBox"))
        op(list, "row", 2)
        wait(180)
        assert(op(list, "selection") == 2)
    elseif name == "shells" then
        local page = assert(driver.find(main, "YacaWindow", t("shells_title")))
        local picker = assert(driver.find(page, "ComboBox"))
        op(picker, "choose", 3)
        wait(160)
        local console = assert(driver.find(page, "RICHEDIT50W") or driver.find(page, "RichEdit20W"))
        op(console, "replace", "dir backup.log")
        wait(120)
    elseif name == "lua" then
        local page = assert(driver.find(main, "YacaWindow", t("lua_title")))
        local source = assert(driver.find(page, "RICHEDIT50W") or driver.find(page, "RichEdit20W"))
        local folder = assert(driver.find(page, "Edit", output))
        op(folder, "text", "C:\\YacaSample")
        local sample = "local text = assert(fs.read('backup.log', 65536))\r\n"
            .. "for line in text:gmatch('[^\\r\\n]+') do\r\n    if line:find('ERROR') then print(line) end\r\nend"
        op(source, "text", sample)
        op(assert(driver.find(page, "Button", t("lua_check"))), "click")
        wait(380)
    end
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
    if guide then example(name) end
    local x, y, overlaps = measure(main, name, dpi)
    issues = issues + overlaps
    if x > 0 then
        print("horizontal overflow", name, x)
        issues = issues + 1
    end
    -- The physical monitor may cap a large DPI request, so check the actual frame.
    local left, top, right, bottom = op(main, "client")
    if (right - left) * 96 >= 774 * dpi and (bottom - top) * 96 >= 564 * dpi and y > 0 then
        print("unnecessary vertical scrolling", name, y)
        issues = issues + 1
    end
    local width, height = native.ui_size(tab.current.body)
    print(name, width, height, x, y)
    for _, issue in ipairs(native.ui_audit(app.root)) do
        print("layout", name, issue.kind, util.truncate(issue.text, 54))
        issues = issues + 1
    end
    if guide and illustrations[name] then
        local png = require("tools.png")
        local page = assert(driver.find(main, "YacaWindow", t("options")))
        local width, height, pixels = driver.capture(page, true)
        png.write(util.join(output, illustrations[name] .. ".png"), width, height, png.reduce(width, height, pixels))
    elseif arg[4] == "shots" then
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

-- Check rows that appear only while changing a setting without moving any profile data.
--@param key string Active section name.
--@return nil No return value.
--@effect Toggles a draft location and saves a series of slider changes in the test profile.
--@error Rejects stale controls, an enabled empty destination, lost edits or extra scrolling after reset.
local function exercise(key)
    if key == "options" then
        local page = assert(driver.find(main, "YacaWindow", t("general")))
        local action = assert(driver.find(page, "Button", t("data_switch")))
        local draft = util.join(output, "example")
        click("data_custom")
        local edit = assert(driver.find(page, "Edit", ""))
        assert(op(action, "enabled") == 0, "empty destination")
        op(edit, "text", draft)
        wait(160)
        assert(op(action, "enabled") == 1 and not native.fs_stat(draft))
        local x, _, overlaps = measure(main, "custom folder", dpi)
        assert(x == 0 and overlaps == 0)
        click("data_portable")
        assert(op(edit, "visible") == 0 and op(action, "enabled") == 0)
        click("data_custom")
        assert(op(edit, "visible") == 1 and op(edit, "text") == draft, "lost custom folder text")
        click("data_portable")
        inspect("portable")
    elseif key == "prompts" then
        local slider = assert(driver.find(main, "msctls_trackbar32"))
        local original = op(slider, "position")
        for i = 62, 88 do op(slider, "slider", i) end
        wait(120)
        assert(driver.find(main, "Static", "88%"), "stale threshold preview")
        local started = native.now_ms()
        while app.settings.compact_percent ~= 88 and ((native.now_ms() - started) & 0xffffffff) < 4000 do wait(50) end
        assert(config.load(data).compact_percent == 88, "threshold was not saved")
        op(slider, "slider", original)
        app.menu(require("yaca.ui.window").MENU.subagents)
        wait(390)
        assert(config.load(data).compact_percent == original, "switching pages lost the threshold edit")
    end
end

-- Visit each top-level settings page and both types of connection editor.
--@param none Uses this test's private process and generated data.
--@return nil No return value.
--@effect Measures each page, then exits the test message loop.
--@error Rejects missing controls, overlapping siblings, horizontal scrolling or unexpected vertical overflow.
local function visit()
    wait(180)
    if guide then
        op(main, "resize", w, h)
        op(main, "resize_end")
    else
        op(main, "scale_test", dpi, w, h)
    end
    assert(native.ui_scale(96) == dpi)
    wait(180)
    print("frame", op(main, "client"))
    for _, category in ipairs(require("yaca.ui.preferences").categories) do
        inspect(category[1], require("yaca.ui.window").MENU[category[1]])
        if arg[4] == "actions" then exercise(category[1]) end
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
    if guide then
        op(assert(driver.find(main, "Button", "DeepSeek")), "click")
        inspect("preset")
    end
    print("exceptions", issues)
    assert(issues == 0, "settings layout exceptions")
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
