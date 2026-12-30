--[[
Author: WaterRun
Date: 2026-12-30
File: controls.lua
Description: Operate every visible control of the settings, lists and tools of the real program: buttons, check boxes, drop-down fields, lists with their context menus and text fields. No control may raise an internal error, block the window or damage the configuration and the saved conversations.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local config = require("yaca.config")
local driver = require("yaca.test")
local f = require("test.fixture")
local i18n = require("yaca.i18n")
local sessions = require("yaca.sessions")
local util = require("yaca.util")
local op = f.op

-- Pages of ui/window.lua by command number. Updates, credits and the program information lead to a browser or the network.
local PAGES = { 1206, 1209, 1011, 1214, 1205, 1213, 1012, 1211, 1212, 1019, 1003, 1002, 1017, 1038, 1007, 1022, 1302, 1304, 1031 }

-- Captions that start Explorer, Notepad, a browser or another instance, or play sounds, in every language.
local LEFT_OUT = { "open_data", "show_folder", "viewer_system", "admin_request", "menu_data", "menu_exit", "restart", "github_link",
    "issues_link", "update_open", "update_install", "sound_preview", "restart_now" }

-- Build the set of captions that stay untouched.
--@param none Uses both languages of the program.
--@return table Captions as keys.
--@effect Changes the language of this test process and restores English.
local function left_out()
    local set = {}
    for _, language in ipairs({ "zh", "en" }) do
        i18n.language = language
        for _, key in ipairs(LEFT_OUT) do set[i18n.t(key)] = true end
    end
    return set
end
local skipped = left_out()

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

-- Dismiss everything that a control opened above the main window.
--@param main integer Main frame, which stays open.
--@param label string Page and control for a failure.
--@return integer Number of lists, dialogs and windows that were dismissed.
--@effect Cancels dialogs, side windows and pop-up lists of the test program and answers questions with No.
--@error Raises with the text of a dialog that reports an internal error, or when a window does not go away.
local function settle(main, label)
    local closed = 0
    -- Look for one more window and send it away.
    --@param none Uses the main frame.
    --@return boolean True when only the usable main frame is left.
    f.until_ready(function()
        local list = f.find(0, "#32768")
        if list then
            closed = closed + 1
            pcall(op, list, "key", 27)
            return false
        end
        local dialog = f.find(0, "#32770")
        if dialog then
            local text = words(dialog)
            assert(not text:find("%.lua:%d+:") and not text:find("stack traceback", 1, true), label .. ": " .. text)
            closed = closed + 1
            pcall(op, dialog, "menu", 2)
            pcall(op, dialog, "menu", 7)
            return false
        end
        for index = 1, 6 do
            local window = f.find(0, "YacaWindow", nil, index)
            if not window then break end
            if window ~= main then
                closed = closed + 1
                pcall(op, window, "close")
                return false
            end
        end
        return op(main, "enabled") == 1 and op(main, "sync") ~= -1
    end, label .. " left a window open")
    return closed
end

-- List the usable controls in front, named by what a person sees.
--@param main integer Main frame.
--@return table Records {id, class, name}, where name holds the class, the caption and the number among equal ones.
local function visible(main)
    local list, count = {}, {}
    for _, class in ipairs({ "Button", "ComboBox", "ListBox", "Edit" }) do
        for index = 1, 80 do
            local id = f.find(main, class, nil, index)
            if not id then break end
            local known, text = pcall(op, id, "text")
            local caption = class == "Button" and known and text or ""
            local name = class .. " " .. caption
            count[name] = (count[name] or 0) + 1
            local usable, enabled = pcall(op, id, "enabled")
            if usable and enabled == 1 and not skipped[caption] then
                list[#list + 1] = { id = id, class = class, name = name .. " #" .. count[name] }
            end
        end
    end
    return list
end

-- Use one control in every way that a person can.
--@param item table Record from visible.
--@param main integer Main frame.
--@param label string Page for a failure.
--@return nil No return value.
--@effect Clicks, chooses, types or opens the context menu, and dismisses what appears.
--@error Raises through settle for an internal error.
local function use(item, main, label)
    -- Perform one action on a control that may have been replaced by the one before.
    --@param action string Driver action.
    --@param ... any Arguments of the action.
    --@return nil No return value.
    --@effect Waits for the program and dismisses its windows.
    local function act(action, ...)
        if not op(item.id, "exists") then return end
        pcall(op, item.id, action, ...)
        f.wait(30)
        settle(main, label .. " " .. item.name .. " " .. action)
    end
    if item.class == "Button" then
        act("click")
        -- A second click takes back a check box or a switch.
        act("click")
    elseif item.class == "ComboBox" then
        local ok, count = pcall(op, item.id, "choices")
        local _, before = pcall(op, item.id, "index")
        for option = 1, ok and math.min(count, 4) or 0 do act("choose", option) end
        if ok and count > 0 and math.type(before) == "integer" and before > 0 then act("choose", before) end
    elseif item.class == "ListBox" then
        local ok, count = pcall(op, item.id, "count")
        for row = 1, ok and math.min(count, 2) or 0 do
            act("row", row)
            act("context", row)
            act("bookmark", row)
            act("bookmark", row)
        end
        if ok and count > 0 then act("double") end
    else
        local ok, before = pcall(op, item.id, "text")
        local fixed, readonly = pcall(op, item.id, "readonly")
        if not ok or not fixed or readonly ~= 0 then return end
        act("text", "7")
        act("text", "")
        act("text", before)
    end
end

-- Read the program's own log for errors that a dialog may have hidden.
--@param data string Private data folder.
--@return nil No return value.
--@error Raises with the name of the log file that holds an internal error.
local function clean(data)
    for _, entry in ipairs(native.fs_list(util.join(data, "LOG")) or {}) do
        local text = native.fs_read(util.join(data, "LOG\\" .. entry.name)) or ""
        assert(not text:find("ui_error", 1, true), "internal error recorded in " .. entry.name .. ": "
            .. (text:match("[^\r\n]*ui_error[^\r\n]*") or ""):sub(1, 400))
    end
end

-- Answer connection checks and other requests until the model is not asked any more.
--@param none Uses the loopback model.
--@return integer Number of requests.
--@effect Sends a short reply to each request.
local function serve()
    local count = 0
    while true do
        local peer = f.wire.request(80)
        if not peer then return count end
        f.answer(peer, f.stream("openai", "OK"))
        count = count + 1
    end
end

-- Walk through all pages with saved conversations and two connections present.
--@param root string Private folder that holds the program copy.
--@param data string Private data folder.
--@return nil No return value.
--@effect Changes most settings of the private copy and reads them back.
--@error Raises for an internal error, a page without controls, an unreadable configuration or a lost conversation.
f.case("Every control of the pages", function(root, data)
    local port = f.wire.listen()
    f.configure(data, port, "openai", "en", "[Agent]\r\nConfirmYolo=0\r\n[Connection.2]\r\nProtocol=openai\r\nName=spare\r\n"
        .. "Endpoint=http://127.0.0.1:" .. port .. "/v1/chat/completions\r\n")
    local kept = {}
    for index = 1, 3 do
        local item = f.session(data, root, "Kept " .. index)
        kept[#kept + 1] = item.id
    end
    f.start(root, root)
    local main = f.control()
    local total, pages = 0, 0
    for _, page in ipairs(PAGES) do
        local done, here = {}, 0
        -- Find the next control that has not been used on this page.
        --@param none Uses the main frame.
        --@return table|nil Control record.
        local function following()
            for _, item in ipairs(visible(main)) do if not done[item.name] then return item end end
        end
        op(main, "menu", page)
        f.wait(120)
        settle(main, tostring(page))
        local title = op(main, "text")
        while here < 45 do
            if op(main, "text") ~= title then
                op(main, "menu", page)
                f.wait(80)
                settle(main, tostring(page))
                title = op(main, "text")
            end
            local item = following()
            if not item then break end
            done[item.name], here = true, here + 1
            use(item, main, page .. " " .. title)
            if here % 10 == 0 then serve() end
        end
        serve()
        clean(data)
        print(page, title, here .. " controls")
        total = total + here
        if here > 0 then pages = pages + 1 end
    end
    print("controls used", total, "pages", pages)
    assert(total >= 150 and pages >= #PAGES - 2, "too few controls were found")
    settle(main, "end")
    -- Leave through the program's own command and accept its question.
    op(main, "menu", 1005)
    local ended = native.now_ms()
    while driver.wait(60) == nil do
        local dialog = f.find(0, "#32770")
        if dialog then
            assert(not words(dialog):find("%.lua:%d+:"), words(dialog))
            pcall(op, dialog, "menu", 6)
            pcall(op, dialog, "menu", 1)
        end
        assert((native.now_ms() - ended) & 0xffffffff < 20000, "the program did not end")
    end
    clean(data)
    assert(config.load(data), "configuration unreadable")
    local left = {}
    for _, item in ipairs(sessions.list(data)) do left[item.title] = sessions.load(data, item.id) end
    for index = 1, #kept do assert(left["Kept " .. index], "lost conversation " .. index) end
end)
