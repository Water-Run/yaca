--[[
Author: WaterRun
Date: 2027-01-02
File: web.lua
Description: Web tool preferences: switch the model's search and fetch tools on or off, choose the search provider and the remote extractor, and store the provider keys in config.ini.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local kit = require("yaca.ui.kit")
local util = require("yaca.util")
local web = require("yaca.web")
local t = require("yaca.i18n").t
local M = {}

-- Return the position of a stored preference in its ordered list, defaulting to the first entry.
--@param list table Ordered allowed values.
--@param value string|nil Stored value.
--@return integer One-based index.
local function position(list, value)
    for index, item in ipairs(list) do if item == value then return index end end
    return 1
end

-- Build the web page inside the settings tab.
--@param owner table Settings section that owns the form.
--@param app table Application with shared preferences.
--@param saved function Applies committed preferences to open pages.
--@return nil No return value.
--@effect Writes the configuration when a switch or provider changes, or shortly after a key is edited.
function M.show(owner, app, saved)
    local settings = app.settings
    local form = kit.form(owner, { text = t("web_title"), resize = true, min_width = 560, min_height = 466 })
    local search_on = kit.create("check", form, { text = t("web_search_enable"), tip = t("web_search_hint") })
    local search_label = kit.create("label", form, { text = t("web_search_engine") })
    local search_combo = kit.create("combo", form, { tip = t("web_search_hint") })
    local fetch_on = kit.create("check", form, { text = t("web_fetch_enable"), tip = t("web_fetch_hint") })
    local remote_label = kit.create("label", form, { text = t("web_remote") })
    local remote_combo = kit.create("combo", form, { tip = t("web_remote_hint") })
    local key_labels, key_edits = {}, {}
    local keys = { { "web_anysearch_key", "web_anysearch_key" }, { "web_tavily_key", "web_tavily_key" },
        { "web_jina_key", "web_jina_key" } }
    for index, item in ipairs(keys) do
        key_labels[index] = kit.create("label", form, { text = t(item[2]) })
        key_edits[index] = kit.create("edit", form, { text = settings[item[1]] or "", password = true, eye = true })
    end
    local keys_hint = kit.create("label", form, { text = t("web_keys_hint"), small = true, muted = true })
    local hint = kit.create("label", form, { text = t("web_hint"), small = true, muted = true })
    local engine_options, remote_options = {}, {}
    for _, name in ipairs(web.ENGINES) do engine_options[#engine_options + 1] = t("web_engine_" .. name) end
    for _, name in ipairs(web.REMOTES) do remote_options[#remote_options + 1] = t("web_remote_" .. name) end
    native.ui_checked(search_on, settings.web_search ~= false)
    native.ui_checked(fetch_on, settings.web_fetch ~= false)
    kit.items(search_combo, engine_options, position(web.ENGINES, settings.web_engine))
    kit.items(remote_combo, remote_options, position(web.REMOTES, settings.web_remote))
    -- Commit every control together so the advertised tools always match the stored values.
    --@param event table|nil Control notification.
    --@return nil No return value.
    --@effect Saves the configuration and refreshes the open chats.
    local function commit(event)
        local changes = {
            web_search = native.ui_checked(search_on), web_fetch = native.ui_checked(fetch_on),
            web_engine = web.ENGINES[native.ui_index(search_combo)] or "auto",
            web_remote = web.REMOTES[native.ui_index(remote_combo)] or "auto",
        }
        for index, item in ipairs(keys) do changes[item[1]] = util.trim(native.ui_text(key_edits[index])) end
        local ok, err = config.change(settings, changes)
        kit.verdict(hint, t("web_hint"), not ok and err or nil)
        if ok then saved() end
    end
    -- Coalesce typing in a key field before writing the INI.
    --@param event table Native text edit.
    --@return nil No return value.
    --@effect Replaces the previous delayed commit.
    local function edit(event) kit.edited(owner, commit) end
    kit.on(search_on, "click", commit)
    kit.on(fetch_on, "click", commit)
    kit.on(search_combo, "select", commit)
    kit.on(remote_combo, "select", commit)
    for _, id in ipairs(key_edits) do kit.on(id, "change", edit) end
    -- Stack the switches, provider choices and key fields; long hints wrap within the width.
    --@param w integer Logical page width.
    --@param h integer Logical page height.
    --@return nil No return value.
    --@effect Positions all controls inside a single scrolling column.
    kit.reflow(form, function(w, h)
        local x, span = 16, w - 32
        local y = 12
        -- Place one control on its own row and advance the cursor.
        --@param id integer Control handle.
        --@param height integer Row height in logical pixels.
        --@return nil No return value.
        --@effect Updates the local layout cursor.
        local function row(id, height) kit.place(id, x, y, span, height) y = y + height + 6 end
        -- Place a labelled provider choice on one row and advance the cursor.
        --@param label integer Label handle.
        --@param combo integer Combo box handle.
        --@return nil No return value.
        --@effect Updates the local layout cursor.
        local function choice(label, combo)
            kit.place(label, x, y + 4, 196, 24)
            kit.place(combo, x + 200, y, span - 200, 30)
            y = y + 36
        end
        row(search_on, 26)
        choice(search_label, search_combo)
        y = y + 8
        row(fetch_on, 26)
        choice(remote_label, remote_combo)
        y = y + 8
        for index in ipairs(keys) do
            row(key_labels[index], 22)
            row(key_edits[index], 30)
        end
        row(keys_hint, 34)
        row(hint, 42)
        native.ui_extent(form, y + 30)
    end)
    kit.show_modal(form, owner)
    return form
end

return M
