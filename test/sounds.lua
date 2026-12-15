--[[
Author: WaterRun
Date: 2026-12-15
File: sounds.lua
Description: Check the actual PCM sent to Windows, including category timbres and the SSH two-pulse prefix, without opening an audio device.
]]

local test = ...
local render = require("yaca.test").sound_wave
local events = require("yaca.sound").events
local rate = 22050

-- Extract a time window from a mono WAVE image, excluding the end time.
--@param wave string Complete PCM WAVE image.
--@param start number First millisecond.
--@param stop number Millisecond just after the window.
--@return string Interleaved low and high sample bytes.
local function window(wave, start, stop)
    return wave:sub(45 + 2 * (start * rate // 1000), 44 + 2 * (stop * rate // 1000))
end

-- Measure peak amplitude and upward zero crossings without an FFT or sound driver.
--@param data string Little-endian 16-bit PCM bytes.
--@return integer Maximum absolute sample.
--@return integer Number of positive-going crossings, for comparing equal-duration intervals.
local function measure(data)
    local peak, count, previous = 0, 0, 0
    for i = 1, #data, 2 do
        local v = string.unpack("<i2", data, i)
        peak = math.max(peak, math.abs(v))
        if previous <= 0 and v > 0 then count = count + 1 end
        previous = v
    end
    return peak, count
end

-- Compare two equally long pieces of audio independently of their gain.
--@param a string First PCM interval.
--@param b string Second PCM interval.
--@return number Absolute normalized correlation, one for a scaled duplicate.
local function similarity(a, b)
    -- The product of the two energies can exceed a signed 64-bit integer.
    local xy, xx, yy = 0.0, 0.0, 0.0
    for i = 1, #a, 2 do
        local x, y = string.unpack("<i2", a, i), string.unpack("<i2", b, i)
        xy, xx, yy = xy + x * y, xx + x * x, yy + y * y
    end
    return math.abs(xy) / math.sqrt(xx * yy)
end

-- Exercise all registered cues with the renderer used by both playback and preview.
--@param none Uses the event catalogue and the test-only WAVE reader.
--@return nil No return value.
--@error Rejects missing events, duplicates, invalid headers, clicks, clipping or a broken volume control.
test("notification PCM levels and fades", function()
    local seen = {}
    assert(#events == 24 and not pcall(render, "invalid", 100))
    for _, event in ipairs(events) do
        local wave = render(event, 100)
        assert(wave:sub(1, 4) == "RIFF" and wave:sub(9, 16) == "WAVEfmt " and wave:sub(37, 40) == "data", event)
        local format, channels, hz = string.unpack("<I2I2I4", wave, 21)
        assert(format == 1 and channels == 1 and hz == rate and string.unpack("<I2", wave, 35) == 16, event)
        assert(string.unpack("<I4", wave, 5) == #wave - 8 and string.unpack("<I4", wave, 41) == #wave - 44, event)
        assert(#wave > 44 and #wave < 44 + rate * 2 and not seen[wave], event)
        seen[wave] = true
        assert(wave:sub(45, 46) == "\0\0" and wave:sub(-2) == "\0\0", event)
        local peak = measure(wave:sub(45))
        assert(peak > 4000 and peak < 30000, event)
        assert(math.abs(measure(render(event, 50):sub(45)) * 2 - peak) <= 10, event)
        assert(measure(render(event, 0):sub(45)) == 0, event)
    end
end)

-- Match equal-pitch openings across categories to catch substitutions of a single common instrument.
--@param none Uses two pairs starting at 523 Hz and 440 Hz, plus the ascending chat sound.
--@return nil No return value.
--@error Rejects near-identical waveforms, a lost percussive decay or a flat conversation tone.
test("notification family contrast", function()
    local bell, reed = render("done", 70), render("update", 70)
    local block, steady = render("approval", 70), render("connection_ok", 70)
    assert(similarity(window(bell, 12, 78), window(reed, 12, 78)) < .95)
    assert(similarity(window(block, 3, 60), window(steady, 3, 60)) < .90)
    assert(measure(window(block, 1, 21)) > 8 * measure(window(block, 56, 76)))
    local drop = render("sent", 70)
    local _, low = measure(window(drop, 6, 30))
    local _, high = measure(window(drop, 52, 76))
    assert(high > low * 1.3)
end)

-- Verify an identical two-pulse call sign, then a rise, two low pulses or a continuous fall.
--@param none Uses the three application-group SSH notifications.
--@return nil No return value.
--@error Rejects a missing prefix, reused call sign or ambiguous outcome.
test("SSH audible prefix and endings", function()
    local up, no, down = render("ssh_connect", 70), render("ssh_reject", 70), render("ssh_disconnect", 70)
    local prefix = window(up, 0, 130)
    for _, event in ipairs(events) do
        assert((window(render(event, 70), 0, 130) == prefix) == (event:sub(1, 4) == "ssh_"), event)
    end
    assert(measure(window(up, 4, 30)) > 2000 and measure(window(up, 40, 53)) == 0)
    assert(measure(window(up, 60, 88)) > 2000 and measure(window(up, 96, 130)) == 0)
    local _, first = measure(window(up, 140, 170))
    local _, last = measure(window(up, 204, 234))
    assert(last > first * 1.3)
    local _, high = measure(window(down, 145, 190))
    local _, low = measure(window(down, 293, 338))
    assert(high > low * 1.6 and measure(window(down, 227, 261)) > 1000)
    local a, left = measure(window(no, 145, 206))
    local b, right = measure(window(no, 275, 336))
    assert(a > 2000 and b > 2000 and measure(window(no, 227, 261)) == 0)
    assert(math.abs(left - right) <= 1 and left < 30)
end)
