--[[
Author: WaterRun
Date: 2026-12-12
File: motion.lua
Description: Time-based logo poses for startup, idle glances, waiting and streamed speech. Uses at most one pending timer per visible mark and never queues one frame per token.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")
local M = {}

-- Smoothly travel from zero to one with zero velocity at both ends.
--@param t number Fractional progress.
--@return number Clamped progress on the easing curve.
local function ease(t)
    t = math.max(0, math.min(1, t))
    return t * t * (3 - 2 * t)
end

-- Evaluate both faces at an elapsed time, including pauses between streamed text fragments.
--@param mode string welcome, waiting, speaking or idle.
--@param elapsed integer Milliseconds since the current motion began.
--@param silence integer Milliseconds since the last visible fragment.
--@return number Satellite travel in turns.
--@return number Planet eyelid closure.
--@return number Satellite eyelid closure.
--@return number Gaze rotation in radians.
--@return number Planet mouth opening.
--@return number Satellite mouth opening.
--@return integer Milliseconds until another frame is needed.
function M.pose(mode, elapsed, silence)
    local phase, blink, wink, glance, mouth, companion = 0, 0, 0, 0, 1, 1
    local delay = 40
    if mode == "welcome" and elapsed < 1280 then
        phase = ease(elapsed / 1280)
    elseif mode == "speaking" and silence < 520 then
        local wave = math.sin(math.pi * elapsed / 280)
        local envelope = 1 - ease((silence - 240) / 280)
        mouth = (1.34 + 0.14 * math.cos(elapsed / 140)) * wave * wave * envelope
        companion = 0.4 + 0.6 * math.cos(math.pi * elapsed / 500) ^ 2
        glance = 0.18 * math.sin(elapsed / 490)
        blink = math.max(0, 1 - math.abs(elapsed % 4260 - 2320) / 95)
        wink = math.max(0, 1 - math.abs(elapsed % 5630 - 1280) / 95)
    elseif mode == "waiting" then
        phase = 0.055 * math.sin(elapsed / 840)
        glance = -0.8 * math.sin(elapsed / 730) ^ 2
        blink = math.max(0, 1 - math.abs(elapsed % 4160 - 1720) / 110)
        wink = math.max(0, 1 - math.abs(elapsed % 5160 - 2050) / 110)
        mouth = 0.3 + 0.4 * math.cos(elapsed / 260)
        delay = 66
    else
        local period = mode == "welcome" and 7600 or 10400
        local tick = (elapsed - (mode == "welcome" and 1280 or 0)) % period
        if tick < 1280 then
            blink = math.max(0, 1 - math.abs(tick - 360) / 90)
            wink = math.max(0, 1 - math.abs(tick - 680) / 90)
            glance = -1.35 * math.sin(math.pi * ease((tick - 160) / 1120)) ^ 2
            mouth = 1 - blink
            companion = 1 - wink
        else
            delay = period - tick
        end
    end
    return phase, blink, wink, glance, math.max(0, mouth), companion, delay
end

-- Detach any pending timer when leaving a state or closing a window.
--@param view table Main view holding the animation cancellation callback.
--@return nil No return value.
--@effect Stops one native timer and forgets the current mode.
function M.stop(view)
    if view.stop_motion then view.stop_motion() end
    view.stop_motion, view.motion = nil, nil
end

-- Change expression or extend speech while new text arrives.
--@param view table Main view with logo handle and motion preference.
--@param mode string welcome, idle, waiting or speaking.
--@return nil No return value.
--@effect Samples the current clock and schedules only the next required logo repaint.
function M.set(view, mode)
    if not view.shown then return end
    if view.reduced and view.motion == "static" then return end
    local now = native.now_ms()
    if mode == "speaking" then view.last_word = now end
    if view.motion == mode and mode ~= "welcome" then return end
    M.stop(view)
    if view.reduced then
        view.motion = "static"
        native.ui_orbit(view.hero, 0)
        return
    end
    view.motion = mode
    -- Sample the current clock, skipping missed frames on slow systems or after standby.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Advances the active pose and arms a single one-shot timer if motion is enabled.
    local function frame()
        view.stop_motion = nil
        local tick = native.now_ms()
        local silence = (tick - (view.last_word or now)) & 0xffffffff
        local elapsed = (tick - now) & 0xffffffff
        if mode == "speaking" and silence >= 520 then
            M.set(view, view.busy and "waiting" or "idle")
            return
        end
        local turn, blink, wink, gaze, mouth, companion, delay = M.pose(mode, elapsed, silence)
        if native.ui_orbit(view.hero, turn, blink, wink, gaze, mouth, companion) then
            view.stop_motion = sched.after(delay, frame)
        end
    end
    frame()
end

return M
