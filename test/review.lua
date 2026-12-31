--[[
Author: WaterRun
Date: 2026-12-14
File: review.lua
Description: Exercise real application windows, the review countdown and both network conversations on isolated loopback endpoints. Only a synthetic marker can be written inside the fixture.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sessions = require("yaca.sessions")
local cases = {
    { "allow", "ALLOW", true }, { "deny", "DENY" }, { "ask", "ASK" },
    { "incomplete", "ALLOW" }, { "tool", "ALLOW" }, { "early", "ALLOW" },
    { "deadline", "ALLOW" }, { "manual delete", "ALLOW" },
    { "short", "ALLOW" }, { "inspect", "ALLOW" }, { "stop", "ALLOW" },
    { "background", "ALLOW", true }, { "minimized", "ALLOW", true }, { "whole file", "ALLOW", true },
    { "passing fault", "ALLOW", true }, { "lasting fault", "ALLOW" }, { "mode change", "ASK", true },
    { "late answer", "ALLOW", true }, { "crossed deny", "ALLOW" }, { "crossed stop", "ALLOW" },
}

for _, row in ipairs(cases) do
    -- A marker is created only after an explicit, complete authorization from the isolated reviewer.
    --@param root string Disposable workspace owned by the current test.
    --@param data string Private data root and XML folder.
    --@return nil No return value.
    --@effect Starts a separate desktop instance, drives its pending action and inspects its saved outcomes.
    --@error Raises for tool leakage, a missing prompt, uncontrolled fallback, duplicate delivery or unauthorized writes.
    f.case("Permission review " .. row[1], function(root, data)
        local scenario = row[1]
        f.configure(data, f.wire.listen(), nil, nil, ((scenario == "short" or scenario == "late answer") and "[Agent]\r\nReviewSeconds=3\r\n"
            or scenario == "mode change" and "[Agent]\r\nConfirmYolo=0\r\n" or ""))
        local marker = root .. "\\review-proof.txt"
        local deletion = scenario == "manual delete"
        if deletion then assert(native.fs_write(marker, "original", true)) end
        f.start(root, root)
        local main = f.control(nil, nil, "New chat  -  yaca")
        f.op(f.control(main, "Edit"), "text", "One local test action")
        f.click(main, "Send")
        local peer = f.request()
        local args = { path = "review-proof.txt" }
        -- A source file of ordinary length is no reason to call the user.
        local content = scenario == "whole file" and ("local value = 1\r\n"):rep(3000) or "verified"
        if not deletion then args.content = content end
        if scenario == "background" then
            f.click(main, "New chat")
            f.control(nil, nil, "New chat  -  yaca")
        elseif scenario == "minimized" then f.op(main, "minimize") end
        local calls = { { deletion and "delete" or "write", args, "one" } }
        f.answer(peer, f.stream("openai", nil, calls))
        if scenario == "background" or scenario == "minimized" then
            -- Nobody looks at the chat: the review starts and lets the task go on.
            local reviewer = f.request()
            assert(not f.find(main, "YacaWindow", "Approval needed") and not native.fs_stat(marker))
            f.answer(reviewer, f.stream("openai", row[2]))
            local tail, body = f.request()
            assert(body.tools and native.fs_read(marker) == "verified")
            f.answer(tail, f.stream("openai", "REVIEW_FINISHED"))
            if scenario == "minimized" then f.op(main, "restore") else f.click(main, "Replied · One local test action") end
            f.finished(main, "REVIEW_FINISHED")
            f.op(main, "close")
            f.exit(0)
            return
        end
        local dialog = f.control(main, nil, "Approval needed")
        assert(f.op(main, "enabled") == 1 and not f.find(0, "YacaWindow", nil, 2), "authorization opened a second window")
        for _, caption in ipairs({ "Deny", "Allow", "Details" }) do
            assert(f.op(f.control(dialog, "Button", caption), "point", 0) == 1, caption .. " not reachable")
        end
        if deletion then
            assert(not f.wire.request(320), "deletion was delegated to the reviewer")
            f.click(dialog, "Deny")
        else
            local reviewer, request = f.request()
            assert(not request.tools and #request.messages == 2 and request.messages[2].content:find("One local test action", 1, true))
            assert(request.messages[2].content:find("review-proof.txt", 1, true))
            assert(not request.messages[2].content:find("Earlier requests", 1, true))
            assert(not native.fs_stat(marker))
            local body = f.stream("openai", row[2], scenario == "tool" and calls or nil, scenario == "incomplete")
            if scenario == "passing fault" or scenario == "lasting fault" then
                -- A local model service that is short of memory refuses with status 400 and works again later.
                local refusal = '{"error":{"message":"prefill memory guard rejected this prompt: free system memory or reduce context length"}}'
                f.answer(reviewer, refusal, 400)
                for _ = 1, scenario == "lasting fault" and 3 or 0 do f.answer(f.request(), refusal, 400) end
                if scenario == "passing fault" then reviewer = f.request() end
            end
            if scenario == "crossed deny" or scenario == "crossed stop" then
                -- The consent arrives while the window is busy, and the user refuses before it could show that.
                local button = f.control(scenario == "crossed deny" and dialog or main, "Button", scenario == "crossed deny" and "Deny" or "Stop")
                assert(f.op(button, "enabled") == 1 and f.op(main, "freeze") == 1)
                f.answer(reviewer, body)
                f.wait(400)
                local pressed = f.op(button, "click")
                assert(f.op(main, "thaw") == 1 and pressed == 1)
                if scenario == "crossed stop" then
                    f.expect(main, "Stopped.")
                    f.wait(240)
                    assert(not native.fs_stat(marker) and not f.wire.request(220))
                    f.op(main, "close")
                    f.exit(0)
                    return
                end
            elseif scenario == "stop" or scenario == "inspect" then
                f.answer(reviewer, "", 200, body)
                if scenario == "stop" then
                    f.click(main, "Stop")
                    f.expect(main, "Stopped.")
                    assert(not f.find(main, "YacaWindow", "Approval needed"))
                    pcall(f.wire.respond, reviewer, body, false)
                    f.wait(240)
                    assert(not native.fs_stat(marker) and not f.wire.request(220))
                    f.op(main, "close")
                    f.exit(0)
                    return
                end
                assert(f.op(f.control(dialog, "Button", "Details"), "point", 1) == 1)
                local details = f.control(nil, nil, "Action details")
                assert(f.op(main, "enabled") == 0 and not f.find(details, "Button", "Allow"))
                f.expect(details, "review-proof.txt")
                f.expect(details, "Full arguments")
                pcall(f.wire.respond, reviewer, body, false)
                f.click(details, "Close")
                assert(f.op(main, "enabled") == 1 and f.control(main, nil, "Approval needed") == dialog)
                f.control(dialog, "Static", "Review stopped. Confirm this action.")
                assert(not native.fs_stat(marker) and not f.wire.request(210))
                assert(f.op(f.control(dialog, "Button", "Deny"), "point", 1) == 1)
            elseif scenario == "deadline" or scenario == "early" or scenario == "short" or scenario == "late answer" then
                f.answer(reviewer, "", 200, body)
                if scenario ~= "early" then
                    local started = native.now_ms()
                    local target = (scenario == "short" or scenario == "late answer") and 3000 or require("yaca.config").REVIEW_SECONDS * 1000
                    -- The default review period is longer than the general fixture timeout.
                    --@param none Uses the active review strip.
                    --@return integer|nil Handle of the notice that calls the user.
                    f.until_ready(function()
                        return f.find(dialog, "Static", "No answer from the model yet. Decide now or keep waiting.")
                    end, "review timeout notice", target + 3000)
                    local elapsed = (native.now_ms() - started) & 0xffffffff
                    assert(elapsed >= target - 1100 and elapsed < target + 3000, elapsed)
                    assert(not native.fs_stat(marker))
                end
                if scenario == "late answer" then
                    -- Nobody has decided in the meantime, so the answer counts.
                    f.wait(1500)
                    assert(f.wire.respond(reviewer, body, false))
                else
                    f.click(dialog, "Deny")
                    -- A busy computer takes a moment. The answer comes once the refusal has been taken.
                    --@param none Looks at the main window.
                    --@return boolean True without a pending question.
                    f.until_ready(function() return not f.find(main, "YacaWindow", "Approval needed") end, "refusal taken")
                    pcall(f.wire.respond, reviewer, body, false)
                end
            elseif scenario == "lasting fault" then
                f.control(dialog, "Static", "The model service failed and is asked again. You can decide now.")
                assert(not native.fs_stat(marker))
                f.click(dialog, "Deny")
            else
                f.answer(reviewer, body)
                -- An answer that breaks off is asked for again, a few times.
                for _ = 1, scenario == "incomplete" and 3 or 0 do f.answer(f.request(), body) end
                if scenario == "mode change" then
                    f.control(dialog, "Static", "Review inconclusive. Confirm this action.")
                    assert(not native.fs_stat(marker))
                    f.click(main, "Yolo")
                elseif scenario == "ask" or scenario == "tool" or scenario == "incomplete" then
                    f.control(dialog, "Static", scenario == "incomplete"
                        and "The model service failed and is asked again. You can decide now."
                        or "Review inconclusive. Confirm this action.")
                    assert(not native.fs_stat(marker))
                    f.click(dialog, "Deny")
                end
            end
        end
        local next_peer, next_body = f.request()
        assert(next_body.tools and next_body.messages[#next_body.messages].role == "tool")
        f.answer(next_peer, f.stream("openai", "REVIEW_FINISHED"))
        f.finished(main, "REVIEW_FINISHED")
        assert(not f.find(main, "YacaWindow", "Approval needed"))
        if scenario == "allow" then f.expect(main, "Allowed by review") end
        assert(not f.wire.request(150))
        f.op(main, "close")
        f.exit(0)
        local saved = assert(sessions.load(data, sessions.list(data)[1].id))
        assert(#saved.messages == 4 and saved.messages[3].role == "tool")
        local verdict = "deny"
        if scenario == "mode change" then verdict = nil
        elseif row[3] then verdict = "review_allow"
        elseif scenario == "deny" then verdict = "review_deny" end
        assert(saved.messages[3].decision == verdict)
        for _, message in ipairs(next_body.messages) do assert(message.decision == nil, "local verdict leaked to model") end
        if row[3] then assert(native.fs_read(marker) == content and not saved.messages[3].is_error)
        elseif deletion then assert(native.fs_read(marker) == "original")
        else assert(not native.fs_stat(marker) and saved.messages[3].is_error) end
    end)
end
