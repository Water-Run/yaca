--[[
Author: WaterRun
Date: 2027-01-03
File: providers.lua
Description: Open every preset in the real editor without sending credentials. Verify gateway filtering, retention of custom limits and stable selection after save, reopen and cancellation.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local config = require("yaca.config")
local catalog = require("yaca.providers.catalog")
local native = require("yaca.native")
local secret = require("yaca.secret")
local output = arg[2] and assert(native.fs_full_path(arg[2]))
if output then assert(require("yaca.fsx").mkdirs(output)) end

-- Capture only the isolated connection editor. No test key has been entered at any capture point.
--@param main integer Fixture frame.
--@param name string ASCII filename stem.
--@return nil No return value.
--@effect Writes a PNG only when the caller supplied a capture directory.
local function snapshot(main, name)
    if not output then return end
    f.wait(230)
    local w, h, pixels = f.wire.capture(main)
    require("tools.png").write(output .. "\\" .. name .. ".png", w, h, pixels)
end

-- Locate the exact displayed id, allowing the descriptive suffix for unverified endpoints.
--@param combo integer Test model selector.
--@param id string Literal public id.
--@return integer One-based index of the matching model.
--@error Rejects a model absent from the open menu.
local function position(combo, id)
    for i = 1, op(combo, "choices") do
        local label = op(combo, "option", i)
        if label == id or label:sub(1, #id + 2) == id .. "  " then return i end
    end
    error("missing model " .. id)
end

-- Check each named channel through its own Add and Back route, then configure an offline example.
--@param root string Disposable installation path.
--@param data string Temporary preferences containing a synthetic credential only.
--@return nil No return value.
--@effect Opens selectors and commits one profile. The network test and submit actions are never used.
--@error Rejects an unexpected service name, changed credentials, bad selection, stale limits or a missing focus indicator.
f.case("Preset catalog and filtered model editor", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local home = f.menu(main, 1209, "Model connections")
    f.click(home, "Add")
    for index, provider in ipairs(catalog.rows) do
        local first = f.control(main, nil, "Add model")
        f.click(first, provider.title)
        local edit = f.control(main, nil, "Model and connection")
        local models = f.control(edit, "ComboBox")
        local names = catalog.models(index)
        assert(op(models, "choices") == #names + 1)
        assert(op(models, "option", 1) == provider.model)
        assert(op(models, "option", #names + 1) == "Other model…")
        assert(op(f.control(edit, "Edit"), "masked") ~= 0)
        if index == 6 then
            local effort
            for i = 1, 8 do
                local candidate = f.find(edit, "ComboBox", nil, i)
                if not candidate then break end
                if op(candidate, "option", 1) == catalog.effort_label("default") then effort = candidate break end
            end
            assert(effort, "missing effort selector")
            assert(op(effort, "choices") == 5, "initial Grok 4.7 levels")
            op(models, "choose", position(models, "grok-4.3"))
            f.wait(200)
            assert(op(effort, "choices") == 4 and op(effort, "option", 2) == catalog.effort_label("off"),
                "model switch did not refresh the effort list")
            op(models, "choose", 1)
            f.wait(200)
            assert(op(effort, "choices") == 5, "switch back did not restore Grok 4.7 levels")
        end
        local left, _, right = op(edit, "bounds")
        local back = f.control(edit, "Button", "Choose a service")
        assert(op(back, "left") > (left + right) // 2 and op(back, "point", 0) == 1)
        f.click(edit, "Choose a service")
    end
    f.click(f.control(main, nil, "Add model"), "Poe")
    local edit = f.control(main, nil, "Model and connection")
    local model = f.control(edit, "ComboBox")
    local effort = f.control(edit, "ComboBox", nil, 3)
    local key = f.control(edit, "Edit")
    local size = f.control(edit, "Edit", nil, 2)
    local filter = f.control(edit, "Edit", nil, secret.windows_available() and 6 or 9)
    local total = op(model, "choices")
    assert(total > 100)
    op(filter, "text", "claude")
    f.wait(210)
    assert(position(model, "claude-haiku-5.5") == 2 and position(model, "claude-opus-5.6") == 3)
    assert(op(model, "option", 2):find("Check access", 1, true))
    f.click(edit, "Clear filter")
    f.wait(180)
    local previous, limit = op(model, "index"), op(size, "text")
    op(model, "key", 115)
    f.wait(150)
    assert(op(model, "expanded") == 1)
    op(model, "key", 35)
    f.wait(100)
    assert(op(model, "expanded") == 1 and op(model, "index") == total, "End committed the custom entry")
    assert(op(size, "text") == limit, "navigation alone changed the context")
    op(model, "key", 27)
    f.wait(110)
    assert(op(model, "expanded") == 0 and op(model, "index") == previous, "Escape did not roll back the preview")
    assert(op(size, "text") == limit)
    op(model, "key", 115)
    f.wait(95)
    op(model, "key", 40)
    f.wait(85)
    op(model, "key", 13)
    f.wait(125)
    assert(op(model, "expanded") == 0 and op(model, "index") == previous + 1, "Enter did not commit")
    op(model, "choose", previous)
    f.wait(120)
    f.click(edit, "Save")
    f.control(edit, "Static", "This service requires an API key.")
    snapshot(main, "missing")
    op(filter, "text", "XAI 4.7")
    f.wait(250)
    assert(op(model, "choices") == 3 and op(model, "option", 1):find("Current", 1, true))
    op(model, "choose", position(model, "grok-4.7"))
    f.wait(300)
    assert(op(size, "text") == "500000")
    assert(op(effort, "option", op(effort, "index")) == "High")
    snapshot(main, "filtered")
    f.click(edit, "Clear filter")
    assert(op(model, "choices") == total and op(model, "option", op(model, "index")) == "grok-4.7")
    op(size, "text", "8192")
    op(model, "choose", position(model, "gemini-3.8-flash"))
    f.wait(240)
    assert(op(size, "text") == "8192")
    f.click(edit, "Reset Context length to 1048576")
    assert(op(size, "text") == "1048576")
    op(filter, "text", "nothing.*[!")
    f.wait(210)
    assert(op(model, "choices") == 2, "no-match must keep the chosen model and manual option")
    f.click(edit, "Clear filter")
    op(key, "text", "synthetic-provider-test")
    if not secret.windows_available() then
        op(f.control(edit, "Edit", nil, 6), "text", "public-fixture")
        op(f.control(edit, "Edit", nil, 7), "text", "public-fixture")
    end
    assert(op(f.control(edit, "Button", "Save"), "point", 1) == 1)
    home = f.control(main, nil, "Model connections")
    local saved = config.load(data)
    assert(saved.model == "gemini-3.8-flash" and saved.context_window == 1048576 and saved.effort == "high")
    assert(not native.fs_read(data .. "\\config.ini"):find("synthetic-provider-test", 1, true))
    f.click(home, "Edit")
    local reopened = f.control(main, nil, "Model and connection")
    model = f.control(reopened, "ComboBox")
    assert(op(model, "option", op(model, "index")) == saved.model)
    op(f.control(reopened, "Edit", nil, 6), "text", "OpenAI")
    f.wait(190)
    f.click(reopened, "Model connections")
    f.control(main, nil, "Model connections")
    assert(config.load(data).model == saved.model)
    op(main, "close")
    f.exit(0)
end)

-- Change the actual billing host twice and reopen the saved connection without making a request.
--@param root string Private copy of the executable.
--@param data string Disposable data folder.
--@return nil No return value.
--@effect Saves only a non-working fixture in this profile, using Windows protection when available.
--@error Rejects retained credentials across origins or an inaccessible save button.
f.case("Kimi billing region and credential isolation", function(root, data)
    f.configure(data)
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    local home = f.menu(main, 1209, "Model connections")
    f.click(home, "Add")
    f.click(f.control(main, nil, "Add model"), "Kimi")
    local edit = f.control(main, nil, "Model and connection")
    local model = f.control(edit, "ComboBox")
    local region = f.control(edit, "ComboBox", nil, 4)
    local key = f.control(edit, "Edit")
    assert(op(region, "option", 1):find("api.moonshot.cn", 1, true))
    op(key, "text", "moonshot-fixture")
    op(model, "choose", position(model, "Kimi Code K3.2 Flash"))
    f.wait(230)
    snapshot(main, "kimi")
    assert(op(key, "masked") ~= 0 and op(region, "option", 1):find("api.kimi.com", 1, true))
    f.click(edit, "Show API key")
    assert(op(key, "text") == "")
    op(key, "text", "domestic-fixture")
    op(region, "choose", 2)
    f.wait(230)
    assert(op(key, "masked") ~= 0 and op(region, "option", 2):find("api.kimi.ai", 1, true))
    f.click(edit, "Show API key")
    assert(op(key, "text") == "")
    f.click(edit, "Hide API key")
    op(key, "text", "overseas-fixture")
    if not secret.windows_available() then
        op(f.control(edit, "Edit", nil, 6), "text", "public-fixture")
        op(f.control(edit, "Edit", nil, 7), "text", "public-fixture")
    end
    assert(op(f.control(edit, "Button", "Save"), "point", 1) == 1)
    home = f.control(main, nil, "Model connections")
    local saved = assert(config.load(data))
    assert(saved.model == "k3.2-flash" and saved.endpoint == "https://api.kimi.ai/coding/v1/chat/completions")
    f.click(home, "Edit")
    edit = f.control(main, nil, "Model and connection")
    assert(op(f.control(edit, "ComboBox", nil, 4), "index") == 2)
    model = f.control(edit, "ComboBox")
    assert(op(model, "index") == position(model, "Kimi Code K3.2 Flash"))
    f.click(edit, "Model connections")
    f.control(main, nil, "Model connections")
    op(main, "close")
    f.exit(0)
end)
