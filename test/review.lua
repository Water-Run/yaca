--[[
Author: WaterRun
Date: 2026-12-12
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
        f.configure(data, f.wire.listen())
        local marker = root .. "\\review-proof.txt"
        local deletion = scenario == "manual delete"
        if deletion then assert(native.fs_write(marker, "original", true)) end
        f.start(root, root)
        local main = f.control(nil, nil, "New chat  -  yaca")
        f.op(f.control(main, "Edit"), "text", "One local test action")
        f.click(main, "Send")
        local peer = f.request()
        local args = { path = "review-proof.txt" }
        if not deletion then args.content = "verified" end
        local calls = { { deletion and "delete" or "write", args, "one" } }
        f.answer(peer, f.stream("openai", nil, calls))
        local dialog = f.control(nil, nil, "Approval needed")
        if deletion then
            assert(not f.wire.request(320), "deletion was delegated to the reviewer")
            f.click(dialog, "Deny")
        else
            local reviewer, request = f.request()
            assert(not request.tools and #request.messages == 2 and request.messages[2].content:find("One local test action", 1, true))
            assert(request.messages[2].content:find("review-proof.txt", 1, true))
            assert(not native.fs_stat(marker))
            local body = f.stream("openai", row[2], scenario == "tool" and calls or nil, scenario == "incomplete")
            if scenario == "deadline" or scenario == "early" then
                f.answer(reviewer, "", 200, body)
                if scenario == "deadline" then
                    local started = native.now_ms()
                    f.control(dialog, "Static", "Review timed out. Confirm this action.")
                    local elapsed = (native.now_ms() - started) & 0xffffffff
                    assert(elapsed >= 12000 and elapsed < 21000, elapsed)
                    assert(not native.fs_stat(marker))
                end
                f.click(dialog, "Deny")
                pcall(f.wire.respond, reviewer, body, false)
            else
                f.answer(reviewer, body)
                if scenario == "ask" or scenario == "tool" or scenario == "incomplete" then
                    f.control(dialog, "Static", "Review inconclusive. Confirm this action.")
                    assert(not native.fs_stat(marker))
                    f.click(dialog, "Deny")
                end
            end
        end
        local next_peer, next_body = f.request()
        assert(next_body.tools and next_body.messages[#next_body.messages].role == "tool")
        f.answer(next_peer, f.stream("openai", "REVIEW_FINISHED"))
        f.expect(main, "REVIEW_FINISHED")
        assert(not f.wire.request(150))
        f.op(main, "close")
        f.exit(0)
        local saved = assert(sessions.load(data, sessions.list(data)[1].id))
        assert(#saved.messages == 4 and saved.messages[3].role == "tool")
        if row[3] then assert(native.fs_read(marker) == "verified" and not saved.messages[3].is_error)
        elseif deletion then assert(native.fs_read(marker) == "original")
        else assert(not native.fs_stat(marker) and saved.messages[3].is_error) end
    end)
end
