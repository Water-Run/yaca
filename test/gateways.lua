--[[
Author: WaterRun
Date: 2026-12-28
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

-- Find the list of recent conversations once it is filled, which happens after the window appears.
--@param main integer Main window of the restarted program.
--@return integer List with at least one conversation.
--@error Raises when no conversation is listed in time.
local function listed(main)
    local list = f.control(f.control(main, nil, "Navigation"), "ListBox")
    -- Look for the first row.
    --@param none Captures the list.
    --@return boolean True once there is a row to select.
    f.until_ready(function() return op(list, "count") > 0 end, "recent conversations")
    return list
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
        if protocol == "openai" then stream = stream:gsub('"finish_reason":"tool_calls"', '"finish_reason":"content_filter"')
        else stream = stream:gsub('"stop_reason":"tool_use"', '"stop_reason":"pause_turn"') end
        f.answer(peer, stream)
        f.finished(main, "Error")
        assert(not f.wire.request(180) and not f.find(main, "YacaWindow", "Approval needed"))
        assert(not native.fs_stat(root .. "\\never.txt"))
        local previous = assert(sessions.list(data)[1])
        assert(previous.state == "error", "failure not shown in the catalog")
        assert(#sessions.load(data, previous.id).messages == 1)
        op(main, "close")
        f.exit(0)
        f.start(root, root)
        main = f.control(nil, nil, "New chat  -  yaca")
        op(listed(main), "row", 1)
        f.expect(main, "previous request")
        local resume = f.control(main, "Button", "Resume task")
        assert(op(resume, "point", 1) == 1)
        local retry, body = f.request()
        assert(protocol == "anthropic" or f.said(body.messages[#body.messages].content) == "Gateway test")
        f.answer(retry, response(protocol))
        local follow, history = f.request()
        local result = history.messages[#history.messages]
        local content = protocol == "openai" and result.content or result.content[1].content
        assert(content:find("LOCAL_READBACK", 1, true))
        local final = "\239\187\191" .. f.stream(protocol, "FINAL_ANSWER"):gsub("\n", "\r")
        f.answer(follow, final)
        f.finished(main, "FINAL_ANSWER")
        op(main, "close")
        f.exit(0)
        local item = assert(sessions.list(data)[1])
        assert(item.hash == previous.hash and item.state == "done")
        local saved = assert(sessions.load(data, item.id))
        assert(#saved.messages == 4 and saved.messages[3].tool_call_id == "one")
    end)

    -- A reply that reaches the output limit continues by itself three times. After that the user decides.
    --@param root string Private model simulation installation.
    --@param data string Temporary settings and conversation folder.
    --@return nil No return value.
    --@effect Restarts the program after a partial reply and clicks the action on the restored transcript.
    --@error Rejects a missing or endless continuation, a repeated partial call, an orphan continuation or a lost draft.
    f.case("Output limit and continuation " .. protocol, function(root, data)
        f.configure(data, f.wire.listen(), protocol)
        f.start(root, root)
        local main = f.control(nil, nil, "New chat  -  yaca")
        local input = f.control(main, "Edit")
        op(input, "text", "Long answer")
        f.click(main, "Send")
        local peer = f.request()
        local stream = f.stream(protocol, "PART_ONE", { { "write", { path = "truncated.txt", content = "no" } } })
        stream = stream:gsub('"finish_reason":"tool_calls"', '"finish_reason":"length"')
            :gsub('"stop_reason":"tool_use"', '"stop_reason":"max_tokens"')
        for _ = 1, 3 do
            f.answer(peer, stream)
            local request
            peer, request = f.request()
            local tail = request.messages[#request.messages]
            local text = protocol == "openai" and tail.content or tail.content[1].text
            assert(tail.role == "user" and text:find("Continue exactly where it stopped", 1, true), text)
            assert(request.messages[#request.messages - 1].role == "assistant" and not request.messages[#request.messages - 1].tool_calls)
        end
        op(input, "text", "Next task")
        f.answer(peer, stream)
        f.expect(main, "length limit")
        assert(not f.wire.request(280), "endless continuation of truncated output")
        assert(op(input, "text") == "Next task")
        assert(not native.fs_stat(root .. "\\truncated.txt"))
        local item = assert(sessions.list(data)[1])
        assert(item.state == "truncated")
        op(input, "text", "")
        f.wait(100)
        op(main, "close")
        f.exit(0)
        f.start(root, root)
        main = f.control(nil, nil, "New chat  -  yaca")
        op(listed(main), "row", 1)
        f.expect(main, "length limit")
        local resume = f.control(main, "Button", "Resume task")
        assert(op(resume, "point", 1) == 1)
        local next_peer, req = f.request()
        local tail = req.messages[#req.messages]
        assert(tail.role == "user" and not req.messages[#req.messages - 1].tool_calls)
        f.answer(next_peer, f.stream(protocol, "PART_TWO"))
        f.finished(main, "PART_TWO")
        op(main, "close")
        f.exit(0)
        local saved = assert(sessions.load(data, item.id))
        assert(saved.state == "answered" and #saved.messages == 7)
        assert(saved.messages[2].truncated and saved.messages[5].truncated and saved.messages[6].role == "user")
        assert(not native.fs_stat(root .. "\\truncated.txt"))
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
    local seen = f.finished(main, "HTTP 401")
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
