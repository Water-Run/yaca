--[[
Author: WaterRun
Date: 2026-12-13
File: probe.lua
Description: Shared, explicit model connection checks. Send a synthetic ping without tools or chat data and measure the entire streamed response with the monotonic clock.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local catalog = require("yaca.providers.catalog")
local model = require("yaca.model")
local sched = require("yaca.sched")
local t = require("yaca.i18n").t
local M = {}
local results = {}

-- Return the volatile status of one exact connection, including credential and proxy identity.
--@param settings table Active connection settings.
--@return table Result record with state and display text.
function M.get(settings)
    return results[catalog.key(settings, true)] or { flag = 0, text = t("test") }
end

-- Keep the compact lamp clickable with a localized accessible caption and a latency tooltip.
--@param button integer Native action handle.
--@param state table Current test state.
--@return nil No return value.
--@effect Updates the button without changing focus or model selection.
function M.paint(button, state)
    native.ui_flag(button, state.flag)
    local label = state.elapsed and state.flag ~= 3 and (t("retest") .. "  " .. state.text) or state.text
    native.ui_text(button, label)
    native.ui_tip(button, state.flag == 0 and t("test") or t("test") .. "  ·  " .. label)
    native.ui_enable(button, state.flag ~= 4)
end

-- Run a cancellable test against the specified configuration snapshot.
--@param settings table Validated connection fields.
--@param changed function Receives a result record with flag, text, detail and elapsed milliseconds.
--@return function Detaches the listener and cancels unfinished work.
--@effect Uses one anonymous test message, never conversation context or permission tools.
function M.run(settings, changed)
    local key, start = catalog.key(settings, true), native.now_ms()
    local request, stopped
    local snapshot = config.model(settings)
    snapshot.timeout_ms = math.min(30000, snapshot.timeout_ms)
    local state = { flag = 4, text = t("checking"), detail = t("testing") }
    changed(state)
    -- Publish a terminal result only while this view still owns its test.
    --@param reply table|nil Completed model response.
    --@param err string|nil Transport or protocol error.
    --@return nil No return value.
    --@effect Updates latency and status for the originating identity only.
    local function finish(reply, err)
        request = nil
        if stopped then return end
        local elapsed = (native.now_ms() - start) & 0xffffffff
        state.elapsed = elapsed
        state.flag = reply and (elapsed <= 1500 and 1 or 2) or 3
        state.text = reply and (elapsed .. " ms") or t("probe_failed")
        state.detail = reply and t("probe_ok", elapsed) or t("test_failed", require("yaca.failure").explain(err))
        results[key] = state
        changed(state)
        require("yaca.sound").play(reply and "connection_ok" or "connection_failed")
    end
    -- Track the native network id separately from a running chat.
    --@param id integer Native HTTP worker.
    --@return nil No return value.
    --@effect Saves the worker for cancellation.
    local function started(id) request = id end
    -- Send a single synthetic message using the form snapshot.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Waits inside a scheduler coroutine and reports the final status.
    local function run()
        finish(model.complete(snapshot, "Reply with the single word OK.",
            { { role = "user", content = "ping" } }, {}, { on_start = started }))
    end
    -- Convert a failed coroutine into a regular test result.
    --@param message string Scheduler error.
    --@return nil No return value.
    --@effect Releases the busy state.
    local function failed(message) finish(nil, message) end
    sched.spawn(run, failed)
    -- Detach a retired test page before its native handles are reused.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Cancels the active network request and forgets unfinished cached state.
    return function()
        stopped = true
        if request then native.http_cancel(request) end
    end
end

return M
