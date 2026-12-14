--[[
Author: WaterRun
Date: 2026-12-14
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
        assert((request.reasoning_effort or request.output_config.effort) == "deep-v2")
        if i == 2 then assert(body:find("EARLIER_1", 1, true)) end
        f.answer(peer, f.stream(protocol, "EARLIER_" .. i))
        f.expect(dialog, "EARLIER_" .. i)
        f.control(dialog, "Button", "Send")
    end
    op(dialog, "close")
    f.wait(180)
    assert(#sessions.list(data) == 0)
    op(main, "menu", 1005)
    f.exit(0)
end

f.case("Temporary connection chat", exchange)
