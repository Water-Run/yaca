--[[
Author: WaterRun
Date: 2026-12-12
File: interaction.lua
Description: Measure completed pointer steps, repeated page switches and private GDI counts with animations enabled. The timings include Windows message delivery, not physical display refresh.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local config = require("yaca.config")
local op = f.op

-- Report an ordered sample with its tail instead of hiding slow events behind an average.
--@param name string Description of the operation.
--@param samples table Millisecond measurements, sorted in place.
--@return nil No return value.
--@effect Prints median, 95th percentile and maximum.
local function summarize(name, samples)
    table.sort(samples)
    print(string.format("%s n=%d median=%.2f ms p95=%.2f ms max=%.2f ms",
        name, #samples, samples[(#samples + 1) // 2], samples[math.ceil(#samples * .95)], samples[#samples]))
end

-- Verify selection stability under rapid pointer updates and repeated warm tab activation.
--@param root string Fixture workspace.
--@param data string Temporary preferences folder.
--@return nil No return value.
--@effect Runs an animated fixture without a network connection or system-wide input.
--@error Raises if selection jumps before release, the selected document fails to change or handles accumulate.
f.case("Interactive paint and navigation", function(root, data)
    f.configure(data)
    local prefs = assert(config.load(data))
    assert(config.change(prefs, { animate = true }))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local page = f.menu(main, 1012, "Input and sending")
    local list = f.control(page, "ListBox")
    local samples = {}
    for pass = 1, 4 do
        local batch, selected = op(list, "sweep", 48)
        assert(selected == 1, "selection followed mouse before drop")
        f.wait(230)
        assert(op(list, "selection") == 3)
        for _, ms in ipairs(batch) do samples[#samples + 1] = ms end
    end
    summarize("drag", samples)
    local about = f.menu(main, 1301, "About")
    assert(f.find(about, "Button", "Open configuration file"))
    f.menu(main, 1206, "General")
    f.wait(270)
    local before = op(main, "gdi")
    samples = {}
    for i = 1, 32 do
        local expected = i % 2 == 1 and "About  -  yaca" or "Settings  -  yaca"
        local start = native.now_ms()
        op(main, "menu", i % 2 == 1 and 1301 or 1206)
        while op(main, "text") ~= expected do
            assert(((native.now_ms() - start) & 0xffffffff) < 4000, "tab activation timeout")
            f.wait(1)
        end
        op(main, "sync")
        samples[i] = (native.now_ms() - start) & 0xffffffff
        f.wait(25)
    end
    summarize("switch", samples)
    f.wait(400)
    local after = op(main, "gdi")
    print("GDI before/after: " .. before .. "/" .. after)
    assert(after <= before + 8)
    op(main, "close")
    f.exit(0)
end)
