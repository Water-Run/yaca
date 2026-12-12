--[[
Author: WaterRun
Date: 2026-12-13
File: drawing.lua
Description: Repeat reversible resize, document switching and streaming scroll interactions in a private GUI. Measure application CPU and GDI handles without a display-speed pass threshold.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local f = require("test.fixture")
local op = f.op

-- Settle the queue before reading counters so that pending paints belong to this sample.
--@param main integer Private root handle.
--@param name string Name of the visible document.
--@param dpi integer Windows DPI of the private fixture.
--@return nil No return value.
--@effect Moves the private window through the same sequence three times, then prints the median measurement.
--@error Raises if the program becomes unresponsive or leaks handles on every pass.
local function resize(main, name, dpi)
    local times, cpu, handles = {}, {}, {}
    local edge = f.control(main, "Button", "Settings")
    for pass = 1, 4 do
        f.wait(120)
        local tick, before = native.now_ms(), op(main, "cpu")
        for i = 1, 48 do
            local n = math.abs(i % 24 - 12)
            assert(op(main, "resize", (822 + n * 19) * dpi // 96, (542 + n * 12) * dpi // 96) ~= 0)
        end
        op(main, "resize_end")
        -- Ensure queued layout and painting caught up with the true last client size.
        --@param none Captures the main frame and rightmost action.
        --@return boolean True when the action reaches the window's right edge.
        f.until_ready(function()
            local _, _, client = op(main, "client")
            local _, _, right = op(edge, "bounds")
            return math.abs(client - right) <= math.max(2, dpi // 48)
        end, "final resize geometry")
        assert(op(main, "sync") == 1)
        local elapsed = (native.now_ms() - tick) & 0xffffffff
        f.wait(120)
        handles[pass] = op(main, "gdi")
        if pass > 1 then
            times[pass - 1] = elapsed
            cpu[pass - 1] = op(main, "cpu") - before
        end
    end
    table.sort(times)
    table.sort(cpu)
    print(string.format("%s %d DPI: 48 resizes median %d ms, CPU %.1f ms, GDI %d -> %d",
        name, dpi, times[2], cpu[2] / 10000, handles[1], handles[4]))
    assert(handles[4] <= handles[1] + 8, "GDI handles grew after warmup")
end

-- Measure real window operations and check manual scrolling while a response is arriving.
--@param root string Disposable executable directory.
--@param data string Private settings and Context root.
--@return nil No return value.
--@effect Uses one loopback response and changes only fixture window geometry and scroll position.
--@error Raises on a lost scroll position, missing follow action or failed activation.
f.case("Drawing and follow", function(root, data)
    f.configure(data, f.wire.listen())
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local dpi = op(main, "dpi")
    resize(main, "start", dpi)
    local settings = f.menu(main, 1206, "Settings")
    f.control(settings, nil, "General")
    resize(main, "settings", dpi)
    f.close(main, settings)
    f.op(f.control(main, "Edit"), "text", "scroll")
    f.click(main, "Send")
    local peer = f.request()
    local partial = f.stream("openai", string.rep("A short paragraph about the test.\n", 160), nil, true)
    local tail = f.stream("openai", string.rep("second part\n", 50) .. "END_OF_SAMPLE")
    f.answer(peer, partial, 200, tail)
    f.expect(main, "A short paragraph")
    local text = f.find(main, "RICHEDIT50W") or f.control(main, "RichEdit20W")
    -- Confirm that streaming followed the most recent line before simulating a user scroll.
    --@param none Uses the active transcript.
    --@return boolean True once the output extends past the viewport.
    f.until_ready(function() return op(text, "first_line") > 20 end, "automatic scroll")
    op(text, "scrollbar", 6)
    local follow = f.control(main, "Button", "Follow latest")
    assert(f.wire.respond(peer, tail, false))
    f.expect(main, "END_OF_SAMPLE")
    f.wait(250)
    assert(op(text, "first_line") <= 1 and op(follow, "visible") == 1, "manual scroll lost")
    f.click(main, "Follow latest")
    assert(op(text, "first_line") > 20 and op(follow, "visible") == 0)
    resize(main, "chat", dpi)
    op(main, "close")
    f.exit(0)
end)
