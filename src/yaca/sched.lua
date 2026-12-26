--[[
Author: WaterRun
Date: 2026-12-26
File: sched.lua
Description: Cooperative scheduler joining Lua coroutines with native events. Long work (an agent turn) runs in a coroutine and waits on keys; event sinks route HTTP, process and timer events and wake the waiting coroutine.
]]

local native = require("yaca.native")

local M = {}

local waiting = {}
local sinks = {}
--@metatable error_handlers Weak-keyed map from scheduled coroutines to their error callbacks.
--@field __mode string Fixed "k": finished coroutines are collected with their entry.
local error_handlers = setmetatable({}, { __mode = "k" })
local tick_serial = 0

-- Resume a coroutine and report a failure through its error handler.
--@param thread thread Coroutine to resume.
--@param ... any Values returned from its pending wait.
--@return nil No return value.
--@effect Runs coroutine code; calls the registered error handler on failure.
--@error Raises the traceback when there is no error handler.
local function resume(thread, ...)
    local ok, err = coroutine.resume(thread, ...)
    if not ok then
        local handler = error_handlers[thread]
        local message = debug.traceback(thread, tostring(err))
        if handler then handler(message) else error(message, 0) end
    end
end

-- Start a function as a scheduled coroutine.
--@param body function Work to run; it may call sched.wait and sched.tick.
--@param on_error function|nil Receives the traceback text when body raises an error.
--@return thread The started coroutine.
--@effect Runs body until it yields or completes.
--@error Propagates unhandled coroutine failures.
function M.spawn(body, on_error)
    local thread = coroutine.create(body)
    error_handlers[thread] = on_error
    resume(thread)
    return thread
end

-- Suspend the running coroutine until wake(key) is called.
--@param key string Unique wait key, such as "http:12".
--@return any Values passed to wake.
--@error Raises an error when called outside a scheduled coroutine.
function M.wait(key)
    local thread, main = coroutine.running()
    if main then error("sched.wait called outside a coroutine", 2) end
    waiting[key] = thread
    return coroutine.yield()
end

-- Resume the coroutine waiting on a key.
--@param key string Wait key.
--@param ... any Values returned from that coroutine's wait call.
--@return boolean True when a coroutine was waiting.
--@effect Runs coroutine code synchronously.
function M.wake(key, ...)
    local thread = waiting[key]
    if not thread then return false end
    waiting[key] = nil
    resume(thread, ...)
    return true
end

-- Tell whether a coroutine waits on a key.
--@param key string Wait key.
--@return boolean True when someone waits.
function M.is_waiting(key)
    return waiting[key] ~= nil
end

-- Let the message loop catch up, then continue the running coroutine.
--@param none No arguments.
--@return nil No return value.
--@effect Yields until pending input, painting and timers have been served. Without anything pending the work goes
-- on at once.
function M.tick()
    tick_serial = tick_serial % 0x7fffffff + 1
    local key = "tick:" .. tick_serial
    if not native.events_idle(tick_serial) then
        -- Resume only after returning to Win32; a directly queued event can run in the same dispatch.
        --@param none No arguments.
        --@return nil No return value.
        M.after(1, function() M.wake(key) end)
    end
    M.wait(key)
end

-- Longest piece of cooperative work in milliseconds. The clock moves in steps of about 16 ms.
local SLICE = 10

-- Make the function that long work calls between its small pieces.
--@param none No arguments.
--@return function Gives way to the window once the current slice is used up. Outside a coroutine it does nothing.
function M.slices()
    local start = native.now_ms()
    -- Compare the clock with the start of the slice.
    --@param none Uses the captured start.
    --@return nil No return value.
    --@effect May suspend the caller until pending input, painting and timers have been served.
    return function()
        if ((native.now_ms() - start) & 0xffffffff) < SLICE or not coroutine.isyieldable() then return end
        M.tick()
        start = native.now_ms()
    end
end

local timer_serial = 1000

-- Call a function once after a delay, from the message loop.
--@param milliseconds integer Delay in milliseconds.
--@param callback function Called with no arguments when the delay elapses.
--@return function Cancel function; calling it before the delay prevents the callback.
--@effect Arms a native timer.
--@error Raises when the timer cannot be registered.
function M.after(milliseconds, callback)
    timer_serial = timer_serial + 1
    local id = timer_serial
    -- Stop the timer and forget its sink.
    --@param none No arguments.
    --@return nil No return value.
    local function cancel()
        native.timer_stop(id)
        M.off("timer", id)
    end
    -- Fire the callback once on the first timer tick.
    --@param event table Native timer event (unused).
    --@return nil No return value.
    M.on("timer", id, function(event)
        cancel()
        callback()
    end)
    if not native.timer_start(id, milliseconds) then
        M.off("timer", id)
        error("could not start a timer")
    end
    return cancel
end

-- Register a sink receiving every event of one source and id.
--@param source string Event source ("http", "proc", "timer").
--@param id integer Handle id.
--@param sink function Called as sink(event).
--@return nil No return value.
function M.on(source, id, sink)
    sinks[source .. ":" .. id] = sink
end

-- Remove a sink.
--@param source string Event source.
--@param id integer Handle id.
--@return nil No return value.
function M.off(source, id)
    sinks[source .. ":" .. id] = nil
end

-- Route one native event that is not a user interface event.
--@param event table Event with source, type, id, number and optional data.
--@return boolean True when a sink or waiter consumed it.
--@effect Calls sinks and may resume coroutines.
function M.dispatch(event)
    if event.source == "tick" then return M.wake("tick:" .. event.id) end
    if event.source == "commit" then return M.wake("commit:" .. event.id, event) end
    local sink = sinks[event.source .. ":" .. event.id]
    if sink then
        sink(event)
        return true
    end
    return false
end

return M
