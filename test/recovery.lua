--[[
Author: WaterRun
Date: 2027-01-01
File: recovery.lua
Description: Verify archival consent, untouched XML, local repair draft creation and an explicitly requested loopback conversation from a recovery window.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local native = require("yaca.native")
local i18n = require("yaca.i18n")
local sessions = require("yaca.sessions")
local config = require("yaca.config")
local t = i18n.t

-- Verify declining leaves the original untouched and accepting builds a new private profile.
--@param root string Disposable application copy.
--@param data string Fixture data directory.
--@return nil No return value.
--@effect Uses generated invalid INI content and the default interface language.
--@error Refuses lost input, a missing archive or disclosure of the old file text.
f.case("Recovery after a damaged INI", function(root, data)
    i18n.choose("auto", native.sys_info().ui_language)
    local raw = "[Model\nApiKey=PRIVATE_RECOVERY_MARKER\r\n"
    local path = data .. "\\config.ini"
    assert(native.fs_write(path, raw, true))
    f.start(root, root)
    op(f.control(nil, "#32770"), "menu", 7)
    f.exit(1)
    assert(native.fs_read(path) == raw)
    f.wire.finish()
    f.start(root, root)
    op(f.control(nil, "#32770"), "menu", 6)
    local dialog = f.control(nil, nil, t("repair_ini"))
    local copies = native.fs_list(data .. "\\Archive")
    assert(#copies == 1 and native.fs_read(data .. "\\Archive\\" .. copies[1].name .. "\\config.ini") == raw)
    local restored = assert(config.load(data))
    assert(restored.model == "" and restored.tray and restored.close_to_tray)
    local prompt = op(f.control(dialog, "Edit"), "text")
    assert(prompt:find("config.ini", 1, true) and prompt:find("Archive", 1, true))
    assert(not prompt:find("PRIVATE_RECOVERY_MARKER", 1, true))
    local private = assert(f.wire.private_paste(), "unverified private clipboard")
    if private then
        assert(op(f.control(dialog, "Button", t("repair_copy")), "point", 1) == 1)
        f.control(dialog, "Static", t("prompt_copied"))
        assert(f.wire.private_paste(), "clipboard station lost before closing the prompt")
    end
    assert(op(f.control(dialog, "Button", t("repair_draft")), "point", 1) == 1)
    local main, input
    -- The prompt closes first and the draft appears in the chat after that.
    --@param none Looks for the main window each time, because the prompt has the same class until it closes.
    --@return boolean True once the draft is complete.
    f.until_ready(function()
        main = f.find(0, "YacaWindow")
        input = main and f.find(main, "Edit")
        return input and op(input, "text") == prompt
    end, "repair text as the draft")
    assert(op(input, "first_line") == 0 and op(input, "highlighted") == 0)
    local _, last, page_size = op(input, "viewport", 0)
    assert(last and last > 0 and page_size >= 2, "long repair draft lacks a scroll bar")
    op(input, "wheel", -1200)
    assert(op(input, "first_line") == last, "repair draft cannot reach its final line")
    op(input, "wheel", 1200)
    assert(op(input, "first_line") == 0 and op(input, "text") == prompt)
    if private then
        op(input, "text", "")
        f.wire.private_paste(input)
        assert(op(input, "text") == prompt, "clipboard differs from repair prompt")
        print("Private recovery clipboard PASS")
    end
    op(input, "text", "")
    f.wait(260)
    op(main, "menu", 1005)
    f.exit(0)
end)

-- After a power failure a file can be full of zeros, cut short or empty. The settings come back from their copy.
--@param root string Disposable application copy.
--@param data string Fixture data directory.
--@return nil No return value.
--@effect Damages the generated settings in several ways and restarts the program each time.
--@error Rejects lost connections, a changed copy, a lost original or a repair prompt after a complete recovery.
f.case("Settings restored from their copy", function(root, data)
    f.configure(data, f.wire.listen())
    f.start(root, root)
    op(f.control(nil, nil, "New chat  -  yaca"), "close")
    f.exit(0)
    local path = data .. "\\config.ini"
    local good = assert(native.fs_read(path))
    assert(good:find("local-chat", 1, true) and native.fs_read(data .. "\\config.last.ini") == good)
    for _, bad in ipairs({ ("\0"):rep(#good), good:sub(1, #good // 2) .. "\n[Conn", "[Model\n" }) do
        assert(native.fs_write(path, bad))
        f.start(root, root)
        op(f.control(nil, "#32770"), "menu", 6)
        local main = f.control(nil, nil, "New chat  -  yaca")
        assert(native.fs_read(path) == good, "settings not restored")
        op(main, "close")
        f.exit(0)
    end
    assert(#native.fs_list(data .. "\\Archive") == 3)
end)

-- Restore a real conversation while the original startup prompt still refers to an ordinary file.
--@param root string Temporary installation and workspace.
--@param data string Private profile with a synthetic conflict.
--@return nil No returned values.
--@effect Repairs the directory before answering the original prompt and inspects the resulting profile.
--@error Rejects archiving a new directory or losing the repaired chat on startup.
f.case("Archive consent expires on repair", function(root, data)
    f.configure(data)
    local path = data .. "\\CONTEXT"
    assert(native.fs_write(path, "not a folder", true))
    f.start(root, root)
    local box = f.control(nil, "#32770")
    assert(native.fs_rename(path, path .. ".old"))
    local restored = f.session(data, root, "Restored")
    assert(config.load(data, true))
    op(box, "menu", 6)
    local main = f.control(nil, nil, "New chat  -  yaca")
    assert(assert(sessions.load(data, restored.id)).hash == restored.hash)
    assert(not native.fs_stat(data .. "\\Archive"))
    op(main, "close")
    f.exit(0)
end)

-- Open an unreadable conversation manually, then choose to send only the reviewed repair text.
--@param root string Private installation.
--@param data string Test workspace mirror.
--@return nil No return value.
--@effect Opens the diagnostic window and receives a single local HTTP request.
--@error Rejects overwrites, silent attachment of original content or a lost draft.
f.case("Unreadable XML repair chat", function(root, data)
    f.configure(data, f.wire.listen())
    local item = f.session(data, root, "Damaged fixture")
    local path = assert(sessions.path(data, item.id))
    local damaged = "<YacaContext>PRIVATE_RECOVERY_MARKER"
    assert(native.fs_write(path, damaged, false))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local original = f.control(main, "Edit")
    op(original, "text", "Retain original draft")
    local dock = f.control(main, nil, "Navigation")
    local list = f.control(dock, "ListBox")
    -- The conversations are read behind the open window, which takes a while from a slow disk.
    --@param none Uses the captured list.
    --@return boolean True once the damaged conversation is listed.
    f.until_ready(function() return op(list, "count") >= 1 end, "listed conversation")
    op(list, "row", 1)
    local dialog = f.control(nil, nil, "Repair conversation XML")
    assert(op(f.control(dialog, "Button", "Copy prompt"), "point", 0) == 1)
    local shown = op(f.control(dialog, "Edit"), "text")
    assert(op(f.control(dialog, "Button", "New chat and send"), "point", 1) == 1)
    local peer, request = f.request()
    local value = f.said(request.messages[#request.messages].content)
    assert(value == require("yaca.util").lf(shown) and value:find("context.lua", 1, true))
    assert(not value:find("PRIVATE_RECOVERY_MARKER", 1, true))
    f.answer(peer, f.stream("openai", "CHECK_ONLY"))
    f.finished(main, "CHECK_ONLY")
    assert(native.fs_read(path) == damaged and op(original, "text") == "Retain original draft")
    op(original, "text", "")
    f.wait(240)
    op(main, "close")
    f.exit(0)
end)

-- Read a conversation whose work folder is away and go on with it once the folder is back.
--@param root string Private installation.
--@param data string Profile with one conversation of a folder that does not exist.
--@return nil No return value.
--@effect Creates the folder while the conversation is open and serves one local request.
--@error Rejects a conversation that cannot be read, a message sent without the folder and one refused with it.
f.case("Conversation without its folder", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en")
    i18n.choose("en", 0)
    local folder = root .. "\\carried"
    assert(native.fs_mkdir(folder))
    local item = sessions.new(folder)
    item.messages = { { role = "user", content = "Where is the log?" }, { role = "assistant", content = "EARLIER_ANSWER", model = "m" } }
    assert(sessions.save(data, item, "Carried away"))
    assert(native.fs_remove(folder))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local list = f.control(f.control(main, nil, "Navigation"), "ListBox")
    -- The conversations are read behind the open window.
    --@param none Uses the captured list.
    --@return boolean True once the conversation is listed.
    f.until_ready(function() return op(list, "count") >= 1 end, "listed conversation")
    op(list, "row", 1)
    op(f.control(nil, "#32770"), "menu", 7)
    f.expect(main, "EARLIER_ANSWER")
    local field = f.control(main, "Edit")
    op(field, "text", "Go on")
    f.click(main, "Send")
    local box = f.control(nil, "#32770")
    f.control(box, "Static", i18n.t("media_changed"))
    assert(op(f.control(box, "Button"), "point", 1) == 1)
    -- Wait until the message is gone.
    --@param none Captures the message box and the main window.
    --@return boolean True once the window can be used again.
    f.until_ready(function() return not op(box, "exists") and op(main, "enabled") == 1 end, "message closed")
    assert(op(field, "text") == "Go on", "the draft is lost")
    assert(native.fs_mkdir(folder))
    f.click(main, "Send")
    local peer, request = f.request()
    assert(request.messages[#request.messages].role == "user")
    f.answer(peer, f.stream("openai", "BACK_AGAIN"))
    f.finished(main, "BACK_AGAIN")
    op(main, "close")
    f.exit(0)
end)

-- One Escape, which may have been meant for a program that the task tests, leaves the task running. A second one stops it.
--@param root string Private installation.
--@param data string Empty profile.
--@return nil No return value.
--@effect Serves two local requests, which stay open until the task ends.
--@error Rejects a task that ends after one key or after two that are far apart, and one that goes on after two.
f.case("Escape during a task", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en")
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local field = f.control(main, "Edit")
    op(field, "text", "Work for long")
    f.click(main, "Send")
    f.request()
    local stop = f.control(main, "Button", "Stop")
    -- Look for a text in the status line.
    --@param text string Literal beginning.
    --@param window integer|nil Window to search with everything in it, the main window by default.
    --@return boolean True while a visible label begins with it.
    local function says(text, window)
        for _, child in ipairs(op(window or main, "children")) do
            if op(child, "class") == "Static" and op(child, "visible") == 1 and op(child, "text"):find(text, 1, true) == 1
                or says(text, child) then return true end
        end
        return false
    end
    for _ = 1, 2 do
        op(field, "key", 27)
        -- Wait for the question.
        --@param none Uses the status line.
        --@return boolean True once it asks for the second key.
        f.until_ready(function() return says("Press Esc again") end, "question after the first Escape")
        assert(op(stop, "visible") == 1, "one Escape stopped the task")
        -- The first key is forgotten after three seconds.
        --@param none Uses the status line.
        --@return boolean True once the question is gone.
        f.until_ready(function() return not says("Press Esc again") end, "question withdrawn")
        assert(op(stop, "visible") == 1, "the task ended by itself")
    end
    op(field, "key", 27)
    op(field, "key", 27)
    -- Wait for the end of the task.
    --@param none Uses the status line.
    --@return boolean True once it has stopped.
    f.until_ready(function() return says("Stopped") end, "task stopped by two keys")
    op(main, "close")
    f.exit(0)
end)

-- Set or clear the read-only mark of a file, as a copy from a CD has it.
--@param path string File.
--@param sign string "+" or "-".
--@return nil No return value.
--@error Raises when the mark did not change.
local function mark(path, sign)
    os.execute(('attrib %sr "%s"'):format(sign, path))
    assert((native.fs_stat(path).readonly == true) == (sign == "+"), "the mark did not change")
end

-- Read the words of a message box.
--@param box integer Message box.
--@return string Text of all labels.
local function words(box)
    local said = {}
    for _, child in ipairs(op(box, "children")) do
        if op(child, "class") == "Static" then said[#said + 1] = op(child, "text") end
    end
    return require("yaca.util").lf(table.concat(said, "\n"))
end

-- A settings file that another program has open is neither damaged nor in conflict. The start waits, then asks to try again.
--@param root string Disposable application copy.
--@param data string Fixture data directory.
--@return nil No return value.
--@effect Holds the generated settings during four starts.
--@error Rejects advice to move the file, a changed file, a question for a short delay and an exit without a choice.
f.case("Settings held by another program", function(root, data)
    i18n.choose("auto", native.sys_info().ui_language)
    f.configure(data)
    local path = data .. "\\config.ini"
    local good = assert(native.fs_read(path))
    f.wire.hold(path)
    f.start(root, root)
    f.wait(1200)
    f.wire.hold()
    op(f.control(nil, nil, "New chat  -  yaca"), "close")
    f.exit(0)
    f.wire.hold(path)
    f.start(root, root)
    local box = f.control(nil, "#32770")
    assert(words(box):find(t("recover_held"):match("^[^\n]+"), 1, true), words(box))
    f.wire.hold()
    op(box, "menu", 1)
    op(f.control(nil, nil, "New chat  -  yaca"), "close")
    f.exit(0)
    f.wire.hold(path)
    f.start(root, root)
    op(f.control(nil, "#32770"), "menu", 2)
    f.exit(1)
    f.wire.hold()
    local now = assert(native.fs_read(path))
    assert(now:find("Theme=light", 1, true) and good:find("Theme=light", 1, true), "settings lost")
    assert(not native.fs_stat(data .. "\\Archive"), "settings were moved")
end)

-- A change that cannot be saved says why in words, on the page where it was made, and can be repeated.
--@param root string Disposable application copy.
--@param data string Fixture data directory.
--@return nil No return value.
--@effect Marks the generated settings read-only during one change.
--@error Raises on a bare Windows error, a changed file or a second change that is not saved.
f.case("Settings marked read-only", function(root, data)
    f.configure(data, f.wire.listen())
    i18n.choose("en", 0)
    local path = data .. "\\config.ini"
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    f.menu(main, 1011)
    local box = f.control(main, "Button", i18n.t("confirm_yolo"))
    local good = assert(native.fs_read(path))
    mark(path, "+")
    f.click(main, i18n.t("confirm_yolo"))
    f.control(main, "Static", i18n.t("setting_unsaved", i18n.t("fail_readonly")))
    assert(native.fs_read(path) == good)
    mark(path, "-")
    f.click(main, i18n.t("confirm_yolo"))
    f.control(main, "Static", i18n.t("scope_note"))
    assert(op(box, "exists"))
    op(main, "close")
    f.exit(0)
end)

-- A conversation that is open elsewhere, or empty, needs no repair by the model. A read-only one says so at once.
--@param root string Disposable application copy.
--@param data string Fixture data directory.
--@return nil No return value.
--@effect Holds, empties and marks generated conversations and serves one local request.
--@error Rejects a repair window for an intact or empty file, a changed file, a long wait and a lost draft.
f.case("Conversation held, empty or read-only", function(root, data)
    f.configure(data, f.wire.listen())
    i18n.choose("en", 0)
    local item = f.session(data, root, "Sample chat")
    local path = assert(sessions.path(data, item.id))
    local good = assert(native.fs_read(path))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local list = f.control(f.control(main, nil, "Navigation"), "ListBox")
    -- The conversations are read behind the open window.
    --@param none Uses the captured list.
    --@return boolean True once the conversation is listed.
    f.until_ready(function() return op(list, "count") >= 1 end, "listed conversation")
    -- Open the conversation and answer the message that explains why this is not possible.
    --@param key string Expected message.
    --@param extra string|nil Expected cause.
    --@return nil No return value.
    --@error Rejects another message and the repair window.
    local function refused(key, extra)
        op(list, "row", 1)
        local box = f.control(nil, "#32770")
        local said = words(box)
        assert(said:find(i18n.t(key):match("^[^\n]+"), 1, true) and (not extra or said:find(i18n.t(extra), 1, true)), said)
        assert(not f.find(0, "YacaWindow", i18n.t("repair_xml")), "repair offered")
        op(box, "menu", 2)
        -- Wait until the window can be used again.
        --@param none Uses the captured windows.
        --@return boolean True once the message is gone.
        f.until_ready(function() return not op(box, "exists") and op(main, "enabled") == 1 end, "message closed")
    end
    f.wire.hold(path)
    refused("chat_unread", "fail_locked")
    f.wire.hold()
    assert(native.fs_read(path) == good)
    for _, blank in ipairs({ "", ("\0"):rep(#good) }) do
        assert(native.fs_write(path, blank))
        refused("chat_blank")
        assert(native.fs_read(path) == blank)
    end
    assert(native.fs_write(path, good))
    op(list, "row", 1)
    main = f.control(nil, nil, "Sample chat  -  yaca")
    f.expect(main, "Sample chat")
    mark(path, "+")
    op(f.control(main, "Edit"), "text", "Go on")
    f.click(main, "Send")
    -- Another program would be given a minute. The mark does not go away by waiting.
    --@param none Uses the captured window.
    --@return boolean True once the reason is shown.
    f.until_ready(function()
        local rich = f.rich(main)
        return op(rich, "text"):find(i18n.t("fail_readonly"), 1, true)
    end, "read-only conversation", 8000)
    assert(not op(f.rich(main), "text"):find(i18n.t("save_held"), 1, true), "waited for another program")
    assert(op(f.control(main, "Edit"), "text") == "Go on", "the draft is lost")
    assert(native.fs_read(path) == good)
    mark(path, "-")
    f.click(main, "Send")
    f.answer(f.request(), f.stream("openai", "SAVED_NOW"))
    f.finished(main, "SAVED_NOW")
    assert(native.fs_read(path):find("SAVED_NOW", 1, true))
    op(main, "close")
    f.exit(0)
end)

-- A conversation that was cut off gives back its complete messages as a new one. The damaged file is kept.
--@param root string Disposable application copy.
--@param data string Fixture data directory.
--@return nil No return value.
--@effect Cuts a generated conversation off, declines once, then saves and continues what could be read.
--@error Rejects a changed original, a missing repair window, a lost message and a new chat that cannot go on.
f.case("Conversation cut off in the middle", function(root, data)
    f.configure(data, f.wire.listen())
    i18n.choose("en", 0)
    local item = f.session(data, root, "Sample chat")
    item.messages[2] = { role = "assistant", content = "FIRST_ANSWER" }
    item.messages[3] = { role = "user", content = "LOST_QUESTION" }
    assert(sessions.save(data, item))
    local path = assert(sessions.path(data, item.id))
    local good = assert(native.fs_read(path))
    local damaged = good:sub(1, assert(good:find("LOST_QUESTION", 1, true)) + 3)
    assert(native.fs_write(path, damaged))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local list = f.control(f.control(main, nil, "Navigation"), "ListBox")
    -- The conversations are read behind the open window.
    --@param none Uses the captured list.
    --@return boolean True once the conversation is listed.
    f.until_ready(function() return op(list, "count") >= 1 end, "listed conversation")
    -- Open the damaged conversation and answer the question about its messages.
    --@param answer integer Command of Yes or No.
    --@return nil No return value.
    --@error Rejects another text or number of messages.
    local function asked(answer)
        op(list, "row", 1)
        local box = f.control(nil, "#32770")
        local said = words(box)
        assert(said:find("could read 2 complete messages", 1, true), said)
        op(box, "menu", answer)
    end
    asked(7)
    local repair = f.control(nil, "YacaWindow", i18n.t("repair_xml"))
    f.click(repair, i18n.t("close"))
    -- Wait until the main window can be used again.
    --@param none Uses the captured windows.
    --@return boolean True once the repair window is gone.
    f.until_ready(function() return not op(repair, "exists") and op(main, "enabled") == 1 end, "repair window closed")
    asked(6)
    main = f.control(nil, nil, "Recovered Sample chat  -  yaca")
    -- The messages are drawn after the page opens.
    --@param none Uses the captured window.
    --@return boolean True once the saved answer is shown.
    f.until_ready(function() return op(f.rich(main), "text"):find("FIRST_ANSWER", 1, true) end, "recovered messages")
    assert(native.fs_read(path) == damaged, "the damaged file was changed")
    op(f.control(main, "Edit"), "text", "Go on")
    f.click(main, "Send")
    f.answer(f.request(), f.stream("openai", "GOES_ON"))
    f.finished(main, "GOES_ON")
    op(main, "close")
    f.exit(0)
end)
