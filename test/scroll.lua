--[[
Author: WaterRun
Date: 2026-12-22
File: scroll.lua
Description: Reproduce reading a long answer during streaming, interrupted follow and later formatting. Exercises a private Windows process and synthetic loopback data only.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local sessions = require("yaca.sessions")
local op = f.op

-- Look up the view regardless of the actual system RichEdit class.
--@param parent integer Visible fixture-owned page.
--@return integer RichEdit control.
--@error Raises when neither Windows implementation is visible.
local function text_control(parent)
    return f.rich(parent)
end

-- Read both line and pixel coordinates while the stream is temporarily held.
--@param control integer Chat view.
--@param label string Diagnostic name for this checkpoint.
--@return integer First visible line.
--@return integer Pixel position as reported by the scrollbar.
--@effect Writes only numeric offsets, never message contents.
local function sample(control, label)
    local first = op(control, "first_line")
    local pixel, bottom = op(control, "viewport")
    print(label, first, pixel, bottom)
    io.stdout:flush()
    return first, pixel
end

-- Read far enough down a large document to exceed short pixel offsets, leave follow,
-- append more content and return to the bottom only after an explicit command.
--@param root string Isolated installation and workspace.
--@param data string Generated profile.
--@return nil No return value.
--@effect Drives a private GUI with timed loopback replies while inspecting the real scrollbar.
--@error Raises on unbounded scrolling, lost reader position or an ignored follow command.
f.case("Read while receiving", function(root, data)
    f.configure(data, f.wire.listen())
    assert(require("yaca.config").change(assert(require("yaca.config").load(data)), { animate = true }))
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "scroll test")
    f.click(main, "Send")
    local peer = f.request()
    local text = text_control(main)
    local chunk = f.stream("openai", ("Row A\r\n"):rep(5300), nil, true)
    local more = f.stream("openai", ("Next row\r\n"):rep(80), nil, true)
    local tail = f.stream("openai", "\n\nLast line")
    f.answer(peer, chunk, 200, more .. more .. tail)
    -- Establish that automatic following has finished, including initial layout.
    --@param none Captures the visible transcript.
    --@return boolean True once the stream has moved beyond the initial viewport.
    f.until_ready(function() return op(text, "first_line") > 5100 end, "initial follow")
    sample(text, "bottom")
    for i = 1, 6 do op(text, "wheel", 120) end
    local follow = f.control(main, "Button", "Follow latest")
    f.wait(220)
    local first = sample(text, "manual")
    local before = op(text, "length")
    assert(f.wire.respond(peer, more, true))
    -- Confirm that the next batch arrived before comparing line positions.
    --@param none Uses the initial length and transcript handle.
    --@return boolean True once new text has been inserted.
    f.until_ready(function() return op(text, "length") > before end, "append while reading")
    f.wait(230)
    local after = sample(text, "append")
    assert(math.abs(after - first) <= 1, "manual offset drift on append")
    op(follow, "click")
    f.wait(45)
    op(text, "scrollbar", 6)
    f.wait(270)
    assert(op(text, "first_line") <= 1, "follow resumed after scroll to top")
    assert(f.wire.respond(peer, more, true))
    f.wait(280)
    assert(op(text, "first_line") <= 1, "follow resumed on next batch")
    assert(f.wire.respond(peer, tail, false))
    -- The driver's text preview only includes the first 8191 characters.
    --@param none Captures the private chat and its current transcript.
    --@return boolean True after the task leaves the busy state and the long view remains populated.
    --@effect Polls the actual controls without scrolling the test window.
    f.until_ready(function()
        return not f.find(main, "Button", "Stop") and op(text, "length") > 26000
    end, "long reply formatting and save")
    local item = assert(sessions.list(data)[1])
    local messages = assert(sessions.load(data, item.id)).messages
    assert(messages[#messages].role == "assistant" and messages[#messages].content:match("Last line$"))
    assert(op(text, "first_line") <= 1, "formatting moved the reader")
    f.click(main, "Follow latest")
    f.wait(300)
    assert(op(text, "first_line") > 1)
    op(main, "close")
    f.exit(0)
end)

-- Scroll and select inside the asynchronous reader before the last block has been formatted.
--@param root string Private installation with no API.
--@param data string Disposable preferences.
--@return nil No return value.
--@effect Displays only bundled documents and reports end-to-end loading time and reader offsets.
--@error Rejects a forced return to the first paragraph or a discarded user selection.
f.case("Read notices during loading", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local credits = f.menu(main, 1305, "Credits")
    local tick = native.now_ms()
    op(f.control(credits, "Button", "Third-party notices"), "click")
    local page = f.control(main, nil, "Third-party notices")
    local rich = text_control(page)
    -- Wait for the first screenful without depending on the reader's batch size.
    --@param none Uses the notices document.
    --@return boolean True when the visible text can be scrolled.
    f.until_ready(function() return op(rich, "length") > 4000 end, "notice text")
    op(rich, "scrollbar", 3)
    local line = sample(rich, "first page down")
    op(rich, "highlight", 1850, 1859)
    local first = op(rich, "first_line")
    f.control(page, "Static", "Local, read-only")
    local elapsed = (native.now_ms() - tick) & 0xffffffff
    f.wait(200)
    local after = sample(rich, "finished")
    local a, b = op(rich, "highlighted")
    print("notices ms", elapsed, "selection", a, b, "chars", op(rich, "length"))
    assert(line > 0 and math.abs(first - after) <= 1, "reader returned to top")
    assert(a == 1850 and b == 1859, "reader dropped selection")
    op(main, "close")
    f.exit(0)
end)
