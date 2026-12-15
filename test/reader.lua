--[[
Author: WaterRun
Date: 2026-12-15
File: reader.lua
Description: Load a generated Markdown document from the public command line and a saved chat through the normal history path. Exercise scrolling, source view and the lifetime of pending render work.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sessions = require("yaca.sessions")
local op = f.op
local n = math.tointeger(tonumber(arg[2]) or 1200)
assert(n and n >= 50 and n <= 3000)
local part = "### Archive 备份\n\nStep **1** read " .. string.char(96) .. "data.log" .. string.char(96) ..
    " and *verify* the result.\n\n- 读取日志\n- Check the destination.\n\n"
local body = ("# Report\n\n" .. part:rep(n) .. "END_OF_DOCUMENT\n")

-- Report elapsed wall time including real rendering, rather than only the parser duration.
--@param start integer Start tick in milliseconds.
--@return integer Elapsed milliseconds across a possible clock wrap.
local function elapsed(start)
    return (native.now_ms() - start) & 0xffffffff
end

-- Fetch a real visible document control using either compatible Windows class.
--@param page integer Fixture-owned parent.
--@return integer Handle for the test only.
--@error Raises on a failed creation or a hidden document.
local function view(page)
    return f.rich(page)
end

-- Read during loading, change preview modes repeatedly and close during an active render.
--@param root string Private working folder.
--@param data string Disposable settings folder.
--@return nil No return value.
--@effect Creates a single local Markdown file, starts the real application and prints measured times.
--@error Detects visible jumps, stale callbacks, missing text or a blocked frame.
f.case("Markdown opening and switching", function(root, data)
    f.configure(data)
    local file = root .. (arg[1]:find("visual.exe", 1, true) and "\\demo report.md" or "\\项目 report.md")
    assert(native.fs_write(file, body, true))
    local tick = native.now_ms()
    f.start(root, file)
    local main = f.control()
    local page = f.control(main, nil, "Markdown viewer")
    local reader = view(page)
    -- Ensure the first visible chunk is large enough for a real scroll.
    --@param none Uses the document handle.
    --@return boolean True once the reader has received an initial text body.
    f.until_ready(function() return op(reader, "length") > 1800 end, "first screen")
    local initial, before = elapsed(tick), op(main, "cpu")
    op(reader, "scrollbar", 3)
    local first = op(reader, "first_line")
    local a, b = 100, 108
    op(reader, "highlight", a, b)
    local anchor = op(reader, "first_line")
    f.control(page, "Static", "Local, read-only")
    assert(op(reader, "readonly") == 1, "formatted Markdown is editable")
    local last = op(reader, "first_line")
    local low, high = op(reader, "highlighted")
    local length = op(reader, "length")
    print("reader", n, "initial ms", initial, "loaded ms", elapsed(tick), "CPU ms", (op(main, "cpu") - before) / 10000,
        "first", first, anchor, last, "selection", low, high, "length", length)
    assert(first > 0 and math.abs(last - anchor) <= 1 and low == a and high == b, "reader moved during load")
    assert(length > n * 65)
    op(reader, "wheel", 60, 8)
    op(reader, "wheel", 60, 8)
    local zoom = f.control(page, "Button", "110%")
    assert(op(zoom, "point", 1) == 1, "reset zoom not reachable")
    f.control(page, "Button", "100%")
    assert(op(reader, "length") == length, "zoom modified text")
    local smaller = f.control(page, "Button", "−")
    for _ = 1, 2 do assert(op(smaller, "point", 1) == 1) f.wait(110) end
    local restore = f.control(page, "Button", "80%")
    assert(op(smaller, "enabled") == 0 and op(restore, "focus") == 1, "minimum zoom lost focus")
    assert(op(restore, "point", 1) == 1)
    f.control(page, "Button", "100%")
    f.click(page, "Show source")
    assert(op(reader, "text"):find("### Archive", 1, true))
    assert(op(reader, "readonly") == 1, "Markdown source is editable")
    f.click(page, "Show source")
    assert(op(reader, "readonly") == 1, "returning from source enabled editing")
    f.close(main, page)
    assert(native.fs_read(file) == body, "viewer changed the original file")
    f.wait(330)
    assert(op(main, "sync") == 1)
    op(main, "close")
    f.exit(0)
end)

-- Reopen a large real session, check first appearance and display the same content in the viewer.
--@param root string Temporary program directory.
--@param data string Disposable configuration and XML folder.
--@return nil No return value.
--@effect Measures the history and last-reply paths without starting a network request.
--@error Raises for a truncated conversation, a stalled window or lost view selection.
f.case("Rich history replay", function(root, data)
    f.configure(data)
    local chat = sessions.new(root)
    chat.title = "Long answer"
    chat.messages = { { role = "user", content = chat.title }, { role = "assistant", content = body } }
    assert(sessions.save(data, chat))
    local tick = native.now_ms()
    f.start(root, "--reopen", root, chat.title)
    local main = f.control(nil, nil, chat.title .. "  -  yaca")
    local reader = view(main)
    -- Wait for the terminal visible paragraph in the restored chat.
    --@param none Uses the real restored document and the known input size.
    --@return boolean True after the full text has reached the native window.
    f.until_ready(function() return op(reader, "length") > n * 65 end, "history visible")
    print("history", n, "startup ms", elapsed(tick), "length", op(reader, "length"))
    tick = native.now_ms()
    local page = f.menu(main, 1106, "Markdown viewer")
    f.control(page, "Static", "Local, read-only")
    print("last reply loaded ms", elapsed(tick))
    f.close(main, page)
    op(main, "close")
    f.exit(0)
end)
