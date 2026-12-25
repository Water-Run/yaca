--[[
Author: WaterRun
Date: 2026-12-26
File: session_end.lua
Description: Ask the packaged frame whether Windows may log off while it is idle, holds a draft or a script, or runs a task. No logoff is started and only a loopback service is contacted.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local op = f.op
-- Documented bits of the WM_QUERYENDSESSION reason. Windows ignores the answer to a critical request.
local ordinary, critical = 0, 0x40000000

-- Compare the answer to a logoff request in every state that an ordinary exit protects.
--@param root string Test installation and workspace.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Types drafts, sends one message to a loopback server and closes the program normally.
--@error Raises when unsent or running work would be lost silently, or when an idle program holds up a logoff.
f.case("Logoff protection", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en", "[Sound]\r\nEnabled=0\r\n")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local input = f.control(main, "Edit")
    -- Systems before Windows Vista cannot show a reason. Windows 6.0 shows it, but does not let another
    -- process read it. There, a refusal without a prompt from yaca means that Windows took the reason.
    local system = native.sys_info()
    local readable = system.major > 6 or system.major == 6 and system.minor >= 1
    -- Wait for the frame to give the expected answer to an ordinary logoff request.
    --@param allowed boolean True when nothing would be lost.
    --@param state string Description of the current state.
    --@param reason string|nil Text that Windows would show with a refusal.
    --@return nil No return value.
    --@error Raises after the fixture timeout, or for a missing, wrong or outdated reason.
    local function answers(allowed, state, reason)
        -- Ask again until the page has processed the last change.
        --@param none Captures the expected answer.
        --@return boolean True once the answers agree.
        f.until_ready(function() return (op(main, "end_session", ordinary) ~= 0) == allowed end, state, 6000)
        assert(op(main, "end_session", critical) ~= 0, "refused a critical shutdown while " .. state)
        if readable then
            local shown = op(main, "end_reason")
            assert(shown == reason, state .. ": " .. tostring(shown))
        elseif system.major == 6 and not allowed then
            f.wait(200)
            assert(not f.find(0, "#32770"), "Windows did not take the reason while " .. state)
        end
    end
    answers(true, "idle")
    op(input, "text", "half a sentence")
    answers(false, "holding a draft", "Unsent or unsaved work: New chat")
    op(input, "text", "")
    answers(true, "idle after clearing the draft")
    op(input, "text", "first question")
    f.click(main, "Send")
    local peer = f.request()
    answers(false, "running a task", "A task is still running: first question")
    -- Work in a background tab counts as well.
    op(main, "menu", 1001)
    f.control(nil, nil, "New chat  -  yaca")
    answers(false, "running a task in another tab", "A task is still running: first question")
    f.answer(peer, f.stream("openai", "ALL_DONE"))
    answers(true, "idle after the reply")
    -- An unsaved script on the interpreter page is written by the user too.
    local form = f.menu(main, 1212, "Lua")
    -- Find either native generation of RichEdit. The source is the first one on the page.
    --@param none Captures the interpreter page.
    --@return integer|nil Script editor once it is visible.
    local script = f.until_ready(function()
        return f.find(form, "RICHEDIT50W", nil, 1) or f.find(form, "RichEdit20W", nil, 1)
    end, "script editor")
    answers(true, "showing an empty script")
    op(script, "text", "while true do end")
    answers(false, "holding a script", "Unsent or unsaved work: Lua")
    f.click(form, "Run")
    op(f.control(nil, "#32770", "Lua"), "menu", 6)
    local stop = f.control(form, "Button", "Stop")
    -- Verify that the worker started before clearing its source.
    --@param none Captures this page's Stop button.
    --@return boolean True once execution can be cancelled.
    f.until_ready(function() return op(stop, "enabled") == 1 end, "manual worker")
    answers(false, "running a script", "A task is still running: Lua")
    op(stop, "click")
    -- The source can be edited again only after the worker has ended.
    --@param none Captures the script editor.
    --@return boolean True once the page is idle.
    f.until_ready(function() return op(script, "enabled") == 1 end, "script to stop")
    op(script, "text", "")
    answers(true, "idle after clearing the script")
    assert(not f.find(0, "#32770"), "an idle program showed a prompt")
    op(main, "close")
    f.exit(0)
end)
