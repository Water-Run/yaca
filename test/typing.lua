--[[
Author: WaterRun
Date: 2026-12-28
File: typing.lua
Description: Drive local command completion and literal messages in an isolated editor, checking that typos and local navigation never cause model traffic.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local sessions = require("yaca.sessions")
local op = f.op
local output = arg[2] and assert(require("yaca.native").fs_full_path(arg[2]))
if output then assert(require("yaca.fsx").mkdirs(output)) end

-- Exercise real keyboard dispatch with a disposable synthetic service.
--@param root string Private copy of the tested executable.
--@param data string Settings and XML directory for this case.
--@return nil No return value.
--@effect Opens local pages and sends exactly one explicitly escaped literal to the loopback peer.
--@error Rejects wrong completion, unwanted delivery, clearing a rejected draft or opening an unfiltered history.
f.case("Command choices and literal delivery", function(root, data)
    f.configure(data, f.wire.listen())
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local field = f.control(main, "Edit")
    -- Let the input controller see the latest text before each simulated key.
    --@param draft string Single-line command, fragment or ordinary text.
    --@param ... integer Virtual keys in delivery order.
    --@return string Current draft after handling the keys.
    --@effect Replaces the test editor content and dispatches keyboard messages to this child only.
    local function type_keys(draft, ...)
        op(field, "text", draft)
        f.wait(140)
        for _, key in ipairs({ ... }) do op(field, "key", key) f.wait(100) end
        return op(field, "text")
    end
    for _, typo in ipairs({ "/model-2 check", "/read_only", "/effort2 high", "/model 0", "/move 99", "/stop" }) do
        local rest = type_keys(typo, 13)
        assert(not f.wire.request(200), "local typo sent to service: " .. typo)
        assert(rest == typo, "rejected command lost: " .. typo)
    end
    assert(#sessions.list(data) == 0)
    assert(type_keys("/mark", 40, 13) == "/marked ", "explicit choice was ignored")
    assert(type_keys("/theme ", 40, 9) == "/theme light ", "theme arguments unavailable")
    assert(type_keys("/model loc", 9) == "/model 1 ", "model name missing")
    local begin, finish = op(field, "highlighted")
    assert(begin == 9 and finish == begin, "completion put the caret before the argument")
    assert(type_keys("/tab ", 9) == "/tab 1 ", "active tab not listed")
    assert(type_keys("/theme d", 27) == "/theme d", "Esc should preserve the draft")
    assert(type_keys("/theme dark", 13) == "")
    for _, command in ipairs({ "/view", "/editor" }) do
        type_keys(command, 13)
        f.control(main, nil, "View code/text")
        op(main, "menu", 1006)
        f.wait(200)
        assert(not f.wire.request(120))
    end
    type_keys("/history Report 2026", 13)
    local page = f.control(main, nil, "Open conversation")
    local query = f.control(page, "Edit")
    assert(op(query, "text") == "Report 2026")
    local first, last = op(query, "highlighted")
    print("search caret", first, last)
    assert(first == 11 and last == first, "prefilled search caret should follow the filter")
    op(main, "menu", 1006)
    f.wait(200)
    assert(not f.wire.request(200))
    type_keys("//model literal", 13)
    local peer, request = f.request()
    local messages = request.messages
    assert(f.said(messages[#messages].content) == "/model literal")
    f.answer(peer, f.stream("openai", "LITERAL_OK"))
    f.finished(main, "LITERAL_OK")
    assert(not f.wire.request(220))
    op(main, "close")
    f.exit(0)
end)

-- Locate the completion list by its public row count, never by a hard-coded handle or z-order.
--@param main integer Private application frame.
--@param count integer Unique list length in this fixture.
--@return integer Visible candidate list window.
--@error Rejects hidden controls and a list that did not finish populating.
local function candidates(main, count)
    for i = 1, 20 do
        local list = f.find(main, "ListBox", nil, i)
        if not list then break end
        if op(list, "count") == count then return list end
    end
    error("missing command suggestions")
end

-- Require pointer access over both populated welcome lists and an open chat in a narrow window.
--@param root string Disposable program and workspace.
--@param data string Synthetic installation and chat mirror.
--@return nil No return value.
--@effect Changes only fixture settings. Optionally stores isolated screenshots at both widths.
--@error Rejects unreachable menu rows or a click that fails to return a completed command to the editor.
f.case("Pointer completion over welcome and transcript", function(root, data)
    f.configure(data, f.wire.listen())
    local cfg = require("yaca.config")
    local settings = assert(cfg.load(data))
    local profiles = {}
    for i = 1, 8 do
        profiles[i] = cfg.connection(settings)
        profiles[i].model = "local-" .. i
    end
    assert(cfg.publish(settings, profiles))
    assert(cfg.change(settings, { animate = true, theme = "dark" }))
    for i = 1, 4 do f.session(data, root, "Chat " .. i) end
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local dpi = op(main, "dpi")
    for pass, size in ipairs({ { 1090, 768 }, { 712, 530 } }) do
        if pass == 2 then
            op(f.control(f.control(main, nil, "Navigation"), "ListBox"), "row", 1)
            f.expect(main, "Chat ")
        end
        op(main, "resize", size[1] * dpi // 96, size[2] * dpi // 96)
        f.wait(220)
        if pass == 2 then assert(not f.find(main, "YacaWindow", "Navigation"), "sidebar should collapse") end
        local field = f.control(main, "Edit")
        op(field, "text", "/model ")
        f.wait(400)
        local list = candidates(main, 8)
        if output then
            local w, h, pixels = f.wire.capture(main)
            require("tools.png").write(output .. "\\choices" .. pass .. ".png", w, h, pixels)
        end
        local x, y, right, bottom = op(list, "bounds")
        local step = 32 * dpi // 96
        assert(bottom - y >= step * 2)
        for _, dy in ipairs({ 4, step + step // 2, bottom - y - 5 }) do
            for _, dx in ipairs({ 4, (right - x) // 2, right - x - 30 * dpi // 96 }) do
                assert(op(list, "point", 0, dx, dy) == 1, "inaccessible completion row")
            end
        end
        assert(op(list, "point", 1, (right - x) // 2, step + step // 2) == 1)
        f.wait(180)
        print("pointer pass", pass, "choice", op(field, "text"), "focus", op(field, "focus"))
        assert(op(field, "text") == "/model 2 " and op(field, "focus") == 1, "single click did not complete")
        op(field, "text", "/model ")
        f.wait(140)
        list = candidates(main, 8)
        assert(op(list, "point", 1, 30, step // 2) == 1)
        f.wait(180)
        assert(op(field, "text") == "/model 1 " and op(field, "focus") == 1, "first row did not complete")
        op(field, "text", "")
        f.wait(120)
        if pass == 2 then
            op(main, "resize", 1090 * dpi // 96, 768 * dpi // 96)
            f.wait(240)
            local history = f.control(f.control(main, nil, "Navigation"), "ListBox")
            assert(op(history, "option", 1):find("Paused", 1, true), "wrong state before typing")
            op(field, "text", "Pending draft")
            f.wait(150)
            assert(op(history, "option", 1):find("Draft", 1, true), "draft not reflected in the sidebar")
            op(field, "text", "/effort high")
            f.wait(150)
            op(field, "key", 13)
            f.wait(650)
            assert(op(field, "text") == "" and op(history, "option", 1):find("Paused", 1, true),
                "draft state survived local submission")
        end
    end
    assert(not f.wire.request(150))
    op(main, "close")
    f.exit(0)
end)
