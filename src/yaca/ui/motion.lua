--[[
Author: WaterRun
Date: 2026-12-15
File: motion.lua
Description: Time-based logo poses for startup, idle glances, waiting and streamed speech. Uses at most one pending timer per visible mark and never queues one frame per token.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")
local M = {}

-- Restart only marks with an active animation when a desktop's policy changes.
--@metatable active_marks Visible marks and the last requested activity.
--@field __mode string Weak keys avoid retaining closed pages.
local active = setmetatable({}, { __mode = "k" })

-- Smoothly travel from zero to one with zero velocity at both ends.
--@param t number Fractional progress.
--@return number Clamped progress on the easing curve.
local function ease(t)
    t = math.max(0, math.min(1, t))
    return t * t * (3 - 2 * t)
end

-- Evaluate both faces at an elapsed time, including pauses between streamed text fragments.
--@param mode string Welcome, About orbit, chat activity, update search, result reaction or idle.
--@param elapsed integer Milliseconds since the current motion began.
--@param silence integer Milliseconds since the last visible fragment.
--@param side boolean|nil True for the satellite-led side question.
--@return number Satellite travel in turns.
--@return number Planet eyelid closure.
--@return number Satellite eyelid closure.
--@return number Gaze rotation in radians.
--@return number Planet mouth opening.
--@return number Satellite mouth opening.
--@return integer Milliseconds until the next frame, or zero for a stationary approval.
function M.pose(mode, elapsed, silence, side)
    local phase, blink, wink, glance, mouth, companion = 0, 0, 0, 0, 1, 1
    local delay = 16
    if mode == "about" then
        phase = (elapsed % 12800) / 12800
        blink = math.max(0, 1 - math.abs(elapsed % 4830 - 1650) / 115)
        wink = math.max(0, 1 - math.abs(elapsed % 5460 - 2020) / 115)
        delay = 33
    elseif mode == "welcome" and elapsed < 1280 then
        phase = ease(elapsed / 1280)
    elseif mode == "speaking" and silence < 520 then
        local wave = math.sin(math.pi * elapsed / 280)
        local envelope = 1 - ease((silence - 240) / 280)
        mouth = (1.34 + 0.14 * math.cos(elapsed / 140)) * wave * wave * envelope
        if side then
            companion, mouth = mouth, 0.5
            phase = 0.018 * math.sin(elapsed / 190) * envelope
        else
            companion = 0.75
        end
        glance = 0.18 * math.sin(elapsed / 490)
        blink = math.max(0, 1 - math.abs(elapsed % 4260 - 2320) / 95)
        wink = math.max(0, 1 - math.abs(elapsed % 5630 - 1280) / 95)
    elseif mode == "searching" then
        local cycle = elapsed % 3600
        -- Accelerate away, overshoot the original position and settle while the eye catches up.
        phase = 0.62 * ease(cycle / 1560) + 0.43 * ease((cycle - 1470) / 1420) - 0.05 * ease((cycle - 2780) / 820)
        glance = 0.64 * math.sin((cycle - 210) * math.pi / 1800) - 0.35
        blink = math.max(0, 1 - math.abs(cycle - 2220) / 94)
        wink = math.max(0, 1 - math.abs(cycle - 3050) / 88)
        mouth = 0.45 + 0.65 * math.sin(cycle * math.pi / 1800) ^ 2
        companion = 1 - wink
        delay = 24
    elseif (mode == "found" or mode == "current" or mode == "offline") and elapsed < 1500 then
        local age = elapsed / 1500
        local swing = math.sin(math.pi * age) * (1 - age)
        phase = mode == "found" and ease(age) or (mode == "current" and 0.14 or -0.075) * swing
        wink = math.max(0, 1 - math.abs(elapsed - 940) / 128)
        blink = math.max(0, 1 - math.abs(elapsed - (mode == "offline" and 770 or 420)) / 130)
        mouth = mode == "offline" and 1 - 0.95 * swing or 1 + swing
        glance = (mode == "offline" and 2.2 or -0.9) * swing
        companion = 1 - wink
        delay = 24
    elseif mode == "approval" then
        glance, mouth, companion, delay = 1.15, 0.2, 0.3, 0
    elseif mode == "waiting" then
        -- Avoid a flash of motion for a warm cache hit or a brief pause between words.
        local period = side and 2600 or 3200
        phase = math.max(0, elapsed - 250) % period / period
        glance = 0.08 * math.sin(elapsed / 730)
        blink = math.max(0, 1 - math.abs(elapsed % 4160 - 1720) / 110)
        wink = math.max(0, 1 - math.abs(elapsed % 5160 - 2050) / 110)
        mouth, companion = 0.5, 0.45
        delay = elapsed < 250 and 250 - elapsed or 32
    else
        local period = mode == "welcome" and 7600 or 10400
        local offset = mode == "welcome" and 1280 or mode == "idle" and 0 or 1500
        local tick = (elapsed - offset) % period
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

-- Choose the expression for a quiet stream from its own window's request state.
--@param view table Primary chat or side question. The latter never inherits the primary busy flag.
--@return string Approval, waiting or idle activity.
function M.quiet(view)
    if view.approval then return "approval" end
    if view.side then return view.active and "waiting" or "idle" end
    return view.busy and "waiting" or "idle"
end

-- Detach any pending timer when leaving a state or closing a window.
--@param view table Main view holding the animation cancellation callback.
--@return nil No return value.
--@effect Stops one native timer and forgets the current mode.
function M.stop(view)
    active[view] = nil
    if view.stop_motion then view.stop_motion() end
    if view.clear_tone then view.clear_tone() end
    view.stop_motion, view.motion, view.clear_tone, view.tone = nil, nil, nil, 0
end

-- Change expression or extend speech while new text arrives.
--@param view table Main view with logo handle and motion preference.
--@param mode string Requested activity, including welcome, search, waiting, speaking, approval or idle.
--@return nil No return value.
--@effect Samples the current clock and schedules only the next required logo repaint.
function M.set(view, mode)
    if not view.shown or view.minimized then return end
    if view.welcome and view.indexing and not view.busy then mode = "searching" end
    if view.approval then mode = "approval" end
    if view.reduced and view.motion == "static" then return end
    local now = native.now_ms()
    if mode == "speaking" then view.last_word = now end
    if view.motion == mode and mode ~= "welcome" then return end
    local previous = view.motion and view.pose and view.pose[1] or 0
    local offset = (previous + 0.5) % 1 - 0.5
    local settle = mode ~= "welcome" and mode ~= "searching" and math.abs(offset) > 0.001
    M.stop(view)
    if view.reduced then
        view.motion = "static"
        view.pose = nil
        native.ui_orbit(view.hero, 0, 0, 0, 0, 1, 1, 0, view.side)
        return
    end
    view.motion, active[view] = mode, mode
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
            M.set(view, M.quiet(view))
            return
        end
        local turn, blink, wink, gaze, mouth, companion, delay = M.pose(mode, elapsed, silence, view.side)
        if settle and elapsed < 240 then
            turn = turn + offset * (1 - ease(elapsed / 240))
            delay = 24
        end
        local look = mode == "approval" and 0 or (view.gaze or 0)
        local enabled, remote, held = native.ui_orbit(view.hero, turn, blink, wink, gaze + look,
            mouth, companion, view.tone or 0, view.side, mode == "approval")
        if not held then view.pose = { turn, blink, wink, gaze, mouth, companion } end
        if held then delay = 100 end
        if enabled and delay > 0 then
            local cost = (native.now_ms() - tick) & 0xffffffff
            view.stop_motion = sched.after(math.max(10, math.max(remote and 42 or 16, delay) - cost), frame)
        end
    end
    frame()
end

-- Re-evaluate visible marks after a local/remote session or accessibility transition.
--@param none Reads the weak set of active marks, including secondary top-level windows.
--@return nil No return value.
--@effect Cancels old timers and samples each active mark under the new native policy.
function M.reapply()
    local snapshot = {}
    for view, mode in pairs(active) do snapshot[view] = mode end
    for view, mode in pairs(snapshot) do
        M.stop(view)
        M.set(view, mode)
    end
end

-- React to input or a status change without adding a repeating animation timer.
--@param view table Visible mark and cached animation pose.
--@param gaze number|nil Small pupil adjustment in radians.
--@param tone integer|nil Temporary failure, attention or muted tint.
--@return nil No return value.
--@effect Repaints the current pose only and restores the regular palette after a brief indication.
function M.react(view, gaze, tone)
    if not view or not view.hero or not view.shown or view.reduced or view.minimized then return end
    if view.motion == "approval" then return end
    if gaze then view.gaze = math.max(-1.3, math.min(1.3, gaze)) end
    if tone then
        view.tone = tone
        if view.clear_tone then view.clear_tone() end
        -- Return to the primary blue after the brief status feedback.
        --@param none Uses this mark only.
        --@return nil No return value.
        --@effect Clears the tint unless the view was already retired.
        view.clear_tone = sched.after(1250, function()
            view.clear_tone, view.tone = nil, 0
            M.react(view)
        end)
    end
    local p = view.pose or { 0, 0, 0, 0, 1, 1 }
    native.ui_orbit(view.hero, p[1], p[2], p[3], p[4] + (view.gaze or 0), p[5], p[6], view.tone or 0, view.side)
end

return M
