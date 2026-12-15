--[[
Author: WaterRun
Date: 2026-12-15
File: tree_lines.lua
Description: Check native workspace branches on an isolated desktop with synthetic drives, folders and chats.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local driver = require("yaca.test")
local sched = require("yaca.sched")
local config = require("yaca.config")
local fs = require("yaca.fsx")
local util = require("yaca.util")
local op = driver.op
local output = util.dirname(native.fs_exe_path())
assert(util.is_within(output, native.fs_full_path("build")) and util.basename(output):match("^display%-%x+$"))
local data = config.data_dir()
assert(not native.fs_stat(data) and fs.mkdirs(data), "fresh display fixture required")
driver.observe_self()
local lang = arg[1] == "en" and "en" or "zh"
local theme = arg[2] == "dark" and "dark" or "light"
local settings = assert(config.load(data))
local preferences = { language = lang, theme = theme, animate = false, automatic = false }
assert(config.change(settings, preferences))
local app = assert(require("yaca.app").start({ "--selftest", output }))
local main = assert(driver.find(0, "YacaWindow"))

-- Resume only after pending layout and native paint messages have reached the host.
--@param delay integer Milliseconds before the next checkpoint.
--@return nil No return value.
--@effect Schedules one coroutine wakeup.
local function wait(delay)
    local key = "screen:" .. native.now_ms()
    -- Wake this scenario inside the usual application message pump.
    --@param none Captures the test wait key.
    --@return nil No return value.
    --@effect Resumes this test only.
    sched.after(delay, function() sched.wake(key) end)
    sched.wait(key)
end

-- Exercise the native workspace tree independently of disk discovery and the user's history.
--@param none Uses the isolated application window and an optional simulated DPI.
--@return nil No return value.
--@effect Draws synthetic rows and records only the tree control in the test folder.
--@error Raises on missing or stray lines, broken collapse or a failed capture.
local function visit()
    local dpi = tonumber(arg[3]) or 96
    wait(210)
    op(main, "scale_test", dpi, 860, 600)
    wait(170)
    local kit = require("yaca.ui.kit")
    local tree = kit.create("tree", app.root, { workspace_tree = true, tip = "" })
    kit.place(tree, 10, 80, 245, 296)
    native.ui_show(tree, true)
    local serial = 0
    -- Insert a node with an actual application image, and a distinct native identity.
    --@param parent integer Parent handle, or zero for a root drive.
    --@param title string Short synthetic caption.
    --@param icon integer Workspace image index.
    --@param children boolean True for expandable nodes.
    --@return integer Inserted tree item handle.
    --@effect Updates only the private workspace tree.
    local function add(parent, title, icon, children)
        serial = serial + 1
        return native.ui_tree(tree, "add", parent, title, serial, children, icon)
    end
    local drive = add(0, "C:", 0, true)
    local src = add(drive, "Projects", 1, true)
    local folder = add(src, "yaca", 3, true)
    add(folder, "Check layout\tComplete", 2, false)
    local running = add(folder, "Read log\tWorking", 2, false)
    add(src, "Assets", 1, false)
    local disk = add(0, "D:", 0, true)
    add(disk, "Check backup\tComplete", 2, false)
    for _, id in ipairs({ drive, src, folder, disk }) do native.ui_tree(tree, "expand", id) end
    native.ui_tree(tree, "select", src)
    wait(180)
    local handle = assert(driver.find(main, "SysTreeView32"))
    local w, h, rgb = driver.capture(handle)
    assert(op(handle, "trees") == 8)
    require("tools.png").write(util.join(output, "tree.png"), w, h, rgb)
    -- Compare the status rows with native columns from the title above, without assuming icon offsets.
    local height = native.ui_scale(24)
    local stride = 3 * w + 1
    local line = theme == "dark" and string.char(125, 128, 143) or string.char(133, 140, 158)
    -- Test one point in a top-down RGB scanline, skipping the PNG filter byte.
    --@param x integer Zero-based column.
    --@param y integer Zero-based row.
    --@return boolean True for a tree line pixel in the selected theme.
    local function dot(x, y)
        local at = stride * y + 3 * x + 2
        return rgb:sub(at, at + 2) == line
    end
    local columns = {}
    for x = 0, w // 2 do
        local y = 3 * height
        if dot(x, y) and dot(x, y + 2) and dot(x, y + 4) then columns[#columns + 1] = x end
    end
    assert(#columns == 3, "expected native branches for the drive, folder and first chat")
    local root, parent, leaf = table.unpack(columns)
    local step = leaf - parent
    assert(parent - root == step * 2, "an intermediate folder has no sibling and must not draw a branch")
    for dy = 0, height - 2, 2 do
        for _, row in ipairs({ 4, 6 }) do
            local y = row * height + dy
            assert(dot(root, y) and dot(parent, y), "interrupted ancestor at " .. y)
            assert(not dot(root + step, y), "unexpected intermediate branch")
            assert(dot(leaf, y) == (row == 4), "conversation branch ended on the wrong row")
        end
        assert(not dot(root, 10 * height + dy), "continued past the final drive")
    end
    for i, x in ipairs({ root + step, parent, leaf }) do
        assert(dot(x, i * height - 2), "gap below the expanded parent icon")
    end
    assert(dot(root + step, 9 * height - 2), "gap below the drive with chats")
    native.ui_focus(tree)
    op(handle, "key", 37)
    wait(180)
    w, h, rgb = driver.capture(handle)
    assert(not dot(parent, height * 2 - 2), "collapsed folder kept its outgoing branch")
    native.ui_tree(tree, "expand", src)
    wait(180)
    w, h, rgb = driver.capture(handle)
    assert(dot(parent, height * 2 - 2), "reopening the folder lost the child branch")
    -- Clip every ancestor of the second chat above the viewport. The root and folder still continue.
    kit.place(tree, 10, 80, 245, 144)
    op(handle, "scrollbar", 7)
    wait(160)
    w, h, rgb = driver.capture(handle)
    require("tools.png").write(util.join(output, "scroll.png"), w, h, rgb)
    for dy = 0, height - 2, 2 do
        assert(dot(root, height + dy) and dot(parent, height + dy), "lost the off-screen parent")
        assert(not dot(leaf, height + dy), "scrolling revealed a dangling line")
    end
    -- A single color phase must reach the drive, both folder shapes and the selected chat.
    local path = { drive, src, folder, running }
    local shape = { 0, 1, 3, 2 }
    native.ui_tree(tree, "live", path)
    for i, row in ipairs(path) do
        native.ui_tree(tree, "select", row)
        assert(op(handle, "selected_icon") == 12 + shape[i], "wrong running shape at " .. i)
    end
    native.ui_theme(theme == "dark", false, 100, true)
    wait(385)
    local phase = op(handle, "selected_icon") // 4
    assert(phase >= 3 and phase <= 8, "missing live selected image")
    for i, row in ipairs(path) do
        native.ui_tree(tree, "select", row)
        assert(op(handle, "selected_icon") == phase * 4 + shape[i], "phases differ")
    end
    print("active path phase", phase)
    native.ui_theme(theme == "dark", false, 100, false)
    assert(op(handle, "selected_icon") == 14)
    native.ui_tree(tree, "tone", running, 1)
    native.ui_tree(tree, "live", {})
    assert(op(handle, "selected_icon") == 6, "completion erased failure")
    native.ui_tree(tree, "tone", running, 2)
    assert(op(handle, "selected_icon") == 10, "approval color missing")
    native.ui_tree(tree, "tone", running, 0)
    for i, row in ipairs(path) do
        native.ui_tree(tree, "select", row)
        assert(op(handle, "selected_icon") == shape[i], "bad idle shape")
    end
    -- Compare full icons at fixed phases independently of the system's animation preference.
    native.ui_tree(tree, "clear")
    kit.place(tree, 10, 30, 245, 354)
    for _, shade in ipairs({ 0, 3, 8 }) do
        for _, kind in ipairs({ 0, 1, 3 }) do add(0, "Workspace", shade * 4 + kind, false) end
        add(0, "Chat\tStatus", shade * 4 + 2, false)
    end
    wait(155)
    w, h, rgb = driver.capture(handle)
    require("tools.png").write(util.join(output, "badges.png"), w, h, rgb)
    local side = native.ui_scale(16)
    local left = root + (side + native.ui_scale(4) + 1) // 2
    -- Classic controls add padding to the image cell. Start after the horizontal
    -- connector so its alternating dot phase cannot be mistaken for an icon change.
    while left < root + step and (dot(left, height // 2) or dot(left + 1, height // 2)) do
        left = left + 1
    end
    local top = (height - side) // 2
    -- Measure ink in the icon cell independently of hue and user-selected theme.
    --@param row integer Zero-based row measured in single-line units.
    --@param x integer Pixel offset from the start of the image.
    --@param y integer Pixel offset from its top.
    --@return integer Total channel difference from the empty canvas.
    local function contrast(row, x, y)
        local pos = (row * height + top + y) * (3 * w + 1) + (left + x) * 3 + 2
        local sum = 0
        for c = 0, 2 do sum = sum + math.abs(rgb:byte(pos + c) - rgb:byte(2 + c)) end
        return sum
    end
    for _, base in ipairs({ 0, 5, 10 }) do
        local added = 0
        for y = 0, side - 1 do
            for x = 0, side + native.ui_scale(3) - 1 do
                local diff = contrast(base + 2, x, y) - contrast(base + 1, x, y)
                if x < side // 2 or y < side // 2 then assert(diff == 0, "membership dot escaped corner") end
                if math.abs(diff) > 4 then added = added + 1 end
                if base > 0 and x >= native.ui_scale(2) then
                    for _, delta in ipairs({ 0, 1, 3 }) do
                        local a, b = contrast(delta, x, y), contrast(base + delta, x, y)
                        assert(not (a < 4 and b > 90), "activity added a mark to a plain icon")
                    end
                end
            end
        end
        assert(added > 0, "folder membership dot missing")
    end
    -- Keep a synthetic selected row and both kinds of ancestors visible together.
    native.ui_tree(tree, "clear")
    local volume = add(0, "D:", 0, true)
    local parent_folder = add(volume, "Projects", 1, true)
    local workspace = add(parent_folder, "yaca", 3, true)
    local zh = lang == "zh"
    local working = add(workspace, zh and "说明当前的工作目录\t进行中 7 秒" or "Inspect the workspace\tRunning 7 s", 2, false)
    local waiting = add(workspace, zh and "检查依赖\t等待批准" or "Check dependencies\tAwaiting approval", 2, false)
    local failed = add(workspace, zh and "检查连接\t出错" or "Check connection\tError", 2, false)
    add(workspace, zh and "生成报告\t已完成 10 秒" or "Make a report\tCompleted 10 s", 2, false)
    for _, node in ipairs({ volume, parent_folder, workspace }) do native.ui_tree(tree, "expand", node) end
    native.ui_tree(tree, "select", working)
    native.ui_tree(tree, "live", { volume, parent_folder, workspace, working })
    native.ui_tree(tree, "tone", waiting, 2)
    native.ui_tree(tree, "tone", failed, 1)
    wait(110)
    local aw, ah, pixels = driver.capture(handle)
    require("tools.png").write(util.join(output, "activity.png"), aw, ah, pixels)
    native.ui_tree(tree, "live", {})
    -- Exercise the actual navigation controller with an initially collapsed chat,
    -- a direct sibling and a second workspace that shares only the upper path.
    local browser = app.nav.browser
    local chat = app.tabs.active.chat
    local id = chat.session.id
    local project = "C:\\Demo\\Project"
    local active = { id = id, title = "Task", workspace = project, transient = true }
    local other = { id = "sibling", title = "Idle", workspace = project, transient = true }
    app.groups = { { path = project, items = { active, other } }, { path = "C:\\Demo\\Other", items = {} } }
    app.catalog = { active, other }
    chat.session.workspace = project
    chat.agent = { running = true }
    browser.roots(project)
    local project_node = assert(browser.by_path[project:lower()])
    assert(project_node.tone == 3 and project_node.parent.tone == 3, "collapsed path did not light up")
    native.ui_tree(browser.id, "expand", project_node.handle)
    wait(140)
    local child = assert(browser.by_id[id], "chat was not populated on expansion")
    assert(child.tone == 3 and browser.by_id.sibling.tone ~= 3, "wrong chat activity")
    assert(browser.by_path["c:\\demo\\other"].tone ~= 3, "sibling folder lit up")
    chat.pending_approval = {}
    browser.activity()
    assert(child.tone == 2 and project_node.tone == 2, "approval path missing")
    chat.pending_approval, chat.agent.running, chat.failed = nil, false, true
    browser.activity()
    assert(child.tone == 1 and project_node.tone == 1, "failed path missing")
    chat.failed = false
    browser.activity()
    assert(child.tone == 0 and project_node.tone == 0, "idle path did not clear")
    print("workspace tree branches and live path PASS", dpi, theme)
    native.ui_quit(0)
end

-- Stop this private run with a usable diagnostic on the first unexpected condition.
--@param message string Failure and stack trace from the scheduled test.
--@return nil No return value.
--@effect Prints the failure and exits only this test host.
local function fail(message)
    io.stderr:write(message, "\n")
    native.ui_quit(1)
end

sched.spawn(visit, fail)
os.exit(native.ui_run())
