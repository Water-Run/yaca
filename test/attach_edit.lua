--[[
Author: WaterRun
Date: 2027-01-02
File: attach_edit.lua
Description: Right-click a file path in the composer of the real program on an ordinary desktop and run the editor's own commands from the submenu of the file menu. No clipboard content is read or written.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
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

-- Right-click a path, open the submenu of the editor's commands and return the menu that lists them.
--@param input integer Composer of the private program.
--@return function Sends one character code to the submenu.
--@return integer Window of the submenu.
--@effect Leaves the submenu open in front of the file menu.
local function editor_menu(input)
    local press, letter, menu = open(input, 3)
    for _ = 1, 5 do press(40) end
    press(39)
    -- Report the submenu as soon as it exists.
    --@param none Uses the desktop of the test.
    --@return boolean True once two menus are open.
    f.until_ready(function() return #menus() == 2 end, "edit submenu")
    for _, window in ipairs(menus()) do
        if window ~= menu then return letter, window end
    end
    error("the submenu of the editor's commands did not open")
end

-- The editor's commands of the file menu follow the selection of the composer and act on it.
--@param root string Disposable application copy.
--@param data string Test-only profile directory.
--@return nil No return value.
--@effect Starts the program on a private desktop of the logged-on session and closes it without a draft.
--@error Rejects a submenu that lists other commands, offers an unavailable command or leaves the text unchanged.
f.case("editor commands of the file menu", function(root, data)
    f.configure(data)
    local file = util.join(root, "note.txt")
    assert(native.fs_write(file, "hello", true))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local input = f.control(main, "Edit")
    local quoted = '"' .. file .. '" '
    op(input, "text", quoted)
    op(input, "highlight", 0, 5)
    f.wait(200)

    -- A selection of the first characters enables cut, copy and delete, while nothing can be undone yet.
    local letter, sub = editor_menu(input)
    local items = op(sub, "items")
    assert(names(sub) == "Undo|Cut|Copy|Paste|Delete|Select all", "the submenu lists other commands")
    assert(not items[1].enabled and items[2].enabled and items[3].enabled and items[5].enabled and items[6].enabled,
        "the commands do not follow the selection")
    letter(65)
    closed()
    local first, last = op(input, "highlighted")
    assert(first == 0 and last == op(input, "length"), "select all did not reach the submenu")

    -- The whole text is selected now, so delete empties the composer.
    letter, sub = editor_menu(input)
    assert(op(sub, "items")[6].enabled, "select all is unavailable with a selection")
    letter(68)
    closed()
    assert(op(input, "text") == "", "delete did not reach the submenu")

    op(main, "close")
    f.exit(0)
end)
