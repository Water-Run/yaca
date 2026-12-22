--[[
Author: WaterRun
Date: 2026-12-22
File: stop.lua
Description: Time Stop during a private, finite cmd to Windows PowerShell wait. The fixture approves only its own loopback request and never uses a saved connection or real conversation.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sessions = require("yaca.sessions")

-- Verify the process started before measuring the time from a Stop click to the idle notice.
--@param root string Fresh test workspace and executable folder.
--@param data string Disposable settings and XML mirror.
--@return nil No return value.
--@effect Runs a bounded PowerShell wait, cancels via the GUI and reopens the resulting XML.
--@error Raises on a missing approval, missing start marker or an observable write after stopping.
f.case("Stop during nested PowerShell", function(root, data)
    f.configure(data, f.wire.listen())
    f.start(root, root)
    local main = f.control()
    f.op(f.control(main, "Edit"), "text", "Synthetic stop test")
    f.click(main, "Send")
    local peer = f.request()
    local command = 'powershell.exe -NoProfile -NonInteractive -Command "Set-Content -Path ready.txt -Value ready; Start-Sleep -Seconds 5; Set-Content -Path later.txt -Value late"'
    f.answer(peer, f.stream("openai", nil, { { "exec", { command = command, timeout = 600 } } }))
    local review = f.request()
    f.answer(review, f.stream("openai", "ASK"))
    f.click(f.control(main, nil, "Approval needed"), "Allow")
    -- The file belongs to the disposable workspace and can only be written by the child.
    --@param none Captures the private directory.
    --@return boolean True after Windows PowerShell begins the test.
    f.until_ready(function() return native.fs_stat(root .. "\\ready.txt") ~= nil end, "PowerShell started")
    local button = f.control(main, "Button", "Stop")
    local start = native.now_ms()
    assert(f.op(button, "click") == 1)
    f.expect(main, "Stopped.")
    local elapsed = (native.now_ms() - start) & 0xffffffff
    print("Click to stop notice (ms)", elapsed)
    assert(not f.wire.request(200), "another request followed cancellation")
    f.wait(6200)
    assert(not native.fs_stat(root .. "\\later.txt"), "PowerShell continued writing after Stop")
    f.op(main, "close")
    f.exit(0)
    local saved = assert(sessions.load(data, sessions.list(data)[1].id))
    assert(saved.state == "stopped", "stopped action should remain distinct from an interrupted or failed request")
    local last = saved.messages[#saved.messages]
    assert(last.role == "tool" and last.content:find("[stopped by the user]", 1, true))
    local osinfo = native.sys_info()
    if arg[2] == "outer" and (osinfo.major < 6 or osinfo.major == 6 and osinfo.minor < 2) then
        assert(last.content:find("No private job", 1, true), "missing legacy job fallback diagnostic")
        print("Legacy process tree fallback confirmed")
    end
    local lines = {}
    for _, entry in ipairs(native.fs_list(data .. "\\LOG")) do
        lines[#lines + 1] = assert(native.fs_read(data .. "\\LOG\\" .. entry.name))
    end
    local log = table.concat(lines)
    assert(log:find("\tstopping\t") and log:match("\tstopped\t%x+\t%d+"))
    assert(elapsed < 5000, "stop waited for the child to finish")
end)
