--[[
Author: WaterRun
Date: 2026-12-30
File: menus.lua
Description: Run every menu command of the real program in an empty conversation, during a task and after it, in menu order and shuffled. No command may raise an internal error, leave the window blocked or lose the conversation.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local f = require("test.fixture")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local op = f.op

-- The commands of ui/window.lua by number. Left out are those that end the program (1005, 1016, 1029, 1033), stop the task
-- under test (1101) or leave the private desktop: Explorer (1004), Notepad (1024), a browser (1306, 1307), the network (1303).
local COMMANDS = { 1001, 1002, 1003, 1006, 1007, 1008, 1009, 1010, 1011, 1012, 1013, 1014, 1015, 1017, 1018, 1019, 1021, 1022,
    1023, 1025, 1026, 1027, 1028, 1030, 1031, 1032, 1035, 1036, 1037, 1038, 1102, 1103, 1104, 1105, 1106, 1202, 1203, 1204,
    1205, 1206, 1207, 1208, 1209, 1211, 1212, 1213, 1214, 1301, 1302, 1304, 1305 }

-- Read the text of a dialog that may disappear at the same moment.
--@param dialog integer Message box.
--@return string Text of its labels, empty once it is gone.
local function words(dialog)
    local text = {}
    local open, children = pcall(op, dialog, "children")
    for _, child in ipairs(open and children or {}) do
        local known, class = pcall(op, child, "class")
        if known and class == "Static" then
            local ok, label = pcall(op, child, "text")
            text[#text + 1] = ok and label or ""
        end
    end
    return table.concat(text, " ")
end

-- Close every window that a command opened above the main one.
--@param main integer Main frame, which stays open.
--@param label string Command and state for a failure.
--@return nil No return value.
--@effect Cancels dialogs, side windows and pop-up lists of the test program.
--@error Raises with the text of a dialog that reports an internal error, or when a window does not go away.
local function settle(main, label)
    -- Look for one more window and send it away.
    --@param none Uses the main frame.
    --@return boolean True when only the usable main frame is left.
    f.until_ready(function()
        local list = f.find(0, "#32768")
        if list then
            pcall(op, list, "key", 27)
            return false
        end
        local dialog = f.find(0, "#32770")
        if dialog then
            local text = words(dialog)
            assert(not text:find("%.lua:%d+:") and not text:find("stack traceback", 1, true), label .. ": " .. text)
            -- Cancel. A message with a single button is dismissed by the same command.
            pcall(op, dialog, "menu", 2)
            return false
        end
        for index = 1, 6 do
            local window = f.find(0, "YacaWindow", nil, index)
            if not window then break end
            if window ~= main then
                pcall(op, window, "close")
                return false
            end
        end
        return op(main, "enabled") == 1 and op(main, "sync") ~= -1
    -- Windows 8 needs more than half a minute for its file dialog in the window station of this check, on a desktop less than a second.
    end, label .. " left a window open", 70000)
end

-- Give every command once in the given order.
--@param main integer Main frame.
--@param order table Command numbers.
--@param state string Name of the conversation state.
--@return nil No return value.
--@effect Opens and closes most pages of the program.
--@error Raises for a command that fails or blocks the window, or when the commands did not reach the program.
local function run(main, order, state)
    local seen, pages = {}, 0
    for _, id in ipairs(order) do
        assert(op(main, "menu", id) == 1)
        f.wait(70)
        local title
        -- The dialog of Windows may still be on its way when the window looks usable.
        --@param none Uses the main frame and the current command.
        --@return boolean True once the title can be read.
        f.until_ready(function()
            settle(main, state .. " " .. id)
            local known, text = pcall(op, main, "text")
            title = known and text or nil
            return known
        end, state .. " " .. id .. " blocked the window", 70000)
        print(state, id, title)
        if not seen[title] then seen[title], pages = true, pages + 1 end
    end
    assert(pages >= 12, state .. ": only " .. pages .. " different pages were opened")
end

-- Repeatable different order, so commands meet pages that others left open.
--@param seed integer Any number.
--@return table Shuffled copy of the command list.
local function shuffled(seed)
    local list = table.move(COMMANDS, 1, #COMMANDS, 1, {})
    for index = #list, 2, -1 do
        seed = (seed * 1103515245 + 12345) & 0x7fffffff
        local other = seed // 65536 % index + 1
        list[index], list[other] = list[other], list[index]
    end
    return list
end

-- Read the program's own log for errors that a dialog may have hidden.
--@param data string Private data folder.
--@return nil No return value.
--@error Raises with the log line of an internal error.
local function clean(data)
    for _, entry in ipairs(native.fs_list(util.join(data, "LOG")) or {}) do
        local text = native.fs_read(util.join(data, "LOG\\" .. entry.name)) or ""
        assert(not text:find("ui_error", 1, true), "internal error recorded in " .. entry.name)
    end
end

-- Answer the connection check and any other request that a command sent.
--@param text string Reply for each of them.
--@return integer Number of requests answered.
--@effect Serves the loopback model until it is quiet for a moment.
local function serve(text)
    local count = 0
    while true do
        local peer = f.wire.request(300)
        if not peer then return count end
        f.answer(peer, f.stream("openai", text))
        count = count + 1
    end
end

-- An empty new conversation has no reply, no file and no task.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Runs all commands twice without a conversation, then holds one.
--@error Raises for an internal error or a program that no longer converses.
f.case("Commands without a conversation", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en", "[Agent]\r\nConfirmYolo=0\r\n")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    run(main, COMMANDS, "empty")
    run(main, shuffled(7), "empty, shuffled")
    serve("OK")
    clean(data)
    f.menu(main, 1001)
    -- Until the new page is in front, the editor of the page before it is the one that would be found. The page has a number
    -- when the commands have left another empty conversation open.
    --@param none Uses the main frame.
    --@return boolean True once the title is that of a new conversation.
    f.until_ready(function() return op(main, "text"):find("^New chat[ %d]*  %-  yaca") ~= nil end, "a new conversation in front")
    op(f.control(main, "Edit"), "text", "Are you still there")
    f.click(main, "Send")
    local peer = f.request()
    f.answer(peer, f.stream("openai", "Still here."))
    f.finished(main, "Still here.")
    op(main, "close")
    f.exit(0)
    clean(data)
end)

-- The same commands while a reply is arriving and after it. The conversation must survive them unchanged.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Holds one conversation and runs all commands during and after its second reply.
--@error Raises for an internal error, a task that ends or a changed record.
f.case("Commands around a task", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en", "[Agent]\r\nConfirmYolo=0\r\n")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "First question")
    f.click(main, "Send")
    f.answer(f.request(), f.stream("openai", "First answer."))
    f.finished(main, "First answer.")
    f.wait(280)
    op(f.control(main, "Edit"), "text", "Second question")
    f.click(main, "Send")
    local peer = f.request()
    run(main, COMMANDS, "running")
    f.answer(peer, f.stream("openai", "Second answer."))
    -- The task ends in the background, whatever page is in front.
    --@param none Reads the saved conversation.
    --@return boolean True once both answers are on disk.
    f.until_ready(function()
        serve("OK")
        for _, item in ipairs(sessions.list(data) or {}) do
            local chat = sessions.load(data, item.id)
            if chat and #chat.messages >= 4 and chat.messages[4].content == "Second answer." then return true end
        end
        return false
    end, "second answer saved")
    run(main, COMMANDS, "finished")
    run(main, shuffled(11), "finished, shuffled")
    serve("OK")
    clean(data)
    local found = 0
    for _, item in ipairs(sessions.list(data)) do
        local chat = assert(sessions.load(data, item.id))
        if chat.messages[1] and chat.messages[1].content == "First question" then
            found = found + 1
            assert(chat.messages[2].content == "First answer." and chat.messages[4].content == "Second answer.")
        end
    end
    assert(found == 1, found .. " copies of the conversation")
    op(main, "close")
    f.exit(0)
end)
