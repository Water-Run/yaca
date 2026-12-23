--[[
Author: WaterRun
Date: 2026-12-23
File: proxy_guard.lua
Description: Reject direct delivery of a test message when a nonempty INI proxy has an invalid port.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
-- Try to send with an invalid proxy and preserve the unsent draft.
--@param root string Disposable program root.
--@param data string Synthetic portable profile.
--@return nil No value.
--@effect Starts a local server, operates the real program and dismisses only the test dialog.
--@error Rejects direct delivery, a cleared draft or missing configuration feedback.
f.case("Invalid proxy", function(root, data)
    f.configure(data, f.wire.listen(), "openai", "en", "ProxyUrl=http://127.0.0.1:78900\r\n")
    f.start(root, root)
    local main = f.control()
    local edit = f.control(main, "Edit")
    f.op(edit, "text", "LOCAL_SENTINEL")
    f.click(main, "Send")
    assert(not f.wire.request(700), "invalid proxy sent directly")
    local box = f.control(nil, "#32770")
    local seen = false
    for _, child in ipairs(f.op(box, "children")) do
        if f.op(child, "class") == "Static" and f.op(child, "text"):find("HTTP proxy", 1, true) then seen = true end
    end
    assert(seen and f.op(box, "menu", 2) == 1)
    assert(f.op(edit, "text") == "LOCAL_SENTINEL")
    f.op(edit, "text", "")
    f.op(main, "close")
    f.exit(0)
end)
