--[[
Author: WaterRun
Date: 2026-12-26
File: publication.lua
Description: Exercise conflicting file saves, exact encoded byte limits, extraction rollback and ZIP naming with disposable data.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local util = require("yaca.util")
local docs = require("yaca.agent.documents")
local archive = require("yaca.archive")
local root = util.join(scratch, "publication")
assert(native.fs_mkdir(root, true))

-- Resolve only fixture-owned paths for the archive writer.
--@param name string Name under this case's scratch directory.
--@return string Absolute canonical path.
local function path(name)
    return util.canonical(util.join(root, name))
end
local writer = require("yaca.agent.scriptlib.archive").new(path)

-- Force another complete save at the Lua/native handoff after the last Lua revision check.
--@param none Uses a local work file and a temporary wrapper around the real publisher.
--@return nil No result.
--@effect Replaces one fixture file, restoring the original native entry point even on failure.
--@error Rejects stale edits, stale whole-file overwrites and leaked temporary files.
test("publish checks the previous version at replacement", function()
    local file, write = path("editor.txt"), native.fs_write
    for _, args in ipairs({{ old = "before", new = "after" }, { content = "overwrite" }}) do
        assert(write(file, "before"))
        local changed
        -- Install an independent editor's version before the checked native commit.
        --@param target string Work file in this fixture.
        --@param ... any Payload, exclusive flag and optional revision information.
        --@return boolean|nil Native publication result.
        --@return string|nil Native error.
        --@effect Writes two competing versions of this disposable file.
        --@error Rejects an unexpected target or failed competing write.
        native.fs_write = function(target, ...)
            assert(target == file and write(target, "edited"))
            changed = true
            return write(target, ...)
        end
        local ok, size, reason = pcall(docs.publish, file, args)
        native.fs_write = write
        assert(ok and changed and not size and reason, "stale editor overwrote an external save")
        equal(native.fs_read(file), "edited")
        for _, row in ipairs(assert(native.fs_list(root))) do assert(not row.name:match("^~yaca%-")) end
    end
end)

-- Exercise the final byte limit after BOM and UTF-16 conversion for both edit and write.
--@param none Uses the private work file.
--@return nil No result.
--@effect Writes an exactly 32 MiB fixture then removes it.
--@error Rejects publication above the limit or loss of the previous bytes.
test("edit bounds the encoded result", function()
    local file, limit = path("wide.txt"), 32 * 1024 * 1024
    local before = "\255\254" .. ("A\0"):rep(limit // 2 - 2) .. "B\0"
    assert(native.fs_write(file, before, true))
    assert(not docs.publish(file, { old = "B", new = "BCD" }), "oversized edit accepted")
    assert(not docs.publish(file, { content = ("a"):rep(limit // 2) }), "oversized write accepted")
    assert(native.fs_read(file) == before)
    equal(docs.publish(file, { old = "B", new = "C" }), limit)
    assert(native.fs_remove(file))
end)

for _, folder in ipairs({"alpha", "beta"}) do
    assert(native.fs_mkdir(path(folder), true))
    assert(native.fs_write(path(folder .. "/run.log"), folder, true))
end

-- Preserve a prior archive when inputs collapse to the same output member.
--@param none Uses ordinary fixture logs inside and outside the base.
--@return nil No result.
--@effect Attempts to replace a disposable archive, then reads back a valid one.
--@error Rejects ambiguous names or a change to a pre-existing archive on error.
test("zip rejects colliding relative names", function()
    local file = path("bundle.zip")
    assert(native.fs_write(file, "prior", true))
    for _, sources in ipairs({{"alpha", "beta"}, {"alpha", "alpha/run.log"}}) do
        local count, reason = writer.zip("bundle.zip", sources, {base = "alpha"})
        assert(not count and reason:find("run.log", 1, true), "duplicate member published")
        equal(native.fs_read(file), "prior")
    end
    equal(writer.zip("bundle.zip", {"alpha", "beta"}), 2)
    assert(archive.inspect(assert(native.fs_read(file))))
    equal(writer.read("bundle.zip", "beta/run.log"), "beta")
end)

-- Verify the entire staged tree including entries that did not come from the archive.
--@param none Uses a locally generated archive with two directories.
--@return nil No result.
--@effect Adds a foreign note in the root or a nested directory between extraction steps.
--@error Rejects publication of an extra entry, loss of the note or a missing retention warning.
test("extraction rejects unexpected staged files", function()
    assert(writer.zip("notes.zip", {"alpha", "beta"}) == 2)
    local sample = assert(archive.inspect(assert(native.fs_read(path("notes.zip")))))
    for _, sub in ipairs({"", "alpha"}) do
        local parent = path("notes-" .. sub)
        assert(native.fs_mkdir(parent, true))
        local note
        -- Save an unrelated file in the private staging directory.
        --@param done integer Number of extracted members.
        --@return boolean Continue to the final verification.
        --@effect Writes a test note only after the first archive member.
        --@error Raises on a missing stage or failed write.
        local function add(done)
            if done == 1 then
                local folder = util.join(parent, assert(native.fs_list(parent))[1].name)
                note = util.join(util.join(folder, sub), "local-note.txt")
                assert(native.fs_write(note, "outside", true))
            end
            return true
        end
        local dest = util.join(parent, "out")
        local ok, _, kept = archive.extract(sample, dest, add)
        assert(not ok and kept and not native.fs_stat(dest) and native.fs_read(note) == "outside")
    end
end)

-- Cancel after a staged member is replaced, modified or left alone.
--@param none Uses a two-member ZIP created inside the test folder.
--@return nil No result.
--@effect Substitutes a file in an extraction callback and checks rollback ownership.
--@error Rejects deletion of a replacement, a leaked clean member or partial publication.
test("cancel extract keeps external changes", function()
    assert(writer.zip("two.zip", {"alpha", "beta"}) == 2)
    local sample = assert(archive.inspect(assert(native.fs_read(path("two.zip")))))
    -- On FAT a rewritten member with the same bytes and times cannot be told from the first one.
    local numbered = native.fs_drive_info(root:sub(1, 3)).format == "NTFS"
    for _, mode in ipairs(numbered and {"clean", "replace", "modify", "folder"} or {"clean", "modify", "folder"}) do
        local parent = path(mode)
        assert(native.fs_mkdir(parent, true))
        local member
        -- Intervene between first and second member, before the destination exists.
        --@param done integer Number of completed members.
        --@return boolean False after observing the first member.
        --@effect Rewrites a test member or substitutes its parent in two of the cases.
        --@error Rejects missing staging data or an unexpected file identity.
        local function cancel(done)
            if done == 0 then return true end
            local row = assert(native.fs_list(parent))[1]
            assert(row and row.name:match("^yaca%-unzip%-"))
            local folder = util.join(parent, row.name .. "\\alpha")
            member = util.join(folder, "run.log")
            equal(native.fs_read(member), "alpha")
            if mode == "replace" then
                assert(native.fs_rename(member, member .. ".old"))
                assert(native.fs_write(member, "alpha", true))
            elseif mode == "modify" then
                assert(native.fs_write(member, "later"))
            elseif mode == "folder" then
                assert(native.fs_rename(folder, folder .. "-old"))
                assert(native.fs_mkdir(folder, true))
            end
            return false
        end
        local destination = util.join(parent, "output")
        local ok, reason = archive.extract(sample, destination, cancel)
        assert(not ok and reason == "zip_cancel" and member and not native.fs_stat(destination))
        if mode == "clean" then equal(#assert(native.fs_list(parent)), 0)
        elseif mode == "folder" then assert(native.fs_stat(util.dirname(member)))
        else equal(native.fs_read(member), mode == "replace" and "alpha" or "later") end
    end
end)

-- Emulate a same-file, same-length and same-time source change at the worker boundary.
--@param none Uses one selected revision and a real background copy.
--@return nil No result.
--@effect Changes only the private XML and substitutes its fresh metadata for the simulated preserved identity.
--@error Rejects export of either a newer generation or different bytes from the selected generation.
test("backup binds the clicked XML bytes", function()
    local backup = require("yaca.backup")
    local sessions = require("yaca.sessions")
    local sched = require("yaca.sched")
    local settings = assert(require("yaca.config").load(path("data")))
    settings.backup_dir, settings.logging = path("copies"), false
    local doc = sessions.new(root)
    doc.title, doc.messages = "entry", {{role = "user", content = "FIRST"}}
    assert(sessions.save(settings.data_dir, doc))
    local source = assert(sessions.path(settings.data_dir, doc.id))
    local before = assert(native.fs_read(source))
    local app = {settings = settings, catalog = {}}
    -- Exit only on a terminal comparison or copy event.
    --@param none Captures the one queued source.
    --@return nil No result.
    --@effect Ends the current nested test event loop.
    function app.backup_changed()
        if next(app.backups.records) and not app.backups.id then native.ui_quit(0) end
    end
    native.events_set_handler(sched.dispatch)
    for _, generation in ipairs({"2", "1"}) do
        -- FAT keeps times in steps of two seconds. An earlier write of the same size would not show in the list.
        if native.fs_drive_info(root:sub(1, 3)).format ~= "NTFS" then os.execute("ping -n 4 127.0.0.1 >nul") end
        assert(native.fs_write(source, before))
        local row = sessions.list(settings.data_dir)[1]
        backup.configure(app, true)
        local target = util.join(app.backups.root, "CONTEXT\\" .. row.id .. ".xml")
        assert(require("yaca.fsx").mkdirs(util.dirname(target)))
        assert(native.fs_write(target, before))
        local start, changed = native.fs_backup, false
        -- Simulate a filesystem that preserves the input identity and timestamp on overwrite.
        --@param input string Source XML.
        --@param output string Destination XML.
        --@param copy boolean Copy flag.
        --@param units integer Root prefix length in bytes.
        --@param selection string Original identity and FILETIME.
        --@param ... any Size and selected content reference.
        --@return integer|nil Worker id.
        --@return string|nil Native start error.
        --@effect Rewrites the source, then launches the real worker with equal metadata.
        --@error Rejects a different source selection, length or failed mutation.
        native.fs_backup = function(input, output, copy, units, selection, ...)
            assert(selection == row.identity .. row.stamp)
            local after = before:gsub('generation="1"', 'generation="' .. generation .. '"'):gsub("FIRST", "OTHER")
            assert(#before == #after and native.fs_write(source, after))
            changed = true
            return start(input, output, copy, units, native.fs_identity(source) .. native.fs_stat(source).stamp, ...)
        end
        local ok, err = pcall(backup.request, app, {row}, true)
        native.fs_backup = start
        assert(ok and changed, err)
        -- Bound worker completion without mistaking timeout for a verified failure.
        --@param none Uses the native test loop.
        --@return nil No result.
        --@effect Requests a failing exit after six seconds.
        local cancel = sched.after(6000, function() native.ui_quit(1) end)
        local code = native.ui_run()
        cancel()
        local state = backup.status(app, row)
        backup.stop(app)
        assert(code == 0 and state == "failed" and native.fs_read(target) == before, "unselected XML published: " .. tostring(state) .. " code " .. tostring(code))
    end
end)

-- Compare worker parts and single-string snapshots through edits to mutable records.
--@param none Uses temporary in-memory histories with escaped Unicode content and tool results.
--@return nil No result.
--@error Rejects stale cache hits, duplicate lines or changed XML limits.
test("worker lines preserve every updated field", function()
    local context = require("yaca.context")
    local session = require("yaca.sessions").new(root)
    session.hash, session.checkpoint_cache = "1234567890ABCDEF", {}
    local text = ("日志 & text\r\n"):rep(250)
    local result = {role="tool", name="read", tool_call_id="a", content=text, is_error=true}
    local call = {id="a", name="read", arguments='{"path":"sample.txt"}'}
    session.messages = {{role="user",content=text}, {role="assistant",content="",tool_calls={call}}, result}
    for generation = 1, 7 do
        if generation == 6 then call.arguments = '{"path":"other.txt"}' end
        if generation == 7 then call.signature = "signed" end
        if generation == 2 then result.content, result.is_error, result.elapsed = text.."new", nil, 51 end
        if generation == 3 then result.decision, result.at = "allow", session.updated end
        if generation == 4 then call.id, result.tool_call_id, call.name, result.name = "b", "b", "list", "list" end
        if generation == 5 then session.messages[1].content = "short" end
        local parts = context.encode(session, "worker", generation, session.updated, nil, true)
        local plain = {}
        for key, value in pairs(session) do plain[key] = value end
        plain.checkpoint_cache = nil
        local xml = context.encode(plain, "worker", generation, session.updated)
        equal(table.concat(parts, "\r\n"), xml)
        equal(context.decode(xml).messages[3].content, result.content)
    end
    assert(not native.xml_fits({("<N/>"):rep(300000), "<N/>"}))
    -- The elements of the parts add up to those of the document, with and without kept records.
    local limit = native.xml_nodes
    local _, nodes = native.xml_fits(context.encode(session, "worker", 8, session.updated))
    for round = 1, 2 do
        native.xml_nodes = nodes
        local fits = pcall(context.encode, session, "worker", 8, session.updated, nil, true)
        native.xml_nodes = nodes - 1
        local tight = pcall(context.encode, session, "worker", 8, session.updated, nil, true)
        native.xml_nodes = limit
        assert(fits and not tight, "element count differs in round " .. round)
        session.checkpoint_cache = {}
    end
    -- Records made ahead are those of the save itself.
    local steps, before = 0, context.encode(session, "worker", 9, session.updated)
    session.checkpoint_cache = {}
    -- Count the messages.
    --@param none Called after each message.
    --@return nil No return value.
    --@effect Advances the counter.
    context.prepare(session, function() steps = steps + 1 end)
    equal(steps, 3)
    equal(context.encode(session, "worker", 9, session.updated), before)
end)

-- Check batch boundaries independently of native RichEdit text or display language.
--@param none Uses short turns, a long response and multi-call assistant batches.
--@return nil No value.
--@error Rejects omissions, unpaired results or a batch that cannot make forward progress.
test("conversation batches preserve tool results", function()
    local pages = require("yaca.ui.scrollback")
    local messages = {}
    for i = 1, 500 do
        messages[#messages+1] = {role="user",content="Q" .. i}
        messages[#messages+1] = {role="assistant",content="",tool_calls={{id="one"},{id="two"}}}
        messages[#messages+1] = {role="tool",content="A"}
        messages[#messages+1] = {role="tool",content="B"}
        messages[#messages+1] = {role="assistant",content=i == 50 and ("large"):rep(10000) or "done"}
    end
    local last, visited = #messages, 0
    while last > 0 do
        local first = pages.first(messages, last)
        assert(first > 0 and first <= last and messages[first].role ~= "tool")
        if messages[last].role == "tool" then assert(messages[last].content == "B") end
        visited, last = visited + last - first + 1, first-1
    end
    equal(visited, #messages)
end)

-- Keep archived chats out of the everyday lists while the catalog still holds them.
--@param none Uses four saved conversations and a controller without windows.
--@return nil No return value.
--@effect Writes and reads a disposable profile.
--@error Rejects a lost, listed or renumbered conversation, a forgotten mark or a stale archive entry.
test("archived conversations leave only the lists", function()
    local config, sessions = require("yaca.config"), require("yaca.sessions")
    local navigation = require("yaca.ui.navigation")
    local data = util.join(root, "archived")
    assert(native.fs_mkdir(data))
    local settings, chats = assert(config.load(data)), {}
    for i, title in ipairs({ "one", "two", "three", "four" }) do
        chats[i] = sessions.new(root)
        chats[i].title, chats[i].messages = title, { { role = "user", content = title } }
        assert(sessions.save(data, chats[i]))
    end
    local app = { settings = settings, tabs = { items = {} }, root = 0 }
    navigation.refresh(app)
    equal(#app.recent, 4)
    navigation.mark(app, chats[2])
    assert(navigation.archive(app, chats[2], true) and navigation.archive(app, chats[3], true))
    assert(navigation.archive(app, chats[3], true), "a repeated request must succeed")
    for _, state in ipairs({ app, { settings = assert(config.load(data)), tabs = app.tabs, root = 0 } }) do
        navigation.refresh(state)
        equal(#state.catalog, 4)
        equal(#state.recent, 2)
        equal(#state.combined, 2)
        equal(#state.marked, 0)
        equal(state.archived_count, 2)
        equal(#state.groups[1].items, 2)
        equal(state.groups[1].archived, 2)
        assert(state.settings.marked[chats[2].hash], "archiving dropped the mark")
    end
    -- Removal must see every conversation of the folder, not only the listed ones.
    equal(#assert(sessions.prepare_workspace(data, root, app.catalog, false)), 4)
    assert(navigation.archive(app, chats[2], false))
    equal(#app.marked, 1)
    equal(#app.recent, 3)
    for _, item in ipairs(sessions.list(data)) do
        if item.hash == chats[3].hash then
            assert(sessions.delete(data, assert(sessions.prepare_delete(data, item))))
            navigation.mark(app, item, true)
        end
    end
    equal(#app.catalog, 3)
    assert(not assert(config.load(data)).archived[chats[3].hash], "a deleted chat is still listed as archived")
end)

-- Recover old oversized parameters without relaxing the budget on ordinary XML.
--@param none Uses a generated conversation and a wide array in the old format.
--@return nil No result.
--@error Rejects changed call pairing, retained over-budget arguments or a missing whole-document guard.
test("legacy wide argument recovery and cumulative node limit", function()
    local context = require("yaca.context")
    local sessions = require("yaca.sessions")
    local chat = sessions.new(root)
    chat.hash = "AB0123456789CDEF"
    chat.messages = {{role="user",content="read"},
        {role="assistant",content="",tool_calls={{name="read",id="a",arguments='{"path":"x"}'}}},
        {role="tool",name="read",tool_call_id="a",content="refused",is_error=true}}
    local xml = context.encode(chat, "sample", 1, chat.updated)
    local wide = "<Arguments><Array>" .. ("<Number>0</Number>"):rep(300001) .. "</Array></Arguments>"
    local old = xml:gsub("<Arguments>.-</Arguments>", wide)
    local saved = context.decode(old)
    equal(saved.messages[2].tool_calls[1].arguments, "")
    equal(saved.messages[3].content, "refused")
    local again = context.encode(saved, "sample", 2, chat.updated)
    assert(again:find("<Invalid/>", 1, true) and context.decode(again))
    assert(native.xml_fits(("<N/>"):rep(300000)))
    assert(not native.xml_fits(("<N/>"):rep(300001)))
end)

-- Reject an oversized message on publication and recover one written by an earlier build.
--@param none Uses one local example image and a compressed model view.
--@return nil No result.
--@effect Reads an existing manual image without sending data.
--@error Rejects lost images, detached references or a successful over-limit save.
test("legacy pictures preserve compressed references", function()
    local context = require("yaca.context")
    local images = require("yaca.images")
    local pic = assert(images.parse(assert(native.fs_read("docs/images/en/question.png"))))
    local chat = require("yaca.sessions").new(root)
    chat.hash = "AB0123456789CDEF"
    local user = { role = "user", content = "caption", images = {pic,pic,pic,pic,pic} }
    local reply = { role = "assistant", content = "reply" }
    chat.facts = {user, reply}
    chat.messages = {{role="user",summary=true,content="summary"}, {role="assistant",content="ok"}, user, reply}
    assert(not pcall(context.encode, chat, "photo", 1, chat.updated))
    table.remove(user.images)
    local xml = context.encode(chat, "photo", 1, chat.updated)
    local legacy = xml:gsub("(<Image .-</Image>)", "%1%1", 1)
    local saved = context.decode(legacy)
    equal(#saved.facts, 3)
    equal(#saved.facts[1].images, 4)
    equal(saved.facts[2].images[1].bytes, pic.bytes)
    equal(saved.messages[4], saved.facts[2])
    equal(saved.messages[5].content, "reply")
    assert(context.decode(context.encode(saved, "photo", 2, chat.updated)))
end)
