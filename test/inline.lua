--[[
Author: WaterRun
Date: 2026-12-22
File: inline.lua
Description: Test a conversation-owned permission request under resize, tab switching, keyboard entry and inspection. Sample the actual painted countdown pixels in a private application instance.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local config = require("yaca.config")
local native = require("yaca.native")
local i18n = require("yaca.i18n")
local t = i18n.t
local output = arg[2] and assert(native.fs_full_path(arg[2]))
if output then assert(require("yaca.fsx").mkdirs(output)) end

-- Save optional images of the synthetic fixture for visual inspection.
--@param window integer Fixture-owned frame or detail window.
--@param name string Language and test state.
--@return nil No return value.
--@effect Writes a PNG only to a directory named by the test invocation.
local function shot(window, name)
    if not output then return end
    local w, h, pixels = f.wire.capture(window)
    require("tools.png").write(output .. "\\" .. name .. ".png", w, h, pixels)
end

-- Count pixels matching the painted foreground of the review line, away from the outline.
--@param panel integer Native child page of the active chat.
--@return integer Number of active meter pixels across the second scanline.
--@return integer Physical strip width.
local function meter(panel)
    local w, _, pixels = f.wire.capture(panel)
    local row, active = 3 * w + 3, 0
    local ink = pixels:sub(row + 12, row + 14)
    for x = 1, w - 2 do
        local start = row + x * 3
        if pixels:sub(start, start + 2) == ink then active = active + 1 end
    end
    return active, w
end

-- Test each edge and center against every ancestor and sibling before pressing the button.
--@param panel integer Visible native permission strip.
--@param command string Localized button name.
--@return integer Button handle whose tested points remain visible.
--@error Rejects clipping, disabled decisions or a command painted over other controls.
local function reachable(panel, command)
    local button = f.control(panel, "Button", t(command))
    local x, y, right, bottom = op(button, "bounds")
    for _, dx in ipairs({ 5, (right - x) // 2, right - x - 6 }) do
        for _, dy in ipairs({ 5, (bottom - y) // 2, bottom - y - 6 }) do
            assert(op(button, "point", 0, dx, dy) == 1, "unreachable " .. command)
        end
    end
    return button
end

for _, language in ipairs({ "en", "zh" }) do
    i18n.choose(language, 0)
    -- Check the whole request lifecycle without granting a single write or accepting a stale response.
    --@param root string Generated working folder.
    --@param data string Portable test preferences and conversation files.
    --@return nil No return value.
    --@effect Uses an ephemeral loopback service. The proposed file must never be created.
    --@error Raises for a bad time limit, blank progress line, hidden controls, extra windows or executed writes.
    f.case("Inline decision geometry " .. language, function(root, data)
        f.configure(data, f.wire.listen(), nil, language)
        assert(config.change(assert(config.load(data)), { animate = true, theme = language == "zh" and "dark" or "light" }))
        -- Keep the workspace private without giving its directory to a long-lived input service.
        f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
        local main = f.control(nil, nil, t("new") .. "  -  yaca")
        local dpi = op(main, "dpi")
        local page = f.menu(main, 1011, t("permission_modes"))
        local field = f.control(page, "Edit", "36")
        -- Observe a real persisted change instead of guessing the write latency on an older host.
        --@param wanted integer Expected value after the edit debounce.
        --@return nil No return value.
        --@error Rejects a missing or stalled write and reports the exact elapsed time.
        local function persisted(wanted)
            local start = native.now_ms()
            repeat
                f.wait(85)
                local current = config.load(data)
                if current and current.review_seconds == wanted then break end
            until ((native.now_ms() - start) & 0xffffffff) > 3000
            local ms = (native.now_ms() - start) & 0xffffffff
            assert(config.load(data).review_seconds == wanted, "review value " .. wanted .. " missing after " .. ms .. " ms")
            print("review setting", wanted, "elapsed ms", ms)
        end
        for _, value in ipairs({ "", "2", "121", "15.2" }) do
            op(field, "text", value)
            f.control(page, "Static", t("review_invalid"))
            f.wait(275)
            assert(config.load(data).review_seconds == 36)
        end
        op(field, "text", "120")
        persisted(120)
        f.click(page, t("reset_value", t("review_seconds"), 36))
        persisted(36)
        op(field, "text", "12")
        persisted(12)
        shot(main, language .. "-setting")
        f.close(main, page)
        local editor = f.control(main, "Edit")
        op(editor, "text", "Inspect one write")
        f.click(main, t("send"))
        local peer = f.request()
        local file = "inline-test.txt"
        local args = { path = file, content = ("one line\n"):rep(180) .. "END OF PROPOSAL" }
        f.answer(peer, f.stream("openai", nil, { { "write", args, "test" } }))
        local review = f.request()
        local delayed = f.stream("openai", "ALLOW")
        f.answer(review, "", 200, delayed)
        local panel = f.control(main, nil, t("approval_title"))
        assert(not f.find(0, "YacaWindow", nil, 2) and op(main, "enabled") == 1)
        f.wait(190)
        local rendered, early, width = pcall(meter, panel)
        if not rendered then
            local system = native.sys_info()
            assert(system.server and system.major == 6 and system.minor == 0 and
                tostring(early):find("window capture failed", 1, true), early)
            assert(not pcall(f.wire.capture, main), "unexpected blank approval on a drawable desktop")
            print("SKIP cross-process pixels on disconnected Server 2008. Verify review line pixels in --selftest-ui.")
            f.control(panel, "Static", t("review_checking", 11))
            f.control(panel, "Static", t("review_checking", 10))
        else
            f.wait(1150)
            local later = meter(panel)
            print("meter pixels", width, early, later)
            assert(early > width * 0.7 and later < early - width / 20 and later > width / 2)
        end
        for i, size in ipairs({ { 1080, 728 }, { 660, 480 }, { 520, 410 }, { 896, 622 } }) do
            op(main, "resize", size[1] * dpi // 96, size[2] * dpi // 96)
            op(main, "resize_end")
            f.wait(190)
            for _, key in ipairs({ "approval_detail", "deny", "allow" }) do reachable(panel, key) end
            local _, _, _, edge = op(panel, "bounds")
            local _, input_y = op(editor, "bounds")
            assert(edge <= input_y, "approval covers editor")
            shot(main, language .. "-strip" .. i)
        end
        local switch_tick = native.now_ms()
        assert(op(main, "menu", 1001) == 1)
        -- Verify the destination independently of the approval, even when a busy desktop delays the menu command.
        --@param none Observes only the main caption and editor identity of this private instance.
        --@return boolean True once the new document owns a different visible editor.
        --@effect Samples each dispatch without dismissing or modifying the original request.
        f.until_ready(function()
            local active = f.find(main, "Edit")
            return active ~= nil and active ~= editor and op(main, "text") == t("new") .. "  -  yaca"
        end, "new chat activation while reviewing")
        print("switched editors ms", (native.now_ms() - switch_tick) & 0xffffffff)
        assert(op(panel, "exists"), "approval was discarded when leaving its owner")
        assert(not f.find(main, "YacaWindow", t("approval_title")), "request followed a different chat")
        f.menu(main, 1008)
        assert(f.control(main, nil, t("approval_title")) == panel)
        assert(f.control(main, "Edit") == editor, "approval returned to a different editor")
        assert(op(reachable(panel, "approval_detail"), "point", 1) == 1)
        local more = f.control(nil, nil, t("approval_title_full"))
        f.expect(more, "END OF PROPOSAL")
        shot(more, language .. "-details")
        pcall(f.wire.respond, review, delayed, false)
        op(more, "close")
        f.control(panel, "Static", t("review_taken"))
        f.wait(150)
        assert(not native.fs_stat(root .. "\\" .. file))
        assert(op(reachable(panel, "deny"), "point", 1) == 1)
        local tail, answer = f.request()
        assert(answer.messages[#answer.messages].content:find("denied", 1, true))
        f.answer(tail, f.stream("openai", "COMPLETED_LOCAL_TEST"))
        f.finished(main, "COMPLETED_LOCAL_TEST")
        assert(not native.fs_stat(root .. "\\" .. file) and not f.find(main, "YacaWindow", t("approval_title")))
        op(main, "close")
        f.exit(0)
    end)
end
