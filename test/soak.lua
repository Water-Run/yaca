--[[
Author: WaterRun
Date: 2026-12-13
File: soak.lua
Description: Repeatedly enter and leave real settings and reading views on a private desktop. Exercise pointer hit testing, focus, capture cancellation, bounded resizing and post-input stability without using a user profile.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local config = require("yaca.config")
local native = require("yaca.native")
local op = f.op
local cycles = tonumber(arg[2]) or 4
assert(cycles >= 1 and cycles <= 120 and math.type(cycles) == "integer")

-- Wait for a specific visible button to become actionable, then use its actual center.
--@param parent integer Parent of the expected button.
--@param label string Accessible caption.
--@return nil No return value.
--@effect Posts only fixture mouse events, then waits for normal application handling.
--@error Raises on an occluded or disabled button, including a target clipped by a viewport.
local function click(parent, label)
    local target = f.control(parent, "Button", label)
    -- Wait for any active layout, rather than clicking stale geometry.
    --@param none Captures the target button.
    --@return boolean True once pointer hit testing reaches the requested action.
    f.until_ready(function() return op(target, "point") == 1 end, "hit " .. label)
    assert(op(target, "point", 1) == 1)
    f.wait(100)
end

-- Cycle through created and reused documents, recording GDI counts after a full return to the same chat.
--@param root string Disposable test installation and work folder.
--@param data string Private configuration.
--@return nil No return value.
--@effect Uses a synthetic catalog, switches between themes, changes the window rectangle and retires all test tabs.
--@error Raises on stale controls, lost selection, a leaked timer, a draft change or persistent handle growth.
f.case("Document and property sheet endurance", function(root, data)
    f.configure(data)
    local marks = {}
    for i = 1, 32 do
        local session = f.session(data, root, "Synthetic history " .. i)
        if i <= 6 then marks[session.hash] = i end
    end
    assert(config.change(config.load(data), { animate = true, marked = marks }))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local dpi = op(main, "dpi")
    local input = f.control(main, "Edit")
    local start = native.now_ms()
    local base, peak, worst = nil, 0, 0
    for cycle = 1, cycles do
        local tick = native.now_ms()
        local theme = cycle % 2 == 1 and "dark" or "light"
        op(input, "text", "/theme " .. theme)
        click(main, "Send")
        -- Confirm local command completion before entering an unrelated draft.
        --@param none Uses the generated input and test preferences.
        --@return boolean True once the editor no longer contains a command.
        f.until_ready(function() return op(input, "text") == "" end, "local theme command")
        local draft = "Hold draft " .. cycle
        op(input, "text", draft)
        local width = 870 + (cycle * 47) % 250
        local height = 590 + (cycle * 29) % 160
        op(main, "resize", width * dpi // 96, height * dpi // 96)
        op(main, "resize_end")
        f.wait(130)
        local splitter = f.control(main, "Button", "Resize navigation pane")
        local dock = f.control(main, nil, "Navigation")
        local before_width = op(dock, "width")
        op(splitter, "split_drag", 38 * dpi // 96)
        f.wait(150)
        op(splitter, "split_drag", -38 * dpi // 96)
        f.wait(180)
        assert(math.abs(op(dock, "width") - before_width) <= 4, "divider drift")
        local settings = f.menu(main, 1206, "Settings")
        for _, item in ipairs({ {1205,"Appearance"}, {1209,"Model connections"}, {1011,"Permission modes"},
             {1012,"Input and sending"}, {1210,"Remote connections"}, {1019,"Backup and logs"},
             {1211,"Command shells"}, {1212,"Lua"}, {1206,"General"} }) do
            f.menu(main, item[1], item[2])
        end
        f.menu(main, 1006)
        -- Distinguish a rejected close from a stale window identity or an unexpected prompt.
        --@param none Captures only this fixture's frame, settings page and cycle number.
        --@return boolean True after the exact settings object has been retired.
        --@error Reports the synthetic case and visible prompt if no edit was made but a prompt appeared.
        f.until_ready(function()
            if not op(settings, "exists") then return true end
            local box = f.find(0, "#32770")
            if box then
                local note = f.find(box, "Static", nil, 2) or f.find(box, "Static")
                error("unexpected prompt at cycle " .. cycle .. " " .. op(box, "text") .. " " .. (note and op(note, "text") or ""))
            end
            return false
        end, "retire settings at cycle " .. cycle)
        local shortcuts = f.menu(main, 1304, "Keyboard shortcuts")
        local document = f.rich(shortcuts)
        op(document, "wheel", -120)
        f.wait(200)
        local line = op(document, "first_line")
        local about = f.menu(main, 1301, "About")
        local credits = f.menu(main, 1305, "Credits")
        click(credits, "Third-party notices")
        local notices = f.control(main, nil, "Third-party notices")
        click(notices, "Back to credits")
        assert(f.control(main, nil, "Credits") == credits)
        f.close(main, credits)
        f.close(main, about)
        assert(f.control(main, nil, "Keyboard shortcuts") == shortcuts)
        assert(op(document, "first_line") == line, "scroll drift without input")
        f.close(main, shortcuts)
        assert(op(input, "text") == draft)
        op(input, "text", "")
        f.wait(290)
        local gdi = op(main, "gdi")
        local time = (native.now_ms() - tick) & 0xffffffff
        peak, worst = math.max(peak, gdi), math.max(worst, time)
        if cycle == 2 then base = gdi end
        if base then assert(gdi <= base + 8, "GDI count grew across cycles") end
        if cycle <= 3 or cycle % 5 == 0 or cycle == cycles then
            print("cycle", cycle, "ms", time, "gdi", gdi, "elapsed_ms", (native.now_ms() - start) & 0xffffffff)
            io.stdout:flush()
        end
    end
    print("max cycle ms", worst, "peak GDI", peak)
    op(main, "close")
    f.exit(0)
end)
