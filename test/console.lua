--[[
Author: WaterRun
Date: 2026-12-22
File: console.lua
Description: Probe scrollback, editable prompt boundaries and on-screen output on an isolated local command shell.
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
local t = require('yaca.i18n').t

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

-- Submit local commands and keep reading earlier output while later lines arrive.
--@param none Uses the generated workspace and private host only.
--@return nil No return value.
--@effect Starts and stops one local CMD process, exercises keyboard input and optionally prints the settings page.
--@error Fails if history can change or console output overwrites pending text or displaces the reader.
local function visit()
    app.menu(1211)
    wait(250)
    local page = assert(driver.find(main, "YacaWindow", t("shells_title")))
    local picker = assert(driver.find(page, "ComboBox"))
    local console = assert(driver.find(page, "RICHEDIT50W") or driver.find(page, "RichEdit20W"))
    op(picker, "choose", 3)
    wait(180)
    print("initial", op(console, "text"))
    assert(op(console, "text") == "cmd>> ")
    op(console, "highlight", 0, 3)
    op(console, "replace", "bad")
    assert(op(console, "text") == "cmd>> ", "editable prompt")
    op(console, "highlight", 6, 6)
    op(console, "replace", "echo console-ready")
    local submitted = native.now_ms()
    op(console, "key", 13)
    repeat
        wait(40)
    until op(console, "text"):find("console%-ready[\r\n]+console%-ready") or
        ((native.now_ms() - submitted) & 0xffffffff) >= 10000
    print("First echo check (ms)", (native.now_ms() - submitted) & 0xffffffff)
    print("echo", op(console,"text"))
    assert(op(console, "text"):find("console%-ready[\r\n]+console%-ready"))
    op(console, "replace", "echo OK ready & echo WARNING check & echo ERROR failed")
    op(console, "key", 13)
    wait(540)
    local draft = 'echo "pending text" %TEMP% /?'
    op(console, "replace", draft)
    local _, caret = op(console, "highlighted")
    wait(170)
    assert(op(console, "text"):sub(-#draft) == draft and op(console, "highlighted") == caret)
    op(picker, "choose", 2)
    wait(220)
    op(console, "replace", 'Write-Output "test" $env:TEMP')
    wait(180)
    assert(op(console, "text"):find('Write-Output "test" $env:TEMP', 1, true))
    if arg[3] == "shots" then
        local width, height, pixels = driver.capture(assert(driver.find(main, "YacaWindow", t("options"))), true)
        require("tools.png").write(util.join(output, "powershell.png"), width, height, pixels)
    end
    op(console, "highlight", 13, -1)
    op(console, "replace", "")
    op(picker, "choose", 3)
    wait(200)
    assert(op(console, "text"):sub(-#draft) == draft)
    if arg[3] == "shots" then
        local width, height, pixels = driver.capture(assert(driver.find(main, "YacaWindow", t("options"))), true)
        local ink = require("yaca.ui.ink")
        for _, name in ipairs({ "indigo", "sky", "purple", "green", "orange", "red" }) do
            local color = ink[name][theme == "dark" and 2 or 1]
            assert(pixels:find(string.pack(">I3", color), 1, true), "missing terminal color " .. name)
        end
        require("tools.png").write(util.join(output, "terminal.png"), width, height, pixels)
    end
    op(console, "highlight", caret - #draft, caret)
    op(console, "replace", "for /L %i in (1,1,100) do @echo line-%i")
    op(console, "key", 13)
    wait(690)
    local bottom = op(console, "first_line")
    print("output", op(console, "length"), op(console, "text"):sub(-128), bottom, op(console, "viewport", 0))
    print("caret", op(console, "highlighted"))
    assert(bottom > 0, "console did not follow its tail")
    op(console, "replace", "ping -n 3 127.0.0.1 >nul & echo delayed")
    op(console, "key", 13)
    wait(210)
    op(console, "replace", "echo unfinished")
    op(console, "wheel", 480)
    local first = op(console, "first_line")
    assert(first < bottom, "wheel did not move")
    wait(2600)
    local text = op(console, "text")
    print("anchor", first, op(console, "first_line"), text:sub(-85))
    assert(text:find("delayed[\r\n]+cmd>> echo unfinished$"))
    assert(op(console, "first_line") == first, "new output moved the reader")
    op(picker, "choose", 2)
    wait(210)
    assert(op(console, "text") == "powershell>> ")
    op(picker, "choose", 3)
    wait(230)
    assert(op(console, "text"):find("cmd>> echo unfinished$"))
    assert(op(console, "first_line") == first, "switching shells lost the scroll anchor")
    op(assert(driver.find(page, "Button", t("stop"))), "click")
    wait(500)
    app.tabs.active.current.cancel()
    print("console navigation PASS")
    native.ui_quit(0)
end

-- Stop this private run with a usable diagnostic on the first unexpected condition.
--@param message string Failure and stack trace from the scheduled test.
--@return nil No return value.
--@effect Prints the failure and exits only this test host.
local function fail(message)
    if app.tabs.active.current and app.tabs.active.current.cancel then app.tabs.active.current.cancel() end
    io.stderr:write(message, "\n")
    native.ui_quit(1)
end

sched.spawn(visit, fail)
os.exit(native.ui_run())
