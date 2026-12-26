--[[
Author: WaterRun
Date: 2026-12-26
File: archived_chats.lua
Description: Archive, find, reopen and restore a conversation in the packaged program, check that an archived one is locked and a running one stays, and count archived chats when a workspace is removed. Uses synthetic conversations on a private desktop.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local op = f.op
local evidence = arg[2] and assert(native.fs_full_path(arg[2]))
if evidence then assert(require("yaca.fsx").mkdirs(evidence)) end

-- Record the generated window when screenshots were requested.
--@param main integer Main window.
--@param name string File stem.
--@return nil No return value.
--@effect Writes one PNG to the chosen folder.
local function shot(main, name)
    if not evidence then return end
    f.wait(350)
    local w, h, rgb = f.capture(main)
    if w then require("tools.png").write(evidence .. "\\" .. name .. ".png", w, h, rgb) end
end

-- Drive every entry point that changes or shows the archive.
--@param root string Test installation and workspace.
--@param data string Disposable profile.
--@return nil No return value.
--@effect Saves four conversations, changes only the archive list and sends one message to a loopback server.
--@error Raises when a chat is lost, a list still shows it, its file changes, an archived chat can continue or a
-- running chat can be archived.
f.case("Archive and restore", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en", "[Sound]\r\nEnabled=0\r\n")
    local items = {}
    for i, title in ipairs({ "Disk report", "Network check", "Print queue", "Service restart" }) do
        items[i] = f.session(data, root, title)
    end
    local file = assert(sessions.path(data, items[2].id))
    local original = assert(native.fs_read(file))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local list = f.control(f.control(main, nil, "Navigation"), "ListBox")
    -- Wait for the navigation list to show an exact number of chats.
    --@param count integer Expected rows.
    --@return nil No return value.
    --@error Raises after the fixture timeout.
    local function rows(count)
        -- Compare the visible list.
        --@param none Captures the list and the expected count.
        --@return boolean True when the count matches.
        f.until_ready(function() return op(list, "count") == count end, count .. " listed chats")
    end
    rows(4)
    local page = f.menu(main, 1002, "All chats")
    f.control(page, "Button", "Chats  4")
    f.control(page, "Button", "Archived  0")
    local search, results = f.control(page, "Edit"), f.control(page, "ListBox")
    op(search, "text", "Network")
    -- Narrow the page to the chat under test.
    --@param none Captures the result list.
    --@return boolean True with one result.
    f.until_ready(function() return op(results, "count") == 1 end, "one match")
    f.click(page, "Archive chat")
    rows(3)
    assert(config.load(data).archived[items[2].hash], "the archive list was not saved")
    assert(native.fs_read(file) == original, "archiving changed the conversation file")
    -- The search still says where the chat went.
    f.control(page, "Static", "No matching chats. Matches in the archive: 1")
    shot(main, "search")
    f.click(page, "Archived  1")
    results = f.control(page, "ListBox")
    assert(op(results, "count") == 1 and op(results, "option", 1):find("Network check", 1, true))
    f.control(page, "Button", "Unarchive")
    shot(main, "archived")
    f.click(page, "Open")
    f.control(nil, nil, "Network check  -  yaca")
    f.control(main, "Static", "Archived  ·  " .. root)
    rows(3)
    shot(main, "chat")
    -- An archived chat is read-only: its editor is locked and the send button restores it instead.
    local input = f.control(main, "Edit")
    f.control(main, "Static", "This chat is archived and read-only. Unarchive it to continue.")
    assert(op(input, "enabled") == 0, "the editor of an archived chat accepts text")
    assert(not f.find(main, "Button", "Send"), "an archived chat still offers to send")
    for _, id in ipairs({ 1102, 1103, 1105 }) do
        assert(op(main, "menu_state", id) & 3 ~= 0, "an archived chat offers command " .. id)
    end
    f.click(main, "Unarchive")
    rows(4)
    assert(not next(config.load(data).archived), "the chat stayed archived")
    f.control(main, "Static", root)
    -- Wait for the unlocked editor.
    --@param none Captures the editor.
    --@return boolean True once it accepts text.
    f.until_ready(function() return op(input, "enabled") == 1 end, "unlocked editor")
    assert(not f.find(main, "Static", "This chat is archived and read-only. Unarchive it to continue."), "the note stayed")
    op(input, "text", "Check again")
    f.click(main, "Send")
    -- A chat with a running task stays where it is, whichever way the archive is reached.
    local peer = f.request()
    assert(op(main, "menu_state", 1037) & 3 ~= 0, "a running chat can be archived from the menu")
    page = f.menu(main, 1002, "All chats")
    op(f.control(page, "Edit"), "text", "Network")
    -- Narrow the page to the running chat.
    --@param none Captures the page.
    --@return boolean True with one result.
    f.until_ready(function()
        local box = f.find(page, "ListBox")
        return box and op(box, "count") == 1
    end, "running chat found")
    f.click(page, "Archive chat")
    local refusal = f.control(nil, "#32770", "Archive chat")
    op(refusal, "menu", 2)
    -- The page accepts clicks again once the message has closed.
    --@param none Captures the message box.
    --@return boolean True after it has gone.
    f.until_ready(function() return not op(refusal, "exists") end, "refusal closed")
    assert(not next(config.load(data).archived), "a running chat was archived")
    f.answer(peer, f.stream("openai", "Checked."))
    f.click(page, "Open")
    f.control(nil, nil, "Network check  -  yaca")
    f.finished(main, "Checked.")
    op(search, "text", "Network")
    -- The menu archives the open chat and closes its idle tab.
    f.menu(main, 1037)
    rows(3)
    -- Wait until the archived chat's tab has gone.
    --@param none Captures the main window.
    --@return boolean True once another document is shown.
    f.until_ready(function() return op(main, "text") ~= "Network check  -  yaca" end, "archived tab closed")
    page = f.menu(main, 1038, "All chats")
    f.click(page, "Unarchive")
    rows(4)
    f.control(page, "Static", "No matching archived chats. Matches in other chats: 1")
    op(search, "text", "")
    f.control(page, "Static", "No archived chats.")
    f.click(page, "Chats  4")
    op(search, "text", "Disk")
    -- Archive one more chat before the whole workspace goes.
    --@param none Captures the page.
    --@return boolean True with one result.
    f.until_ready(function()
        local box = f.find(page, "ListBox")
        return box and op(box, "count") == 1
    end, "second match")
    f.click(page, "Archive chat")
    rows(3)
    page = f.menu(main, 1003, "Workspaces")
    f.click(page, "Remove workspace")
    local box = f.control(nil, "#32770", "Remove workspace")
    local text = ""
    for _, child in ipairs(op(box, "children")) do
        if op(child, "class") == "Static" then text = text .. op(child, "text") end
    end
    assert(text:find("all 4 conversations", 1, true) and text:find("archived chats: 1", 1, true), text)
    op(box, "menu", 7)
    -- Refuse the removal and make sure every file survived.
    --@param none Captures the confirmation.
    --@return boolean True after it has closed.
    f.until_ready(function() return not op(box, "exists") end, "confirmation closed")
    assert(#sessions.list(data) == 4)
    op(main, "close")
    f.exit(0)
end)
