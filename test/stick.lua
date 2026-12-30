--[[
Author: WaterRun
Date: 2026-12-29
File: stick.lua
Description: Carries the packaged program on a real volume of its own, a virtual disk with FAT32 or exFAT, and takes it through the life of a memory stick: first use, another drive letter, removal while the model answers, a full disk, write protection and leaving no trace on the computer.
]]

-- Started by hand by an administrator of Windows 7 or later, with a virtual disk made for this purpose:
--   build\host\lua.exe -E -e "require('yaca.test').isolate('.')" test/stick.lua build/out/yaca.exe <mode> <letter:> <disk.vhd>
-- The volume label has to start with YACA. Everything the check writes is in one new folder of that volume, except for mode first.
package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local n = require("yaca.native")
local fs = require("yaca.fsx")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local op, wire = f.op, f.wire
local mode, letter, disk = assert(arg[2]), assert(arg[3]), assert(arg[4])
local home = letter
assert(letter:match("^[D-Z]:$") and disk:lower():match("^%a:\\.+%.vhd$") and n.fs_stat(disk), "a drive letter and a virtual disk are needed")
local script = n.fs_full_path("build\\stick-" .. util.hex(n.random_bytes(4)) .. ".txt")

-- Tell whether a drive is the virtual disk of this check.
--@param drive string Letter with a colon.
--@return boolean True for a volume that carries the label.
local function ours(drive)
    local info = n.fs_drive_info(drive .. "\\")
    return info.ready == true and (info.label or ""):sub(1, 4) == "YACA"
end

-- Let diskpart work on the virtual disk only. Without a successful selection it stops at the first line.
--@param ... string Commands that follow the selection.
--@return nil No return value.
--@effect Changes the attachment or the letter of the virtual disk.
--@error Raises with the output when diskpart reports an error.
local function diskpart(...)
    assert(n.fs_write(script, table.concat({ 'select vdisk file="' .. disk .. '"', ... }, "\r\n") .. "\r\n"))
    local pipe = assert(io.popen('diskpart /s "' .. script .. '" 2>&1'))
    local text = pipe:read("a")
    local ok = pipe:close()
    n.fs_remove(script)
    assert(ok, text)
end

-- Pull the stick out without a warning.
--@param none Uses the virtual disk.
--@return nil No return value.
--@effect Detaches the disk even while files on it are open.
--@error Raises when the volume stays.
local function pull()
    assert(ours(letter), "another volume has the letter")
    diskpart("detach vdisk")
    assert(not n.fs_stat(letter .. "\\"), "the volume is still there")
end

-- Plug the stick in again and wait for its volume.
--@param option string|nil Word after the command, such as readonly.
--@return nil No return value.
--@effect Attaches the disk. Windows gives it the letter it had.
--@error Raises when the volume does not come back within ten seconds.
local function plug(option)
    diskpart("attach vdisk" .. (option and " " .. option or ""))
    for _ = 1, 100 do
        if ours(letter) then return end
        f.wait(100)
    end
    error("the volume did not come back as " .. letter)
end

-- Move the volume to another letter, as another computer would.
--@param to string New letter with a colon.
--@return nil No return value.
--@effect Changes the letter and the one this check goes on with.
--@error Raises when the new letter is in use.
local function move(to)
    assert(ours(letter) and not n.fs_stat(to .. "\\"), "the new letter is in use")
    diskpart("select partition 1", "remove letter=" .. letter:sub(1, 1), "assign letter=" .. to:sub(1, 1))
    letter = to
    assert(ours(letter), "the letter did not change")
end

-- An earlier run may have left the disk write-protected.
if ours(letter) then pull() end
plug()
local folder = "\\qa " .. util.hex(n.random_bytes(3)) .. " 工具"
local binary = assert(n.fs_read(arg[1]))

-- Name a path on the stick with its present letter.
--@param path string|nil Path below the folder of this check.
--@return string Absolute path.
local function at(path) return letter .. folder .. (path and "\\" .. path or "") end

-- Start the program from the stick, the way Explorer does.
--@param ... string Arguments.
--@return integer Main window.
--@effect Starts the private program with the folder of the program as its working directory.
local function launch(...)
    local values = { ... }
    for index, value in ipairs(values) do values[index] = '"' .. value .. '"' end
    wire.start(at("yaca.exe"), at(), table.concat(values, " "))
    return f.control()
