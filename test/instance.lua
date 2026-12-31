--[[
Author: WaterRun
Date: 2026-12-31
File: instance.lua
Description: Exercise repeat launch, restore, concurrent chat counts and normal exit confirmations in a disposable copy of the packaged application.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local util = require("yaca.util")
local f = require("test.fixture")
local op = f.op
-- Some input method helpers inherit the working directory and outlive the test window.
-- Keep all three launches in a stable directory. Only the explicit workspace is disposable.
local working = assert(native.fs_full_path("build"))

-- Send the empty request used by a second interactive process with this profile.
--@param data string Absolute synthetic data directory.
--@param title string Expected dialog caption in the running process's language.
--@return integer Existing process's dialog window.
--@effect Uses the normal profile mutex and bounded window request.
--@error Fails on a duplicate owner, missing prompt or blocked delivery.
local function relaunch(data, title)
    local key = util.hex(native.sha256(util.canonical(native.fs_full_path(data)):lower()))
    local first, reason = native.ui_instance(key, "", false)
    assert(first == false, reason or "second owner")
    -- Locate only the synthetic application's visible top-level prompt.
    --@param none Uses the expected title.
    --@return integer|nil Popup window once visible.
    local function prompt() return f.find(0, "YacaWindow", title) end
    return f.until_ready(prompt, title, 4500)
end

-- Dismiss only the existing test instance's exit confirmation.
--@param answer integer IDNO to cancel or IDYES to confirm.
--@return nil No return value.
--@effect Sends one choice to the standard message box and waits for dismissal on cancellation.
--@error Rejects an exit that does not protect pending work.
local function confirm(answer)
    local dialog = f.control(nil, "#32770", "yaca")
    local text = ""
    for _, id in ipairs(op(dialog, "children")) do
        if op(id, "class") == "Static" then text = text .. op(id, "text") end
    end
    assert(text:find("discard unsaved changes", 1, true), text)
    op(dialog, "menu", answer)
    if answer == 7 then
        -- Allow the native message loop to return before trying the next launch.
        --@param none Uses only the original message box handle.
        --@return boolean True when the confirmation is gone.
        f.until_ready(function() return not op(dialog, "exists") end, "exit cancelled")
    end
end

-- Record a prompt when a picture was requested.
--@param dialog integer Existing process's dialog window.
--@param suffix string Text added before the file extension.
--@return nil No return value.
--@effect Writes one PNG, or none where Windows cannot draw for another process.
--@error Raises for a failed capture on a drawable desktop.
local function picture(dialog, suffix)
    if not arg[2] then return end
    local w, h, rgb = f.capture(dialog)
    if w then require("tools.png").write(arg[2]:gsub("%.png$", suffix .. ".png"), w, h, rgb) end
end

-- Observe one and two pending conversations, including a background chat, then decline and accept exit.
--@param root string Temporary application and working folder.
--@param data string Isolated settings folder.
--@return nil No return value.
--@effect Starts a real second EXE and two loopback requests. Records an optional diagnostic screenshot.
--@error Rejects lost drafts, a stacked prompt, a stale count or a bypassed confirmation.
f.case("Running instance", function(root, data)
    f.configure(data, f.wire.listen())
    f.wire.start(root .. "\\yaca.exe", working, '"' .. root .. '"')
    local main = f.control()
    local title = "yaca is already running"
    local idle = "No conversations in progress."
    local dialog = relaunch(data, title)
    f.control(dialog, "Static", idle)
    f.control(dialog, "Static", "yaca " .. require("yaca.app").VERSION)
    assert(op(f.control(dialog, "Edit"), "text"):lower() == (root .. "\\yaca.exe"):lower())
    local stamp
    for _, id in ipairs(op(dialog, "children")) do
        if op(id, "class") == "Static" and op(id, "text"):match("Started .*%d%d:%d%d:%d%d") then stamp = id end
    end
    assert(stamp, "missing start time")
    assert(relaunch(data, title) == dialog and not f.find(0, "YacaWindow", title, 2))
    f.click(dialog, "OK")
    -- The prompt goes after its own message has been handled, which a busy computer can delay.
    --@param none Uses the prompt and its owner.
    --@return boolean True when the prompt is gone and the frame can be used again.
    f.until_ready(function() return not op(dialog, "exists") and op(main, "enabled") == 1 end, "prompt closed", 5000)
    op(main, "minimize")
    f.wait(250)
    assert(op(main, "minimized") == 1)
    f.wire.start(root .. "\\yaca.exe", working, '--data "' .. data .. '"', true)
    dialog = f.control(nil, nil, title)
    f.click(dialog, "OK")
    assert(op(main, "minimized") == 1, "acknowledging restored the owner")
    f.click(relaunch(data, title), "Bring to front")
    assert(op(main, "minimized") == 0 and op(main, "visible") == 1)
    op(f.control(main, "Edit"), "text", "FIRST_LOCAL_REQUEST")
    f.click(main, "Send")
    local first = f.request()
    op(main, "menu", 1001)
    f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "SECOND_LOCAL_REQUEST")
    f.click(main, "Send")
    local second = f.request()
    dialog = relaunch(data, title)
    f.control(dialog, "Static", "2 conversations in progress.")
    picture(dialog, "")
    f.answer(first, f.stream("openai", "First reply"))
    f.control(dialog, "Static", "1 conversation in progress.")
    f.click(dialog, "Close running yaca")
    confirm(7)
    f.answer(second, f.stream("openai", "Second reply"))
    f.finished(main, "Second reply")
    local draft = f.control(main, "Edit")
    op(draft, "text", "LOCAL_DRAFT")
    dialog = relaunch(data, title)
    f.control(dialog, "Static", idle)
    f.click(dialog, "Close running yaca")
    confirm(7)
    assert(op(draft, "text") == "LOCAL_DRAFT")
    f.click(relaunch(data, title), "Close running yaca")
    confirm(6)
    f.exit(0)
end)

-- Closing a notification is harmless even when the real frame normally hides to the tray.
--@param root string Temporary program folder.
--@param data string Independent Chinese settings folder.
--@return nil No return value.
--@effect Hides the private frame using its configured close action and then exits through the prompt.
--@error Rejects a hidden prompt, clipped buttons or a tray-only exit.
f.case("Tray instance", function(root, data)
    f.configure(data, nil, nil, "zh")
    local config = require("yaca.config")
    local settings = assert(config.load(data))
    settings.tray, settings.close_to_tray = true, true
    assert(config.save(settings))
    f.wire.start(root .. "\\yaca.exe", working, '"' .. root .. '"')
    local main = f.control()
    local title = "yaca 已在运行"
    op(main, "close")
    f.wait(300)
    local dialog = relaunch(data, title)
    f.control(dialog, "Static", "当前没有正在进行的对话。")
    for _, label in ipairs({ "确定", "置顶窗口", "关闭运行中的 yaca" }) do
        assert(op(f.control(dialog, "Button", label), "point", 0) == 1, label)
    end
    picture(dialog, "-zh")
    op(dialog, "close")
    f.wait(200)
    assert(op(main, "minimized") == 1 or op(main, "visible") == 0)
    f.click(relaunch(data, title), "置顶窗口")
    assert(op(main, "visible") == 1 and op(main, "minimized") == 0)
    local exit = f.control(relaunch(data, title), "Button", "关闭运行中的 yaca")
    assert(op(exit, "click") == 1)
    f.exit(0)
end)
