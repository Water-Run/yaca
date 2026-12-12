--[[
Author: WaterRun
Date: 2026-12-13
File: catalog.lua
Description: Exercise full and filtered selections in a large synthetic backup catalog. Does not enable backups or access an existing user profile.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op

-- Wait for a redraw after filtering without assuming how long the host takes to scan the folder.
--@param list integer Backup list in the test instance.
--@param count integer Number of expected rows.
--@return nil No return value.
--@effect Polls the fixture control until the count agrees.
--@error Stops if the displayed result is truncated or stale.
local function expect_count(list, count)
    -- Check the native item count after processing the edit notification.
    --@param none Captures the list and required row count.
    --@return boolean Whether the list has reached the expected size.
    f.until_ready(function() return op(list, "count") == count end, "catalog size " .. count)
end

-- Populate one thousand actual files and verify full selection and a ten-row filtered subset.
--@param root string Test program directory.
--@param data string Private storage root.
--@return nil No return value.
--@effect Creates generated messages and drives the backup interface with file copying disabled.
--@error Rejects an incomplete list, a hidden selection or accidental loss of visible rows.
f.case("Large backup catalog", function(root, data)
    f.configure(data)
    for i = 0, 999 do f.session(data, root, string.format("Example %03d", i)) end
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    op(f.control(main, "Edit"), "text", "/backup")
    f.click(main, "Send")
    local page = f.control(main, nil, "Backup and logs")
    local list = f.control(page, "ListBox")
    local filter = f.control(page, "Edit", "")
    expect_count(list, 1000)
    f.click(page, "Select all")
    assert(op(list, "selected_count") == 1000)
    op(filter, "text", "Example 42")
    expect_count(list, 10)
    assert(op(list, "selected_count") == 10)
    op(filter, "text", "")
    expect_count(list, 1000)
    assert(op(list, "selected_count") == 10)
    f.click(page, "Clear")
    assert(op(list, "selected_count") == 0)
    op(main, "close")
    f.exit(0)
end)
