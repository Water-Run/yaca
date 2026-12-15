--[[
Author: WaterRun
Date: 2026-12-15
File: sounds.lua
Description: Four adaptive groups of notification settings with per-event switches and playback, live volume and a master switch applied at startup.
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
    local form = kit.form(owner, { text = t("sounds_title"), resize = true, min_width = 510, min_height = 397 })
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
            row.tip = t("sound_preview") .. "  ·  " .. t("sound_" .. event)
            native.ui_tip(row.play, row.tip)
            members[#members + 1], rows[#rows + 1] = row, row
        end
        groups[g] = { title = t(group[1]), rows = members }
    end
    -- Release the warm preview device when the property sheet changes or closes.
    --@param visible boolean Whether this section is active.
    --@return nil No return value.
    --@effect Opens or retires the preview device asynchronously.
    function owner.visibility(visible)
        native.ui_sound_preview(visible)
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
    --@effect Shows the selected volume without changing playback during the drag.
    kit.track(owner, volume, "select", function(event)
        native.ui_text(amount, native.ui_index(volume) .. "%")
    end, changed)
    kit.on(enabled, "click", changed)
    for _, row in ipairs(rows) do
        kit.on(row.check, "click", changed)
        -- Play this event's cue at the current volume, even while it is switched off.
        --@param event table Button click.
        --@return nil No return value.
        --@effect Starts asynchronous audio output.
        kit.on(row.play, "click", function(event)
            sound.preview(row.event, native.ui_index(volume), row.play, event.number)
        end)
        -- Display a measurement only when the shared endpoint actually consumed cue frames.
        --@param event table Microseconds from press to observed consumption and the submitted cue id.
        --@return nil No return value.
        --@effect Updates this button's tooltip only, leaving the restart notice and selected volume intact.
        kit.on(row.play, "preview_start", function(event)
            if event.data == row.event then
                native.ui_tip(row.play, row.tip .. "\r\n" .. t("sound_latency", (event.number + 500) // 1000))
            end
        end)
    end
    -- Give the four event groups aligned preview buttons and balance their row counts.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Positions every control of the page.
    kit.reflow(form, function(w, h)
        local zh = i18n.language == "zh"
        local wide = w >= (zh and 703 or 728)
        local top = wide and 90 or (zh or w >= 632) and 101 or 117
        local x, y, span = kit.group(form, 1, t("sounds_title"), 12, 6, w - 24, top - 14)
        local sx = x + (zh and 172 or 218)
        kit.place(enabled, x, y + 2, sx - x - 8, 25)
        kit.place(note, x, y + 32, span, top - 69)
        local slider_w = math.min(407, x + span - sx - 125)
        kit.place(volume_label, sx, y + 4, 62, 23)
        kit.place(volume, sx + 65, y - 3, slider_w, 33)
        kit.place(amount, sx + 70 + slider_w, y + 4, 52, 23)
        local columns = wide and 3 or 2
        local button = zh and 61 or 56
        local lower_cols = w >= (zh and 916 or 954) and 4 or columns
        local upper_rows = math.max(#groups[1].rows, #groups[2].rows, #groups[3].rows)
        local lines = {}
        for i, group in ipairs(groups) do
            local n = i > 3 and lower_cols or 1
            lines[i] = (#group.rows + n - 1) // n
        end
        local row_count = (wide and upper_rows or math.max(lines[1] + lines[2], lines[3])) + lines[4]
        local headers = (wide and 2 or 3) * 34 + 3
        local pitch = math.max(25, math.min(34, (h - top - headers) // row_count))
        local first = (w - 12) // columns
        local lower_top = top + 34 + upper_rows * pitch
        if not wide then lower_top = top + 68 + math.max(lines[1] + lines[2], lines[3]) * pitch end
        for i, group in ipairs(groups) do
            local side = wide and (i - 1) or (i == 3 and 1 or 0)
            local start = not wide and i == 2 and top + 34 + lines[1] * pitch or top
            local step, width = first, first - 12
            if i > 3 then
                start = lower_top
                lower_top = start + 34 + lines[i] * pitch
                side, step, width = 0, (w - 12) // lower_cols, w - 24
            end
            local gx, gy = kit.group(form, i + 1, group.title, 12 + side * first, start, width, 27 + lines[i] * pitch)
            for index, row in ipairs(group.rows) do
                local cell = index - 1
                if i == 4 and lower_cols >= 3 and row.event:match("^ssh_") then
                    cell = (lower_cols - 1) * lines[i] + index - (#group.rows - 2)
                end
                local left = gx + cell // lines[i] * step
                local line = gy + cell % lines[i] * pitch
                kit.place(row.check, left, line, step - 39 - button, 25)
                kit.place(row.play, left + step - 36 - button, line, button, 25)
            end
        end
        native.ui_extent(form, top + headers + row_count * 25)
    end)
    -- Pre-open the output before the first click on each visit, even with automatic sounds disabled.
    --@param event table|nil Reload event, absent at creation.
    --@return nil No return value.
    --@effect Queues device preparation and refreshes the controls.
    local function activate(event)
        owner.visibility(true)
        reload()
    end
    kit.on(form, "reload", activate)
    activate()
    kit.show_modal(form, owner)
    native.ui_focus(enabled)
    return form
end

return M
