--[[
Author: WaterRun
Date: 2026-12-13
File: clipboard.lua
Description: Paste synthetic pixels from an entirely private Windows station into the actual editor and check the generated PNG in an isolated model request.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local images = require("yaca.images")
local op = f.op

-- Send a generated bitmap through the normal paste event, inspect the draft and receive it on loopback.
--@param root string Disposable application copy.
--@param data string Test-only profile directory.
--@return nil No return value.
--@effect Uses only the noninteractive clipboard of an explicitly isolated test station.
--@error Rejects access to the ordinary clipboard, a stale composer or any changed dimensions.
f.case("private bitmap paste and delivery", function(root, data)
    f.configure(data, f.wire.listen())
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local input = f.control(main, "Edit")
    op(input, "text", "Check the sample")
    f.wire.paste_sample(input)
    f.control(main, "Button", "Preview image 1")
    assert(op(input, "text") == "Check the sample")
    if arg[2] then
        f.wait(120)
        local w, h, rgb = f.wire.capture(main)
        require("tools.png").write(arg[2], w, h, rgb)
    end
    f.click(main, "Send")
    local peer, request = f.request()
    local message = request.messages[#request.messages]
    local data_url = message.content[1].image_url.url
    local bytes = native.base64(assert(data_url:match("^data:image/png;base64,(.+)$")), true)
    local sample = assert(images.parse(bytes))
    assert(sample.width == 91 and sample.height == 56 and message.content[2].text == "Check the sample")
    local length = string.unpack(">I4", bytes, 34)
    assert(bytes:sub(38, 41) == "IDAT" and length + 57 == #bytes)
    local stride = 1 + 3 * sample.width
    local raw = assert(native.inflate(bytes:sub(42, 41 + length), stride * sample.height))
    for line = 1, sample.height do
        local first = 1 + (line - 1) * stride
        local expected = line <= 28 and string.char(1, 210, 0, 0) or string.char(1, 0, 210, 0)
        assert(raw:sub(first, first + 3) == expected, "incorrect row direction or RGB order")
        assert(raw:sub(first + 4, first + stride - 1) == string.rep("\0", stride - 4), "incorrect PNG Sub filter")
    end
    f.answer(peer, f.stream("openai", "IMAGE_RECEIVED"))
    f.expect(main, "IMAGE_RECEIVED")
    f.wait(160)
    op(main, "close")
    f.exit(0)
end)
