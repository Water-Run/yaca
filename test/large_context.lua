--[[
Author: WaterRun
Date: 2026-12-22
File: large_context.lua
Description: Measure cold and warm catalog reads and a streamed XML load with a private multi-megabyte Context on the 32-bit host.
]]

package.path = "src/?.lua;" .. package.path
local sessions = require("yaca.sessions")
local native = require("yaca.native")
local util = require("yaca.util")
local fsx = require("yaca.fsx")

-- Time a synchronous Context operation using a wrap-safe millisecond clock.
--@param operation function Save, list or load operation.
--@param ... any Arguments supplied to the measured function.
--@return any First successful return value.
--@return integer Elapsed milliseconds.
--@effect Performs the selected filesystem operation.
--@error Raises if the operation fails.
local function timed(operation, ...)
    local start = native.now_ms()
    local result = assert(operation(...))
    return result, (native.now_ms() - start) & 0xffffffff
end

local data = util.join(native.fs_full_path("build"), "large-" .. util.hex(native.random_bytes(4)))
assert(fsx.mkdirs(data))
local record = sessions.new("C:\\Logs")
record.title = "Large log"
local content = string.rep("Long tool result & ordinary text. ", 800)
for i = 1, 400 do
    record.messages[i] = { role = i % 2 == 1 and "user" or "assistant", content = content .. i }
end
local _, save = timed(sessions.save, data, record)
local cold, first = timed(sessions.list, data)
local warm, repeat_ms = timed(sessions.list, data)
local result, read = timed(sessions.load, data, record.id)
assert(#result.messages == 400 and result.messages[400].content == content .. 400)
assert(cold[1].size > 10 * 1024 * 1024 and cold[1].size == warm[1].size)
assert(result.revision == record.revision and warm[1].title == record.title)
print(string.format("Expat: %s, %d bytes, save %d ms, catalog %d ms, cached %d ms, read %d ms",
    util.format_size(cold[1].size), cold[1].size, save, first, repeat_ms, read))
assert(sessions.delete(data, assert(sessions.prepare_delete(data, warm[1]))))
