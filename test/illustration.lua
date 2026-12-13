--[[
Author: WaterRun
Date: 2026-12-13
File: illustration.lua
Description: Verify an actual pointer click on a guide picture without selecting the embedded object or displacing the chapter when the preview is closed.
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
    --@effect Uses the program's own bundled picture without reading the network or a user conversation.
    --@error Rejects missing navigation, stale content, a shifted viewport or a replaced selection.
    f.case("Illustration round trip " .. language, function(root, data)
        f.configure(data, nil, nil, language)
        f.start(root, root)
        local main = f.control(nil, nil, t("new") .. "  -  yaca")
        local page = f.menu(main, 1302, t("guide_title"))
        local rich = f.rich(page)
        local zoom = t("picture_smaller") .. "  (Esc)"
        f.wait(340)
        for pass = 1, 2 do
            op(rich, "highlight", 3, 8)
            op(rich, "scrollbar", 6)
            f.wait(95)
            local line = op(rich, "first_line")
            local l, top, right, bottom = op(rich, "bounds")
            assert(op(rich, "point", 1, (right - l) // 2, (bottom - top) * 4 // 5) == 1)
            f.wait(410)
            local button = assert(f.find(page, "Button", zoom), "actual image point did not open a preview")
            if pass == 1 then assert(op(button, "point", 1) == 1) else op(main, "menu", 1101) end
            f.wait(210)
            assert(not f.find(page, "Button", zoom))
            local a, b = op(rich, "highlighted")
            local after = op(rich, "first_line")
            print("preview", pass, line, after, a, b)
            assert(after == line and a == 3 and b == 8, "preview moved the reader")
        end
        assert(op(f.control(page, "Button", t("next_topic")), "point", 1) == 1)
        f.control(page, "Static", "2 / 12")
        assert(op(f.control(page, "Button", t("prev_topic")), "point", 1) == 1)
        f.control(page, "Static", "1 / 12")
        assert(op(f.control(page, "ListBox"), "focus") == 1, "first chapter lost focus")
        assert(op(f.control(page, "Button", t("guide_advanced")), "point", 1) == 1)
        f.control(page, "Static", "1 / 10")
        assert(op(f.control(page, "Button", t("next_topic")), "point", 1) == 1)
        f.control(page, "Static", "2 / 10")
        assert(op(f.control(page, "Button", t("guide_basic")), "point", 1) == 1)
        f.control(page, "Static", "1 / 12")
        assert(op(f.control(page, "Button", t("guide_advanced")), "point", 1) == 1)
        f.control(page, "Static", "2 / 10")
        op(f.control(page, "Edit"), "text", "Agent Loop")
        f.wait(200)
        assert(op(f.control(page, "ListBox"), "count") == 1)
        assert(op(rich, "text"):find("Agent Loop", 1, true))
        op(main, "close")
        f.exit(0)
    end)
end
