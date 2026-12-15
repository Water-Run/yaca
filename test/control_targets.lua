--[[
Author: WaterRun
Date: 2026-12-15
File: control_targets.lua
Description: Use a loopback model with manual approval to verify application commands keep their original target while the user visits the issuing conversation.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local permissions = "[Agent]\r\nApplicationAccess=control\r\nDefaultMode=User\r\n[Permission.User]\r\n"
    .. "Read=allow\r\nWrite=confirm\r\nOutsideWorkspace=deny\r\nShell=deny\r\nDelete=deny\r\n"

-- Request one native UI action from the simulated model and wait for an unobstructed per-chat decision.
--@param main integer Test-owned main frame.
--@param peer integer Waiting local model connection.
--@param id string Unique synthetic invocation identifier.
--@param action string Application action to propose.
--@param value string|nil The proposed target.
--@return integer Decision strip in the originating chat.
--@effect Returns from a background utility only when the pending task is visible on the tab bar.
--@error Rejects a missing pending task or a stand-alone confirmation window.
local function propose(main, peer, id, action, value)
    f.answer(peer, f.stream("openai", nil, { { "yaca", { action = action, value = value }, id } }))
    -- The pending approval can arrive on either the visible editor or a background tab.
    --@param none Uses the window of the issued action.
    --@return string|nil Visible approval location, or nil while the checkpoint is saving.
    local function location()
        if f.find(main, "YacaWindow", "Approval needed") then return "editor" end
        if f.find(main, "Button", "Approval needed · SELF_CONTROL") then return "tab" end
    end
    if f.until_ready(location, "approval for " .. id) == "tab" then f.click(main, "Approval needed · SELF_CONTROL") end
    local panel = f.control(main, nil, "Approval needed")
    assert(op(main, "enabled") == 1 and not f.find(0, "YacaWindow", nil, 2))
    return panel
end

-- Click the intended approval once and verify the exact paired result.
--@param panel integer Current strip within the issuing conversation.
--@param id string Call identifier to expect on the next turn.
--@param success boolean Whether the action should still be valid.
--@return integer Next synthetic request peer.
--@return string Text returned to the local model for this operation.
--@effect Authorizes only the UI command requested by this test.
--@error Rejects an unavailable action, false success or malformed result pair.
local function approve(panel, id, success)
    local button = f.control(panel, "Button", "Allow")
    assert(op(button, "point", 1) == 1)
    local peer, request = f.request()
    local result = request.messages[#request.messages]
    assert(result.role == "tool" and result.tool_call_id == id)
    assert((result.content:find("Applied yaca", 1, true) ~= nil) == success, id .. " " .. result.content)
    return peer, result.content
end

-- Stage a new private window using the custom permission profile.
--@param root string Test workspace.
--@param data string Disposable preferences.
--@return integer Main frame.
--@return integer First request peer.
--@effect Opens the test application without personal data and submits one synthetic message.
local function begin(root, data)
    f.configure(data, f.wire.listen(), "openai", "en", permissions)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "SELF_CONTROL")
    f.click(main, "Send")
    local peer = f.request()
    return main, peer
end

-- Retire the test conversation and require one final response only.
--@param main integer Test frame.
--@param peer integer Pending synthetic request.
--@return nil No return value.
--@effect Completes the fixture and releases the application.
--@error Rejects a missing visible result or a blocked close.
local function done(main, peer)
    f.answer(peer, f.stream("openai", "CONTROL_COMPLETE"))
    f.wait(280)
    if not f.find(main, "Button", "Send") then f.menu(main, 1008) end
    f.finished(main, "CONTROL_COMPLETE")
    op(main, "close")
    f.exit(0)
end

-- User approval temporarily returns to the chat. A chapter action still belongs to the opened guide.
--@param root string Isolated program location.
--@param data string Temporary portable state.
--@return nil No return value.
--@effect Approves two native commands against bundled local help.
--@error Fails when the setting is applied to the wrong document or lost on a tab switch.
f.case("Application control after inline approval", function(root, data)
    local main, peer = begin(root, data)
    peer = approve(propose(main, peer, "help", "open", "help"), "help", true)
    local page = f.control(main, nil, "Getting started")
    peer = approve(propose(main, peer, "chapter", "topic", "3"), "chapter", true)
    assert(f.control(main, nil, "Getting started") == page)
    local total = op(f.control(page, "ListBox"), "count") - 2
    f.control(page, "Static", "3 / " .. total)
    done(main, peer)
end)

-- Reject a request whose target moved after the original position was presented to the user.
--@param root string Staged fixture.
--@param data string Independent test state.
--@return nil No return value.
--@effect Reorders private tabs while one close request waits. No document should be lost.
--@error Rejects closing a different page from the one identified when approval started.
f.case("Application control rejects moved target", function(root, data)
    local main, peer = begin(root, data)
    peer = approve(propose(main, peer, "help", "open", "help"), "help", true)
    local panel = propose(main, peer, "close", "close_tab", "2")
    local about = f.menu(main, 1301, "About")
    f.menu(main, 1025)
    f.menu(main, 1008)
    assert(f.control(main, nil, "Approval needed") == panel)
    local response
    peer, response = approve(panel, "close", false)
    assert(response:find("changed", 1, true), response)
    assert(op(about, "exists"))
    done(main, peer)
end)
