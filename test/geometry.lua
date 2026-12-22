--[[
Author: WaterRun
Date: 2026-12-22
File: geometry.lua
Description: Validate actual client coordinates and pointer reachability of connection actions after key protection, resizing and conditional field changes. Optional screenshots contain synthetic data only.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local native = require("yaca.native")
local config = require("yaca.config")
local secret = require("yaca.secret")
local i18n = require("yaca.i18n")
local op, t = f.op, i18n.t
local output = arg[2] and assert(native.fs_full_path(arg[2]))
if output then assert(require("yaca.fsx").mkdirs(output)) end

-- Request a complete paint of this test frame only when collecting review evidence.
--@param main integer Fixture frame.
--@param name string File stem unique to the test scenario.
--@return nil No return value.
--@effect Writes a PNG into the explicitly selected test directory.
local function snapshot(main, name)
    if not output then return end
    local w, h, pixels = f.wire.capture(main)
    require("tools.png").write(output .. "\\" .. name .. ".png", w, h, pixels)
end

-- Exercise the actual mouse handler after testing the button center against all clipping parents.
--@param parent integer Root of the visible fixture form.
--@param title string Localized button label.
--@return nil No return value.
--@effect Sends pointer events only to an unobscured fixture control and lets posted events run.
--@error Raises if an ancestor clips the button or another sibling covers it.
local function press(parent, title)
    local control = f.control(parent, "Button", title)
    assert(op(control, "point", 1) == 1, "unreachable button " .. title)
    f.wait(160)
end

-- Confirm that the center and all four interior corners are exposed, including on a small display.
--@param parent integer Panel containing the action.
--@param key string Localized action name.
--@return boolean Whether the complete button face is reachable.
local function exposed(parent, key)
    local control = f.control(parent, "Button", t(key))
    local x, y, x2, y2 = op(control, "bounds")
    for _, dx in ipairs({ 4, (x2 - x) // 2, x2 - x - 5 }) do
        for _, dy in ipairs({ 4, (y2 - y) // 2, y2 - y - 5 }) do
            if op(control, "point", 0, dx, dy) ~= 1 then return false end
        end
    end
    return true
end

for _, language in ipairs({ "zh", "en" }) do
    i18n.choose(language, 0)
    -- Toggle protection, open and close a custom field, resize repeatedly and save by pointer.
    --@param root string Temporary application.
    --@param data string Disposable configuration path.
    --@return nil No return value.
    --@effect Stages one synthetic key under password protection without making any network request.
    --@error Rejects invisible actions, lost draft fields or missing persistence.
    f.case("Reachable model actions " .. language, function(root, data)
        f.configure(data, nil, nil, language)
        assert(config.change(assert(config.load(data)), { theme = language == "zh" and "light" or "dark", animate = true }))
        -- A Windows input service can outlive the form. Keep its inherited directory stable.
        f.wire.start(root .. "\\yaca.exe", native.fs_full_path("build"), '"' .. root .. '"')
        local main = f.control(nil, nil, t("new") .. "  -  yaca")
        local dpi, failed = op(main, "dpi"), 0
        local home = f.menu(main, 1209, t("connections"))
        press(home, t("add_connection"))
        press(f.control(main, nil, t("add_model")), "DeepSeek")
        local page = f.control(main, nil, t("settings_title"))
        local models = f.control(page, "ComboBox")
        local storage = f.control(page, "ComboBox", nil, 2)
        op(models, "wheel", -120)
        f.wait(200)
        assert(op(models, "index") == 1, "wheel changed a closed model selector")
        local choice = secret.windows_available() and 2 or 1
        op(storage, "choose", choice)
        f.wait(300)
        for i, size in ipairs({ { 1090, 768 }, { 800, 600 }, { 648, 480 }, { 742, 650 }, { 1040, 720 } }) do
            op(main, "resize", size[1] * dpi // 96, size[2] * dpi // 96)
            f.wait(260)
            if i == 2 then op(models, "choose", op(models, "choices")) end
            if i == 4 then op(models, "choose", 1) end
            f.wait(140)
            for _, key in ipairs({ "save", "cancel", "test" }) do
                if not exposed(page, key) then failed = failed + 1; print("clipped", size[1], size[2], key) end
            end
            if i ~= 4 then snapshot(main, language .. "-protection-" .. i) end
        end
        assert(failed == 0, "clipped actions " .. failed)
        op(f.control(page, "Edit"), "text", "synthetic-value")
        op(f.control(page, "Edit", nil, 6), "text", "test-only")
        op(f.control(page, "Edit", nil, 7), "text", "test-only")
        press(page, t("save"))
        f.control(main, nil, t("connections"))
        assert(config.load(data).protected_key:match("^pw2:"))
        op(main, "close")
        f.exit(0)
    end)
end
