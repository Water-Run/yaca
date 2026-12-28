--[[
Author: WaterRun
Date: 2026-12-29
File: agent_contract.lua
Description: Verify the packaged first request, result masking and unsupported file claims against a disposable loopback connection in each protocol.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local f = require("test.fixture")
local json = require("yaca.json")
local sessions = require("yaca.sessions")

for _, protocol in ipairs({ "openai", "anthropic" }) do
    for _, size in ipairs({ 4096, 8192 }) do
        -- Inspect the wire body and the actual persisted transcript, keeping all values synthetic.
        --@param root string Disposable application directory containing a private sample file.
        --@param data string Temporary settings and history directory.
        --@return nil No return value.
        --@effect Opens a local connection, serves one read and two replies, then closes the test program.
        --@error Rejects silent omissions, an exposed value, damaged evidence or a stale success status.
        f.case(protocol .. " small window " .. size, function(root, data)
            f.configure(data, f.wire.listen(), protocol, "en", "ContextWindow=" .. size ..
                "\r\n[Prompt]\r\nMaskSecrets=1\r\nPreferLua=0\r\n[Sound]\r\nEnabled=0\r\n")
            local marker = "DEMO_ONLY_729"
            local raw = "password=" .. marker .. "\r\nstatus=ok"
            assert(native.fs_write(root .. "\\example.ini", raw, true))
            if size == 8192 then assert(native.fs_write(root .. "\\AGENTS.md", ("a"):rep(8192), true)) end
            f.start(root, root)
            local main = f.control()
            f.op(f.control(main, "Edit"), "text", "Read example.ini")
            f.click(main, "Send")
            local peer, body = f.request()
            local system = body.system or body.messages[1].content
            if type(system) == "table" then
                local parts = {}
                for index, block in ipairs(system) do parts[index] = block.text end
                system = table.concat(parts, "\n")
            end
            assert(system:find("Std:") and system:find("OutsideWorkspace=review") and #body.tools >= 10)
            assert(not system:find("Prefer built-in Lua", 1, true))
            if size == 8192 then
                assert(system:find("AGENTS.md", 1, true))
                if not system:find(("a"):rep(8192), 1, true) then
                    assert(system:find("truncated", 1, true))
                    f.expect(main, "Instructions were not loaded in full")
                end
            end
            f.answer(peer, f.stream(protocol, nil, { { "read", { path = "example.ini" } } }))
            local next_peer, next_body = f.request()
            local text = json.encode(next_body.messages)
            assert(text:find("[redacted]", 1, true) and text:find("status=ok", 1, true))
            assert(not text:find(marker, 1, true))
            f.answer(next_peer, f.stream(protocol, "FIRST_DONE"))
            f.finished(main, "FIRST_DONE")
            local item = assert(sessions.list(data)[1])
            assert(item.state == "done")
            f.op(f.control(main, "Edit"), "text", "Read the file again and check its status.")
            f.click(main, "Send")
            local final, asked = f.request()
            local summarized = #(asked.tools or {}) == 0
            if summarized then
                -- The smallest window has no room for a second round, so the conversation is summarized first.
                assert(size == 4096, "summary in a window with enough room")
                f.answer(final, f.stream(protocol, "The user asked for the status in example.ini. It is ok."))
                final, asked = f.request()
                assert(#asked.tools >= 10 and json.encode(asked.messages):find("Read the file again", 1, true))
            end
            f.answer(final, f.stream(protocol, "UNSUPPORTED_CLAIM"))
            f.finished(main, "UNSUPPORTED_CLAIM")
            assert(not f.wire.request(200))
            f.op(main, "close")
            f.exit(0)
            local history = assert(sessions.load(data, item.id))
            assert(history.state == "answered" and #history.messages == (summarized and 4 or 6))
            assert(sessions.list(data)[1].state == "answered")
            assert(not native.fs_read(assert(sessions.path(data, item.id))):find(marker, 1, true))
            assert(native.fs_read(root .. "\\example.ini") == raw)
        end)
    end
end
