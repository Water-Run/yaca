--[[
Author: WaterRun
Date: 2026-12-15
File: trial.lua
Description: Check a custom connection, temporary chat presentation, streaming cancellation, clearing and wire history.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sessions = require("yaca.sessions")
local config = require("yaca.config")
local json = require("yaca.json")
local op = f.op

-- Run one isolated exchange for each supported request dialect.
--@param root string Private fixture workspace.
--@param data string Temporary data folder.
--@return nil No return value.
--@effect Persists a custom profile, drives a separate window, uses a loopback listener and discards local drafts.
--@error Rejects a wrong request URL, tools, a leaked alias, lost history or a persisted temporary conversation.
local function exchange(root, data)
    local port = f.wire.listen()
    f.configure(data, port)
    local settings = assert(config.load(data))
    local protocol = arg[2] or "openai"
    local base = "http://127.0.0.1:" .. port .. "/v1"
    assert(config.change(settings, { label = "Original alias", protocol = protocol, variant = "custom",
        context_window = 4096, max_tokens = 8192,
        endpoint = base, effort_levels = "eco,deep-v2", effort = "deep-v2", auto_endpoint = "1" }))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local page = f.menu(main, 1209, "Model connections")
    f.click(page, "Edit")
    local editor = f.control(main, nil, "Model and connection")
    local alias = f.control(editor, "Edit", "Original alias")
    local custom = f.control(editor, "Edit", "eco,deep-v2")
    op(alias, "text", "Offline sample")
    op(custom, "text", "eco,deep-v2,another")
    local auto = f.control(editor, "Button", "Complete endpoint URL")
    assert(op(auto, "checked") == 1)
    f.click(editor, "Complete endpoint URL")
    f.control(editor, "Static", base)
    f.click(editor, "Complete endpoint URL")
    f.control(editor, "Static", base .. (protocol == "openai" and "/chat/completions" or "/messages"))
    f.click(editor, "Save")
    page = f.control(main, nil, "Model connections")
    local stored = assert(config.load(data))
    assert(stored.label == "Offline sample" and stored.effort_levels == "eco,deep-v2,another")
    f.click(page, "Temporary chat")
    local dialog = f.control(nil, nil, "Temporary chat  ·  Offline sample")
    local input = f.control(dialog, "Edit")
    assert(not f.find(dialog, "Button", "Clear"), "empty window offered a redundant action")
    for i = 1, 2 do
        op(input, "text", "PRIVATE_" .. i)
        f.click(dialog, "Send")
        local peer, header, body = f.wire.request(15000)
        local path = protocol == "openai" and "/v1/chat/completions" or "/v1/messages"
        assert(peer and header:find("POST " .. path .. " ", 1, true))
        local request = json.decode(body)
        assert(not request.tools and request.model == "local-chat")
        assert(request.max_tokens and request.max_tokens < 4096)
        assert((request.reasoning_effort or request.output_config.effort) == "deep-v2")
        if i == 2 then assert(body:find("EARLIER_1", 1, true)) end
        local answer = i == 1 and "\r\n\n**EARLIER_1**" or "EARLIER_2\n\n~~~lua\nprint(42)\n~~~"
        f.answer(peer, f.stream(protocol, answer))
        f.expect(dialog, "EARLIER_" .. i)
        f.control(dialog, "Button", "Send")
        local rich = f.rich(dialog)
        local text = require("yaca.util").lf(op(rich, "text"))
        if i == 1 then
            assert(text:match("You +%d+:%d%d:%d%d") and text:match("yaca +%d+:%d%d:%d%d\nEARLIER_1"),
                "missing timestamp, extra empty paragraphs or literal Markdown: " .. text)
            op(rich, "hover")
            f.control(dialog, "Button", "Copy")
            f.click(dialog, "Info")
            local details = f.control(nil, nil, "Conversation details")
            local report = f.expect(details, "local-chat")
            assert(not report:find(root, 1, true), "workspace included in a private message")
            f.click(details, "Close")
        else
            assert(text:find("print(42)", 1, true) and not text:find("~~~", 1, true), "raw code fence")
        end
    end
    op(input, "text", "INCOMPLETE_INPUT")
    f.click(dialog, "Send")
    local peer = f.request()
    local short = f.stream(protocol, "PARTIAL_OUTPUT"):gsub('"finish_reason":"stop"', '"finish_reason":"length"')
        :gsub('"stop_reason":"end_turn"', '"stop_reason":"max_tokens"')
    f.answer(peer, short)
    f.control(dialog, "Static", "Cut short")
    f.expect(dialog, "The reply hit the length limit")
    op(input, "text", "COMPLETE_FOLLOWUP")
    f.click(dialog, "Send")
    local next_peer, next_request = f.request()
    local sent = json.encode(next_request.messages)
    assert(sent:find("EARLIER_2", 1, true) and not sent:find("INCOMPLETE_INPUT", 1, true)
        and not sent:find("PARTIAL_OUTPUT", 1, true))
    f.answer(next_peer, f.stream(protocol, "COMPLETE_OK"))
    f.expect(dialog, "COMPLETE_OK")
    f.control(dialog, "Button", "Send")
    local long = string.rep("字", 4500)
    op(input, "text", long)
    f.click(dialog, "Send")
    f.control(dialog, "Static", "Shorten the question to fit the context window.")
    assert(op(input, "text") == long and not f.wire.request(200))
    f.click(dialog, "Clear")
    assert(not f.find(dialog, "Button", "Clear") and op(input, "text") == long)
    op(input, "text", "AFTER_CLEAR")
    f.click(dialog, "Send")
    local running, fresh = f.request()
    local context = json.encode(fresh.messages)
    assert(context:find("AFTER_CLEAR", 1, true) and not context:find("EARLIER_", 1, true))
    local tail = f.stream(protocol, "TOO_LATE")
    f.answer(running, f.stream(protocol, "\n\nVISIBLE_PART", nil, true), 200, tail)
    f.expect(dialog, "VISIBLE_PART")
    f.control(dialog, "Static", "Answering…")
    op(input, "key", 27)
    f.control(dialog, "Static", "Stopped")
    f.wire.respond(running, tail)
    op(input, "text", "AFTER_STOP")
    f.click(dialog, "Send")
    local last, request = f.request()
    assert(not json.encode(request.messages):find("VISIBLE_PART", 1, true))
    f.answer(last, f.stream(protocol, "SAFE_END"))
    local result = f.expect(dialog, "SAFE_END")
    assert(result:find("VISIBLE_PART", 1, true) and not result:find("TOO_LATE", 1, true))
    op(dialog, "close")
    f.wait(180)
    assert(#sessions.list(data) == 0)
    op(main, "menu", 1005)
    f.exit(0)
end

f.case("Temporary connection chat", exchange)
