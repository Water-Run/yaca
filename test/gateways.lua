--[[
Author: WaterRun
Date: 2026-12-13
File: gateways.lua
Description: Verify that interrupted provider output cannot dispatch incomplete work, that pending input returns to its draft and that retry after reopening keeps one complete tool exchange.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sessions = require("yaca.sessions")
local op = f.op

-- Build a complete non-streaming tool request for a compatibility endpoint.
--@param protocol string Provider adapter name.
--@return string JSON envelope requesting only a single read of an isolated file.
local function response(protocol)
    if protocol == "openai" then
        return [=[{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"one","type":"function","function":{"name":"read","arguments":"{\"path\":\"one.txt\"}"}}]},"finish_reason":"tool_calls"}]}]=]
    end
    return [=[{"type":"message","role":"assistant","content":[{"type":"tool_use","id":"one","name":"read","input":{"path":"one.txt"}}],"stop_reason":"tool_use"}]=]
end

for _, protocol in ipairs({ "openai", "anthropic" }) do
    -- Trigger an interrupted action, restart the private process and return one valid JSON response on resume.
    --@param root string Generated installation and workspace.
    --@param data string Temporary model settings.
    --@return nil No return value.
    --@effect Never approves a new write. Reads only the local fixture after manual resume.
    --@error Rejects a misleading success, duplicate replay, changed history or unpaired tool call.
    f.case("Gateway interruption and resume " .. protocol, function(root, data)
        f.configure(data, f.wire.listen(), protocol)
        assert(native.fs_write(root .. "\\one.txt", "LOCAL_READBACK", true))
        f.start(root, root)
        local main = f.control(nil, nil, "New chat  -  yaca")
        op(f.control(main, "Edit"), "text", "Gateway test")
        f.click(main, "Send")
        local peer = f.request()
        local stream = f.stream(protocol, nil, { { "write", { path = "never.txt", content = "incomplete" }, "cut" } })
        if protocol == "openai" then stream = stream:gsub('"finish_reason":"tool_calls"', '"finish_reason":"aborted"')
        else stream = stream:gsub('"stop_reason":"tool_use"', '"stop_reason":"pause_turn"') end
        f.answer(peer, stream)
        f.expect(main, "Error")
        assert(not f.wire.request(180) and not f.find(main, "YacaWindow", "Approval needed"))
        assert(not native.fs_stat(root .. "\\never.txt"))
        local previous = assert(sessions.list(data)[1])
        assert(previous.state == "error", "failure not shown in the catalog")
        assert(#sessions.load(data, previous.id).messages == 1)
        op(main, "close")
        f.exit(0)
        f.start(root, root)
        main = f.control(nil, nil, "New chat  -  yaca")
        local recent = f.control(f.control(main, nil, "Navigation"), "ListBox")
        op(recent, "row", 1)
        f.expect(main, "previous request")
        local resume = f.control(main, "Button", "Resume task")
        assert(op(resume, "point", 1) == 1)
        local retry, body = f.request()
        assert(body.messages[#body.messages].content == "Gateway test" or protocol == "anthropic")
        f.answer(retry, response(protocol))
        local follow, history = f.request()
        local result = history.messages[#history.messages]
        local content = protocol == "openai" and result.content or result.content[1].content
        assert(content:find("LOCAL_READBACK", 1, true))
        local final = "\239\187\191" .. f.stream(protocol, "FINAL_ANSWER"):gsub("\n", "\r")
        f.answer(follow, final)
        f.expect(main, "FINAL_ANSWER")
        op(main, "close")
        f.exit(0)
        local item = assert(sessions.list(data)[1])
        assert(item.hash == previous.hash and item.state == "done")
        local saved = assert(sessions.load(data, item.id))
        assert(#saved.messages == 4 and saved.messages[3].tool_call_id == "one")
    end)
end

-- The application must not echo a provider's reflected key or continue consuming queued input after failure.
--@param root string Private installation folder.
--@param data string Synthetic connection only.
--@return nil No return value.
--@effect Replies with a single 401 and checks the owning editor's draft, then discards that fixture.
--@error Rejects reflected data, lost input or a second network request after the first failed.
f.case("Reflected credential and pending draft", function(root, data)
    local marker = "fixture-reflected-credential"
    f.configure(data, f.wire.listen(), "openai", "en", "ApiKey=" .. marker .. "\r\n")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local input = f.control(main, "Edit")
    op(input, "text", "Primary")
    f.click(main, "Send")
    local peer = f.request()
    op(input, "text", "Keep this draft")
    f.click(main, "Send")
    f.answer(peer, '{"error":{"message":"Unexpected key ' .. marker .. '"}}', 401)
    local seen = f.expect(main, "HTTP 401")
    assert(not seen:find(marker, 1, true))
    assert(not f.wire.request(350), "queued text submitted during a failed turn")
    assert(op(input, "text") == "Keep this draft")
    local item = assert(sessions.list(data)[1])
    assert(not native.fs_read(sessions.path(data, item.id)):find(marker, 1, true))
    op(input, "text", "")
    f.wait(120)
    op(main, "close")
    f.exit(0)
end)
