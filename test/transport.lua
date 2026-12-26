--[[
Author: WaterRun
Date: 2026-12-26
File: transport.lua
Description: Drive the packaged HTTP and agent self-tests using a private IPv4 loopback listener, including incomplete replies, retries and exact XML tool-result pairing.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sessions = require("yaca.sessions")
local json = require("yaca.json")
local driver = f.wire
local chunked = "HTTP/1.1 200 OK\r\nTransfer-Encoding: Chunked\r\n\r\n"
local examples = {
    { "/chunks", chunked .. "3;ext=yes\r\nabc\r\n3\r\ndef\r\n0\r\nX-Test: end\r\n\r\n", 0, "body_head=abcdef" },
    { "/cut", chunked .. "3\r\nabc\r\n0\r\n", 1, "inside chunk trailers" },
    { "/delimiter", chunked .. "3\r\nabcwrong\r\n0\r\n\r\n", 1, "missing chunk terminator" },
    { "/empty", "HTTP/1.1 304 Not Modified\r\nContent-Length: 10\r\n\r\n", 0, "status=304\r\nbody_bytes=0" },
    { "http://origin.invalid/probe", "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nproxy", 0, "body_head=proxy" },
    { "/closed", nil, 1, "cannot connect" },
}

-- Exercise six network edge cases against the exact staged binary.
--@param root string Private application directory.
--@param data string Private data directory, unused for network self-tests.
--@return nil No return value.
--@effect Starts one loopback socket and six bounded child runs.
--@error Raises on a wrong request target, incorrect client exit or response mismatch.
f.case("HTTP transport (6 cases)", function(root, data)
    local url = "http://127.0.0.1:" .. driver.listen()
    for i, item in ipairs(examples) do
        local report = root .. "\\http-" .. i .. ".txt"
        if not item[2] then driver.finish() end
        if i == 5 then f.start(root, "--selftest-net", item[1], report, url)
        else f.start(root, "--selftest-net", url .. item[1], report) end
        if item[2] then
            local peer, header = driver.request(12000)
            assert(peer and header:find("GET " .. item[1] .. " ", 1, true), header or "network timeout")
            assert(driver.respond(peer, item[2]))
        end
        f.exit(item[3])
        local text = assert(native.fs_read(report))
        assert(text:find(item[4], 1, true), text)
    end
end)

local calls = { { "write", { path = "proof.txt", content = "YACA_OK" } }, { "read", { path = "proof.txt" } } }
for _, protocol in ipairs({ "openai", "anthropic" }) do
    for _, scenario in ipairs({ "retry", "auth", "cut", "lost" }) do
        -- Simulate failures before and after one complete permission-gated tool batch.
        --@param root string Synthetic workspace and program location.
        --@param data string Portable data folder, distinct from the agent self-test's own mirror.
        --@return nil No return value.
        --@effect Issues only test-controlled local replies and inspects the corresponding persisted conversation.
        --@error Raises if a failed stream runs a tool, a retry replays work or ids and results change.
        f.case(protocol .. " " .. scenario, function(root, data)
            local endpoint = "http://127.0.0.1:" .. driver.listen() .. "/test"
            local report = root .. "\\agent.txt"
            f.start(root, "--selftest-agent", endpoint, protocol, root, report)
            local peer, opening = f.request()
            if scenario == "cut" or scenario == "lost" then
                -- An unfinished reply runs nothing and is asked for again, twice before any reply has succeeded.
                for _ = 1, scenario == "cut" and 1 or 2 do
                    f.answer(peer, f.stream(protocol, nil, calls, true))
                    local again
                    peer, again = f.request()
                    assert(json.encode(again) == json.encode(opening) and not native.fs_stat(root .. "\\proof.txt"))
                end
            end
            if scenario == "auth" then f.answer(peer, '{"error":"test"}', 401)
            else f.answer(peer, f.stream(protocol, nil, calls, scenario == "lost")) end
            if scenario == "retry" or scenario == "cut" then
                local second, request = f.request()
                f.answer(second, '{"error":"test"}', 503)
                local third, replay = f.request()
                assert(json.encode(request) == json.encode(replay))
                local messages = replay.messages
                local results = protocol == "openai" and { messages[#messages - 1], messages[#messages] } or messages[#messages].content
                local key = protocol == "openai" and "tool_call_id" or "tool_use_id"
                assert(results[1][key] == "call_write" and results[2][key] == "call_read")
                assert(results[2].content:find("YACA_OK", 1, true))
                f.answer(third, f.stream(protocol, "verified"))
            end
            local complete = scenario == "retry" or scenario == "cut"
            f.exit(complete and 0 or 1)
            local text = assert(native.fs_read(report))
            local proof = root .. "\\proof.txt"
            if complete then
                assert(text:find("approvals=1") and text:find("notice retrying") and native.fs_read(proof) == "YACA_OK", text)
                local folder = root .. "\\data"
                local items = sessions.list(folder)
                assert(#items == 1)
                local history = assert(sessions.load(folder, items[1].id)).messages
                assert(#history == 5 and history[5].content == "verified")
                assert(history[3].tool_call_id == "call_write" and history[4].tool_call_id == "call_read")
            else
                assert(text:find("approvals=0") and not native.fs_stat(proof), text)
                assert(text:find(scenario == "auth" and "HTTP 401" or "before the reply was complete", 1, true), text)
            end
        end)
    end
end
