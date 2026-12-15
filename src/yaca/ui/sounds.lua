--[[
Author: WaterRun
Date: 2026-12-15
File: sounds.lua
Description: Settings page for notification cues: the master switch that applies after a restart, the volume, and four groups of events in two columns, each with a switch and a preview button.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local config = require("yaca.config")
local sound = require("yaca.sound")
local i18n = require("yaca.i18n")
local t = i18n.t
local M = {}

-- Build the sounds page inside the settings tab.
--@param owner table Settings section that owns the form.
--@param app table Application with shared preferences.
--@param saved function Applies committed preferences to open pages.
--@return integer Form handle.
--@effect Writes the configuration whenever a switch or the volume changes.
function M.show(owner, app, saved)
    local settings = app.settings
    local form = kit.form(owner, { text = t("sounds_title"), resize = true, min_width = 560, min_height = 397 })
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
    -- Give the four event groups aligned preview buttons and balance their row counts.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Positions every control of the page.
    kit.reflow(form, function(w, h)
        local zh = i18n.language == "zh"
        local wide = w >= (zh and 703 or 936)
        local top = (zh or w >= 632) and 101 or 117
        local x, y, span = kit.group(form, 1, t("sounds_title"), 12, 6, w - 24, top - 14)
        local sx = x + (zh and 172 or 218)
        kit.place(enabled, x, y + 2, sx - x - 8, 25)
        kit.place(note, x, y + 32, span, top - 69)
        local slider_w = math.min(407, x + span - sx - 125)
        kit.place(volume_label, sx, y + 4, 62, 23)
        kit.place(volume, sx + 65, y - 3, slider_w, 33)
        kit.place(amount, sx + 70 + slider_w, y + 4, 52, 23)
        local columns = wide and 3 or 2
        local column = (w - 12) // columns
        local longest = wide and math.max(#groups[1].rows, #groups[2].rows, #groups[3].rows)
        local count = wide and longest + (#groups[4].rows + 2) // 3
            or math.max(#groups[1].rows + #groups[2].rows, #groups[3].rows + #groups[4].rows)
        local pitch = math.max(27, math.min(35, (h - top - 78) // count))
        local tops = { top, top, top }
        local button = zh and 61 or 80
        for g, group in ipairs(groups) do
            local multi = wide and g == 4
            local side = wide and (multi and 1 or g) or (g <= 2 and 1 or 2)
            local start = multi and top + 39 + longest * pitch or tops[side]
            local lines = multi and (#group.rows + 2) // 3 or #group.rows
            local height = 29 + lines * pitch
            local gx, gy = kit.group(form, g + 1, group.title, 12 + (side - 1) * column, start,
                multi and w - 24 or column - 12, height)
            for i, row in ipairs(group.rows) do
                local left = gx + (i - 1) // lines * column
                local line = gy + (i - 1) % lines * pitch
                kit.place(row.check, left, line, column - 39 - button, 25)
                kit.place(row.play, left + column - 36 - button, line, button, 25)
            end
            tops[side] = start + height + 10
        end
        native.ui_extent(form, top + 78 + count * 27)
    end)
    kit.on(form, "reload", reload)
    reload()
    kit.show_modal(form, owner)
    native.ui_focus(enabled)
    return form
end

return M
