--[[
Author: WaterRun
Date: 2026-12-21
File: illustration.lua
Description: Check guide pictures, retained selections, wheel boundaries and persisted manual or automatic navigation in both languages.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local i18n = require("yaca.i18n")
local t, op = i18n.t, f.op

for _, language in ipairs({ "zh", "en" }) do
    i18n.choose(language, 0)
    -- Test both the explicit return command and Escape on a packaged guide.
    --@param root string Fresh executable directory.
    --@param data string Generated preferences.
    --@return nil No return value.
    --@effect Opens the embedded illustration and manual chapter without reading user data or the network.
    --@error Rejects missing navigation, stale content, a shifted viewport or a replaced selection.
    f.case("Illustration round trip " .. language, function(root, data)
        f.configure(data, nil, nil, language)
        f.start(root, root)
        local main = f.control(nil, nil, t("new") .. "  -  yaca")
        local page = f.menu(main, 1302, t("guide_title"))
        local rich = f.rich(page)
        local automatic = f.control(page, "Button", t("guide_auto_turn"))
        local shortcuts = f.control(page, "Button", t("shortcuts"))
        local _, top, right = op(automatic, "bounds")
        local left, link_top = op(shortcuts, "bounds")
        assert(op(automatic, "checked") == 1 and right < left and math.abs(top - link_top) < 12)
        local zoom = t("picture_smaller") .. "  (Esc)"
        f.wait(340)
        local initial = f.control(page, "ListBox")
        assert(op(initial, "selection") == 2 and op(initial, "viewport") == 0,
            "the introduction and the first heading must both be visible")
        for pass = 1, 2 do
            op(rich, "highlight", 3, 8)
            -- The English introduction wraps past the first screen. The figure is the last
            -- illustration above the caption and two short paragraphs in both languages.
            op(rich, "scrollbar", 7)
            f.wait(180)
            local line = op(rich, "first_line")
            assert(line > 0, "the guide did not scroll to the illustration")
            local l, top, right, bottom = op(rich, "bounds")
            assert(op(rich, "point", 1, (right - l) // 2, (bottom - top) // 2) == 1)
            f.wait(410)
            local button = assert(f.find(page, "Button", zoom), "actual image point did not open a preview")
            assert(op(automatic, "visible") == 0 and op(shortcuts, "visible") == 0)
            if pass == 1 then assert(op(button, "point", 1) == 1) else op(main, "menu", 1101) end
            f.wait(210)
            assert(not f.find(page, "Button", zoom))
            assert(op(automatic, "visible") == 1 and op(automatic, "checked") == 1)
            local a, b = op(rich, "highlighted")
            local after = op(rich, "first_line")
            print("preview", pass, line, after, a, b)
            assert(after == line and a == 3 and b == 8, "preview moved the reader")
        end
        assert(op(f.control(page, "Button", t("next_topic")), "point", 1) == 1)
        local topics = f.control(page, "ListBox")
        local total = op(topics, "count") - 2
        assert(total == f.guide_topics(language) and op(topics, "option", 1) == t("guide_basic"))
        f.control(page, "Static", "2 / " .. total)
        assert(op(f.control(page, "Button", t("prev_topic")), "point", 1) == 1)
        f.control(page, "Static", "1 / " .. total)
        assert(op(f.control(page, "ListBox"), "focus") == 1, "first chapter lost focus")
        local boundary
        for i = 2, total + 2 do
            if op(topics, "option", i) == t("guide_advanced") then boundary = i break end
        end
        assert(boundary == 15 and not f.find(page, "Button", t("guide_advanced")))
        op(topics, "row", 12)
        f.control(page, "Static", "11 / " .. total)
        f.expect(page, "Sysnative")
        op(topics, "row", boundary - 1)
        f.control(page, "Static", (boundary - 2) .. " / " .. total)
        op(rich, "scrollbar", 7)
        f.wait(100)
        op(rich, "wheel", -120)
        f.control(page, "Static", (boundary - 1) .. " / " .. total)
        assert(op(topics, "selection") == boundary + 1)
        assert(op(automatic, "point", 1) == 1)
        f.wait(500)
        assert(op(automatic, "checked") == 0)
        for _, edge in ipairs({ { 6, 120 }, { 7, -120 } }) do
            op(rich, "scrollbar", edge[1])
            f.wait(120)
            for _ = 1, 4 do op(rich, "wheel", edge[2]) end
            f.wait(190)
            assert(op(topics, "selection") == boundary + 1, "disabled wheel crossed a topic")
        end
        f.click(page, t("prev_topic"))
        f.control(page, "Static", (boundary - 2) .. " / " .. total)
        f.click(page, t("next_topic"))
        f.control(page, "Static", (boundary - 1) .. " / " .. total)
        f.close(main, page)
        page = f.menu(main, 1302, t("guide_title"))
        automatic = f.control(page, "Button", t("guide_auto_turn"))
        assert(op(automatic, "checked") == 0, "reopening reset the preference")
        rich, topics = f.rich(page), f.control(page, "ListBox")
        op(topics, "row", 6)
        f.control(page, "Static", "5 / " .. total)
        op(rich, "scrollbar", 6)
        op(rich, "wheel", -120)
        assert(op(rich, "first_line") > 0, "ordinary wheel scrolling was disabled")
        op(rich, "scrollbar", 7)
        f.wait(140)
        local before = op(rich, "first_line")
        f.click(page, t("guide_auto_turn"))
        assert(op(rich, "first_line") == before, "toggle moved the document")
        for _ = 1, 8 do op(rich, "wheel", -15) end
        f.control(page, "Static", "6 / " .. total)
        f.wait(550)
        op(rich, "scrollbar", 6)
        op(rich, "wheel", 120)
        f.control(page, "Static", "5 / " .. total)
        op(f.control(page, "Edit"), "text", "Agent Loop")
        f.wait(200)
        assert(op(topics, "count") >= 2)
        assert(op(rich, "text"):lower():find("agent loop", 1, true))
        op(f.control(page, "Edit"), "text", t("repair_kept"))
        f.wait(220)
        assert(op(topics, "count") == 2)
        assert(op(rich, "text"):find(t("repair_kept"), 1, true))
        f.click(page, t("guide_auto_turn"))
        assert(op(automatic, "checked") == 0)
        op(main, "close")
        f.exit(0)
        f.wire.finish()
        f.start(root, root)
        main = f.control(nil, nil, t("new") .. "  -  yaca")
        page = f.menu(main, 1302, t("guide_title"))
        assert(op(f.control(page, "Button", t("guide_auto_turn")), "checked") == 0, "restart reset the preference")
        f.click(page, t("shortcuts"))
        local keys = f.control(main, "YacaWindow", t("shortcuts"))
        assert(not f.find(keys, "Button", t("guide_auto_turn")), "guide checkbox leaked into shortcuts")
        op(main, "close")
        f.exit(0)
    end)
end
