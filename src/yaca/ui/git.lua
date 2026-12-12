--[[
Author: WaterRun
Date: 2026-12-12
File: git.lua
Description: Local read-only Git history document. Displays the workspace root, HEAD, author, subject and message while yielding between bounded history batches.
]]

local kit = require("yaca.ui.kit")
local native = require("yaca.native")
local util = require("yaca.util")
local sched = require("yaca.sched")
local git = require("yaca.git")
local t = require("yaca.i18n").t
local M = {}

-- Display a local repository without invoking programs or parsing its configuration.
--@param tab table Independent document.
--@param path string Initial local workspace.
--@return nil No return value.
--@effect Reads a bounded first-parent history, allowing refresh, folder changes and commit-id copy.
function M.show(tab, path)
    local form = kit.form(tab, { text = t("git_title"), resize = true, min_width = 480, min_height = 380 })
    local address = kit.create("edit", form, { text = path })
    local refresh = kit.create("button", form, { text = t("git_refresh"), primary = true })
    local branch = kit.create("label", form, { strong = true, end_ellipsis = true })
    local list = kit.create("list", form)
    local text = kit.create("rich", form)
    local copy = kit.create("button", form, { text = t("git_copy") })
    local state = kit.create("label", form, { muted = true, small = true, end_ellipsis = true })
    local records, stop = {}, nil
    -- Populate the message pane from the selected in-memory commit.
    --@param event table|nil Native list notification.
    --@return nil No return value.
    --@effect Shows plain text, including control characters only as text.
    local function select_commit(event)
        local row = records[native.ui_index(list)]
        native.ui_enable(copy, row ~= nil)
        native.ui_reading(text, true)
        native.ui_rich_truncate(text, 0)
        if row then
            native.ui_rich_append(text, row.id .. "\n", { mono = true, bold = true })
            native.ui_rich_append(text, row.author .. "\n\n" .. row.body, {})
        end
        native.ui_reading(text, false, 0)
    end
    -- Read only enough metadata to populate this local history window.
    --@param event table|nil Refresh click, Enter or initial activation.
    --@return nil No return value.
    --@effect Cancels any previous enumeration and loads up to 100 most recent first-parent commits.
    local function load(event)
        if stop then stop() stop = nil end
        local ok, repo = pcall(git.open, util.trim(native.ui_text(address)))
        local rows = {}
        records = {}
        kit.items(list, rows, 0)
        select_commit()
        native.ui_text(state, t("git_readonly"))
        if not ok or not repo then native.ui_text(branch, t("git_empty")) return end
        native.ui_text(branch, repo.branch .. "    " .. repo.head .. "    " .. repo.path)
        local next_id = repo.head
        -- Yield on long histories to keep other tabs available.
        --@param none Captures only the active local object directory and next id.
        --@return nil No return value.
        --@effect Adds up to eight summaries per batch and reports any unsupported object.
        local function batch()
            stop = nil
            for _ = 1, 8 do
                if not next_id or #records >= 100 then break end
                local found, row = pcall(git.commit, repo, next_id)
                if not found then
                    native.ui_text(state, t("git_incomplete") .. "  " .. next_id:sub(1, 10))
                    next_id = nil
                    break
                end
                records[#records + 1] = row
                local valid, date = pcall(os.date, "%Y-%m-%d %H:%M", row.time)
                rows[#rows + 1] = row.title .. "\n" .. row.id:sub(1, 10) .. "    " .. (valid and date or "") ..
                    "    " .. util.truncate(row.author, 120)
                next_id = row.parent
            end
            local old = native.ui_index(list)
            kit.items(list, rows, math.max(1, old))
            if old == 0 then select_commit() end
            if next_id and #records < 100 then stop = sched.after(18, batch) end
        end
        batch()
    end
    kit.on(list, "select", select_commit)
    kit.on(refresh, "click", load)
    kit.on(form, "ok", load)
    -- Copy only a verified object id.
    --@param event table Button click.
    --@return nil No return value.
    --@effect Places this commit's SHA-1 on the Unicode clipboard.
    kit.on(copy, "click", function(event)
        local row = records[native.ui_index(list)]
        if row then native.ui_copy(form, row.id) end
    end)
    -- Release the history enumerator before its page is destroyed.
    --@param event table Tab close.
    --@return nil No return value.
    --@effect Cancels the next scheduled batch.
    kit.on(form, "close", function(event)
        if stop then stop() end
        kit.close_modal(form)
    end)
    -- Fit history and message preview into the available document height.
    --@param w integer Logical width.
    --@param h integer Logical height.
    --@return nil No return value.
    --@effect Gives the scrollable list most of the space.
    kit.reflow(form, function(w, h)
        kit.place(address, 14, 10, w - 143, 30)
        kit.place(refresh, w - 120, 10, 106, 30)
        kit.place(branch, 14, 50, w - 28, 26)
        local split = 80 + (h - 136) * 56 // 100
        kit.place(list, 14, 80, w - 28, split - 84)
        kit.place(text, 14, split + 4, w - 28, h - split - 54)
        kit.place(state, 14, h - 33, w - 208, 26)
        kit.place(copy, w - 178, h - 39, 164, 29)
    end)
    kit.show_modal(form, tab)
    load()
    native.ui_focus(address)
end

return M
