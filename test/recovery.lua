--[[
Author: WaterRun
Date: 2026-12-28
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
    f.wait(300)
    local main = f.control()
    local input = f.control(main, "Edit")
    assert(op(input, "text") == prompt)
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
    op(f.control(dock, "ListBox"), "row", 1)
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
