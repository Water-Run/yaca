--[[
Author: WaterRun
Date: 2026-12-30
File: data_ui.lua
Description: Exercise draft warnings, stable log identity, unrelated bookmark order and model aliases through a private packaged application.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local sessions = require("yaca.sessions")
local config = require("yaca.config")
local util = require("yaca.util")
local join = util.join
local commands = require("yaca.commands")
local native = require("yaca.native")

-- Observe one child message, record only guard presence and decline without modifying any settings.
--@param action string Test operation name.
--@param expected string Known fragment in the operation's confirmation.
--@return nil No return value.
--@effect Sends No to the private application and waits for the box to close.
--@error Fails if an unexpected dialog was presented or it failed to close.
local function observe(action, expected)
    local box = f.control(nil, "#32770")
    local fragments = {}
    for _, control in ipairs(op(box, "children")) do
        if op(control, "class") == "Static" then fragments[#fragments + 1] = op(control, "text") end
    end
    local text = table.concat(fragments, " ")
    op(box, "menu", 7)
    -- Confirm dismissal without touching any other foreground window.
    --@param none Uses the captured synthetic dialog.
    --@return boolean True when that dialog has closed.
    f.until_ready(function() return not op(box, "exists") end, "dismiss fixture question")
    assert(text:find(expected, 1, true) and text:find("Unsaved drafts or settings:", 1, true), action .. " omitted the pending draft")
end

-- Compare three confirmations with the same unsent main-chat draft.
--@param root string Temporary application folder.
--@param data string Private settings directory.
--@return nil No return value.
--@effect Launches the packaged application, types synthetic input and declines all proposed changes.
--@error Rejects a real restart, lost draft, or unexpected prompt.
f.case("compare draft warnings", function(root, data)
    f.configure(data)
    f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
    local main = f.control()
    local draft = f.control(main, "Edit")
    op(draft, "text", "LOCAL_DRAFT_72")
    local general = f.menu(main, 1206, "General")
    op(main, "menu", 1029)
    observe("restart", "Restart with this workspace")
    f.click(general, "Restore defaults…")
    observe("reset", "All settings return")
    f.click(general, "For this Windows user")
    f.click(general, "Switch and restart")
    observe("switch", "data will be copied")
    f.menu(main, 1008)
    assert(op(draft, "text") == "LOCAL_DRAFT_72")
    op(draft, "text", "")
    f.wait(100)
    op(main, "close")
    f.exit(0)
end)

-- Observe whether a model trial draft is considered when checking all work before a restart.
--@param root string Temporary application folder.
--@param data string Synthetic profile with an unused loopback listener.
--@return nil No return value.
--@effect Types a draft without submitting it and declines a restart.
--@error Fails if a model request is sent or the window closes unexpectedly.
f.case("temporary draft warning", function(root, data)
    f.configure(data, f.wire.listen())
    f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
    local main = f.control()
    local page = f.menu(main, 1209, "Model connections")
    f.click(page, "Temporary chat")
    local trial = f.control(nil, nil, "Temporary chat  ·  local-chat")
    local draft = f.control(trial, "Edit")
    op(draft, "text", "ONLY_IN_TRIAL_72")
    op(main, "menu", 1029)
    observe("temporary", "Restart with this workspace")
    assert(op(draft, "text") == "ONLY_IN_TRIAL_72" and not f.wire.request(160))
    op(draft, "text", "")
    op(trial, "close")
    f.wait(120)
    op(main, "close")
    f.exit(0)
end)

-- Confirm only the expected synthetic fixture name or absolute workspace inside this test directory.
--@param title string Exact window title belonging to the disposable application.
--@param marker string Required literal sample identifier.
--@return nil No return value.
--@effect Answers one private synthetic confirmation after verifying its text.
--@error Rejects any unexpected operation and waits for the expected modal to close.
local function confirm(title, marker)
    local box = f.control(nil, "#32770", title)
    local shown
    -- The box is there a moment before its text on a slow computer.
    --@param none Captures the box and the expected name.
    --@return boolean True once one of its texts contains the name.
    --@effect Keeps the texts for the diagnostic.
    local function named()
        shown = {}
        for _, child in ipairs(op(box, "children")) do
            if op(child, "class") == "Static" then shown[#shown + 1] = op(child, "text") end
        end
        return table.concat(shown, "\n"):find(marker, 1, true) ~= nil
    end
    local ok = pcall(f.until_ready, named, "fixture name", 3000)
    assert(ok, "fixture name absent: " .. table.concat(shown, " | "))
    op(box, "menu", 6)
    -- Wait for the confirmed modal operation to return.
    --@param none Captures the specific confirmation window.
    --@return boolean True only once the window is gone.
    f.until_ready(function() return not op(box, "exists") end, "fixture consent complete")
end

-- Compare the copyable stable XML ID with the identifier written by the individual deletion action.
--@param root string Private installation.
--@param data string Disposable configuration and catalog.
--@return nil No return value.
--@effect Leaves a pre-rename XML beside one chat, deletes the new title and reads only synthetic logs.
--@error Rejects a wrong action target, missing deletion or missing event.
f.case("deletion keeps event identity", function(root, data)
    f.configure(data)
    local item = f.session(data, root, "AUDIT_CHAT_47")
    local path = assert(sessions.path(data, item.id))
    local original = assert(native.fs_read(path))
    assert(sessions.save(data, item, "RENAMED_47"))
    assert(native.fs_write(path .. ".rename-1234567890abcdef", original, true))
    f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
    local main = f.control()
    local page = f.menu(main, 1002, "All chats")
    local list = f.control(page, "ListBox")
    assert(op(list, "count") == 1 and op(list, "option", 1):find(item.title, 1, true))
    f.click(page, "Delete")
    confirm("Delete", item.title)
    f.wait(300)
    op(main, "close")
    f.exit(0)
    assert(#sessions.list(data) == 0)
    local actual
    for _, entry in ipairs(assert(native.fs_list(join(data, "LOG")))) do
        local text = assert(native.fs_read(join(join(data, "LOG"), entry.name)))
        actual = actual or text:match("\tdeleted\t(%x+)")
    end
    assert(actual)
    assert(actual == item.hash, "deleted event lost its stable conversation identifier")
end)

-- Change the owner of an XML filename while a real confirmation is displayed.
--@param root string Disposable installation.
--@param data string Synthetic profile containing the selected chat.
--@return nil No return value.
--@effect Renames the original and creates a second chat using the original title before confirming.
--@error Rejects a missing conflict prompt, an incorrect log entry or either chat disappearing.
f.case("delete refuses reused name", function(root, data)
    f.configure(data)
    local original = f.session(data, root, "REUSE_47")
    f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
    local main = f.control()
    local page = f.menu(main, 1002, "All chats")
    local list = f.control(page, "ListBox")
    assert(op(list, "count") == 1 and op(list, "option", 1):find(original.title, 1, true))
    f.click(page, "Delete")
    f.control(nil, "#32770", "Delete")
    local title = original.title
    assert(sessions.save(data, original, "MOVED_47"))
    local second = f.session(data, root, title)
    confirm("Delete", title)
    -- Wait for the conflict dialog or detect the original erroneous deletion immediately.
    --@param none Observes only the private child and its second XML.
    --@return integer|nil Conflict window when presented.
    --@error Raises on an unintended removal.
    local box = f.until_ready(function()
        assert(sessions.path(data, second.id), "replacement deleted")
        return f.find(0, "#32770", "Delete")
    end, "changed chat warning")
    f.control(box, "Static", require("yaca.i18n").t("delete_changed"))
    assert(op(f.control(box, "Button"), "point", 1) == 1)
    -- Observe the warning's dismissal and refreshed list before closing the private instance.
    --@param none Captures the warning, main frame and filtered history list.
    --@return boolean True when the frame is enabled again and both titles appear.
    f.until_ready(function()
        return not op(box, "exists") and op(main, "enabled") == 1 and op(list, "count") == 2
    end, "both chat titles")
    op(main, "close")
    f.exit(0)
    assert(assert(sessions.load(data, original.id)).hash == original.hash)
    assert(assert(sessions.load(data, second.id)).hash == second.hash)
    for _, entry in ipairs(assert(native.fs_list(join(data, "LOG")))) do
        assert(not assert(native.fs_read(join(join(data, "LOG"), entry.name))):find("\tdeleted\t", 1, true))
    end
end)

-- Confirm that removing an unrelated synthetic workspace leaves the manual order of retained marks intact.
--@param root string Fixture root with two independent generated workspaces.
--@param data string Disposable settings and history.
--@return nil No return value.
--@effect Removes only the registered XML of a verified test workspace, preserving the other generated records.
--@error Rejects a wrong operation, failure to persist the order or unexpected removal of a retained record.
f.case("workspace removal keeps other ranks", function(root, data)
    f.configure(data)
    local one, other = join(root, "AUDIT_REMOVE"), join(root, "KEEP_MARKS")
    assert(native.fs_mkdir(one) and native.fs_mkdir(other))
    local a = f.session(data, other, "Alpha")
    local b = f.session(data, other, "Beta")
    local victim = f.session(data, one, "REMOVE_ONLY_58")
    local first, second = a, b
    if first.hash < second.hash then first, second = second, first end
    local prefs = assert(config.load(data))
    assert(config.change(prefs, { marked = { [first.hash] = 1, [second.hash] = 2 } }))
    assert(config.load(data).marked[first.hash] == 1)
    f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. one .. '"')
    local main = f.control()
    local page = f.menu(main, 1003, "Workspaces")
    f.click(page, "Remove workspace")
    confirm("Remove workspace", one)
    -- Wait for the real catalog transaction without using the user profile.
    --@param none Captures only the disposable data path.
    --@return boolean True when only the two retained records are present.
    f.until_ready(function() return #sessions.list(data) == 2 end, "removed only fixture workspace")
    f.wait(270)
    op(main, "close")
    f.exit(0)
    local after = assert(config.load(data)).marked
    assert(sessions.load(data, a.id) and sessions.load(data, b.id) and not sessions.load(data, victim.id))
    assert(after[first.hash] == 1 and after[second.hash] == 2 and native.fs_stat(one), "unrelated mark order changed")
end)

-- Observe completion for two connections with the same model ID and different aliases.
--@param root string Private installation.
--@param data string Synthetic configuration folder with an unused HTTP listener.
--@return nil No return value.
--@effect Types command text only, cancelling before delivery. No connection is tested or called.
--@error Rejects missing connection slots, missing command choices or any model request.
f.case("same-model aliases", function(root, data)
    f.configure(data, f.wire.listen())
    local prefs = assert(config.load(data))
    local profiles = { config.connection(prefs), config.connection(prefs) }
    profiles[1].label, profiles[2].label = "LocalEast", "LocalWest"
    assert(config.publish(prefs, profiles))
    local matches = commands.suggest("/model LocalEast", "/", { connections = profiles })
    local by_id = commands.suggest("/model local-chat", "/", { connections = profiles })
    f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
    local main = f.control()
    local edit = f.control(main, "Edit")
    op(edit, "text", "/model ")
    -- Wait for the real suggestions and verify both public aliases and canonical row numbers.
    --@param none Captures the application frame and command editor.
    --@return boolean True once both rows are present in the visible completion list.
    --@error Rejects a suggestion containing only the shared model name.
    f.until_ready(function()
        for i = 1, 12 do
            local list = f.find(main, "ListBox", nil, i)
            if not list then break end
            if op(list, "count") == 2 then
                local a, b = op(list, "option", 1), op(list, "option", 2)
                if a:find("/model", 1, true) then
                    assert(a:find("LocalEast", 1, true) and b:find("LocalWest", 1, true), "missing alias")
                    return true
                end
            end
        end
        return false
    end, "distinct model aliases")
    assert(#matches == 1 and #by_id == 2)
    op(edit, "text", "")
    assert(not f.wire.request(170))
    op(main, "close")
    f.exit(0)
end)
