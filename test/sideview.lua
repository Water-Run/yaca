--[[
Author: WaterRun
Date: 2026-12-30
File: sideview.lua
Description: Exercise the independent side-question window using keyboard submission, bounded answer navigation and unsent drafts while the owner remains interactive.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local native = require("yaca.native")
local config = require("yaca.config")
local json = require("yaca.json")
local i18n = require("yaca.i18n")
local t = i18n.t
local output = arg[2] and assert(native.fs_full_path(arg[2]))
if output then assert(require("yaca.fsx").mkdirs(output)) end

-- Save an optional screenshot from a window owned by this fixture.
--@param side integer Companion with generated data only.
--@param label string Screenshot stem.
--@return nil No return value.
--@effect Writes a PNG under the requested test output directory.
local function shot(side, label)
    if not output then return end
    local w, h, pixels = f.wire.capture(side)
    require("tools.png").write(output .. "\\" .. label .. ".png", w, h, pixels)
end

-- Send pointer events to an unobstructed native control, without changing the desktop pointer.
--@param side integer Owning question window.
--@param key string Localization key.
--@return nil No return value.
--@effect Exercises hit testing and the same press and release handlers used by a mouse.
--@error Rejects disabled, clipped or covered controls.
local function press(side, key)
    local button = f.control(side, "Button", t(key))
    local x, y, right, bottom = op(button, "bounds")
    assert(op(button, "point", 0, 6, 6) == 1 and op(button, "point", 0, right - x - 7, bottom - y - 7) == 1, key)
    assert(op(button, "point", 1) == 1, key)
    f.wait(110)
end

for _, language in ipairs({ "zh", "en" }) do
    i18n.choose(language, 0)
    -- Exercise resize and failure paths with one disposable service per language and palette.
    --@param root string Staged program directory.
    --@param data string Temporary preferences and XML directory.
    --@return nil No return value.
    --@effect Opens and closes a modeless companion using a synthetic loopback service.
    --@error Rejects duplicate requests, a focus trap, mixed history or any side XML content.
    f.case("Side answer history " .. language, function(root, data)
        f.configure(data, f.wire.listen(), nil, language)
        assert(config.change(assert(config.load(data)), { theme = language == "zh" and "dark" or "light", animate = true }))
        f.start(root, root)
        local main = f.control(nil, nil, t("new") .. "  -  yaca")
        local parent = f.control(main, "Edit")
        op(parent, "text", "MAIN_DRAFT")
        f.menu(main, 1105)
        local caption = t("btw_title", "/")
        local side = f.control(nil, nil, caption)
        local draft, dpi = f.control(side, "Edit"), op(main, "dpi")
        assert(op(main, "enabled") == 1 and op(f.control(side, "Button", t("btw_ask")), "enabled") == 0)
        shot(side, language .. "-empty")
        op(side, "resize", 450 * dpi // 96, 374 * dpi // 96)
        op(side, "resize_end")
        f.wait(220)
        shot(side, language .. "-narrow")
        press(side, "btw_access")
        assert(op(draft, "text") == t("btw_access_text"))
        assert(not f.wire.request(150), "sample submitted automatically")
        assert(op(f.control(side, "Button", t("btw_ask")), "enabled") == 1, "sample left Ask disabled")
        press(side, "btw_ask")
        local first, body = f.request()
        assert(not body.tools and not json.encode(body):find("MAIN_DRAFT"))
        local tail = f.stream("openai", "  **SIDE_FINISHED**")
        f.answer(first, f.stream("openai", "# SIDE_STARTED\n\n- one\n- two\n", nil, true), 200, tail)
        f.expect(side, "SIDE_STARTED")
        f.control(side, "Static", t("btw_streaming"))
        assert(op(draft, "text") == "")
        op(draft, "text", "NEXT_DRAFT")
        op(draft, "key", 13)
        assert(not f.wire.request(185))
        shot(side, language .. "-busy")
        assert(f.wire.respond(first, tail))
        f.expect(side, "SIDE_FINISHED")
        assert(op(draft, "text") == "NEXT_DRAFT")
        press(side, "btw_ask")
        local second, query = f.request()
        assert(not query.tools and not json.encode(query):find("SIDE_STARTED"))
        f.answer(second, f.stream("openai", nil, { { "write", { path = "never.txt", content = "no" } } }))
        f.expect(side, t("btw_no_tools"))
        assert(op(f.rich(side), "first_line") == 0, "failure message scrolled past its first line")
        assert(not native.fs_stat(root .. "\\never.txt"))
        shot(side, language .. "-failed")
        press(side, "btw_reuse")
        assert(op(draft, "text") == "NEXT_DRAFT")
        assert(op(f.control(side, "Button", t("btw_ask")), "enabled") == 1, "reuse left Ask disabled")
        assert(op(f.control(side, "Button", t("btw_reuse")), "enabled") == 0)
        press(side, "btw_previous")
        f.expect(side, "SIDE_FINISHED")
        assert(op(draft, "text") == "NEXT_DRAFT")
        assert(op(draft, "focus") == 1, "first answer left keyboard focus on a disabled arrow")
        press(side, "btw_next")
        f.expect(side, t("btw_no_tools"))
        assert(op(draft, "focus") == 1, "last answer left keyboard focus on a disabled arrow")
        press(side, "btw_ask")
        local third = f.request()
        f.answer(third, f.stream("openai", "RETRY_OK"))
        f.expect(side, "RETRY_OK")
        assert(op(draft, "text") == "")
        op(draft, "key", 13)
        assert(not f.wire.request(150), "completed question submitted twice")
        op(side, "resize", 710 * dpi // 96, 549 * dpi // 96)
        op(side, "resize_end")
        f.wait(195)
        for i = 4, 10 do
            op(draft, "text", "QUESTION_" .. i)
            f.wait(45)
            press(side, "btw_ask")
            local next_peer, request = f.request()
            assert(not request.tools and not json.encode(request):find("RETRY_OK"))
            f.answer(next_peer, f.stream("openai", "## Answer " .. i .. "\n\nCheck the \096backup.log\096 file.\n\n- Verify the **folder**\n- Review the time"))
            f.expect(side, "Answer " .. i)
        end
        f.control(side, "Static", "8 / 8")
        shot(side, language .. "-answer")
        for _ = 1, 7 do press(side, "btw_previous") end
        f.expect(side, "RETRY_OK")
        assert(op(f.control(side, "Button", t("btw_previous")), "enabled") == 0)
        assert(op(draft, "focus") == 1, "keyboard focus lost at the beginning of the history")
        op(draft, "text", "SIDE_DRAFT")
        f.menu(main, 1001)
        -- The companion belongs to the chat it was opened for.
        --@param none Uses the caption of the companion.
        --@return boolean True once it is hidden.
        f.until_ready(function() return not f.find(0, "YacaWindow", caption) end, "new chat without the companion")
        f.menu(main, 1008)
        assert(f.control(nil, nil, caption) == side and op(draft, "text") == "SIDE_DRAFT")
        op(draft, "text", "")
        op(draft, "key", 27)
        f.wait(200)
        assert(not f.find(0, "YacaWindow", caption), "idle Escape did not dismiss the companion")
        assert(op(parent, "text") == "MAIN_DRAFT")
        assert(#require("yaca.sessions").list(data) == 0)
        f.menu(main, 1105)
        local reopened = f.control(nil, nil, caption)
        assert(op(f.control(reopened, "Edit"), "text") == "" and not f.find(reopened, "Static", "8 / 8"))
        local again = f.control(reopened, "Edit")
        op(again, "text", "PARTIAL")
        f.wait(95)
        op(again, "key", 13)
        local peer = f.request()
        f.answer(peer, f.stream("openai", "BEFORE_STOP", nil, true), 200, tail)
        f.expect(reopened, "BEFORE_STOP")
        assert(op(again, "point", 1) == 1)
        f.wait(75)
        assert(op(again, "focus") == 1, "draft did not retain keyboard focus")
        op(again, "key", 27)
        f.wait(180)
        assert(f.find(0, "YacaWindow", caption) == reopened, "Escape closed an active request")
        assert(not f.find(reopened, "Button", t("stop")), "Escape did not deliver a cancel action")
        f.control(reopened, "Static", t("stopped"))
        pcall(f.wire.respond, peer, tail, false)
        f.wait(130)
        assert(not f.expect(reopened, "BEFORE_STOP"):find("SIDE_FINISHED"))
        op(reopened, "close")
        op(parent, "text", "")
        f.wait(200)
        op(main, "close")
        f.exit(0)
    end)
end
