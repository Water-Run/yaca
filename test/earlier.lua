--[[
Author: WaterRun
Date: 2026-12-30
File: earlier.lua
Description: Verify that earlier messages inserted above a shown conversation give the same document as one complete layout, keep the reader's place and leave a running reply intact. Also measure the facts beside the chat title and the memory kept by text calls. Uses hidden controls and synthetic messages only.
]]

local test, equal = ...
local native = require("yaca.native")
local util = require("yaca.util")
local kit = require("yaca.ui.kit")
local pages = require("yaca.ui.scrollback")
local timeline = require("yaca.ui.timeline")
local window = require("yaca.ui.window")
local MORE = "▲  " .. require("yaca.i18n").t("load_more") .. "\n"

-- Build a chat view on a window that is never shown.
--@param session table Conversation bound to the view.
--@return table View with a transcript, message actions and a fixed size.
--@effect Creates native controls owned by view.window.
local function mount(session)
    local owner = kit.create("window")
    local view = { window = owner, page = owner, session = session }
    window.mount_transcript(view)
    timeline.mount(view)
    native.ui_move(view.transcript, 0, 0, 640, 420)
    return view
end

-- Create a long conversation that contains every kind of content with its own position records.
--@param turns integer Number of questions.
--@return table Chronological messages.
local function sample(turns)
    local messages = {}
    for i = 1, turns do
        messages[#messages + 1] = { role = "user", content = "Question " .. i .. " 问题😀", at = 1700000000 + i }
        messages[#messages + 1] = { role = "assistant", content = i % 3 == 0 and "Looking." or "", at = 1700000001 + i,
            tool_calls = { { id = "c" .. i, name = "exec", arguments = '{"command":"ver ' .. i .. '"}' } } }
        messages[#messages + 1] = { role = "tool", tool_call_id = "c" .. i, name = "exec", content = "line " .. i, elapsed = 12 }
        messages[#messages + 1] = { role = "assistant", at = 1700000002 + i, content = "Answer " .. i .. " with **bold** text.\n\n"
            .. (i % 2 == 0 and "```lua\nprint(" .. i .. ")\n```\n" or "| A | B |\n|---|---|\n| " .. i .. " | x |\n") .. ("Row of text. "):rep(40) }
    end
    return messages
end

-- Read a document with plain line ends.
--@param view table Chat view.
--@return string Complete visible text.
local function text(view)
    return (util.lf(native.ui_text(view.transcript)))
end

-- Compare positions and records that buttons and later layout rely on.
--@param one table View filled in batches.
--@param two table View filled at once.
--@return nil No return value.
--@error Raises at the first difference.
local function same(one, two)
    equal(text(one), text(two))
    equal(native.ui_rich_length(one.transcript), native.ui_rich_length(two.transcript))
    equal(#one.speakers, #two.speakers)
    for i, item in ipairs(two.speakers) do equal(one.speakers[i].content, item.content) end
    equal(#one.codes, #two.codes)
    for i, block in ipairs(two.codes) do
        equal(one.codes[i].text, block.text)
        equal(one.codes[i].first, block.first)
    end
    equal(one.pending_newlines, two.pending_newlines)
    equal(one.last_role, two.last_role)
end

-- Reach the first message in batches and compare every record with one complete layout.
--@param none Uses synthetic messages.
--@return nil No return value.
--@effect Creates and destroys two hidden documents.
--@error Raises for missing, repeated or misplaced content.
test("earlier messages join above the shown ones", function()
    native.ui_init()
    local messages = sample(130)
    local view, whole = mount({ messages = messages }), mount({ messages = messages })
    window.render_conversation(whole, messages, 1)
    window.render_conversation(view, messages)
    assert(view.shown_first > 1 and text(view):sub(1, #MORE) == MORE, text(view):sub(1, 60))
    assert(not text(view):find("Question 1 ", 1, true))
    local loads = 0
    while view.shown_first > 1 do
        local before, first = text(view), view.shown_first
        window.load_earlier(view)
        loads = loads + 1
        assert(view.shown_first < first, "no progress")
        equal(text(view):sub(-(#before - #MORE)), before:sub(#MORE + 1))
        equal(text(view):sub(1, #MORE) == MORE, view.shown_first > 1)
    end
    assert(loads >= 1)
    same(view, whole)
    -- Nothing is left to load, so another request changes nothing.
    window.load_earlier(view)
    same(view, whole)
    -- A palette or font change lays the retained runs out again. Shifted records must reproduce the text.
    window.refresh_blocks(view)
    same(view, whole)
    native.ui_destroy(view.window)
    native.ui_destroy(whole.window)
end)

-- A conversation opened in a new tab is written before the tab is shown. In a control a few pixels wide each character
-- took a line of its own, which made a slow computer wait seconds for one long chat.
--@param none Uses synthetic messages and a frame that is never shown.
--@return nil No return value.
--@effect Creates and destroys one frame with two pages.
--@error Raises when the hidden page is not as large as the page in front.
test("a hidden page has its size before the first text", function()
    native.ui_init()
    local tabs = require("yaca.ui.tabs")
    local frame = kit.create("window")
    -- Stand in for the application callbacks, which this test does not reach.
    --@param none Ignores its arguments.
    --@return nil No return value.
    local function idle() end
    local deck = tabs.create(frame, { enter = idle, leave = idle, close = idle, empty = idle, menu = idle },
        { toggle = 9001, new = 9002, more = 9003, previous = 9004, next = 9005, admin = 9006, settings_toggle = 9007 })
    native.ui_move(frame, 0, 0, 1000, 700)
    local first = tabs.add(deck, "chat", "First", "home")
    tabs.select(first)
    local tab = tabs.add(deck, "chat", "Second", "home")
    assert(native.ui_size(tab.page) < 320)
    tabs.fit(tab)
    local width, height = native.ui_size(first.page)
    equal(table.pack(native.ui_size(tab.page))[1], width)
    equal(table.pack(native.ui_size(tab.page))[2], height)
    assert(width > 600 and height > 300)
    native.ui_destroy(frame)
end)

-- Load earlier messages while a reply is streaming, a disclosure is open and a tool line is pending.
--@param none Uses synthetic messages.
--@return nil No return value.
--@effect Creates and destroys one hidden document.
--@error Raises when the running reply is lost, doubled or written to the wrong place.
test("earlier messages load during a running reply", function()
    native.ui_init()
    local messages = sample(130)
    local view = mount({ messages = messages })
    window.render_conversation(view, messages)
    window.stream_delta(view, "reasoning", "private thought")
    window.stream_delta(view, "text", "Partial **reply")
    window.flush_stream(view)
    local before = text(view)
    window.load_earlier(view)
    equal(text(view):sub(-(#before - #MORE)), before:sub(#MORE + 1))
    window.stream_delta(view, "text", " ends**.")
    window.end_reply(view, "Partial **reply ends**.")
    assert(text(view):find("Partial reply ends.", 1, true) and not text(view):find("**reply", 1, true))
    local call = { id = "z", name = "exec", arguments = '{"command":"hostname"}' }
    window.tool_line(view, call, "running")
    window.load_earlier(view)
    window.tool_result(view, call, "PENDING_RESULT", false)
    local _, copies = text(view):gsub("hostname", "")
    equal(copies, 1)
    assert(text(view):find("PENDING_RESULT", 1, true))
    native.ui_destroy(view.window)
end)

-- The step line of a change to many files names the files and says that every occurrence is replaced.
--@param none Uses synthetic calls.
--@return nil No return value.
--@effect Creates and destroys one hidden document.
--@error Raises when the folder, the wildcard or the mark for all occurrences is missing.
test("a step line names a change to many files", function()
    native.ui_init()
    local all = require("yaca.i18n").t("step_all")
    local view = mount({ messages = {} })
    for arguments, wanted in pairs({
        ['{"path":".","glob":"*.ini","old":"a","new":"b"}'] = "   *.ini  ·  " .. all,
        ['{"path":"conf","glob":"*.ini","old":"a","new":"b"}'] = "   conf\\*.ini  ·  " .. all,
        ['{"path":"a.ini","old":"a","new":"b","all":true}'] = "   a.ini  ·  " .. all,
        ['{"path":"a.ini","changes":[{"old":"a","new":"b"},{"old":"c","new":"d"}]}'] = "   a.ini  ·  " .. require("yaca.i18n").t("step_changes", 2),
    }) do
        window.tool_line(view, { id = "z", name = "edit", arguments = arguments }, "running")
        assert(text(view):find(wanted, 1, true), text(view))
        window.tool_result(view, { id = "z", name = "edit", arguments = arguments }, "Edited.", false)
    end
    -- A step that ended with the program is explained in the language of the interface.
    local i18n = require("yaca.i18n")
    local language = i18n.language
    for code, wanted in pairs({ zh = "保存结果之前程序已经结束", en = "The program ended before the result was saved" }) do
        i18n.choose(code, 0)
        local call = { id = code, name = "write", arguments = '{"path":"a.ini","content":"x"}' }
        window.tool_line(view, call, "running")
        window.tool_result(view, call, require("yaca.agent.history").INTERRUPTED, true)
        assert(text(view):find(wanted, 1, true) and not text(view):find("Interrupted before a result", 1, true), text(view))
    end
    i18n.choose(language, 0)
    native.ui_destroy(view.window)
end)

-- Keep the visible line where it is, and return to one batch only when nobody reads older text.
--@param none Uses synthetic messages.
--@return nil No return value.
--@effect Creates and destroys one hidden document.
--@error Raises when the reader is moved or a followed view keeps growing.
test("reading position survives earlier messages", function()
    native.ui_init()
    local messages = sample(130)
    local view = mount({ messages = messages })
    window.render_conversation(view, messages)
    native.ui_rich_top(view.transcript)
    local before = native.ui_reading(view.transcript)
    local lines = select(2, text(view):gsub("\n", "\n"))
    window.load_earlier(view)
    local after = native.ui_reading(view.transcript)
    assert(after > before and select(2, text(view):gsub("\n", "\n")) > lines, "the view stayed at the new top")
    -- The second line of the old document must still be the first readable one.
    view.detached = true
    local length, first = native.ui_rich_length(view.transcript), view.shown_first
    pages.sync(view, window.render_conversation, true)
    equal(native.ui_rich_length(view.transcript), length)
    equal(view.shown_first, first)
    native.ui_destroy(view.window)
end)

-- Give the facts beside the title enough room at every width, in both languages and with both clocks.
--@param none Uses a synthetic conversation with wide values.
--@return nil No return value.
--@effect Creates and destroys hidden chat pages, then restores the language and clock preference.
--@error Raises when a caption or value is cut, two columns overlap or the title loses its room.
test("chat header facts fit their columns", function()
    native.ui_init()
    local i18n = require("yaca.i18n")
    local language, clock = i18n.language, timeline.prefs.clock12
    local messages = sample(3)
    local session = { id = "", title = "Disk report", workspace = "C:\\Work", messages = messages, created = 1700000000,
        updated = 1700000000 + 99 * 86400, finished = 1700000000 + 99 * 86400, elapsed = 3599000, compactions = 12,
        last_input = 128000, usage = { input = 1234567, output = 45678 }, generation = 1 }
    messages[#messages].at = session.finished
    -- Ignore requests from controls that are never used.
    --@param none Accepts any handler arguments.
    --@return nil No return value.
    local function nothing() end
    local handlers = {}
    for _, name in ipairs({ "menu", "draft", "model", "effort", "submit" }) do handlers[name] = nothing end
    for _, case in ipairs({ { "en", false }, { "zh", false }, { "en", true }, { "zh", true }, { "zh", false, 86399000 }, { "en", true, 86399000 } }) do
        i18n.choose(case[1], 0)
        timeline.prefs.clock12 = case[2]
        session.elapsed = case[3] or 3599000
        local owner = kit.create("window")
        local page = kit.create("page", owner, { text = "" })
        local view = window.create({ root = owner, page = page }, handlers)
        view.welcome, view.context_window = false, 128000
        view.session = session
        local most = 0
        for _, width in ipairs({ 520, 700, 860, 1000, 1400 }) do
            kit.place(page, 0, 0, width, 600)
            window.layout(view)
            window.layout(view)
            assert(view.fact_columns >= most, "a wider window shows fewer facts")
            most = view.fact_columns
            for i = 1, most * 2 do
                for _, id in ipairs({ view.facts[i].key, view.facts[i].value }) do
                    local need, have = kit.px(native.ui_measure(id, native.ui_text(id))), (native.ui_size(id))
                    assert(need <= have, ("%s %d: %q needs %d of %d"):format(case[1], width, native.ui_text(id), need, have))
                end
            end
            assert((native.ui_size(view.title)) >= kit.px(120), "the title lost its room")
        end
        equal(most, 5)
        native.ui_destroy(owner)
    end
    i18n.choose(language, 0)
    timeline.prefs.clock12 = clock
end)

-- Read the memory this test host has committed.
--@param none Identifies the host by its executable, which no other running program shares. Windows names a program on a
-- network drive by its share, so the part below the drive counts.
--@return integer Committed bytes of the host, or of the largest copy when several are running.
--@effect Collects unreachable Lua values first.
--@error Raises when Windows reports no memory counters for the host.
local function committed()
    local path, most = assert(native.fs_exe_path()):lower():sub(3), nil
    collectgarbage()
    collectgarbage()
    for _, process in ipairs(assert(native.script_processes())) do
        if process.path and process.path:lower():sub(-#path) == path then most = math.max(most or 0, process.private or 0) end
    end
    return assert(most, "no memory counters for the test host")
end

-- Pass long captions through every call that converts text and watch the committed memory.
-- The chat header measures more than twenty captions whenever it is laid out.
--@param none Uses hidden controls and synthetic text.
--@return nil No return value.
--@effect Creates and destroys one hidden window with a few controls.
--@error Raises when a call keeps the text it converted.
test("interface text calls release what they convert", function()
    native.ui_init()
    local owner = kit.create("window")
    local label, edit = kit.create("label", owner, { text = "" }), kit.create("edit", owner, { text = "" })
    local combo, button = kit.create("combo", owner), kit.create("button", owner, { text = "" })
    local form = kit.create("form", kit.create("page", owner, { text = "" }), { text = "" })
    local long = { ("a"):rep(4095), ("b"):rep(4095) }
    -- Measure one caption.
    --@param text string Caption.
    --@return nil No return value.
    local function measure(text) native.ui_measure(label, text) end
    -- Replace a label and read it back.
    --@param text string Caption.
    --@return nil No return value.
    local function caption(text)
        native.ui_text(label, text)
        native.ui_text(label)
    end
    -- Replace an edit's contents.
    --@param text string Contents.
    --@return nil No return value.
    local function field(text) native.ui_text(edit, text) end
    -- Fill a drop-down list with one row.
    --@param text string Row.
    --@return nil No return value.
    local function rows(text) native.ui_items(combo, { text }) end
    -- Replace a hint.
    --@param text string Hint.
    --@return nil No return value.
    local function hint(text) native.ui_tip(button, text) end
    -- Rename a property group.
    --@param text string Group title.
    --@return nil No return value.
    local function group(text) native.ui_group(form, 1, text, 0, 0, 10, 10) end
    local calls = { measure = measure, caption = caption, field = field, rows = rows, hint = hint, group = group }
    for name, call in pairs(calls) do
        for i = 1, 40 do call(long[i % 2 + 1]) end
        local before = committed()
        for i = 1, 2000 do call(long[i % 2 + 1]) end
        local grown = committed() - before
        assert(grown < 4 * 1048576, ("%s kept %d KB after 2000 calls"):format(name, grown // 1024))
    end
    native.ui_destroy(owner)
end)
