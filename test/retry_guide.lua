--[[
Author: WaterRun
Date: 2026-12-23
File: retry_guide.lua
Description: Assert that the first HTTP retry includes guidance submitted while waiting on the packaged desktop.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local json = require("yaca.json")
for _, protocol in ipairs({"openai", "anthropic"}) do
    -- Drive a real retry and inspect the wire history before answering.
    --@param root string Isolated executable directory.
    --@param data string Temporary configuration.
    --@return nil No result.
    --@effect Serves local responses and closes a temporary program instance.
    --@error Rejects a missing guide, duplicate follow-up or unexpected exit.
    f.case(protocol .. " retry guide", function(root, data)
        f.configure(data, f.wire.listen(), protocol)
        f.start(root, root)
        local main = f.control()
        local edit = f.control(main, "Edit")
        f.op(edit, "text", "first")
        f.click(main, "Send")
        local peer = f.request()
        assert(f.wire.respond(peer, "HTTP/1.1 503 Retry\r\nRetry-After: 2\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", false))
        f.expect(main, "Retrying")
        f.op(edit, "text", "TODAY_ONLY")
        f.click(main, "Send")
        local next_peer, body = f.request()
        assert(json.encode(body.messages):find("TODAY_ONLY", 1, true), "retry omitted guide")
        f.answer(next_peer, f.stream(protocol, "RETRY_DONE"))
        f.finished(main, "RETRY_DONE")
        assert(not f.wire.request(200))
        f.op(main, "close")
        f.exit(0)
    end)
end
