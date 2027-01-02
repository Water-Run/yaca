--[[
Author: WaterRun
Date: 2027-01-02
File: attach_menu.lua
Description: Right-click the files and pictures of the composer in the real program: file actions for a path and for a local picture, a single Copy for a clipboard picture and the editor's own menu for plain text. Uses only the private clipboard of an isolated station.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local images = require("yaca.images")
local native = require("yaca.native")
local png = require("tools.png")
local util = require("yaca.util")
local op = f.op

-- List the menus that the private program has open.
--@param none Uses the desktop of the test.
--@return table Window handles of the open menus in the order Windows reports them.
local function menus()
    local list = {}
    for index = 1, 8 do
        local window = f.find(0, "#32768", nil, index)
        if not window then break end
        list[#list + 1] = window
    end
    return list
end

-- Wait until the program has closed every menu.
--@param none Uses the desktop of the test.
--@return nil No return value.
local function closed()
    -- Report the last menu as soon as it is gone.
    --@param none Uses the desktop of the test.
    --@return boolean True while no menu is open.
    f.until_ready(function() return #menus() == 0 end, "menu closed")
end

-- Close every open menu with the Escape key.
--@param none Uses the desktop of the test.
--@return nil No return value.
local function dismiss()
    for _, window in ipairs(menus()) do
        if op(window, "exists") then op(window, "key", 27) end
        f.wait(70)
    end
    closed()
end

-- Right-click a control and return two functions that act on the menu which is in front, and that menu.
--@param control integer Control that receives the right-click.
--@param index integer|nil Row or character of the click, zero for the center of another control.
--@param keyboard boolean|nil Use the keyboard menu key instead of a position.
--@return function Sends one virtual key code to the newest menu, which may be a submenu that a key has just opened.
--@return function Sends one character code to the newest menu, which chooses the item with that mnemonic.
--@return integer Window of the menu that the right-click opened.
--@effect Waits for the menu of the program, which runs its own loop.
local function open(control, index, keyboard)
    op(control, "context", index or 0, keyboard == true)
    -- Report the first menu as soon as it exists.
    --@param none Uses the desktop of the test.
    --@return boolean True once a menu is open.
    f.until_ready(function() return #menus() > 0 end, "context menu")
    local seen, target = {}, nil
    -- Send one message to the menu that opened last.
    --@param action string Driver action, key or char.
    --@param code integer Virtual key or character code.
    --@return nil No return value.
    --@effect Follows a submenu as soon as one appears.
    local function send(action, code)
        for _, window in ipairs(menus()) do
            if not seen[window] then seen[window], target = true, window end
        end
        assert(target, "no menu is open for " .. action .. " " .. code)
        op(target, action, code)
        f.wait(90)
    end
    -- Send one virtual key code to the menu in front.
    --@param code integer Virtual key code.
    --@return nil No return value.
    local function press(code) send("key", code) end
    -- Send one character code to the menu in front.
    --@param code integer Character code of a mnemonic.
    --@return nil No return value.
    local function letter(code) send("char", code) end
    return press, letter, menus()[1]
end

-- Read the names of the items of an open menu in order.
--@param menu integer Window of an open menu.
--@return string Names joined by a vertical bar, where a separator has an empty name.
local function names(menu)
    local list = {}
    for _, item in ipairs(op(menu, "items")) do list[#list + 1] = item.name end
    return table.concat(list, "|")
end

-- Read the text of a message box that may disappear at the same moment.
--@param dialog integer Message box.
--@return string Text of its labels, empty once it is gone.
local function words(dialog)
    local text = {}
    local opened, children = pcall(op, dialog, "children")
    for _, child in ipairs(opened and children or {}) do
        local known, class = pcall(op, child, "class")
        if known and class == "Static" then
            local ok, label = pcall(op, child, "text")
            text[#text + 1] = ok and label or ""
        end
    end
    return table.concat(text, " ")
end

-- Check that a delivered picture still has the rows of the sample, red above green.
--@param url string Data URL of one picture in a request.
--@return nil No return value.
--@error Raises for another size, direction, color order or filter.
local function sample_rows(url)
    local bytes = native.base64(assert(url:match("^data:image/png;base64,(.+)$")), true)
    local sample = assert(images.parse(bytes))
    assert(sample.width == 91 and sample.height == 56, "the sample changed its size")
    local length = string.unpack(">I4", bytes, 34)
    assert(bytes:sub(38, 41) == "IDAT" and length + 57 == #bytes)
    local stride = 1 + 3 * sample.width
    local raw = assert(native.inflate(bytes:sub(42, 41 + length), stride * sample.height))
    for line = 1, sample.height do
        local first = 1 + (line - 1) * stride
        local expected = line <= 28 and string.char(1, 210, 0, 0) or string.char(1, 0, 210, 0)
        assert(raw:sub(first, first + 3) == expected, "incorrect row direction or RGB order")
        assert(raw:sub(first + 4, first + stride - 1) == string.rep("\0", stride - 4), "incorrect PNG Sub filter")
    end
end

-- Right-click every kind of attachment in the composer and check what the menu does.
--@param root string Disposable application copy.
--@param data string Test-only profile directory.
--@return nil No return value.
--@effect Writes files in the private folder, uses the private clipboard and sends one message to a loopback model.
--@error Rejects a menu that does not act, a changed draft or a picture that lost its pixels.
local function checks(root, data)
    f.configure(data, f.wire.listen())
    local file = util.join(root, "note.txt")
    local broken = util.join(root, "broken.exe")
    local folder = util.join(root, "folder")
    local photo = util.join(root, "sample-photo.png")
    assert(native.fs_write(file, "hello", true))
    assert(native.fs_write(broken, "this is not a program", true))
    assert(native.fs_mkdir(folder))
    png.write(photo, 96, 64, ("\0" .. string.char(44, 80, 210):rep(96)):rep(64))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local input = f.control(main, "Edit")
    local quoted = '"' .. file .. '" '
    assert(op(main, "clipboard").text == nil, "the private clipboard is not empty")

    -- A path offers the file itself and its name, at the pointer and from the keyboard menu key.
    op(input, "text", quoted)
    local press, letter, menu = open(input, 3)
    local items = op(menu, "items")
    assert(#items == 6 and items[1].name == "Open file" and items[2].name == "Open folder in Explorer"
        and items[3].name == "Copy file" and items[4].name == "Copy path" and items[5].name == ""
        and items[6].name == "Edit", "the file menu lists other commands")
    assert(items[1].enabled and items[2].enabled and items[3].enabled and items[4].enabled and items[6].enabled,
        "an action of the file menu is disabled")
    letter(70)
    closed()
    local clip = op(main, "clipboard")
    assert(clip.files and #clip.files == 1 and clip.files[1] == file and clip.effect == 1 and clip.text == nil,
        "the file was not copied as a file")
    press, letter = open(input, 3)
    letter(80)
    closed()
    clip = op(main, "clipboard")
    assert(clip.text == file and clip.files == nil, "the path was not copied as text")
    op(input, "highlight", 5, 5)
    press, letter = open(input, 0, true)
    letter(80)
    closed()
    assert(op(main, "clipboard").text == file and op(input, "text") == quoted, "the keyboard menu key lost the path")

    -- Opening a file that Windows cannot start reports the refusal of Windows instead of starting nothing.
    op(input, "text", '"' .. broken .. '" ')
    press, letter = open(input, 3)
    letter(79)
    local dialog = f.control(nil, "#32770")
    assert(op(dialog, "text") == "Open file", "the refusal has no title")
    local refusal = words(dialog)
    assert(refusal:find("file failed (Windows error ", 1, true), refusal)
    assert(op(dialog, "menu", 2) == 1)
    -- Report the message box as soon as it is gone.
    --@param none Uses the desktop of the test.
    --@return boolean True while no message box is open.
    f.until_ready(function() return not f.find(0, "#32770") end, "refusal closed")

    -- The editor's own commands stay in a submenu of the file menu, behind the four file actions. This station
    -- reports no window as visible, so the commands themselves stay unavailable here.
    op(input, "text", quoted)
    press, letter, menu = open(input, 3)
    for _ = 1, 5 do press(40) end
    press(39)
    -- Report the submenu as soon as it exists.
    --@param none Uses the desktop of the test.
    --@return boolean True once two menus are open.
    f.until_ready(function() return #menus() == 2 end, "edit submenu")
    local sub
    for _, window in ipairs(menus()) do if window ~= menu then sub = window end end
    assert(sub and names(sub) == "Undo|Cut|Copy|Paste|Delete|Select all", "the submenu lists other commands")
    dismiss()

    -- Plain text keeps the menu of the edit control, where the same key pastes.
    op(input, "text", "hello")
    press, letter = open(input, 2)
    letter(80)
    closed()
    assert(op(input, "text"):find(file, 1, true), "plain text lost the menu of the editor")

    -- A folder cannot be opened as a file, but it can be copied.
    op(input, "text", '"' .. folder .. '" ')
    press, letter, menu = open(input, 3)
    assert(op(menu, "items")[1].enabled == false, "open is enabled for a folder")
    letter(70)
    closed()
    clip = op(main, "clipboard")
    assert(clip.files and #clip.files == 1 and clip.files[1] == folder, "the folder was not copied as a file")

    -- A picture from the clipboard offers a single command, which puts the same pixels back. The sample needs an
    -- empty clipboard, so the folder copied before it is pasted back and the fixture clears it.
    f.wire.private_paste(input)
    op(input, "text", "")
    f.wire.paste_sample(input)
    local thumb = f.control(main, "Button", "Preview image 1")
    press, letter, menu = open(thumb)
    assert(names(menu) == "Copy", "a clipboard picture offers more than Copy")
    press(40)
    press(13)
    closed()
    clip = op(main, "clipboard")
    assert(clip.dib and clip.bitmap and clip.text == nil and clip.files == nil, "the picture was not copied")
    -- Paste with the ordinary key, so that the clipboard still holds the copy while the program reads it.
    op(input, "char", 22)
    f.control(main, "Button", "Preview image 2")
    f.click(main, "Send")
    local peer, request = f.request()
    local blocks = request.messages[#request.messages].content
    assert(#blocks == 3 and blocks[1].type == "image_url" and blocks[2].type == "image_url", "two pictures were expected")
    sample_rows(blocks[2].image_url.url)
    assert(blocks[1].image_url.url == blocks[2].image_url.url, "the copied picture lost pixels")
    f.answer(peer, f.stream("openai", "IMAGE_RECEIVED"))
    f.finished(main, "IMAGE_RECEIVED")

    -- A picture from a local file offers the actions of that file.
    assert(op(f.control(main, "Button", "Add image or file path"), "point", 1) == 1)
    local picker = f.control(nil, "#32768")
    op(picker, "key", 40)
    op(picker, "key", 13)
    f.browse("Attach image", photo)
    thumb = f.control(main, "Button", "Preview image 1")
    press, letter, menu = open(thumb)
    assert(names(menu) == "Open file|Open folder in Explorer|Copy file|Copy path", "a local picture lists other commands")
    letter(80)
    closed()
    assert(op(main, "clipboard").text == photo, "the picture lost its file path")
    press, letter = open(thumb)
    letter(70)
    closed()
    clip = op(main, "clipboard")
    assert(clip.files and #clip.files == 1 and clip.files[1] == photo, "the picture's file was not copied")

    -- Leave no draft behind, so that the program ends without a question.
    assert(op(f.control(main, "Button", "Remove image 1"), "point", 1) == 1)
    f.wait(150)
    assert(not f.find(main, "Button", "Remove image 1"))
    op(input, "text", "")
    op(main, "close")
    f.exit(0)
end

-- Run the checks and let the fixture release what the program left on the private clipboard, also after a failure.
--@param root string Disposable application copy.
--@param data string Test-only profile directory.
--@return nil No return value.
--@error Raises with the first failed check.
local function run(root, data)
    local ok, err = pcall(checks, root, data)
    f.wire.private_paste()
    assert(ok, err)
end

f.case("attachment context menu", run)
