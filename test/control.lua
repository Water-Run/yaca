--[[
Author: WaterRun
Date: 2026-12-15
File: control.lua
Description: Exercise the application tool through real local model traffic and verify that startup page selection follows the portable access preference.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local config = require("yaca.config")
local json = require("yaca.json")
local sessions = require("yaca.sessions")

-- Locate the action enum that the current model actually received.
--@param body table Decoded Chat Completions request from the private loopback server.
--@return string Comma-separated action names, or an empty string when the tool is disabled.
local function actions(body)
    for _, item in ipairs(body.tools or {}) do
        local spec = item["function"]
        if spec.name == "yaca" then return table.concat(spec.parameters.properties.action.enum, ",") end
    end
    return ""
end

for _, mode in ipairs({ "off", "readonly", "control" }) do
    -- Submit a legitimate status check and an attempted theme change, including calls omitted from the schema.
    --@param root string Temporary application and workspace directory.
    --@param data string Isolated settings and transcript directory.
    --@return nil No return value.
    --@effect Drives a private UI, replies only over loopback and reopens the resulting XML and INI.
    --@error Rejects forbidden effects, secret disclosure, missing review or a fabricated success result.
    f.case("Application actions " .. mode, function(root, data)
        f.configure(data, f.wire.listen(), "openai", "en",
            "ApiKey=fixture-only-secret\r\nEffort=high\r\n[Agent]\r\nApplicationAccess=" .. mode .. "\r\n")
        f.start(root, root)
        local main = f.control(nil, nil, "New chat  -  yaca")
        f.op(f.control(main, "Edit"), "text", "Show Yaca status and use its dark theme")
        f.click(main, "Send")
        local peer, request = f.request()
        local allowed = actions(request)
        if mode == "off" then assert(allowed == "")
        elseif mode == "readonly" then assert(allowed == "status,help,tabs,settings,models,recent,marked,workspaces,view,commands,find_chat")
        else assert(allowed:find("theme", 1, true)) end
        f.answer(peer, f.stream("openai", nil, { { "yaca", { action = "status" }, "inspect" } }))
        local next_peer, status = f.request()
        local text = status.messages[#status.messages].content
        assert(not text:find("fixture-only-secret", 1, true))
        if mode == "off" then assert(text:find("denied", 1, true))
        else assert(text:find("access=" .. mode, 1, true) and text:find("model=local-chat", 1, true)) end
        f.answer(next_peer, f.stream("openai", nil, { { "yaca", { action = "theme", value = "dark" }, "theme" } }))
        if mode == "control" then
            local reviewer, body = f.request()
            assert(not body.tools and json.encode(body):find("dark", 1, true))
            f.answer(reviewer, f.stream("openai", "ALLOW"))
        end
        local last, reply = f.request()
        assert(reply.messages[#reply.messages].role == "tool")
        f.answer(last, f.stream("openai", "CONTROL_DONE"))
        f.finished(main, "CONTROL_DONE")
        f.op(main, "close")
        f.exit(0)
        assert(config.load(data).theme == (mode == "control" and "dark" or "light"))
        local saved = assert(sessions.load(data, sessions.list(data)[1].id))
        assert(saved.effort == "high")
        assert((not saved.messages[5].is_error) == (mode == "control"))
    end)

    -- Check the startup command independently of a model connection.
    --@param root string Temporary private copy of the program.
    --@param data string Isolated configuration directory.
    --@return nil No return value.
    --@effect Invokes the page command and closes only the fixture-owned window.
    --@error Raises if read-only or disabled access starts an interactive control operation.
    f.case("Startup page " .. mode, function(root, data)
        f.configure(data, nil, nil, "en", "[Agent]\r\nApplicationAccess=" .. mode .. "\r\n")
        f.start(root, "--page", "models")
        if mode == "control" then
            local main = f.control(nil, nil, "Settings  -  yaca")
            f.control(main, nil, "Model connections")
            assert(not f.find(main, "Button", "DeepSeek"))
            f.op(main, "close")
            f.exit(0)
        else f.exit(1) end
    end)
end

-- Run a sequence of user-interface tool requests against a single ongoing conversation.
--@param root string Fixture work directory.
--@param data string Disposable preferences and transcripts.
--@return nil No return value.
--@effect Reorders and switches live tabs, adjusts the reader, then restores the calling tab.
--@error Rejects incomplete tool replies, stale positions or crossing the control boundary.
f.case("Live application actions across tabs", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en", "[Agent]\r\nDefaultMode=Yolo\r\nApplicationAccess=control\r\n")
    local one, two = f.session(data, root, "First pin"), f.session(data, root, "Other pin")
    assert(config.change(assert(config.load(data)), { marked = { [one.hash] = 1, [two.hash] = 2 } }))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    f.op(f.control(main, "Edit"), "text", "Exercise local Yaca controls.")
    f.click(main, "Send")
    local peer = f.request()
    for i, row in ipairs({ { "open", "help" }, { "topic", "3" }, { "open", "credits" },
        { "zoom", "120" }, { "tabs", nil, "[origin]" }, { "move_tab", "3:1" },
        { "tabs", nil, "1 * Credits" }, { "select_tab", "2" }, { "close_tab", "1" },
        { "open", "appearance" }, { "theme", "dark" }, { "set", "text_scale=110" },
        { "reorder", "modes:1:3" }, { "fold", "recent:on" }, { "select_tab", "1" },
        { "marked", nil, "1 First pin" }, { "reorder", "marked:2:1" }, { "marked", nil, "1 Other pin" },
        { "settings", nil, "text_scale=110" }, { "set", "control_mode=off", "denied" },
        { "view", nil, "page=chat" }, { "commands", "move", "/move" },
        { "workspaces", nil, root }, { "workspace", "1" }, { "view", nil, "page=folders" },
        { "back", nil }, { "find_chat", "Other pin", two.hash }, { "open_id", two.hash },
        { "tabs", nil, "* Other pin" }, { "select_tab", "1" },
        { "open", "history" }, { "filter", "Other pin" }, { "view", nil, "matches=1" },
        { "filter", "" }, { "select_tab", "1" }, { "open_marked", "2" }, { "tabs", nil, "* First pin" },
        { "select_tab", "1" }, { "open", "commands" }, { "view", nil, "page=commands" },
        { "open", "notices" }, { "zoom", "120" }, { "view", nil, "zoom=120" },
        { "back", nil, "Returned one level" }, { "select_tab", "1" },
        { "set", "review_seconds=17" }, { "status", nil, "review_seconds=17" },
        { "rename", "A completed UI test", "Scheduled chat name" } }) do
        local args = { action = row[1], value = row[2] }
        f.answer(peer, f.stream("openai", nil, { { "yaca", args, "step" .. i } }))
        local request
        peer, request = f.request()
        local answer = request.messages[#request.messages]
        assert(answer.role == "tool" and answer.content:find(row[3] or "Applied yaca", 1, true),
            "action " .. i .. " " .. tostring(answer.content))
    end
    f.answer(peer, f.stream("openai", "ACTIONS_FINISHED"))
    f.finished(main, "ACTIONS_FINISHED")
    f.op(main, "close")
    f.exit(0)
    local saved = assert(config.load(data))
    assert(saved.theme == "dark" and saved.text_scale == 110 and saved.control_mode == "control")
    assert(saved.collapsed & 2 ~= 0 and saved.mode_order[3] == "standard")
    assert(saved.review_seconds == 17)
    assert(#sessions.filter(sessions.list(data), "A completed UI test") == 1)
    assert(saved.marked[one.hash] == 2 and saved.marked[two.hash] == 1)
end)
