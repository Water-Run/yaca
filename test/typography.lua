--[[
Author: WaterRun
Date: 2026-12-15
File: typography.lua
Description: Exercise real Markdown table layout, mixed scripts, narrow viewports and reading during a synthetic stream on a private desktop.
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
local app = assert(require("yaca.app").start({ "--selftest" }))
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

local window = require("yaca.ui.window")
local view = app.tabs.active.chat.window

-- Save a synthetic window, never capturing another process or a real conversation.
--@param name string File stem inside the private test directory.
--@return nil No return value.
--@effect Records a PNG for a visual check of cell edges and wrapping.
local function shot(name)
    wait(230)
    local w, h, rgb = driver.capture(main)
    require("tools.png").write(util.join(output, name .. ".png"), w, h, rgb)
end

-- Check single-row layout at multiple widths and preserve a manual reading position during generation.
--@param none Uses the in-memory sample and the test-owned main frame.
--@return nil No return value.
--@effect Changes only the disposable test view and finishes its message pump.
--@error Rejects lost text, changed selection or a forced jump during an incoming reply.
local function visit()
    wait(100)
    local answer = [[## 代理功能核对

以下各项来自同一组示例。 Test a line before the table.

| 维度 | yaca | DeepSeek Harness | Claude Code | OpenAI Codex | OpenCode | Pi |
|:---|:---|:---|:---:|:---|---:|:---|
| 实现语言 | Lua 5.5 + C 原生层 | TypeScript | TypeScript（闭源） | Rust (codex-rs) | TypeScript | TypeScript |
| 工具执行 | **串行**，每步落盘 | 批处理 | 工具循环 | 工具循环 | 工具循环 | 工具循环 |
| 结果配对 | `history.restore` 按 ID 配对 | — | — | **normalize.rs** | 43 | — |
| 标记 | {\\rtf1} | 甲\|乙 | *hello* | ~~~ | 3 | 末列 |

表格后的文本应当正常换行。The next sentence belongs outside the grid.

| Name | Result |
|---|---:|
| B | 20 |
| Longer | 100 |

End of sample.]]
    op(main, "scale_test", 192, 1400, 750)
    wait(100)
    local session = app.tabs.active.chat.session
    session.messages = { { role = "assistant", content = answer } }
    window.render_conversation(view, session.messages)
    local rich = assert(driver.find(main, "RICHEDIT50W") or driver.find(main, "RichEdit20W"))
    shot("wide")
    local text = op(rich, "text")
    print("rendered bytes", #text, op(rich, "class"), op(rich, "visible"), text:find("│", 1, true) and "plain" or "grid")
    assert(text:find("末列", 1, true) and text:find("End of sample.", 1, true))
    print("wide", op(rich, "viewport", 1))
    -- An older RichEdit can keep the system font DPI when only the frame gets a
    -- simulated DPI event. Force a physically narrow viewport for the horizontal check.
    op(main, "scale_test", 96, 515, 615)
    shot("narrow")
    print("narrow", op(rich, "viewport", 1))
    local _, extent = op(rich, "viewport", 1)
    assert(extent > 0, "the test grid must overflow the narrow viewport")
    op(rich, "wheel", -1200, 4)
    shot("right")
    print("right", op(rich, "viewport", 1))
    op(rich, "wheel", -120, 4)
    wait(120)
    local pos, last = op(rich, "viewport", 1)
    assert(pos == last and pos > 0)
    op(rich, "wheel", 1800, 4)
    op(rich, "scrollbar", 7)
    wait(120)
    op(main, "scale_test", 192, 995, 700)
    shot("scaled")
    window.stream_delta(view, "text", ("First sample\n"):rep(140))
    wait(250)
    op(rich, "wheel", 720)
    wait(100)
    local line = native.ui_reading(view.transcript)
    local length = native.ui_rich_length(view.transcript)
    assert(view.detached and line > 0)
    for i = 1, 15 do
        window.stream_delta(view, "text", "Changing row " .. i .. "\n")
        wait(31)
        assert(native.ui_reading(view.transcript) == line)
        assert(native.ui_rich_length(view.transcript) == length)
    end
    wait(650)
    assert(native.ui_reading(view.transcript) == line and native.ui_rich_length(view.transcript) > length)
    op(rich, "scrollbar", 7)
    wait(200)
    assert(not view.detached and native.ui_rich_length(view.transcript) > length)
    window.end_reply(view, "Complete.")
    wait(120)
    assert(op(rich, "text"):find("Complete.", 1, true))
    local code = [[
### 读懂配置文件

`config.ini` 按用途分节。下面是一份配置摘录。

~~~ini
[Interface]
SystemTray=1
CloseToTray=0
RecentCount=12

[Lua]
OfferTool=1
Libraries=1
~~~

## 在脚本中读取

~~~lua
-- 只显示第一行
local data = assert(fs.read("backup.log", 65536))
print(data:match("[^\r\n]+"))
~~~

End after code.]]
    window.render_conversation(view, { { role = "assistant", content = code } })
    op(rich, "scrollbar", 6)
    shot("code")
    local result = op(rich, "text")
    assert(result:find("Libraries=1", 1, true) and result:find("End after code.", 1, true))
    app.settings.theme = theme == "dark" and "light" or "dark"
    require("yaca.ui.appearance").apply(app)
    shot("code-switch")
    assert(op(rich, "text") == result, "palette changed the code block or surrounding text")
    app.menu(1211)
    shot("shells")
    app.menu(1021)
    shot("workspace")
    app.menu(1011)
    shot("styles")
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
