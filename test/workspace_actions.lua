--[[
Author: WaterRun
Date: 2026-12-30
File: workspace_actions.lua
Description: Check the packaged workspace confirmation against the actual disk catalog, draft guards and file replacements.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op
local sessions = require("yaca.sessions")
local config = require("yaca.config")
local n = require("yaca.native")
local t = require("yaca.i18n").t

for _, mode in ipairs({"blank", "draft", "replace"}) do
    if not arg[2] or arg[2] == mode then
        -- Drive a selected workspace and check its confirmation against the one physical XML.
        --@param root string Folder containing the disposable program image.
        --@param data string Synthetic profile whose only conversation is marked.
        --@return nil No return value.
        --@effect Opens a private desktop child and exercises one guarded workspace operation.
        --@error Rejects a wrong count, missing draft warning, stale approval or inconsistent mark or log.
        f.case("Workspace " .. mode, function(root, data)
            f.configure(data)
            local workspace = root .. "\\GROUP"
            assert(n.fs_mkdir(workspace))
            local saved = f.session(data, workspace, "original")
            local path = assert(sessions.path(data, saved.id))
            local before = assert(n.fs_stat(path))
            assert(config.change(assert(config.load(data)), {marked={[saved.hash]=1}}))
            f.start(root, workspace)
            local main = f.control()
            if mode ~= "replace" then f.menu(main, 1001) end
            local input = f.control(main, "Edit")
            if mode == "draft" then op(input, "text", "unfinished") end
            local page = f.menu(main, 1003, "Workspaces")
            f.click(page, "Remove workspace")
            local box = f.control(nil, "#32770", "Remove workspace")
            if mode ~= "draft" then
                local expected = t("workspace_confirm", workspace, 1)
                local match = false
                for _, c in ipairs(op(box, "children")) do
                    if op(c, "class") == "Static" then
                        local text = op(c, "text"):gsub("\r", "")
                        if text == expected then match = true end
                    end
                end
                assert(match, "confirmation must count one saved conversation")
                if mode == "replace" then
                    assert(n.fs_rename(path, path .. ".kept") and n.fs_copy_new(path .. ".kept", path))
                    assert(n.fs_stat(path).stamp == before.stamp)
                    if n.fs_identity(path) == n.fs_identity(path .. ".kept") then
                        -- FAT has no number for a file, so an exact copy is the same file to the program.
                        print("Workspace replace skipped: this file system does not tell a copy from its original")
                        op(box, "menu", 7)
                        -- Wait until the refused confirmation has gone.
                        --@param none Captures the confirmation and the main window.
                        --@return boolean True once the window can be used again.
                        f.until_ready(function() return not op(box, "exists") and op(main, "enabled") == 1 end, "withdrawn")
                        op(main, "close")
                        f.exit(0)
                        return
                    end
                end
                op(box, "menu", 6)
                -- Wait for the actual storage result before inspecting the error or the XML.
                --@param none Captures the private modal dialog, frame and original file.
                --@return boolean True after the dialog closes and the expected outcome becomes visible.
                --@error Rejects removal of an unconfirmed replacement.
                f.until_ready(function()
                    if mode == "replace" then assert(n.fs_stat(path), "replacement removed") end
                    return not op(box, "exists") and (mode == "replace" and not not f.find(0, "#32770")
                        or mode == "blank" and op(main, "enabled") == 1 and not n.fs_stat(path))
                end, "workspace result")
            end
            if mode ~= "blank" then
                box = f.control(nil, "#32770", "Remove workspace")
                f.control(box, "Static", t(mode == "draft" and "workspace_guard" or "workspace_changed"))
                assert(op(f.control(box, "Button"), "point", 1) == 1)
                -- Wait until the child can close its workspace page again.
                --@param none Captures the private frame and information box.
                --@return boolean True when no modal window owns the page.
                f.until_ready(function() return not op(box, "exists") and op(main, "enabled") == 1 end, "dismiss warning")
                if mode == "draft" then
                    f.close(main, page)
                    assert(op(input, "text") == "unfinished")
                    op(input, "text", "")
                end
            end
            op(main, "close")
            f.exit(0)
            local removed = mode == "blank"
            assert((not n.fs_stat(path)) == removed and n.fs_stat(workspace))
            assert((not config.load(data).marked[saved.hash]) == removed)
            local logged = false
            for _, entry in ipairs(assert(n.fs_list(data .. "\\LOG"))) do
                local log = assert(n.fs_read(data .. "\\LOG\\" .. entry.name))
                if log:find("\tdeleted\t" .. saved.hash, 1, true) then logged = true end
            end
            assert(logged == removed)
        end)
    end
end
if not arg[2] then print("Workspace actions PASS") end
