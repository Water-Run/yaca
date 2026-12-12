--[[
Author: WaterRun
Date: 2026-12-13
File: roundtrip.lua
Description: Repeated, seeded changes of window size, property page order, keyboard cancellation, pointer entry and theme in the compiled application. Exercises only synthetic UI data on an isolated desktop.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local driver, op = f.wire, f.op
local config = require("yaca.config")
local native = require("yaca.native")
local cycles = math.tointeger(tonumber(arg[2]) or 5)
local seed = math.tointeger(tonumber(arg[3]) or 171221)
assert(cycles and cycles >= 1 and cycles <= 250 and seed)
math.randomseed(seed, 8731)
local pages = {
    {1206, "General"}, {1205, "Appearance"}, {1209, "Model connections"},
    {1011, "Permission modes"}, {1012, "Input and sending"}, {1210, "Remote connections"},
    {1019, "Backup and logs"}, {1211, "Command shells"}, {1212, "Lua"}
}

-- Wait for a visible fixture page, recording useful evidence when a modal interferes unexpectedly.
--@param main integer Fixture frame.
--@param title string Requested native page caption.
--@param hidden integer|nil If present, wait for this exact document to retire instead of searching by name.
--@return integer|boolean Native page handle or true after retirement.
--@error Stops on a blocked, unavailable or unexpected modal surface.
local function page(main, title, hidden)
    local start = native.now_ms()
    repeat
        if hidden then
            if not op(hidden, "exists") then return true end
        else
            local found = f.find(main, "YacaWindow", title)
            if found then return found end
        end
        local box = f.find(0, "#32770")
        if box then
            local label = f.find(box, "Static", nil, 2) or f.find(box, "Static")
            error("unexpected dialog " .. op(box, "text") .. " " .. (label and op(label, "text") or ""))
        end
        assert(not driver.wait(20), "test child exited")
    until ((native.now_ms() - start) & 0xffffffff) >= 8000
    error("page timeout " .. title .. " current " .. op(main, "text"))
end

-- Interleave fast navigation and layout changes across a repeatable collection of window sizes.
--@param root string Private application folder.
--@param data string Fixture-only settings folder.
--@return nil No return value.
--@effect Opens each category once per cycle and tests menu, keyboard and direct pointer paths to retirement.
--@error Reports a prompt on unmodified data, retained child, changed original draft or persistent GDI growth.
f.case("Seeded property navigation", function(root, data)
    f.configure(data)
    assert(config.change(assert(config.load(data)), { animate = true }))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local dpi = op(main, "dpi")
    local editor = f.control(main, "Edit")
    local baseline, worst = nil, 0
    for i = 1, cycles do
        local started = native.now_ms()
        local width, height = math.random(650, 1240), math.random(480, 810)
        for k = #pages, 2, -1 do
            local j = math.random(1, k)
            pages[j], pages[k] = pages[k], pages[j]
        end
        local order = {}
        for k, row in ipairs(pages) do order[k] = row[1] end
        print(i, seed, width, height, table.concat(order, ","))
        io.stdout:flush()
        if i % 3 == 1 then
            op(editor, "text", i % 2 == 1 and "/theme dark" or "/theme light")
            assert(op(f.control(main, "Button", "Send"), "point", 1) == 1)
            -- Wait until local processing has cleared the command input.
            --@param none Uses the original fixture input.
            --@return boolean Whether it is safe to type the draft.
            f.until_ready(function() return op(editor, "text") == "" end, "theme command")
        end
        local draft = "Test draft " .. i
        op(editor, "text", draft)
        local settings
        for k, row in ipairs(pages) do
            if k == 1 or k == 4 or k == 8 then
                local w = k == 4 and 742 or k == 8 and 885 or width
                op(main, "resize", w * dpi // 96, height * dpi // 96)
                if k == 4 then op(main, "resize_end") end
            end
            op(main, "menu", row[1])
            local current = page(main, row[2])
            settings = settings or page(main, "Settings")
            if row[1] == 1209 then
                local add = f.control(current, "Button", "Add")
                f.wait(75)
                assert(op(add, "point", 1) == 1, "connection Add outside viewport")
                local picker = page(main, "Add model")
                f.wait(85)
                assert(op(f.control(picker, "Button", "DeepSeek"), "point", 1) == 1, "first service outside viewport")
                page(main, "Model and connection")
                op(main, "menu", 1101)
                page(main, "Add model")
                op(main, "menu", 1101)
                page(main, "Model connections")
            end
            f.wait(math.random(12, 63))
        end
        op(main, "menu", 1006)
        page(main, "Settings", settings)
        assert(op(editor, "text") == draft)
        local resources = op(main, "gdi")
        if i == 3 then baseline = resources end
        if baseline then assert(resources <= baseline + 12, "GDI count increased after repeated close") end
        worst = math.max(worst, (native.now_ms() - started) & 0xffffffff)
        f.wait(70)
    end
    print("GDI", baseline, op(main, "gdi"), "worst cycle ms", worst)
    op(editor, "text", "")
    op(main, "close")
    f.exit(0)
end)
