--[[
Author: WaterRun
Date: 2026-12-15
File: workflow.lua
Description: Real desktop workflows for navigation, local commands, stable XML names, queued rename, backup selection, remote tool permissions and read-only help.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local op = f.op

-- Send a local command or test prompt from the visible composer.
--@param main integer Fixture-owned root window.
--@param text string Test input.
--@return nil No return value.
--@effect Drives the actual Submit path and allows posted notifications to finish.
local function send(main, text)
    op(f.control(main, "Edit"), "text", text)
    f.click(main, "Send")
end

-- Check that local navigation remains independent of the API and of a remote clipboard.
--@param root string Private test folder.
--@param data string Temporary data directory.
--@return nil No return value.
--@effect Uses a local service for one pending conversation, with synthetic files only.
--@error Rejects accidental activation, membership loss, stale XML names or an unexpected model request.
f.case("Hover actions, live rename, list selection and documentation", function(root, data)
    f.configure(data, f.wire.listen())
    local first = f.session(data, root, "Read trace")
    local second = f.session(data, root, "Read trace")
    assert(first.title == "Read trace" and second.title == "Read trace (2)" and first.hash ~= second.hash)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local dock = f.control(main, nil, "Navigation")
    local recent = f.control(dock, "ListBox")
    local list = sessions.list(data)
    -- A cold catalog can be published after the navigation window becomes visible.
    --@param none Uses the two saved fixture conversations.
    --@return boolean True when both history rows are ready for pointer input.
    f.until_ready(function() return op(recent, "count") == #list end, "saved history rows")
    op(recent, "bookmark", 1)
    -- Wait for the actual bookmark commit, independently of disk or desktop load.
    --@param none Uses the newest saved row and the isolated settings directory.
    --@return boolean True once the selected conversation has a stored bookmark rank.
    f.until_ready(function() return config.load(data).marked[list[1].hash] ~= nil end, "bookmark saved")
    assert(op(main, "text") == "New chat  -  yaca", "bookmark activated a chat")
    local splitter = f.control(main, "Button", "Resize navigation pane")
    local width = op(dock, "width")
    local origin = op(splitter, "left")
    local moved, cancelled = op(splitter, "split_drag", 72, true)
    assert(moved > origin and cancelled == origin, "cancelled divider did not return")
    local preview, released = op(splitter, "split_drag", 72)
    assert(preview > origin and math.abs(preview - released) <= 1, "divider snapped back at release")
    f.wait(350)
    assert(op(dock, "width") > width)
    send(main, "/commands tab")
    local reference = f.control(main, nil, "Commands")
    f.expect(reference, "/tab")
    assert(not f.find(reference, "Button", "Show source"))
    f.close(main, reference)
    send(main, "/keys")
    local shortcuts = f.control(main, nil, "Keyboard shortcuts")
    f.expect(shortcuts, "Ctrl+S")
    f.expect(shortcuts, "Action")
    assert(not f.find(shortcuts, "Button", "Show source"))
    f.close(main, shortcuts)
    send(main, "/credits")
    local credits = f.control(main, nil, "Credits")
    assert(not f.find(credits, "Button", "Show source"))
    local credit_text = f.rich(credits)
    op(credit_text, "highlight", 155, 180)
    op(credit_text, "scrollbar", 3)
    f.wait(140)
    local anchor = op(credit_text, "first_line")
    assert(op(f.control(credits, "Button", "Third-party notices"), "point", 1) == 1)
    local notices = f.control(main, nil, "Third-party notices")
    f.expect(notices, "Components")
    f.expect(notices, "GNU Lesser General Public License v3.0")
    f.expect(notices, "6. libarchive license notices")
    local excerpt = op(f.rich(notices), "text")
    assert(not excerpt:find(".. code::", 1, true) and not excerpt:find("`Lua`_", 1, true))
    local back = f.control(notices, "Button", "Back to credits")
    local left, _, right = op(notices, "bounds")
    assert(op(back, "left") > (left + right) // 2 and op(back, "point", 1) == 1)
    assert(f.control(main, nil, "Credits") == credits)
    local a, b = op(credit_text, "highlighted")
    assert(op(credit_text, "first_line") == anchor and a == 155 and b == 180, "lost credits reading position")
    f.click(credits, "Third-party notices")
    f.control(main, nil, "Third-party notices")
    f.menu(main, 1101)
    assert(f.control(main, nil, "Credits") == credits)
    f.close(main, credits)
    send(main, "/backup")
    local storage = f.control(main, nil, "Backup and logs")
    local rows = f.control(storage, "ListBox")
    f.click(storage, "Select all")
    assert(op(rows, "selected_count") == 2)
    f.click(storage, "Clear")
    assert(op(rows, "selected_count") == 0)
    op(rows, "select_more", 2)
    assert(op(rows, "selected_count") == 1)
    f.close(main, storage)
    assert(not f.wire.request(150), "local commands sent to model")
    send(main, "/readonly")
    send(main, "Trace: sample / 01?")
    local peer = f.request()
    local old = sessions.list(data)
    local before
    for _, item in ipairs(old) do if item.title == "Trace sample 01" then before = item end end
    assert(before and before.id:match("Trace sample 01$"))
    send(main, "/rename 服务器日志")
    assert(sessions.path(data, before.id))
    f.answer(peer, f.stream("openai", "RESULT_READY"))
    f.finished(main, "RESULT_READY")
    -- Wait for deferred renaming after completion, independently of machine speed.
    --@param none Captures the fixture data directory.
    --@return table|nil Matching post-rename catalog row.
    local after = f.until_ready(function()
        for _, item in ipairs(sessions.list(data)) do if item.title == "服务器日志" then return item end end
    end, "deferred rename")
    assert(after.hash == before.hash and after.id:match("服务器日志$"))
    assert(not sessions.path(data, before.id))
    local loaded = assert(sessions.load(data, after.id))
    assert(loaded.hash == before.hash and loaded.messages[2].content == "RESULT_READY")
    f.menu(main, 1030)
    local edit = f.control(nil, nil, "Rename conversation")
    op(f.control(edit, "Edit"), "text", "Review results")
    f.click(edit, "Save")
    f.control(nil, nil, "Review results  -  yaca")
    op(main, "close")
    f.exit(0)
end)

-- A configured desktop appears only under enabled Shell permission, and rejection never launches it.
--@param root string Temporary installation.
--@param data string Disposable portable configuration.
--@return nil No return value.
--@effect Simulates an RDP tool request through the loopback service and denies it at the native approval prompt.
--@error Raises if private remote properties are advertised or if denial is ignored.
f.case("RDP alias, additional instructions and user denial", function(root, data)
    if not native.ui_rdp() then print("Desktop client unavailable") return end
    f.configure(data, f.wire.listen(), "openai", "en", "[Agent]\r\nDefaultMode=User\r\n[Permission.User]\r\nShell=confirm\r\n" ..
        "[Remote.1]\r\nType=rdp\r\nAlias=lab\r\nHost=127.0.0.1\r\nPort=3389\r\nNote=LOCAL_NOTE\r\nInstructions=LAB_RULE\r\n")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    send(main, "Check the saved lab target")
    local peer, body = f.request()
    local offered = false
    for _, item in ipairs(body.tools) do
        local spec = item["function"]
        if spec.name == "rdp" then
            offered = spec.parameters.properties.target.enum[1] == "lab"
            assert(not spec.description:find("LOCAL_NOTE", 1, true))
        end
    end
    assert(offered)
    f.answer(peer, f.stream("openai", nil, { { "rdp", { target = "lab" }, "rdp1" } }))
    local second, question = f.request()
    assert(question.messages[#question.messages].content:find("LAB_RULE", 1, true))
    f.answer(second, f.stream("openai", nil, { { "rdp", { target = "lab" }, "rdp2" } }))
    f.click(f.control(main, nil, "Approval needed"), "Deny")
    local final, answer = f.request()
    assert(answer.messages[#answer.messages].content:find("denied", 1, true))
    f.answer(final, f.stream("openai", "RDP_DENIED"))
    f.finished(main, "RDP_DENIED")
    op(main, "close")
    f.exit(0)
end)
