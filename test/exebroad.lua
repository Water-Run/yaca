--[[
Author: WaterRun
Date: 2026-12-22
File: exebroad.lua
Description: Check the XML node limit through two packaged model adapters and a local loopback fixture.
]]

package.path = "src/?.lua;" .. package.path
local sessions = require("yaca.sessions")
local f = require("test.fixture")
local config = require("yaca.config")
local failures = 0
for _, protocol in ipairs({"openai", "anthropic"}) do
    -- Deliver two wide invalid arguments and a final text response through the actual adapter.
    --@param root string Fresh test-only application directory.
    --@param data string Its local profile.
    --@return nil No result.
    --@effect Drives the GUI, serves loopback SSE and reads the saved conversation after exit.
    --@error Rejects a missing request, tool result, final answer or missing XML.
    f.case(protocol .. " exchange", function(root, data)
        f.configure(data, f.wire.listen(), protocol)
        local prefs = assert(config.load(data))
        assert(config.change(prefs, {context_window = 1000000}))
        f.start(root, root)
        local main = f.control()
        f.op(f.control(main, "Edit"), "text", "Check a sample")
        f.click(main, "Send")
        local extra = {}
        for j = 1, 150000 do extra[j] = 0 end
        for i = 1, 2 do
            local peer = f.request()
            f.answer(peer, f.stream(protocol, nil, {{"read", {path = "example.txt", extra = extra}, "dummy" .. i}}))
        end
        local last, body = f.request()
        assert(require("yaca.json").encode(body):find("Unknown argument: extra", 1, true), "tool validation missing")
        f.answer(last, f.stream(protocol, "FINAL_RESPONSE"))
        f.finished(main, "FINAL_RESPONSE")
        f.op(main, "close")
        f.exit(0)
        local row = assert(sessions.list(data)[1])
        local doc, reason = sessions.load(data, row.id)
        print(protocol, "size", row.size, "generation", row.generation, "catalog", row.state, "reopened", not not doc, reason)
        if not doc or #doc.messages ~= 6 or doc.messages[6].content ~= "FINAL_RESPONSE" then failures = failures+1 end
    end)
end
assert(failures == 0, "unreadable conversations: " .. failures)
print("Both protocols reopened PASS")