end

-- Send a message and answer it.
--@param main integer Main window.
--@param question string Text of the user.
--@param answer string Reply of the model.
--@return table Request that arrived.
--@effect Completes one exchange.
local function talk(main, question, answer)
    op(f.control(main, "Edit"), "text", question)
    f.click(main, "Send")
    local peer, request = f.request()
    f.answer(peer, f.stream("openai", answer))
    f.finished(main, answer)
    f.wait(280)
    return request
end

-- End the program through its own window.
--@param main integer Main window.
--@return nil No return value.
--@error Raises for another exit code than zero.
local function leave(main)
    op(main, "menu", 1005)
    f.exit(0)
end

-- Read the only conversation on the stick.
--@param count integer Expected number of messages.
--@return table Conversation.
--@error Raises for another number of conversations or messages.
local function saved(count)
    sessions.portable_drive = letter:sub(1, 1)
    local rows = sessions.list(at("__yaca__"))
    assert(#rows == 1, "conversations: " .. #rows)
    local item = assert(sessions.load(at("__yaca__"), rows[1].id))
    assert(#item.messages == count, "messages: " .. #item.messages)
    return item
end

-- List what the program could have left on the computer.
--@param none Reads the folders of the user.
--@return table Set of full paths.
local function traces()
    local found = {}
    for _, name in ipairs({ "TEMP", "APPDATA", "LOCALAPPDATA", "USERPROFILE", "ProgramData" }) do
        local place = n.env_get(name)
        for _, entry in ipairs(place and n.fs_list(place) or {}) do found[util.join(place, entry.name)] = true end
    end
    return found
end

-- Remove a folder of this check with everything in it.
--@param path string Folder on the stick.
--@return nil No return value.
--@effect Deletes files and folders and never follows a link.
local function clear(path)
    assert(path:sub(1, 2) == letter and #path > 4 and ours(letter), path)
    for _, entry in ipairs(n.fs_list(path) or {}) do
        local item = util.join(path, entry.name)
        if entry.dir and not entry.reparse then clear(item) else n.fs_remove(item) end
    end
    n.fs_remove(path)
end

local modes = {}

-- Use the program for the first time from the root of the stick.
--@param none Uses a stick without yaca.
--@return nil No return value.
--@effect Creates and removes yaca.exe and __yaca__ in the root of the volume.
--@error Raises when data goes elsewhere or something of yaca stays on the computer.
function modes.first()
    assert(not n.fs_stat(letter .. "\\yaca.exe") and not n.fs_stat(letter .. "\\__yaca__"), "the stick is in use")
    local before = traces()
    assert(n.fs_write(letter .. "\\yaca.exe", binary, true))
    wire.start(letter .. "\\yaca.exe", letter .. "\\", "")
    local main = f.control()
    f.wait(1500)
    leave(main)
    assert(n.fs_stat(letter .. "\\__yaca__\\config.ini"), "no settings on the stick")
    local left = {}
    for path in pairs(traces()) do if not before[path] then left[#left + 1] = path end end
    print("new on the computer", #left, table.concat(left, " | "))
    for _, path in ipairs(left) do assert(not path:lower():find("yaca", 1, true), path) end
    clear(letter .. "\\__yaca__")
    assert(n.fs_remove(letter .. "\\yaca.exe"))
end

-- Go on with a conversation after the drive letter has changed.
--@param none Uses the prepared stick.
--@return nil No return value.
--@error Raises when the conversation is not found in the folder it belongs to.
function modes.letter()
    local main = launch(at("work"))
    talk(main, "Remember 4711", "NOTED_4711")
    leave(main)
    move(letter == "W:" and "X:" or "W:")
    main = launch(at("work"))
    local item = saved(2)
    print("recorded as", item.id, "now", tostring(item.workspace))
    assert(item.workspace and item.workspace:lower() == at("work"):lower(), "the conversation did not follow the stick")
    leave(main)
end

-- Go through everything that gives a file another name and then checks that it is still the same one. No window is needed.
--@param none Uses the prepared stick.
--@return nil No return value.
--@error Raises when a title cannot be changed, damaged settings cannot be set aside, or a folder cannot be removed or changed.
function modes.names()
    local data = at("__yaca__")
    local config = require("yaca.config")
    -- Create one conversation of a folder.
    --@param folder string Name of the work folder.
    --@param title string First title.
    --@return table Saved conversation.
    --@effect Creates the folder and the file of the conversation.
    local function talked(folder, title)
        assert(fs.mkdirs(at(folder)))
        local session = sessions.new(at(folder))
        session.messages = { { role = "user", content = "question" }, { role = "assistant", content = "answer" } }
        assert(sessions.save(data, session, title))
        return session
    end
    local item = talked("work", "Before")
    for _, title in ipairs({ "After", "A much longer title that needs more room in the folder", "Short" }) do
        assert(sessions.save(data, item, title))
        assert(sessions.load(data, item.id).title == title and #sessions.list(data) == 1, title)
    end
    print("rename PASS")
    talked("other", "One")
    talked("other", "Two")
    local rows = {}
    for _, row in ipairs(sessions.list(data)) do if row.title ~= "Short" then rows[#rows + 1] = row end end
    assert(#rows == 2 and sessions.remove_workspace(data, at("other"), rows))
    assert(#sessions.list(data) == 1)
    print("remove folder PASS")
    local damaged = "[Model\nApiKey=x\r\n"
    assert(n.fs_write(util.join(data, "config.ini"), damaged))
    local settings, _, conflicts = config.load(data)
    assert(not settings and conflicts)
    local kept = assert(config.archive(data, conflicts))
    assert(n.fs_read(util.join(kept, "config.ini")) == damaged and config.load(data))
    print("set settings aside PASS")
    -- Moving the data to another folder checks every copy under its final name, and so does taking the copies back.
    local migration, target = require("yaca.migration"), at("moved")
    for _, undone in ipairs({ true, false }) do
        local journal = { files = {}, directories = {} }
        assert(migration.copy(journal, data, target))
        assert(migration.verify(journal))
        assert(#sessions.list(target) == 1)
        if undone then
            assert(migration.rollback(journal) == nil)
            assert(not n.fs_stat(target), "the copies are still there")
        end
    end
    print("move data PASS")
end

-- Take the stick out while the model answers, look around in the program, and put it back.
--@param none Uses the prepared stick.
--@return nil No return value.
--@error Raises when the program ends, loses the answer or cannot save it afterwards.
function modes.pull()
    local main = launch(at("work"))
    talk(main, "First", "ANSWER_ONE")
    op(f.control(main, "Edit"), "text", "Second")
    f.click(main, "Send")
    local peer = f.request()
    pull()
    f.answer(peer, f.stream("openai", "ANSWER_TWO"))
    f.finished(main, "Could not save")
    f.expect(main, "ANSWER_TWO")
    -- These pages run code and read pictures that were not needed before.
    for _, id in ipairs({ 1206, 1205, 1209, 1211, 1212, 1213, 1214, 1019, 1023, 1301, 1302, 1303, 1304, 1305 }) do
        local ended = f.wait(0)
        if not ended then
            op(main, "menu", id)
            ended = f.wait(500)
        end
        assert(not ended, ("the program ended with %X at command %d"):format(ended or 0, id))
        local box = f.find(0, "#32770")
        if box then op(box, "close") f.wait(200) end
    end
    plug()
    f.menu(main, 1101)
    for _ = 1, 12 do
        if f.find(main, "Button", "Retry save") then break end
        op(main, "menu", 1006)
        f.wait(250)
    end
    f.click(main, "Retry save")
    f.expect(main, "Conversation saved.")
    saved(4)
    leave(main)
end

-- Take the stick out right after the program has ended and look for a process that still uses it.
--@param none Uses the prepared stick.
--@return nil No return value.
--@error Raises when the volume cannot be locked, which is what a safe removal needs.
function modes.eject()
    local main = launch(at("work"))
    local calls = { { "exec", { command = "dir & ver" }, "once" } }
    op(f.control(main, "Edit"), "text", "Look around")
    f.click(main, "Send")
    f.answer(f.request(), f.stream("openai", nil, calls))
    f.answer(f.request(), f.stream("openai", "DONE"))
    f.finished(main, "DONE")
    leave(main)
    f.wait(1500)
    local pipe = assert(io.popen("chkdsk " .. letter .. " /f < nul 2>&1"))
    local text = pipe:read("a")
    local _, _, code = pipe:close()
    print("chkdsk", code)
    assert(code == 0, text)
end

-- Start from a stick with its switch on write protection.
--@param none Uses the prepared stick with a conversation.
--@return nil No return value.
--@error Raises when the program does not start or ends by itself.
function modes.protected()
    local main = launch(at("work"))
    talk(main, "First", "ANSWER_ONE")
    leave(main)
    pull()
    plug("readonly")
    assert(not n.fs_write(at("probe.txt"), "x", true), "the volume is not protected")
    wire.start(at("yaca.exe"), at(), '"' .. at("work") .. '"')
    f.wait(2500)
    local box, window = f.find(0, "#32770"), f.find(0, "YacaWindow")
    for _, child in ipairs(box and op(box, "children") or {}) do
        if op(child, "class") == "Static" then print("message", op(child, "text")) end
    end
    print("window", window and op(window, "text"))
    assert(box or window, "nothing appeared")
    if box then op(box, "close") f.wait(500) end
    if window then
        op(f.control(window, "Edit"), "text", "Second")
        f.click(window, "Send")
        f.wait(1500)
        box = f.find(0, "#32770")
        for _, child in ipairs(box and op(box, "children") or {}) do
            if op(child, "class") == "Static" then print("after sending", op(child, "text")) end
        end
        if box then op(box, "close") f.wait(500) end
        op(window, "close")
        f.wait(800)
        box = f.find(0, "#32770")
        if box then
            for _, child in ipairs(op(box, "children")) do if op(child, "class") == "Static" then print("closing", op(child, "text")) end end
            op(box, "menu", 6)
        end
    end
    local status = f.wait(6000)
    print("exit", status)
    wire.finish()
    pull()
    plug()
    saved(2)
end

-- Run out of space while a conversation is saved, then go on after making room.
--@param none Uses the prepared stick.
--@return nil No return value.
--@effect Fills the volume with one file for a moment.
--@error Raises when an earlier state is damaged or the answer cannot be saved later.
function modes.full()
    local main = launch(at("work"))
    talk(main, "First", "ANSWER_ONE")
    op(f.control(main, "Edit"), "text", "Second")
    f.click(main, "Send")
    local peer = f.request()
    local block, count = ("0"):rep(4 * 1024 * 1024), 0
    while #block >= 512 do
        if n.fs_write(at("fill" .. count), block, true) then count = count + 1 else block = block:sub(1, #block // 2) end
    end
    f.answer(peer, f.stream("openai", ("LONG "):rep(20000) .. "ANSWER_TWO"))
    local text = f.finished(main, "ANSWER_TWO")
    -- A pattern that begins with a repetition would try every place of the long line.
    print("told", text:sub(-1500):match("[^\r\n]*[Ss]ave[^\r\n]*"))
    assert(#saved(3).messages == 3, "the earlier state is damaged")
    for index = 0, count - 1 do assert(n.fs_remove(at("fill" .. index))) end
    f.click(main, "Retry save")
    f.expect(main, "Conversation saved.")
    saved(4)
    leave(main)
end

local body = assert(modes[mode], "unknown mode")
-- Prepare the stick and run the chosen part.
--@param none Uses the arguments.
--@return nil No return value.
--@effect Writes the program and its settings to the new folder.
--@error Passes on the first failure.
local ok, err = xpcall(function()
    if mode ~= "first" then
        assert(fs.mkdirs(at("work")) and fs.mkdirs(at("__yaca__")))
        assert(n.fs_write(at("yaca.exe"), binary, true))
        f.configure(at("__yaca__"), wire.listen(), "openai", "en", "[Sound]\r\nEnabled=0\r\n[Agent]\r\nDefaultMode=yolo\r\n")
    end
    body()
end, debug.traceback)
wire.finish()
if not ok and ours(letter) then pcall(pull) end
if not ours(letter) then pcall(plug) end
if mode ~= "first" and ours(letter) then clear(at()) end
if letter ~= home then move(home) end
assert(ok, err)
print("Stick " .. mode .. " PASS")
