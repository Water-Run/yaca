--[[
Author: WaterRun
Date: 2026-12-15
File: inputs.lua
Description: Verify real stepper hit areas, scroll routing and numeric error recovery in narrow property sheets without modifying a user configuration.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local config = require("yaca.config")
local op = f.op

-- Activate one half of the native up-down buddy using the control's actual bounds.
--@param spin integer Visible buddy control.
--@param up boolean True for increment.
--@return nil No return value.
--@effect Dispatches mouse movement and a single press-release through hit-tested coordinates.
--@error Rejects a clipped action on either half.
local function step(spin, up)
    local left, top, right, bottom = op(spin, "bounds")
    assert(op(spin, "point", 1, (right - left) // 2, (bottom - top) * (up and 1 or 3) // 4) == 1, "clipped spin action")
    f.wait(140)
end

-- Exercise mouse, wheel, selection, keyboard and reset paths on a single number.
--@param root string Isolated fixture program and workspace.
--@param data string Temporary portable data.
--@return nil No return value.
--@effect Changes the recent count on a generated profile and observes the native indicator and disk.
--@error Rejects missing bounds, wheel-induced edits and settings scroll that keeps advancing after release.
f.case("Numeric input and wheel routing", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local dpi = op(main, "dpi")
    op(main, "resize", 756 * dpi // 96, 490 * dpi // 96)
    op(main, "resize_end")
    local page = f.menu(main, 1206, "General")
    local count = f.control(page, "Edit", "12")
    local spin = f.control(page, "msctls_updown32")
    local date = f.control(page, "ComboBox")
    local selected = op(date, "index")
    local _, start = op(count, "bounds")
    for i = 1, 5 do op(date, "wheel", -120) end
    f.wait(200)
    local _, at = op(count, "bounds")
    assert(at < start, "closed combo did not pass the wheel to the viewport")
    f.wait(430)
    local _, after = op(count, "bounds")
    assert(after == at and op(date, "index") == selected, "unexpected input or continued movement")
    step(spin, true)
    assert(op(count, "text") == "13")
    step(spin, false)
    assert(op(count, "text") == "12")
    op(spin, "wheel", -120)
    f.wait(150)
    local _, scrolled = op(count, "bounds")
    assert(scrolled < after, "stepper did not pass the wheel to the page")
    assert(op(count, "text") == "12", "wheel changed numeric value")
    -- The upper arrow may be outside the viewport after the sixth notch.
    op(spin, "wheel", 120)
    f.wait(150)
    local _, returned = op(count, "bounds")
    assert(returned == after, "stepper wheel round trip moved the control")
    assert(op(count, "text") == "12", "wheel changed numeric value")
    for _, entry in ipairs({ { "1", false }, { "100", true } }) do
        op(count, "text", entry[1])
        f.wait(120)
        step(spin, entry[2])
        assert(op(count, "text") == entry[1])
    end
    -- Establish the last accepted value before submitting invalid text.
    --@param none Captures the isolated profile.
    --@return boolean True once the debounced upper limit is durable.
    f.until_ready(function() return config.load(data).recent_limit == 100 end, "upper limit saved")
    for _, value in ipairs({ "0", "101", "-3", "5.5", "7x", "99999999999999999999999" }) do
        op(count, "text", value)
        f.wait(370)
        f.control(page, "Static", "Choose 1 to 100 recent chats.")
        assert(config.load(data).recent_limit == 100)
    end
    local reset = f.control(page, "Button", "Reset Recent chats to 12")
    assert(op(reset, "point", 1) == 1)
    -- Wait for the valid default to replace only the bad field.
    --@param none Uses the temporary setting and the reset field.
    --@return boolean True once both the widget and durable preferences agree.
    f.until_ready(function() return op(count, "text") == "12" and config.load(data).recent_limit == 12 end, "default count")
    op(main, "close")
    f.exit(0)
end)
