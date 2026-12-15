--[[
Author: WaterRun
Date: 2026-12-15
File: prompts.lua
Description: Settings page for the system prompt: the working approach, standing rules that can be switched on or off, the context compaction threshold, and a read-only view of what yaca tells the model about this computer. Prompt changes apply after a restart, so the prompt stays identical during a run; the threshold applies at once.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local config = require("yaca.config")
local prompt = require("yaca.agent.prompt")
local i18n = require("yaca.i18n")
local t = i18n.t
local M = {}

-- Find the position of a value in a list.
--@param list table Array.
--@param value any Wanted entry.
--@return integer One-based index, or 1 when absent.
local function position(list, value)
    for i, item in ipairs(list) do if item == value then return i end end
    return 1
end

-- Build the prompt page inside the settings tab.
--@param owner table Settings section that owns the form.
--@param app table Application with shared preferences.
--@param saved function Applies committed preferences to open pages.
--@return integer Form handle.
--@effect Writes the configuration whenever a choice changes; the running prompt is unchanged until a restart.
function M.show(owner, app, saved)
    local settings = app.settings
    local form = kit.form(owner, { text = t("prompts_title"), resize = true, min_width = 510, min_height = 440 })
    local style = kit.radios(form, config.styles, position(config.styles, settings.prompt_style))
    local style_help = kit.create("label", form, { small = true, muted = true })
    for i, id in ipairs(style) do
        local key = config.styles[i]
        native.ui_tip(id, t("style_" .. key) .. "\r\n" .. t("team_" .. key))
    end
    local rules = {}
    for i, rule in ipairs(prompt.RULES) do
        rules[i] = { key = rule[1], check = kit.create("check", form, { text = t("rule_" .. rule[1]) }) }
        native.ui_tip(rules[i].check, rule[3])
    end
    local threshold_label = kit.create("label", form, { text = t("compact_threshold") })
    local threshold = kit.create("slider", form, { min = 50, max = 95, value = settings.compact_percent or config.COMPACT_PERCENT,
        tick = 5, default = config.COMPACT_PERCENT })
    local threshold_value = kit.create("label", form, { right = true })
    local threshold_note = kit.create("label", form, { text = t("compact_note"), small = true, muted = true })
    native.ui_text(threshold_value, (settings.compact_percent or config.COMPACT_PERCENT) .. "%")
    local environment = kit.create("multiline", form, { readonly = true })
    local note = kit.create("label", form, { small = true, muted = true })
    local restart = kit.create("button", form, { text = t("restart") })
    -- Apply a pending prompt change only through the ordinary checked restart command.
    --@param event table User click.
    --@return nil No return value.
    --@effect Checks for active jobs and unsaved work before presenting the restart confirmation.
    kit.on(restart, "click", function(event) app.menu(require("yaca.ui.window").MENU.restart) end)
    local _, info = prompt.system_line()
    local text = prompt.environment(info)
    native.ui_text(environment, ((text ~= "" and text or t("prompt_env_none")):gsub("\n", "\r\n")))
    -- Show the stored choices and whether they differ from the prompt in use.
    --@param none Reads the shared preferences and their startup snapshot.
    --@return nil No return value.
    --@effect Updates control states and the restart note.
    local function reload()
        local running = settings.startup and settings.startup.prompt or {}
        local pending = running.style ~= nil and (running.style ~= settings.prompt_style or running.user ~= settings.user_prompt)
        for i, row in ipairs(rules) do
            local chosen = settings.prompt_rules and settings.prompt_rules[row.key]
            if chosen == nil then chosen = prompt.RULES[i][2] end
            native.ui_checked(row.check, chosen)
            local was = running.rules and running.rules[row.key]
            if was == nil then was = prompt.RULES[i][2] end
            if was ~= chosen then pending = true end
        end
        native.ui_show(restart, pending)
        native.ui_text(style_help, (pending and "*  " or "") .. t("style_" .. settings.prompt_style))
        native.ui_text(note, pending and "*  " .. t("restart_saved") or t("prompt_restart_note"))
    end
    -- Commit the visible choices.
    --@param event table|nil Control notification.
    --@return nil No return value.
    --@effect Saves the configuration and refreshes dependent pages.
    local function changed(event)
        local chosen = {}
        for _, row in ipairs(rules) do chosen[row.key] = native.ui_checked(row.check) end
        local ok, err = config.change(settings, { prompt_style = config.styles[kit.radio_index(style)], prompt_rules = chosen })
        if not ok then native.ui_message(form, t("prompts_title"), tostring(err), "error") end
        reload()
        if ok then saved() end
    end
    -- Commit the last position, leaving the percentage display free to track a fast drag.
    --@param none Reads the current thumb position.
    --@return nil No return value.
    --@effect Writes a single threshold change, or restores the saved value on failure.
    local function save_threshold()
        local percent = native.ui_index(threshold)
        if percent == settings.compact_percent then return end
        local ok, err = config.change(settings, { compact_percent = percent })
        if ok then saved() return end
        local old = settings.compact_percent or config.COMPACT_PERCENT
        native.ui_index(threshold, old)
        native.ui_text(threshold_value, old .. "%")
        native.ui_message(form, t("compact_group"), tostring(err), "error")
    end
    -- Preview sliding, arrow-key changes and the reset gesture immediately.
    --@param event table Trackbar notification.
    --@return nil No return value.
    --@effect Displays the current compression threshold during the drag.
    kit.track(owner, threshold, "select", function(event)
        native.ui_text(threshold_value, native.ui_index(threshold) .. "%")
    end, save_threshold)
    for _, id in ipairs(style) do kit.on(id, "click", changed) end
    for _, row in ipairs(rules) do kit.on(row.check, "click", changed) end
    -- Fit rules in readable columns and give the remaining height to the environment text.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Positions every control of the page.
    kit.reflow(form, function(w, h)
        local zh = i18n.language == "zh"
        local compact = w < (zh and 640 or 712)
        local columns = w >= (zh and 681 or 735) and 3 or not zh and w < 560 and 1 or 2
        local rows = (#rules + columns - 1) // columns
        local step = w >= 920 and 32 or 28
        local style_h = compact and 94 or 79
        local x, y, span = kit.group(form, 1, t("prompt_style"), 12, 6, w - 24, style_h)
        local unit = math.min(span // #style, 152)
        local left = x
        -- Leave more room for Codewhale and OpenCode than for DSH and Pi.
        local adjustment = { 16, -16, 16, -16 }
        for i, id in ipairs(style) do
            local width = unit + (unit < 114 and adjustment[i] or 0)
            kit.place(id, left, y, width - 2, 25)
            left = left + width
        end
        kit.place(style_help, x, y + 29, span, style_h - 54)
        local top, rules_h = style_h + 14, 27 + rows * step
        x, y, span = kit.group(form, 2, t("prompt_rules"), 12, top, w - 24, rules_h)
        local pitch = (span + 8) // columns
        local middle = columns == 3 and not zh and math.max(0, 268 - pitch) or 0
        for i, row in ipairs(rules) do
            local column, line = (i - 1) // rows, (i - 1) % rows
            local extra = column == 1 and middle or column == 2 and -middle or 0
            kit.place(row.check, x + column * pitch + (column == 2 and middle or 0), y + line * step, pitch - 8 + extra, 26)
        end
        top = top + rules_h + 9
        local threshold_h = compact and 109 or 95
        x, y, span = kit.group(form, 3, t("compact_group"), 12, top, w - 24, threshold_h)
        local slider = math.min(532, span - 169)
        kit.place(threshold_label, x, y + 4, 96, 24)
        kit.place(threshold, x + 100, y, slider, 30)
        kit.place(threshold_value, x + 104 + slider, y + 4, 60, 24)
        kit.place(threshold_note, x, y + 33, span, threshold_h - 58)
        top = top + threshold_h + 9
        local footer = compact and 57 or 47
        local minimum = top + 91 + footer
        native.ui_extent(form, minimum)
        h = math.max(h, minimum)
        x, y, span = kit.group(form, 4, t("prompt_environment"), 12, top, w - 24, h - top - footer)
        kit.place(environment, x, y, span, h - y - footer - 6)
        kit.place(note, 24, h - footer + 3, w - 207, footer - 4)
        kit.place(restart, w - 174, h - footer + 2, 150, 32)
    end)
    kit.on(form, "reload", reload)
    reload()
    kit.show_modal(form, owner)
    native.ui_focus(style[1])
    return form
end

return M
