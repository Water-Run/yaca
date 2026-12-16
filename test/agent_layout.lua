--[[
Author: WaterRun
Date: 2026-12-16
File: agent_layout.lua
Description: Check first display, resizing, folding and reopening of an already completed subagent's Markdown blocks on a private Windows desktop.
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
local pane = app.tabs.workers
local chat = app.tabs.active.chat
local menu = require("yaca.ui.window").MENU
local sample = { number = 1, title = "Layout", task = "Check the log.", state = "done", steps = 0, trace = "",
    mode = "readonly", requested = "readonly", at = os.time(), finished = os.time(),
    answer = "**Log**\n\n~~~text\n08:30:01  Source ready\n08:30:02  Destination not found\n~~~" }

-- Measure the rendered code cell in the upper part of the actual conversation, above the input bar.
--@param name string Label for this geometry checkpoint.
--@return nil No return value.
--@effect Captures the active page in memory and prints the measured width.
--@error Rejects a code cell sized from a placeholder viewport or a duplicate copy target.
local function verify(name)
    wait(260)
    local page = assert(driver.find(main, "YacaWindow", t("multi_child")))
    local w, h, rgb = driver.capture(page, true)
    local stride = w * 3 + 1
    -- The border is present even when an older RichEdit omits the dark cell background in a print DC.
    local color = theme == "dark" and string.char(63, 67, 78) or string.char(190, 199, 216)
    local span = 0
    for y = native.ui_scale(80), h - native.ui_scale(173) do
        local pos = stride * y + 2
        local line = 0
        for x = 0, w - 1 do
            local offset = pos + 3 * x
            line = rgb:sub(offset, offset + 2) == color and line + 1 or 0
            span = math.max(span, line)
        end
    end
    -- EM_FORMATRANGE uses the capture device DPI even when the private frame simulates another monitor.
    local expected = (native.ui_size(pane.editor.transcript) - native.ui_scale(26))
        * op(main, "dpi") / native.ui_scale(96)
    print(name, expected, span, #pane.editor.codes)
    assert(span > expected * 0.9 and span < expected * 1.06, "code block did not fit the conversation")
    assert(#pane.editor.codes == 1 and pane.editor.codes[1].text:find("Source ready", 1, true))
    assert(op(assert(driver.find(page, "Edit")), "text") == "child draft")
end

-- Start with a completed record and select it before its central page has ever had a width.
--@param none Uses only synthetic UI state in an empty private profile.
--@return nil No return value.
--@effect Simulates resizing, panel changes and switching back to the primary agent.
--@error Rejects layout changes that lose the user's draft or duplicate code actions.
local function visit()
    wait(180)
    local dpi = tonumber(arg[3]) or 96
    op(main, "scale_test", dpi, 1050, 660)
    wait(180)
    chat.session.workers = { sample }
    pane.open(chat)
    pane.select(chat, sample)
    native.ui_text(pane.editor.input, "child draft")
    verify("first")
    app.menu(menu.children)
    verify("folded")
    app.menu(menu.children)
    verify("expanded")
    op(main, "scale_test", dpi, 843, 610)
    verify("narrow")
    pane.select(chat, nil)
    wait(90)
    pane.select(chat, sample)
    verify("reopened")
    pane.select(chat, nil)
    op(main, "scale_test", dpi, 1030, 696)
    wait(180)
    pane.open(chat)
    wait(160)
    local panel = assert(driver.find(main, "YacaWindow", t("multi_panel")))
    op(assert(driver.find(panel, "Button", t("multi_new"))), "click")
    wait(180)
    local page = assert(driver.find(main, "YacaWindow", t("multi_child")))
    local input = assert(driver.find(page, "Edit"))
    local draft = lang == "zh" and "复核备份报告中的失败记录" or "Check the backup report"
    op(input, "text", draft)
    for _, key in ipairs({ "implement", "general", "explore", "review" }) do
        local choice = assert(driver.find(page, "Button", t("worker_" .. key)), key)
        assert(op(choice, "point", 1) == 1, "clipped role " .. key)
        wait(90)
        assert(chat.worker and chat.worker.role == key and chat.worker.fresh)
    end
    assert(op(input, "text") == draft)
    local status
    for _, label in ipairs(op(page, "children")) do
        if op(label, "class") == "Static" and op(label, "text"):find(t("worker_review"), 1, true) then
            status = op(label, "text")
            if status:find("Readonly", 1, true) then break end
        end
    end
    assert(status and status:find(t("not_configured"), 1, true), "missing unconfigured model label")
    local w, h, pixels = driver.capture(page, true)
    require("tools.png").write(util.join(output, "roles.png"), w, h, pixels)
    print("role selection PASS", lang, dpi)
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
