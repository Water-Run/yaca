--[[
Author: WaterRun
Date: 2026-12-15
File: trial.lua
Description: Check a custom alias, derived URL, wire effort and a tool-free two-turn private connection chat.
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
        f.answer(peer, f.stream(protocol, "EARLIER_" .. i))
        f.expect(dialog, "EARLIER_" .. i)
        f.control(dialog, "Button", "Send")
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
    op(dialog, "close")
    f.wait(180)
    assert(#sessions.list(data) == 0)
    op(main, "menu", 1005)
    f.exit(0)
end

f.case("Temporary connection chat", exchange)
