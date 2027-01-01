--[[
Author: WaterRun
Date: 2026-12-29
File: tabs.lua
Description: Verify tab dragging, order, drafts, guide navigation, closing, code and text paging and Markdown preview in a disposable, private yaca copy.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local op = f.op

-- Move the oldest document past two tabs without activating it or disturbing a draft.
--@param root string Temporary installation.
--@param data string Synthetic application data.
--@return nil No return value.
--@effect Uses only fixture-owned child windows and waits for posted strip operations.
--@error Raises if a drag changes active document, loses input or moves the wrong tab.
f.case("Tab drag, draft and keyboard order", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local editor = f.control(main, "Edit")
    op(editor, "text", "draft kept through drag")
    f.menu(main, 1301, "About")
    f.menu(main, 1302, "Getting started")
    local first = f.control(main, "Button", "New chat")
    local about = f.control(main, "Button", "About")
    local last = f.control(main, "Button", "Getting started")
    -- The plus button exposes the same accessible name as the initial document.
    if op(first, "left") > op(about, "left") then first = f.control(main, "Button", "New chat", 2) end
    -- The strip gives a new tab its place after the page has opened.
    --@param none Captures the title controls.
    --@return boolean True once the tabs stand in the order of their opening.
    f.until_ready(function() return op(first, "left") < op(about, "left") and op(about, "left") < op(last, "left") end, "tabs in order")
    op(first, "tab_drop", last, true)
    -- Compare final screen coordinates, independent of theme, DPI and title length.
    --@param none Captures the title controls.
    --@return boolean True after layout has processed the drop.
    f.until_ready(function() return op(first, "left") > op(last, "left") end, "drag tab to end")
    assert(op(main, "text") == "Getting started  -  yaca")
    op(first, "tab_drop", about, false)
    -- Confirm the reverse move before requesting a keyboard reorder.
    --@param none Captures the same live controls.
    --@return boolean True after the inactive source is first.
    f.until_ready(function() return op(first, "left") < op(about, "left") end, "drag tab back")
    op(main, "menu", 1025)
    f.wait(170)
    assert(op(last, "left") < op(about, "left"))
    op(main, "menu", 1008)
    f.wait(170)
    assert(op(editor, "visible") == 1 and op(editor, "text") == "draft kept through drag")
    op(editor, "text", "")
    op(last, "click")
    local guide = f.control(main, nil, "Getting started")
    local topics = f.control(guide, "ListBox")
    local previous = f.control(guide, "Button", "Previous")
    assert(op(previous, "enabled") == 0)
    local text = f.rich(guide)
    op(text, "scrollbar", 7)
    f.wait(180)
    local line = op(text, "first_line")
    op(text, "center")
    local shrink = f.control(guide, "Button", "Zoom out  (Esc)")
    op(shrink, "click")
    f.wait(210)
    assert(op(shrink, "visible") == 0 and op(text, "first_line") == line)
    op(text, "center")
    f.control(guide, "Button", "Zoom out  (Esc)")
    op(main, "menu", 1101)
    f.wait(180)
    assert(op(shrink, "visible") == 0 and op(text, "first_line") == line)
    local last_row = op(topics, "count")
    local chapters = last_row - 2
    assert(chapters == f.guide_topics("en") and op(topics, "selection") == 2)
    f.click(guide, "Next")
    f.control(guide, "Static", "2 / " .. chapters)
    assert(op(topics, "selection") == 3)
    f.click(guide, "Previous")
    f.control(guide, "Static", "1 / " .. chapters)
    assert(op(topics, "selection") == 2)
    op(topics, "row", last_row)
    f.control(guide, "Static", chapters .. " / " .. chapters)
    assert(op(f.control(guide, "Button", "Next"), "enabled") == 0)
    op(main, "close")
    f.exit(0)
end)

-- Check explicit source selection, including Markdown files also supported by the formatted reader.
--@param root string Disposable installation.
--@param data string Synthetic blank settings directory.
--@return nil No return value.
--@effect Cancels and accepts the native file picker, then switches between source and preview.
--@error Raises on unexpected tab changes or a lost source position, selection or preview.
f.case("View code/text preserves the source through preview and cancel", function(root, data)
    f.configure(data)
    local file = root .. "\\notes.md"
    assert(native.fs_write(file, "# Original\r\n" .. ("- **demo** item\r\n"):rep(240), true))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    f.menu(main, 1036)
    f.browse("View code/text", nil)
    -- The picker can disappear before Windows re-enables its owner on the test desktop.
    --@param none Captures the original application frame.
    --@return boolean True once the frame accepts another menu command.
    f.until_ready(function() return op(main, "enabled") == 1 end, "file picker returned control to the frame")
    op(main, "sync")
    assert(f.control(nil, nil, "New chat  -  yaca") == main)
    f.menu(main, 1036)
    f.browse("View code/text", file)
    local page = f.control(main, nil, "View code/text")
    local source = f.rich(page)
    assert(op(source, "text"):find("^# Original"))
    op(source, "highlight", 80, 91)
    op(source, "scroll", 38)
    local first = op(source, "first_line")
    assert(first > 0)
    op(f.control(page, "ComboBox"), "choose", 2)
    f.wait(170)
    assert(op(source, "first_line") == first, "highlighting moved the view")
    for round = 1, 2 do
        f.click(page, "Markdown preview")
        local back = f.control(page, "Button", "Back to source")
        if round == 1 then
            f.menu(main, 1036)
            f.browse("View code/text", nil)
            f.click(page, "Back to source")
        else
            op(back, "key", 27)
        end
        f.control(page, "Button", "Markdown preview")
        local start, stop = op(source, "highlighted")
        assert(start == 80 and stop == 91, "source selection lost")
        assert(op(source, "first_line") == first, "preview moved the view")
    end
    op(main, "close")
    f.exit(0)
end)

-- Open a file of about ten pages from the command line and turn pages in the source tab.
--@param root string Disposable installation.
--@param data string Synthetic blank settings directory.
--@return nil No return value.
--@effect Writes one sample file and reads it only through the viewer.
--@error Raises when the viewer loads the whole file or a page does not change.
f.case("View code/text pages through a large file", function(root, data)
    f.configure(data)
    local lines = {}
    for i = 1, 30000 do lines[i] = string.format("line %05d local value = %d -- note", i, i) end
    local file = root .. "\\sample.lua"
    assert(native.fs_write(file, table.concat(lines, "\r\n"), true))
    f.start(root, file)
    local main = f.control(nil, nil, "sample.lua  -  yaca")
    local view = f.rich(main)
    -- Wait for the first page.
    --@param none Uses the viewer document.
    --@return boolean True once the first line is shown.
    f.until_ready(function() return op(view, "text"):find("^line 00001") ~= nil end, "first page")
    local limit = require("yaca.ui.viewer").PAGE
    local next_line, used = 1, 0
    while used + #lines[next_line] + 2 <= limit do
        used = used + #lines[next_line] + 2
        next_line = next_line + 1
    end
    assert(op(view, "length") == used, "first page must end at the last complete line")
    local syntax = f.control(main, "ComboBox")
    for _, distance in ipairs({ 48, 70, -32 }) do
        local before = op(view, "first_line")
        op(view, "scroll", distance)
        local first = op(view, "first_line")
        assert(first > 0 and (first - before) * distance > 0, "source did not scroll in the requested direction")
        for _, choice in ipairs({ 2, 1 }) do
            op(syntax, "choose", choice)
            f.wait(290)
            assert(op(view, "first_line") == first, "syntax change shifted a long page")
        end
    end
    f.click(main, "Next page")
    -- Wait for the second page, which starts on a later line.
    --@param none Uses the viewer document.
    --@return boolean True once the page changed.
    f.until_ready(function()
        local first = tonumber(op(view, "text"):match("^line (%d+)"))
        return first == next_line
    end, "second page")
    f.click(main, "Previous page")
    -- Wait for the first page again.
    --@param none Uses the viewer document.
    --@return boolean True once the first line is shown again.
    f.until_ready(function() return op(view, "text"):find("^line 00001") ~= nil end, "back to the first page")
    op(main, "close")
    f.exit(0)
end)

-- A task that ends while the user types into a dialog must not move the keyboard to the main window.
--@param root string Disposable installation.
--@param data string Synthetic settings directory.
--@return nil No return value.
--@effect Answers one local request while the rename dialog is open.
--@error Raises when the dialog loses the keyboard or the name is not applied after the task.
f.case("Dialogs keep the keyboard when a task ends", function(root, data)
    f.configure(data, f.wire.listen())
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "First question")
    f.click(main, "Send")
    local peer = f.request()
    op(main, "menu", 1030)
    local dialog = f.control(nil, nil, "Rename conversation")
    local field = f.control(dialog, "Edit")
    -- Wait for the dialog to take the keyboard.
    --@param none Captures the field.
    --@return boolean True once it has the focus.
    f.until_ready(function() return op(field, "focus") == 1 end, "rename field focus")
    op(field, "text", "Half a na")
    f.answer(peer, f.stream("openai", "TASK_DONE"))
    f.expect(main, "TASK_DONE")
    f.wait(500)
    assert(op(field, "focus") == 1, "the finished task took the keyboard from the dialog")
    op(field, "text", "My name")
    f.click(dialog, "Save")
    f.control(nil, nil, "My name  -  yaca")
    -- Without a dialog the input is ready for the next message.
    op(f.control(main, "Edit"), "text", "Second question")
    f.click(main, "Send")
    f.answer(f.request(), f.stream("openai", "AGAIN_DONE"))
    f.expect(main, "AGAIN_DONE")
    -- Wait until the finished task returns the keyboard.
    --@param none Captures the main window.
    --@return boolean True once the input has the focus.
    f.until_ready(function() return op(f.control(main, "Edit"), "focus") == 1 end, "input focus")
    op(main, "close")
    f.exit(0)
end)

-- A folder chosen for a chat that has not been sent yet applies to that chat, and the list follows.
--@param root string Disposable installation.
--@param data string Synthetic settings directory.
--@return nil No return value.
--@effect Changes the workspace of a new chat through the folder page and sends one message.
--@error Raises when another chat is made, the list keeps the old folder or the message runs in the wrong one.
f.case("Folder of an unsent chat", function(root, data)
    local work = root .. "\\second place"
    assert(native.fs_mkdir(work))
    f.configure(data, f.wire.listen(), "openai", "en")
    -- The list of recent chats is shown once there is one.
    local other = f.session(data, root, "Saved one")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local list = f.control(f.control(main, nil, "Navigation"), "ListBox")
    op(main, "menu", 1001)
    f.control(nil, nil, "New chat 2  -  yaca")
    -- Wait for the list to hold the new chat beside the saved one.
    --@param none Captures the list.
    --@return boolean True with two rows.
    f.until_ready(function() return op(list, "count") == 2 end, "two listed chats")
    local page = f.menu(main, 1021, "Add workspace")
    local address = f.control(page, "Edit")
    -- The page opens with a folder of its own, which must be there before another one is typed.
    --@param none Captures the address field.
    --@return boolean True once it is filled.
    f.until_ready(function() return op(address, "text") ~= "" end, "initial folder")
    op(address, "text", work)
    f.click(page, "Add and use")
    f.control(nil, nil, "New chat 2  -  yaca")
    assert(op(list, "count") <= 2, "another chat was made")
    op(f.control(main, "Edit"), "text", "Where are we")
    f.click(main, "Send")
    local peer, request = f.request()
    assert(require("yaca.json").encode(request.messages):lower():find("second place", 1, true), "the model was told another folder")
    f.answer(peer, f.stream("openai", "IN_THE_SECOND"))
    f.finished(main, "IN_THE_SECOND")
    local places = {}
    for _, item in ipairs(require("yaca.sessions").list(data)) do
        if item.id ~= other.id then places[#places + 1] = item.workspace:lower() end
    end
    assert(#places == 1 and places[1] == work:lower(), "saved in " .. table.concat(places, ", "))
    op(main, "close")
    f.exit(0)
end)

-- New chats without content go away when another chat comes to the front. A draft keeps its chat, which the list can delete.
--@param root string Disposable installation.
--@param data string Synthetic settings directory with two saved chats.
--@return nil No return value.
--@effect Opens and switches chats, then uses the context menu of the navigation list.
--@error Raises when a blank chat stays, a draft is lost or the menu does not delete.
f.case("Blank new chats", function(root, data)
    f.configure(data)
    f.session(data, root, "Saved one")
    f.session(data, root, "Saved two")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local list = f.control(f.control(main, nil, "Navigation"), "ListBox")
    -- Find a chat in the list.
    --@param title string Part of its row.
    --@return integer|nil Row, or nil when it is not listed.
    local function row(title)
        for index = 1, op(list, "count") do if op(list, "option", index):find(title, 1, true) then return index end end
    end
    -- Wait until the list holds an exact number of chats.
    --@param count integer Expected rows.
    --@return nil No return value.
    --@error Raises after the fixture timeout.
    local function rows(count)
        -- Compare the visible list.
        --@param none Captures the list and the count.
        --@return boolean True when the count matches.
        f.until_ready(function() return op(list, "count") == count end, count .. " listed chats")
    end
    rows(2)
    op(main, "menu", 1001)
    f.control(nil, nil, "New chat 2  -  yaca")
    rows(3)
    -- Another page is no other chat, so the new one stays.
    local page = f.menu(main, 1002, "All chats")
    f.wait(300)
    assert(op(list, "count") == 3, "a blank chat closed behind a page")
    f.close(main, page)
    op(list, "row", assert(row("Saved one")))
    f.control(nil, nil, "Saved one  -  yaca")
    rows(2)
    assert(not row("New chat"), "a blank chat stayed in the list")
    -- A draft holds its chat.
    op(main, "menu", 1001)
    rows(3)
    op(f.control(main, "Edit"), "text", "KEEP_THIS")
    op(list, "row", assert(row("Saved two")))
    f.control(nil, nil, "Saved two  -  yaca")
    f.wait(300)
    rows(3)
    -- Open the menu of the unsent chat and choose its last command.
    --@param none Captures the list.
    --@return nil No return value.
    --@effect Selects Delete with the keyboard.
    local function delete()
        op(list, "context", assert(row("New chat")))
        local popup = f.control(nil, "#32768")
        op(popup, "key", 38)
        op(popup, "key", 13)
    end
    delete()
    local box = f.control(nil, "#32770")
    op(box, "menu", 7)
    f.wait(300)
    rows(3)
    delete()
    op(f.control(nil, "#32770"), "menu", 6)
    rows(2)
    assert(#require("yaca.sessions").list(data) == 2, "a saved chat was deleted")
    op(main, "close")
    f.exit(0)
end)
