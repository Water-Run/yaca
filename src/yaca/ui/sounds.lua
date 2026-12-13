--[[
Author: WaterRun
Date: 2026-12-13
File: sounds.lua
Description: Settings page for notification cues: the master switch that applies after a restart, the volume, and four groups of events in two columns, each with a switch and a preview button.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local config = require("yaca.config")
local sound = require("yaca.sound")
local t = require("yaca.i18n").t
local M = {}

-- Build the sounds page inside the settings tab.
--@param owner table Settings section that owns the form.
--@param app table Application with shared preferences.
--@param saved function Applies committed preferences to open pages.
--@return integer Form handle.
--@effect Writes the configuration whenever a switch or the volume changes.
function M.show(owner, app, saved)
    local settings = app.settings
    local form = kit.form(owner, { text = t("sounds_title"), resize = true, min_width = 560, min_height = 552 })
    local enabled = kit.create("check", form, { text = t("sound_enabled") })
    local note = kit.create("label", form, { small = true, muted = true })
    local volume_label = kit.create("label", form, { text = t("sound_volume") })
    local volume = kit.create("slider", form, { value = settings.sound_volume or 70, min = 0, max = 100, step = 10,
        default = 70 })
    local amount = kit.create("label", form, { right = true })
    local groups, rows = {}, {}
    for g, group in ipairs(sound.groups) do
        local members = {}
        for _, event in ipairs(group[2]) do
            local row = { event = event }
            row.check = kit.create("check", form, { text = t("sound_" .. event) })
            row.play = kit.create("button", form, { text = t("sound_preview"), tab = 4, symbol = "play" })
            native.ui_tip(row.check, t("sound_" .. event .. "_hint"))
            native.ui_tip(row.play, t("sound_preview") .. "  ·  " .. t("sound_" .. event))
            members[#members + 1], rows[#rows + 1] = row, row
        end
        groups[g] = { title = t(group[1]), rows = members }
    end
    -- Show the stored switches, the volume and whether the master switch waits for a restart.
    --@param none Reads the shared preferences.
    --@return nil No return value.
    --@effect Updates control states only.
    local function reload()
        native.ui_checked(enabled, settings.sound_enabled ~= false)
        local pending = settings.startup and settings.startup.sound_enabled ~= settings.sound_enabled
        native.ui_text(note, pending and "*  " .. t("restart_saved") or t("sound_note"))
        native.ui_text(enabled, t("sound_enabled") .. (pending and " *" or ""))
        native.ui_text(amount, (settings.sound_volume or 70) .. "%")
        for _, row in ipairs(rows) do native.ui_checked(row.check, settings["sound_" .. row.event] ~= false) end
    end
    -- Commit the visible choices.
    --@param event table|nil Control notification.
    --@return nil No return value.
    --@effect Saves the configuration and refreshes dependent pages.
    local function changed(event)
        local changes = { sound_enabled = native.ui_checked(enabled), sound_volume = native.ui_index(volume) }
        for _, row in ipairs(rows) do changes["sound_" .. row.event] = native.ui_checked(row.check) end
        local ok = config.change(settings, changes)
        reload()
        if ok then saved() end
    end
    -- Show the level while dragging and save it once the thumb settles.
    --@param event table Trackbar change.
    --@return nil No return value.
    --@effect Updates the label and schedules one write.
    kit.on(volume, "select", function(event)
        native.ui_text(amount, native.ui_index(volume) .. "%")
        kit.edited(owner, changed)
    end)
    kit.on(enabled, "click", changed)
    for _, row in ipairs(rows) do
        kit.on(row.check, "click", changed)
        -- Play this event's cue at the current volume, even while it is switched off.
        --@param event table Button click.
        --@return nil No return value.
        --@effect Starts asynchronous audio output.
        kit.on(row.play, "click", function(event) sound.preview(row.event, native.ui_index(volume)) end)
    end
    -- General switches on top, then tasks and actions on the left, conversation and application on the right.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Positions every control of the page.
    kit.reflow(form, function(w, h)
        local x, y, span = kit.group(form, 1, t("sounds_title"), 12, 6, w - 24, 144)
        kit.place(enabled, x, y + 2, span, 24)
        kit.place(note, x + 28, y + 28, span - 28, 40)
        kit.place(volume_label, x, y + 80, 131, 23)
        local slider_w = math.min(320, span - 201)
        kit.place(volume, x + 138, y + 72, slider_w, 33)
        kit.place(amount, x + 144 + slider_w, y + 80, 51, 23)
        local column = (w - 36) // 2
        local tops = { 162, 162 }
        for g, group in ipairs(groups) do
            local side = g <= 2 and 1 or 2
            local height = 30 + #group.rows * 34
            local gx, gy, gspan = kit.group(form, g + 1, group.title, 12 + (side - 1) * (column + 12), tops[side],
                column, height)
            for i, row in ipairs(group.rows) do
                local top = gy + (i - 1) * 34
                kit.place(row.check, gx, top + 2, gspan - 96, 26)
                kit.place(row.play, gx + gspan - 90, top + 2, 90, 26)
            end
            tops[side] = tops[side] + height + 10
        end
    end)
    kit.on(form, "reload", reload)
    reload()
    kit.show_modal(form, owner)
    native.ui_focus(enabled)
    return form
end

return M
