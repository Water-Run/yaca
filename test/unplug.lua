--[[
Author: WaterRun
Date: 2026-12-22
File: unplug.lua
Description: Exercise a private packaged application across temporary X and Y SUBST mappings, checking both backing folders and every loopback request.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local n = require("yaca.native")
local fs = require("yaca.fsx")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local op, wire = f.op, f.wire
local mode, protocol = assert(arg[2]), arg[3] or "openai"
local modes = { before=true, firstswap=true, same=true, swap=true, bare=true, late=true, changed=true,
    manual=true, cancel=true, cycle=true, workspace=true, startup=true, transfer=true }
assert(modes[mode] and (protocol == "openai" or protocol == "anthropic"))
local mount, marker = {}, util.hex(n.random_bytes(12))
local system = assert(n.env_get("SystemRoot"))
local subst = '"' .. system .. '\\System32\\subst.exe" '
local profile = "\\便携 1\\__yaca__"

-- Temporarily map only an unused drive to a marked child of the generated private fixture.
--@param letter string X: or Y:.
--@param folder string Test-owned, absolute backing path without command metacharacters.
--@return nil No return value.
--@effect Creates a Windows SUBST mapping and verifies the observed backing directory.
--@error Fails on any collision, unsafe path or unverified mount.
local function attach(letter, folder)
    assert((letter == "X:" or letter == "Y:") and not mount[letter])
    assert(not folder:find('[%%!&|<>"^]') and n.fs_read(folder .. "\\owned.txt") == marker .. folder)
    for _, drive in ipairs(n.fs_drives()) do assert(drive:sub(1, 2):upper() ~= letter, "drive already in use") end
    assert(os.execute('"' .. subst .. letter .. ' "' .. folder .. '""'))
    mount[letter] = folder
    assert(n.fs_read(letter .. "\\owned.txt") == marker .. folder)
end

-- Detach only this test's own mapping, never deleting drive contents.
--@param letter string Previously mapped test letter.
--@return nil No return value.
--@effect Removes the verified mapping and checks the root is no longer visible.
--@error Refuses to unmap a drive if its marker or owner changed.
local function detach(letter)
    assert(mount[letter] and n.fs_read(letter .. "\\owned.txt") == marker .. mount[letter])
    assert(os.execute('"' .. subst .. letter .. ' /D"'))
    mount[letter] = nil
    assert(not n.fs_stat(letter .. "\\"))
end

-- Check an idle retained response without starting a new model turn.
--@param data string Backing data folder, independent of the current letter.
--@param count integer Expected number of complete messages.
--@return table Decoded conversation.
--@effect Reads the file through the product decoder.
--@error Rejects extra sessions, wrong message counts or an unreadable XML.
local function saved(data, count)
    local rows = sessions.list(data)
    assert(#rows == 1, "unexpected history count " .. #rows)
    local item = assert(sessions.load(data, rows[1].id))
    assert(#item.messages == count, "unexpected saved message count " .. #item.messages)
    return item
end

-- Wait for the end of the private application's current task.
--@param main integer Main test window.
--@return boolean True when the Stop control has retired.
--@effect Reads only this fixture's controls.
local function idle(main)
    return not f.find(main, "Button", "Stop")
end

-- Boot the real controller after the original data drive changes letter and X acquires a namesake folder.
--@param a string Original removable backing directory.
--@param b string Replacement for the old drive.
--@return nil No return value.
--@effect Persists the initial preferences and overrides just the drive type in this isolated host.
--@error Rejects a wrong default chat, lost history, wrong recent folder or incorrect fixed-drive fallback.
local function startup(a, b)
    local config, dir = require("yaca.config"), require("yaca.datadir")
    local old, new = "X:\\work", "Y:\\work"
    sessions.portable_drive = "X"
    local source = "X:" .. profile
    assert(config.change(assert(config.load(source)), {workspace=old, folders={old}, automatic=false}))
    local item = sessions.new(old)
    item.messages = {{role="user", content="Portable"}}
    assert(sessions.save(source, item) and item.id == "~\\work\\Portable")
    sessions.portable_drive = nil
    detach("X:")
    attach("Y:", a)
    attach("X:", b)
    local drive_info = n.fs_drive_info
    -- Preserve real directory identities while exercising the removable-volume startup branch.
    --@param path string Windows drive root.
    --@return table Original metadata with the removable flag applied only to Y.
    --@effect Changes a fresh result in this test process only.
    n.fs_drive_info = function(path)
        local info = drive_info(path)
        if path == "Y:\\" then info.kind = "removable" end
        return info
    end
    local current = dir.locate({"--data", "Y:" .. profile})
    wire.observe_self()
    local app = assert(require("yaca.app").start({"--selftest"}))
    n.fs_drive_info = drive_info
    local prior = assert(sessions.load(current.dir, item.id))
    assert(prior.hash == item.hash and prior.workspace == new)
    assert(app.tabs.active.chat.session.workspace == new and app.settings.folders[1] == new)
    assert(n.fs_identity(new) == n.fs_identity(a .. "\\work"))
    sessions.portable_drive = nil
    assert(assert(config.load(current.dir, true)).workspace == new)
end

-- Move the profile to a second removable volume, leaving the original workspace where it was.
--@param root string Disposable installation containing the test pointer.
--@param a string Backing directory of the source drive X.
--@param b string Backing directory of the destination drive Y.
--@return nil No return value.
--@effect Migrates an isolated profile, starts a controller and checks both workspace identities.
--@error Rejects a changed default, recent directory, historical workspace or chat identifier.
local function transfer(root, a, b)
    local config, dir = require("yaca.config"), require("yaca.datadir")
    local source, target, old = "X:" .. profile, "Y:\\newdata", "X:\\work"
    attach("Y:", b)
    local drive_info = n.fs_drive_info
    -- Mark only the two disposable drive letters as removable.
    --@param path string Requested drive root.
    --@return table Actual drive metadata with the simulated type.
    --@effect Probes the original drive without changing Windows settings.
    n.fs_drive_info = function(path)
        local info = drive_info(path)
        if path == "X:\\" or path == "Y:\\" then info.kind = "removable" end
        return info
    end
    local pointer = root .. "\\yaca-data.txt"
    dir.current = {dir=source, mode="portable", candidates={portable=source, pointer=pointer}}
    assert(dir.adopt_volume(sessions) == "X")
    assert(config.change(assert(config.load(source)), {workspace=old, folders={old}, automatic=false}))
    local item = f.session(source, old, "Travel")
    assert(item.id == "~\\work\\Travel")
    assert(dir.relocate("custom", target) == target and util.trim(n.fs_read(pointer)) == target)
    dir.locate({"--data", target})
    wire.observe_self()
    local app = assert(require("yaca.app").start({"--selftest"}))
    local current = app.tabs.active.chat.session.workspace
    local rows = sessions.list(target)
    assert(#rows == 1 and rows[1].hash == item.hash and rows[1].workspace == old)
    assert(current == old and app.settings.folders[1] == old, "default or recent workspace followed the data")
    assert(n.fs_identity(current) == n.fs_identity(a .. "\\work") and n.fs_identity(current) ~= n.fs_identity(b .. "\\work"))
    local cold = assert(config.load(target))
    assert(cold.workspace == old and cold.folders[1] == old)
    n.fs_drive_info = drive_info
end

-- Exercise one controlled disconnection while the client is waiting for an explicit test event.
--@param root string Temporary test installation containing a copy of the paired binary.
--@param unused string Empty fixture profile used only when the work disk is tested independently.
--@return nil No return value.
--@effect Launches a local test process and exchanges synthetic messages over IPv4 loopback.
--@error Rejects cross-media side effects, automatic retries, lost drafts or a lost response.
local function run(root, unused)
    local a, b = root .. "\\A", root .. "\\B"
    for _, folder in ipairs({a, b}) do
        assert(fs.mkdirs(folder .. "\\work"))
        if folder == a or mode ~= "bare" then assert(fs.mkdirs(folder .. profile)) end
        assert(n.fs_write(folder .. "\\owned.txt", marker .. folder, true))
    end
    local data = mode == "workspace" and unused or a .. profile
    assert(n.fs_write(a .. "\\便携 1\\yaca.exe", assert(n.fs_read(root .. "\\yaca.exe")), true))
    f.configure(data, wire.listen(), protocol, "en", "[Sound]\r\nEnabled=0\r\n")
    attach("X:", a)
    if mode == "startup" then startup(a, b) return end
    if mode == "transfer" then transfer(root, a, b) return end
    local exe = mode == "workspace" and root .. "\\yaca.exe" or "X:\\便携 1\\yaca.exe"
    wire.start(exe, n.fs_full_path("build"), '"X:\\work"')
    local main = f.control(nil, nil, "New chat  -  yaca")
    local input = f.control(main, "Edit")
    local first = mode == "before" or mode == "firstswap"
    local approval = mode == "same" or mode == "swap" or mode == "bare" or mode == "workspace"
    local rounds = mode == "cycle" and 20 or 1
    for i = 1, rounds do
        local message = "MEDIA_TEST_" .. i
        op(input, "text", message)
        if first then
            detach("X:")
            if mode == "firstswap" then attach("X:", b) end
            f.click(main, "Send")
            local dialog = f.control(nil, "#32770", "yaca")
            assert(op(f.control(dialog, "Button"), "point", 1) == 1)
            f.wait(350)
            assert(not f.find(0, "#32770") and not wire.request(600), "sent after profile loss")
            assert(op(input, "text") == message and #sessions.list(data) == 0, "draft was lost")
            if mount["X:"] then detach("X:") end
            attach("X:", a)
        end
        f.click(main, "Send")
        local peer = f.request()
        local initial = saved(data, 2*i - 1)
        if approval then
            local calls = {{"write", {path="probe.txt", content="ORIGINAL_ONLY"}, "once"}}
            f.answer(peer, f.stream(protocol, nil, calls))
            local dialog = f.control(main, nil, "Approval needed")
            local review = f.request()
            f.answer(review, f.stream(protocol, "ASK"))
            f.wait(160)
            detach("X:")
            attach("X:", mode == "same" and a or b)
            f.click(dialog, "Allow")
            if mode == "same" then
                f.answer(f.request(), f.stream(protocol, "FINISHED"))
                f.finished(main, "FINISHED")
                assert(n.fs_read(a .. "\\work\\probe.txt") == "ORIGINAL_ONLY")
                assert(saved(data, 4).state == "done")
            else
                assert(not wire.request(800), "continued on the replacement drive")
                -- Do not switch the original drive back before the failed checkpoint is observable.
                --@param none Uses the private main window.
                --@return boolean True after the rejected operation has retired.
                f.until_ready(function() return idle(main) end, "stop after substitution")
                assert(not n.fs_stat(a .. "\\work\\probe.txt") and not n.fs_stat(b .. "\\work\\probe.txt"),
                    "wrong disk received an approved write")
                detach("X:")
                attach("X:", a)
            end
        else
            if not first then detach("X:") end
            if mode == "cycle" then attach("X:", a) end
            if mode == "changed" then attach("Y:", a) end
            local response = "REPLY_" .. i
            f.answer(peer, f.stream(protocol, response))
            local retained = not first and mode ~= "cycle"
            local text = f.finished(main, retained and "Could not save" or response)
            assert(text:find(response, 1, true), "response not visible")
            if retained then
                assert(saved(data, 1).hash == initial.hash)
                if mode == "cancel" then
                    for _, command in ipairs({1006, 1005, 1029}) do
                        op(main, "menu", command)
                        local box = f.control(nil, "#32770")
                        local details = ""
                        for _, child in ipairs(op(box, "children")) do
                            if op(child, "class") == "Static" then details = details .. op(child, "text") end
                        end
                        assert(details:find("unsaved", 1, true), "missing unsaved-response warning")
                        local button = f.control(box, "Button", nil, command == 1029 and 1 or 2)
                        assert(op(button, "point", 1) == 1)
                        -- Wait for the real dialog to retire before submitting another window command.
                        --@param none Captures the current message box and its private owner.
                        --@return boolean True when the application can receive another command.
                        f.until_ready(function()
                            return not op(box, "exists") and op(main, "enabled") == 1
                        end, "dismiss guard for " .. command, 4000)
                        f.expect(main, response)
                        print("retained after command", command)
                    end
                end
                if mode ~= "changed" then attach("X:", a) end
                if mode == "manual" or mode == "cancel" then
                    local started = n.now_ms()
                    f.click(main, "Retry save")
                    -- The click delay can expire before Windows finishes flushing the replacement XML.
                    f.expect(main, "Conversation saved.")
                    -- Wait for both the transcript acknowledgement and the button state to settle.
                    --@param none Uses the retained chat and the private main window.
                    --@return boolean True after Retry save has retired.
                    f.until_ready(function() return not f.find(main, "Button", "Retry save") end, "retire retry button")
                    print("confirmed retry (ms)", (n.now_ms() - started) & 0xffffffff)
                    assert(saved(data, 2).messages[2].content == response)
                    local recent = f.control(f.control(main, nil, "Navigation"), "ListBox")
                    local row = op(recent, "option", 1)
                    assert(row:find("Replied", 1, true), "stale status after retry: " .. row)
                    assert(not f.find(main, "Button", "Retry save"))
                end
            else
                assert(saved(data, i*2).messages[i*2].content == response)
            end
        end
        assert(not wire.request(180), "unrequested model call")
    end
    op(main, "close")
    f.exit(0)
    if not approval then
        local history = saved(data, rounds*2)
        assert(history.messages[rounds*2].content == "REPLY_" .. rounds)
    end
    assert(not n.fs_stat(b .. "\\work\\probe.txt"))
    if mode ~= "bare" then assert(#assert(n.fs_list(b .. profile)) == 0, "profile or log leaked") end
end

-- Always undo the verified mappings before the fixture retires its directories.
--@param root string Generated test installation.
--@param data string Disposable data directory.
--@return nil No return value.
--@effect Closes the private process and detaches only fixture-owned labels.
--@error Propagates the first failure with its original traceback.
local function exercise(root, data)
    local ok, err = xpcall(run, debug.traceback, root, data)
    wire.finish()
    for _, letter in ipairs({"X:", "Y:"}) do if mount[letter] then detach(letter) end end
    assert(ok, err)
end

f.case("Media " .. mode .. " " .. protocol, exercise)
