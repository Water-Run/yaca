--[[
Author: WaterRun
Date: 2027-01-02
File: network.lua
Description: Shared network proxy preferences for models, web tools and Lua http requests, with HTTP, HTTPS and SOCKS5 templates.
]]

local native = require("yaca.native")
local config = require("yaca.config")
local http = require("yaca.http")
local kit = require("yaca.ui.kit")
local t = require("yaca.i18n").t
local util = require("yaca.util")
local M = {}

local TEMPLATES = {
    { scheme = "", sample = "" },
    { scheme = "http://", sample = "http://127.0.0.1:8080" },
    { scheme = "https://", sample = "https://127.0.0.1:8443" },
    { scheme = "socks5://", sample = "socks5://127.0.0.1:1080" },
    { scheme = "direct", sample = "direct" },
}

-- Return the template position matching a stored proxy address.
--@param value string Configured proxy address.
--@return integer One-based template index.
local function template_index(value)
    local lower = util.trim(value or ""):lower()
    if lower == "" then return 1 end
    if lower == "direct" then return #TEMPLATES end
    if not lower:find("://", 1, true) then return 2 end
    for index = 2, #TEMPLATES do
        if lower:sub(1, #TEMPLATES[index].scheme) == TEMPLATES[index].scheme then return index end
    end
    return 1
end

-- Keep an existing host and port while switching its template scheme.
--@param value string Current address text.
--@param scheme string Chosen template scheme, or an empty string for the system default.
--@param sample string Complete sample address for the chosen template.
--@return string Address text to place in the editor.
local function with_template(value, scheme, sample)
    local current = util.trim(value or "")
    if scheme == "" then return current:lower() == "direct" and "direct" or "" end
    if scheme == "direct" then return "direct" end
    if current == "" or current:lower() == "direct" then return sample end
    local rest = current:gsub("^[%a][%w+.-]*://", "")
    if rest == "" then return sample end
    return scheme .. rest
end

-- Build the network page inside the settings tab.
--@param owner table Settings section that owns the form.
--@param app table Application with shared preferences.
--@param saved function Applies committed preferences to open pages.
--@return integer Form handle.
--@effect Writes the shared proxy when the user applies a valid address.
function M.show(owner, app, saved)
    local settings = app.settings
    local form = kit.form(owner, { text = t("network_title"), resize = true, min_width = 560, min_height = 280 })
    local template_label = kit.create("label", form, { text = t("proxy_template") })
    local template = kit.create("combo", form, { tip = t("proxy_note") })
    local proxy_label = kit.create("label", form, { text = t("proxy_url") })
    local proxy = kit.create("edit", form, { text = settings.proxy or "", tip = t("proxy_note") })
    local apply = kit.create("button", form, { text = t("proxy_apply") })
    local note = kit.create("label", form, { text = t("proxy_note"), small = true, muted = true })
    local labels = {}
    for name in t("proxy_templates"):gmatch("[^|]+") do labels[#labels + 1] = name end
    kit.items(template, labels, template_index(settings.proxy))
    local commit
    -- Save a template or finished edit so a new chat cannot silently show an older saved proxy.
    --@param event table|nil Apply click, template choice or edit notification.
    --@return nil No return value.
    --@effect Persists a valid address and refreshes idle chats.
    commit = function(event)
        local value = util.trim(native.ui_text(proxy))
        if http.parse_proxy(value) == false then
            kit.verdict(note, t("proxy_note"), "invalid_proxy")
            return
        end
        if value == settings.proxy then
            kit.verdict(note, t("proxy_saved"), nil)
            return
        end
        local ok, err = config.change(settings, { proxy = value })
        if not ok then
            kit.verdict(note, t("proxy_note"), err or "invalid_proxy")
            return
        end
        if native.ui_text(proxy) ~= value then native.ui_text(proxy, value) end
        kit.verdict(note, t("proxy_saved"), nil)
        saved()
    end
    -- Fill the editor from the chosen template without losing an existing host and port.
    --@param event table|nil Combo selection.
    --@return nil No return value.
    --@effect Places the template address in the editor and saves it.
    local function choose(event)
        local index = native.ui_index(template)
        local item = TEMPLATES[index] or TEMPLATES[1]
        native.ui_text(proxy, with_template(native.ui_text(proxy), item.scheme, item.sample))
        commit()
    end
    kit.on(template, "select", choose)
    -- Save a valid address after the user finishes typing; an incomplete address reports why it was not saved.
    --@param event table|nil Native text edit.
    --@return nil No return value.
    --@effect Coalesces typing into one preference write.
    local function edit(event)
        if util.trim(native.ui_text(proxy)) == settings.proxy then
            kit.verdict(note, t("proxy_note"), nil)
            return
        end
        kit.edited(owner, commit)
    end
    kit.on(proxy, "change", edit)
    kit.on(apply, "click", commit)
    -- Stack the template, address, apply button and help text in one scrolling column.
    --@param w integer Logical page width.
    --@param h integer Logical page height.
    --@return nil No return value.
    --@effect Positions all controls inside the form.
    kit.reflow(form, function(w, h)
        local x, span = 16, w - 32
        local y = 14
        kit.place(template_label, x, y + 5, 150, 23)
        kit.place(template, x + 154, y, span - 154, 30)
        y = y + 42
        kit.place(proxy_label, x, y + 5, 150, 23)
        kit.place(proxy, x + 154, y, span - 154, 30)
        y = y + 42
        kit.place(apply, x + span - 128, y, 128, 30)
        y = y + 42
        kit.place(note, x, y, span, 64)
        native.ui_extent(form, y + 90)
    end)
    kit.show_modal(form, owner)
    return form
end

return M
