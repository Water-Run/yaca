--[[
Author: WaterRun
Date: 2026-12-22
File: rename.lua
Description: Drive the real rename dialog for a closed catalog row in the Lua UI host, changing the source owner while the dialog is open.
]]
package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local n,sched = require("yaca.native"), require("yaca.sched")
local s = require("yaca.sessions")
local appmod = require("yaca.app")

-- Yield the UI for a bounded number of milliseconds.
--@param delay integer Interval in milliseconds.
--@return nil No returned values.
--@effect Creates one wakeup and suspends only this scenario.
local function pause(delay)
    -- Wake the test on the next configured timer event.
    --@param none Uses the scenario's waiting key.
    --@return nil No returned values.
    --@effect Resumes this test coroutine.
    sched.after(delay,function() sched.wake("audit-rename") end)
    sched.wait("audit-rename")
end

-- Start the normal application controller using only temporary files.
--@param root string Private workspace and test installation.
--@param data string Synthetic profile.
--@return nil No returned values.
--@effect Opens the actual dialogs on an isolated desktop and inspects subsequent file names and conversation IDs.
--@error Stops if UI setup, file creation or the control rename fails.
f.case("Rename from history",function(root,data)
    f.configure(data)
    local one=f.session(data,root,"Stable")
    local old=f.session(data,root,"Original")
    local before=old.id
    require("yaca.datadir").locate({"--data",data})
    f.wire.observe_self()
    local app=assert(appmod.start({"--selftest",root}))
    local diagnostic
    -- Capture the conflict without blocking the private UI thread in a native message box.
    --@param owner integer Original dialog owner.
    --@param title string Localized caption.
    --@param text string Diagnostic displayed by the controller.
    --@param kind string Message box type.
    --@return string Negative response, allowing no additional changes.
    --@effect Records the presence of a diagnostic.
    n.ui_message=function(owner, title, text, kind)
        assert(owner == app.root and title == "Rename conversation" and kind == "error")
        diagnostic = text
        return "no"
    end
    -- Pick a closed row and submit the new title using the real dialog controls.
    --@param item table Selected catalog row.
    --@param change boolean Whether a second writer reuses the old name.
    --@return nil No returned values.
    --@effect Renames the original, creates a replacement when requested, then submits the pending dialog.
    --@error Stops for missing controls, invalid input or failure of the unchanged case.
    local function visit(item,change)
        local target=change and "Unexpected" or "Expected"
        local original=item.hash
        app.rename(item)
        pause(120)
        local popup=assert(f.find(0,"YacaWindow","Rename conversation"))
        local field=assert(f.find(popup,"Edit"))
        assert(f.op(field,"text")==item.title)
        local other
        if change then
            assert(s.save(data,old,"Moved"))
            other=f.session(data,root,"Original")
            assert(other.id==before and other.hash~=original)
        end
        f.op(field,"text",target)
        pause(60)
        f.op(assert(f.find(popup,"Button","Save")),"point",1)
        for _ = 1, 100 do
            pause(40)
            if not f.op(popup,"exists") then break end
        end
        assert(not f.op(popup,"exists"))
        local renamed=s.load(data,s.mirror(root).."\\"..target)
        if not change then
            assert(not diagnostic and renamed and renamed.hash == one.hash)
        else
            assert(not renamed, "renamed an unselected replacement")
            assert(diagnostic == require("yaca.i18n").t("rename_changed"))
            assert(assert(s.load(data,before)).hash == other.hash)
            assert(assert(s.load(data,old.id)).hash == original)
        end
    end
    -- Wait for initial indexing and run the control followed by the changed source.
    --@param none Uses the synthetic catalog and application controller.
    --@return nil No returned values.
    --@effect Exercises two real dialogs, then requests a normal UI shutdown.
    --@error Raises on unexpected initial indexing or control state.
    local function run()
        for _ = 1, 100 do
            pause(40)
            if not app.indexing then break end
        end
        local rows={}
        for _,item in ipairs(app.catalog) do rows[item.hash]=item end
        visit(assert(rows[one.hash]),false)
        visit(assert(rows[old.hash]),true)
        appmod.quit(app,true)
    end
    -- End a failed scenario rather than leaving the private desktop running.
    --@param why string Scheduler error.
    --@return nil No returned values.
    --@effect Writes the error and posts the quit message.
    local function abort(why) print(why) n.ui_quit(2) end
    sched.spawn(run,abort)
    assert(n.ui_run()==0)
end)
