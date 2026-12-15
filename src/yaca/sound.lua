--[[
Author: WaterRun
Date: 2026-12-15
File: sound.lua
Description: Synthesized task, action, conversation and application cues. Volume and individual switches apply immediately. The master switch is sampled at startup.
]]

local native = require("yaca.native")

local M = {
    groups = {
        { "sound_group_task", { "done", "background", "failed", "stopped", "truncated" } },
        { "sound_group_action", { "approval", "allowed", "denied", "step_failed" } },
        { "sound_group_chat", { "sent", "reply", "answer", "compacted" } },
        { "sound_group_app", { "notice", "question", "warning", "update", "connection_ok", "connection_failed",
            "copied", "backup", "ssh_connect", "ssh_reject", "ssh_disconnect" } },
    },
    events = {},
    -- Frequent confirmations that would sound on almost every action stay off until chosen.
    quiet = { sent = true, reply = true, answer = true, compacted = true, copied = true },
}
for _, group in ipairs(M.groups) do
    for _, event in ipairs(group[2]) do M.events[#M.events + 1] = event end
end

-- Name of an event's key in the [Sound] section of config.ini.
--@param event string Event identifier such as "step_failed".
--@return string INI key such as "StepFailed".
function M.key(event)
    return (event:gsub("^%l", string.upper):gsub("_(%l)", string.upper))
end

-- Bind the live preferences that every later cue reads.
--@param settings table Application preferences, including the startup snapshot in the window.
--@return nil No return value.
--@effect Replaces the module's preference reference.
function M.attach(settings)
    M.settings = settings
end

-- Play the cue for an event when sounds were on at startup and the event is selected.
--@param event string One of M.events.
--@return boolean True when playback started.
--@effect Starts asynchronous audio output.
function M.play(event)
    local settings = M.settings
    if not settings then return false end
    local base = settings.startup or settings
    if base.sound_enabled == false or settings["sound_" .. event] == false then return false end
    return native.ui_sound(event, settings.sound_volume or 70) == true
end

-- Give every message box a cue from the same set. One hook covers all call sites of ui_message.
--@param none Replaces the native function once.
--@return nil No return value.
--@effect A box that gets a yaca cue is shown without the Windows sound; with yaca cues off, Windows plays its own.
function M.messages()
    if M.message_box then return end
    local show = native.ui_message
    M.message_box = show
    -- Play the cue that matches the box, then show it.
    --@param owner integer|nil Owner window id.
    --@param title string Caption.
    --@param text string Body.
    --@param kind string|nil info, warning, error, yesno, yesnocancel, okcancel or restart.
    --@return string The button chosen.
    native.ui_message = function(owner, title, text, kind)
        local cue = (kind == "warning" or kind == "error") and "warning"
            or (kind == "yesno" or kind == "yesnocancel" or kind == "okcancel" or kind == "restart") and "question"
            or "notice"
        return show(owner, title, text, kind, M.play(cue))
    end
end

-- Play a cue from the settings page, regardless of the switches, so it can be judged first.
--@param event string One of M.events.
--@param volume integer Loudness from 1 to 100.
--@param button integer Preview button id for local playback timing feedback.
--@param pressed integer|nil Native performance-counter tick at pointer press, or zero for keyboard activation.
--@return boolean True when the preview worker accepted the request.
--@effect Replaces a pending audition without changing regular notifications.
function M.preview(event, volume, button, pressed)
    return native.ui_sound_preview(event, math.max(1, volume or 70), button, pressed)
end

return M
