--[[
Author: WaterRun
Date: 2026-12-12
File: appearance.lua
Description: Resolves local light hours, including intervals spanning midnight. Only scheduled mode needs a one-shot clock timer.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")

local M = { modes = { "time", "light", "dark" }, default_start = "07:15", default_end = "18:45" }

-- Parse a 24-hour local time, tolerating a single hour digit and surrounding spaces.
--@param value string Time typed in the settings dialog or read from the portable INI.
--@return integer|nil Minutes since midnight, or nil on malformed or out-of-range input.
function M.minutes(value)
    local hour, minute = value:match("^%s*(%d%d?):(%d%d)%s*$")
    if not hour or tonumber(hour) >= 24 or tonumber(minute) >= 60 then return nil end
    return tonumber(hour) * 60 + tonumber(minute)
end

-- Normalize both lighting boundaries together so a broken schedule cannot persist.
--@param start string First minute of the light interval.
--@param finish string First minute of the dark interval.
--@return string|nil Canonical light start or nil if either boundary is invalid or both are equal.
--@return string|nil Canonical light end or nil on validation failure.
function M.schedule(start, finish)
    local a, b = M.minutes(start), M.minutes(finish)
    if not a or not b or a == b then return nil, nil end
    return string.format("%02d:%02d", a // 60, a % 60), string.format("%02d:%02d", b // 60, b % 60)
end

-- Determine the palette at a local wall-clock minute.
--@param settings table Validated theme, light_start and light_end.
--@param now integer Local number of minutes since midnight.
--@return boolean True for dark colors.
function M.dark(settings, now)
    if settings.theme ~= "time" then return settings.theme == "dark" end
    local a, b = M.minutes(settings.light_start), M.minutes(settings.light_end)
    if a < b then return now < a or now >= b end
    return now >= b and now < a
end

-- Remove the clock callback before reconfiguration or shutdown.
--@param app table Controller owning the optional timer cancellation function.
--@return nil No return value.
--@effect Stops the native timer and releases its callback.
function M.stop(app)
    if app.cancel_clock then app.cancel_clock() end
    app.cancel_clock = nil
end

-- Recheck the wall clock on minute boundaries, also handling a clock change or wake from sleep.
--@param app table Application with loaded settings.
--@return nil No return value.
--@effect Updates visible windows and schedules one timer only for automatic mode.
function M.apply(app)
    M.stop(app)
    local now = os.date("*t")
    app.dark = native.ui_theme(M.dark(app.settings, now.hour * 60 + now.min),
        app.settings.high_contrast, app.settings.text_scale or 100)
    if app.settings.theme == "time" then
        -- Re-read local time rather than counting elapsed minutes.
        --@param none No arguments.
        --@return nil No return value.
        --@effect Reapplies the active schedule and arms the next minute timer.
        app.cancel_clock = sched.after(math.max(1, 60 - now.sec) * 1000, function()
            app.cancel_clock = nil
            M.apply(app)
        end)
    end
end

return M
