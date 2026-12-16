--[[
Author: WaterRun
Date: 2026-12-16
File: drafts.lua
Description: Exercise review drafts, wrapping, direction changes, selection and the edit scrollbar on an isolated private desktop.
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

-- Measure the visible native vertical scroll bar, excluding the enclosing composer frame.
--@param edit integer Draft HWND.
--@return integer Width in physical pixels consumed by the non-client bar.
local function bar(edit)
    local left, _, right = op(edit, "bounds")
    local x, _, r = op(edit, "client")
    return (right - left) - (r - x)
end

-- Drive a draft beyond both boundaries and verify that scrolling preserves editing state.
--@param edit integer Visible native editor.
--@param value string Full original text.
--@return nil No return value.
--@effect Scrolls and selects a range inside the private draft.
--@error Rejects hidden overflow, dead wheel packets, motion after release or edits caused by scrolling.
local function scroll(edit, value)
    op(edit, "scrollbar", 6)
    local first = op(edit, "first_line")
    print("bar", bar(edit), "top", first, "range", op(edit, "viewport", 0))
    assert(first == 0 and bar(edit) > 0, "no reachable top or scroll bar")
    op(edit, "highlight", 2, 8)
    for i = 1, 8 do op(edit, "wheel", -15) end
    local middle = op(edit, "first_line")
    assert(middle > first, "precision wheel ignored")
    for i = 1, 6 do op(edit, "wheel", -1200) end
    local last = op(edit, "first_line")
    wait(120)
    assert(last >= middle and last == op(edit, "first_line"), "inertial overshoot")
    op(edit, "scrollbar", 7)
    print("lines", first, middle, last, op(edit, "first_line"))
    assert(last == op(edit, "first_line"), "wheel and scroll bar bottom differ")
    op(edit, "wheel", 120)
    assert(op(edit, "first_line") < last, "wheel did not reverse")
    local a, b = op(edit, "highlighted")
    assert(a == 2 and b == 8 and op(edit, "text") == value, "scroll affected selection or text")
    op(edit, "scrollbar", 6)
    assert(op(edit, "first_line") == 0)
end

-- Open the real unconfigured recovery flow and try both explicit and automatic line breaks.
--@param none Uses only the disposable application profile.
--@return nil No return value.
--@effect Changes simulated DPI, resizes the chat, inspects its native control and exits the test loop.
--@error Rejects inaccessible text, layout creep, movement of Send or a stale scroll range.
local function visit()
    wait(120)
    local dpi = tonumber(arg[3]) or 96
    op(main, "scale_test", dpi, 1020, 730)
    wait(140)
    app.recover("ini", "C:\\Sample\\Archive\\config.ini")
    wait(210)
    local repair = assert(driver.find(0, "YacaWindow", t("repair_ini")))
    local text = op(assert(driver.find(repair, "Edit")), "text")
    op(assert(driver.find(repair, "Button", t("repair_draft"))), "click")
    wait(400)
    local edit = assert(driver.find(main, "Edit"))
    local send = assert(driver.find(main, "Button", t("send")))
    local _, long_y = op(edit, "bounds")
    local _, send_y = op(send, "bounds")
    print("draft", dpi, #text, op(edit, "highlighted"))
    assert(op(edit, "text") == text and op(edit, "highlighted") == 0, "recovery must start on line one")
    if arg[4] == "shots" then
        local w, h, rgb = driver.capture(main)
        require("tools.png").write(util.join(output, "draft.png"), w, h, rgb)
    end
    scroll(edit, text)
    op(edit, "text", "Short")
    wait(280)
    local _, short_y = op(edit, "bounds")
    local _, fixed_y = op(send, "bounds")
    print("short", bar(edit), long_y, short_y, send_y, fixed_y)
    assert(bar(edit) == 0 and short_y >= long_y and fixed_y == send_y, "short draft did not settle")
    local wrapped = ("Yaca 文本 12345 "):rep(145)
    op(edit, "text", wrapped)
    wait(300)
    scroll(edit, wrapped)
    op(main, "scale_test", dpi, 710, 510)
    wait(250)
    scroll(edit, wrapped)
    local lines = ("a\r\n\r\n"):rep(33) .. "END"
    native.ui_text(app.tabs.active.chat.window.input, lines)
    wait(300)
    assert(op(edit, "first_line") > 0 and op(edit, "highlighted") == op(edit, "length"), "inserted caret not visible")
    scroll(edit, lines)
    op(edit, "text", "")
    wait(220)
    assert(bar(edit) == 0 and op(edit, "first_line") == 0)
    local chat = app.tabs.active.chat
    local question = require("yaca.ui.question")
    assert(question.open(chat, ""))
    wait(200)
    local side = assert(driver.find(0, "YacaWindow", t("btw_title", chat.settings.prefix)))
    local box = assert(driver.find(side, "Edit"))
    op(box, "text", lines)
    wait(220)
    scroll(box, lines)
    question.close(chat)
    local connection = config.connection(settings)
    connection.label = "Fixture"
    require("yaca.ui.trial").open(app, connection)
    wait(180)
    local trial = assert(driver.find(0, "YacaWindow", t("trial") .. "  ·  Fixture"))
    local entry = assert(driver.find(trial, "Edit"))
    op(entry, "text", wrapped)
    wait(220)
    scroll(entry, wrapped)
    assert(op(edit, "text") == "" and op(edit, "first_line") == 0)
    print("draft scrolling PASS")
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
