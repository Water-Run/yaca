--[[
Author: WaterRun
Date: 2026-12-29
File: relocate.lua
Description: Restart the real program for good and go on in the new process: with an open conversation, with the data moved to another folder and back, and with all settings restored to their defaults. Conversations must survive each of them.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local f = require("test.fixture")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local op = f.op

-- Hold one exchange with the loopback model.
--@param main integer Main window with a conversation in front.
--@param question string Text to send.
--@param answer string Reply of the model.
--@return table Decoded request.
--@effect Sends the text and serves one request.
--@error Raises when the request or the reply does not arrive.
local function talk(main, question, answer)
    local field = f.control(main, "Edit")
    op(field, "text", question)
    f.click(main, "Send")
    -- Tell a message that was never sent from a request that did not arrive.
    --@param none Uses the editor that holds the question.
    --@return boolean True once the editor is empty.
    f.until_ready(function() return op(field, "text") == "" end, "the message stays in the editor: " .. question, 10000)
    local peer, request = f.request()
    f.answer(peer, f.stream("openai", answer))
    f.finished(main, answer)
    f.wait(280)
    return request
end

-- Open a new chat and wait until its editor is the one in front. Right after a start this can take a moment.
--@param main integer Main window.
--@return nil No return value.
--@effect Adds a tab.
--@error Raises when the chat in front stays the same.
local function another(main)
    local before = f.control(main, "Edit")
    f.menu(main, 1001)
    -- Compare the visible editors.
    --@param none Uses the editor seen before the command.
    --@return boolean True once another one is visible.
    f.until_ready(function()
        local now = f.find(main, "Edit")
        return now and now ~= before
    end, "a new chat in front")
end

-- Confirm the message box in front.
--@param expected string Known fragment of its text.
--@return nil No return value.
--@effect Answers with Yes.
--@error Raises for another text.
local function agree(expected)
    local box = f.control(nil, "#32770")
    local text = {}
    for _, child in ipairs(op(box, "children")) do
        if op(child, "class") == "Static" then text[#text + 1] = op(child, "text") end
    end
    text = table.concat(text, " ")
    assert(text:find(expected, 1, true), text)
    op(box, "menu", 6)
end

-- Find entries of a folder by the beginning of their names.
--@param folder string Folder to list.
--@param prefix string Beginning of the name.
--@return table Matching names.
local function named(folder, prefix)
    local found = {}
    for _, entry in ipairs(assert(native.fs_list(folder))) do
        if entry.name:sub(1, #prefix) == prefix then found[#found + 1] = entry.name end
    end
    return found
end

-- Check that the first user messages of the saved conversations are exactly the expected ones.
--@param data string Data folder.
--@param expected string Sorted messages joined by a comma.
--@return nil No return value.
--@error Raises for a lost, unreadable or duplicated conversation.
local function holds(data, expected)
    local texts = {}
    for _, item in ipairs(sessions.list(data)) do texts[#texts + 1] = assert(sessions.load(data, item.id)).messages[1].content end
    table.sort(texts)
    assert(table.concat(texts, ",") == expected, table.concat(texts, ","))
end

-- Restart with a conversation in front and continue it.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Starts a second process through the program itself.
--@error Raises when the conversation is not open again or its history is missing from the next request.
f.case("Restart with a conversation", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en")
    f.start(root, root)
    talk(f.control(nil, nil, "New chat  -  yaca"), "Remember 4711", "NOTED_4711")
    op(f.control(), "menu", 1029)
    agree("Restart with this workspace")
    local main = f.follow(root)
    f.expect(main, "NOTED_4711")
    local request = talk(main, "What was the number", "IT_WAS_4711")
    local count = 0
    for _, message in ipairs(request.messages) do if message.role == "user" then count = count + 1 end end
    assert(count == 2, "the earlier exchange is missing")
    op(main, "close")
    f.exit(0)
    holds(data, "Remember 4711")
end)

-- Move the data to a chosen folder and back beside the program.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Copies and retires data folders below the private root only.
--@error Raises when a conversation is lost, the old folder is not kept or the program uses the wrong one.
f.case("Data folder moved and back", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    talk(main, "First place", "ANSWER_ONE")
    local target = util.join(root, "资料 folder")
    local general = f.menu(main, 1206, "General")
    f.click(general, "Chosen folder")
    local field
    for index = 1, 6 do
        local edit = f.find(general, "Edit", nil, index)
        if edit and op(edit, "text") == "" and op(edit, "enabled") == 1 then field = edit end
    end
    op(assert(field, "no field for the folder"), "text", target)
    f.click(general, "Switch and restart")
    agree("data will be copied")
    main = f.follow(root)
    assert(assert(native.fs_read(util.join(root, "yaca-data.txt"))):find(target, 1, true), "the location was not recorded")
    assert(not native.fs_stat(data) and #named(root, "__yaca__.moved-") == 1, "the previous folder was not kept")
    holds(target, "First place")
    another(main)
    talk(main, "Second place", "ANSWER_TWO")
    holds(target, "First place,Second place")
    assert(not native.fs_stat(data), "the program still writes beside itself")
    general = f.menu(main, 1206, "General")
    f.click(general, "Beside the program")
    f.click(general, "Switch and restart")
    agree("data will be copied")
    main = f.follow(root)
    assert(not native.fs_stat(util.join(root, "yaca-data.txt")), "the old location is still recorded")
    holds(data, "First place,Second place")
    another(main)
    talk(main, "Third place", "ANSWER_THREE")
    op(main, "close")
    f.exit(0)
    holds(data, "First place,Second place,Third place")
    holds(target, "First place,Second place")
end)

-- Restore the defaults. Models and keys go, conversations stay and the old settings are kept as a file.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Restarts with a fresh configuration.
--@error Raises when a conversation is lost, the old configuration is gone or still in use.
f.case("Defaults restored", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    talk(main, "Still here", "ANSWER_KEPT")
    f.click(f.menu(main, 1206, "General"), "Restore defaults…")
    agree("All settings return")
    main = f.follow(root)
    f.wait(500)
    local old = named(data, "config.ini.reset-")
    assert(#old == 1 and assert(native.fs_read(util.join(data, old[1]))):find("127.0.0.1", 1, true), "the old settings are gone")
    local fresh = native.fs_read(util.join(data, "config.ini"))
    assert(not fresh or not fresh:find("127.0.0.1", 1, true), "the old model is still configured")
    holds(data, "Still here")
    -- By default the program stays in the notification area when its window is closed.
    op(main, "menu", 1005)
    f.exit(0)
end)
