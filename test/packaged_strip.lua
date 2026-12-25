--[[
Author: WaterRun
Date: 2026-12-26
File: packaged_strip.lua
Description: Click through real tabs and permission controls in the shipped GUI while the mouse moves. No model is configured and all state belongs to a private copy.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local config = require("yaca.config")
local f = require("test.fixture")
local op = f.op

-- Exercise the production message pump without reaching into the application's Lua objects.
--@param root string New fixture directory with a byte-for-byte program copy.
--@param data string Empty portable profile.
--@return nil No return value.
--@effect Operates only this test's visible controls, saves an optional failed frame and exits.
--@error Fails on a lost selection, discontinuous stripe, incorrect button width or stalled fold.
f.case("Packaged strip", function(root, data)
    f.configure(data)
    assert(config.change(assert(config.load(data)), { animate = true, confirm_yolo = false }))
    -- Keep the process working directory stable if the desktop starts an input service.
    -- The workspace and portable profile are both private to this test.
    f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
    local main = f.control(nil, nil, "New chat  -  yaca")
    local labels = { "Std", "Readonly", "Yolo", "User" }
    local buttons = {}
    for i, label in ipairs(labels) do buttons[i] = f.control(main, "Button", label) end
    local long, short = op(buttons[1], "width"), op(buttons[2], "width")
    assert(long > short, "initial Std has no expansion")

    -- Deliver actual pointer messages before, during and after a click without changing the physical cursor.
    --@param control integer Fixture button window.
    --@param name string User-visible action in the log.
    --@return nil No return value.
    --@effect Posts to the private GUI and observes any early process exit.
    --@error Rejects an unreachable target, a failed post or an unexpected exit.
    local function press(control, name)
        print("CHECK", name)
        io.stdout:flush()
        assert(op(main, "pointer", 50, 132) == 1)
        assert(op(control, "point", 1) == 1, "unreachable " .. name)
        for i = 1, 25 do
            assert(op(main, "pointer", 50 + i, 132) == 1)
            assert(op(main, "pointer", 51 + i, 136) == 1)
            assert(not f.wait(14), "unexpected exit during " .. name)
        end
    end

    local about = f.menu(main, 1301, "About")
    assert(about)
    local first = f.control(main, "Button", "New chat")
    local other = f.control(main, "Button", "About")
    if op(first, "left") > op(other, "left") then first = f.control(main, "Button", "New chat", 2) end
    local close = f.control(main, "Button", "Close tab  New chat")
    press(first, "New chat")
    -- Owner-drawn children may return a blank image when printed individually across processes.
    -- Sample both parts of the selected tab from the same complete frame.
    local left, top, seam = op(first, "bounds")
    local edge, y, right = op(close, "bounds")
    assert(seam == edge and top == y, "tab and close button are misaligned")
    local x0, y0 = op(main, "bounds")
    local w, h, pixels = f.capture(main)
    local ink = string.char(25, 49, 154)
    -- Without pixels the stripe is still covered by the motion checks, which draw inside their own process.
    for x = left, w and right - 1 or left - 1 do
        local offset = 2 + (top - y0) * (3 * w + 1) + 3 * (x - x0)
        if pixels:sub(offset, offset + 2) ~= ink then
            if arg[2] then require("tools.png").write(arg[2], w, h, pixels) end
            error(("New chat stripe stopped at pixel %d of %d"):format(x - left, right - left))
        end
    end
    for _, index in ipairs({ 2, 3, 4, 1 }) do
        press(buttons[index], labels[index])
        for i, button in ipairs(buttons) do
            local width = op(button, "width")
            local expected = i == index and long or short
            assert(math.abs(width - expected) <= 1, ("%s after %s: expected %d px, got %d px")
                :format(labels[i], labels[index], expected, width))
        end
    end
    assert(op(main, "menu", 1005) == 1)
    f.exit(0)
end)
