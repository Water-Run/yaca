--[[
Author: WaterRun
Date: 2026-12-13
File: startup.lua
Description: Measure repeated first-paint and interaction delays with a fixed executable path and generated local conversations. Separates the first launch of the test copy from later starts.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sessions = require("yaca.sessions")
local fsx = require("yaca.fsx")
local util = require("yaca.util")
local op = f.op

-- Return elapsed milliseconds on platforms with a wrapping 32-bit clock.
--@param tick integer Saved tick from the same process.
--@return integer Elapsed interval in milliseconds.
local function elapsed(tick)
    return (native.now_ms() - tick) & 0xffffffff
end

-- Populate checked XML headers without a separate UI task for each file.
--@param root string Temporary workspace.
--@param data string Disjoint test profile directory.
--@param count integer Number of contexts to create.
--@return nil No return value.
--@effect Serializes valid sessions to a fixture-owned Context mirror.
--@error Refuses collisions, an invalid workspace or disk errors.
local function populate(root, data, count)
    local context = require("yaca.context")
    local directory = util.join(data, "CONTEXT\\" .. assert(sessions.mirror(root)))
    assert(fsx.mkdirs(directory))
    local now = os.time()
    for i = 1, count do
        local entry = sessions.new(root)
        entry.title = string.format("Trace %05d", i)
        entry.hash = string.format("%016X", i)
        entry.messages = { { role = "user", content = "trace" }, { role = "assistant", content = entry.title } }
        local xml = context.encode(entry, entry.title, 1, now + i)
        assert(native.fs_write(util.join(directory, entry.title .. ".xml"), xml, true))
    end
end

-- Measure actual application starts and first usable controls, then reopen a generated history row.
--@param root string Private copy of the application.
--@param data string Isolated profile with automatic update traffic disabled.
--@return nil No return value.
--@effect Opens and closes the same application repeatedly and prints timings and handle counts.
--@error Fails if the ready state or history selection cannot be reached.
f.case("Repeated startup and catalog", function(root, data)
    local count = math.tointeger(tonumber(arg[2]) or 500)
    assert(count and count >= 5 and count <= 10000)
    f.configure(data)
    if arg[3] then
        local config = require("yaca.config")
        assert(config.change(assert(config.load(data)), { animate = true }))
    end
    for pass = 1, 5 do
        if pass == 4 then populate(root, data, count) end
        local tick = native.now_ms()
        f.start(root, root)
        local main = f.control(nil, nil, "New chat  -  yaca")
        local compose = f.control(main, "Edit")
        op(compose, "sync")
        local initial, cpu = elapsed(tick), op(main, "cpu")
        if pass >= 4 then
            if pass == 4 and arg[3] then
                f.wait(230)
                local w, h, rgb = f.wire.capture(main)
                require("tools.png").write(arg[3], w, h, rgb)
            end
            local dock = f.control(main, nil, "Navigation")
            local list = f.control(dock, "ListBox")
            -- Wait for the requested catalog without assuming a synchronous initial scan.
            --@param none Captures the recent list.
            --@return boolean True when the initial rows are selectable.
            f.until_ready(function() return op(list, "count") >= 5 end, "first five catalog entries")
            op(list, "row", 1)
            f.control(nil, nil, string.format("Trace %05d  -  yaca", count))
        end
        print("pass", pass, "files", pass < 4 and 0 or count, "first", initial, "cpu", cpu / 10000, "ms to use", elapsed(tick))
        io.stdout:flush()
        op(main, "close")
        f.exit(0)
        f.wire.finish()
    end
end)
