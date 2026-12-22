--[[
Author: WaterRun
Date: 2026-12-22
File: audit.lua
Description: Exercise portable session adoption, valid Git branch names and partial searches in disposable local directories.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local util = require("yaca.util")
local fs = require("yaca.fsx")
local config = require("yaca.config")
local tools = require("yaca.agent.tools")

-- Reopen a same-volume history using a fresh catalog with a different drive letter.
--@param none Uses an independent session module and one synthetic conversation.
--@return nil No return value.
--@effect Writes an isolated settings file and XML without switching the host's drive.
--@error Rejects false recovery prompts, lost bytes or an incorrectly reconstructed path.
test("portable history alone or mixed with drive folders", function()
    local data = util.join(scratch, "volume")
    assert(config.load(data))
    local first = assert(loadfile("src/yaca/sessions.lua"))()
    first.portable_drive = "P"
    local item = first.new("P:\\Logs")
    item.messages = { { role = "user", content = "Travel" } }
    assert(first.save(data, item))
    local path = assert(first.path(data, item.id))
    local raw = assert(native.fs_read(path))
    equal(item.id, "~\\Logs\\Travel")
    for _, letter in ipairs({ "P", "R" }) do
        local fresh = assert(loadfile("src/yaca/sessions.lua"))()
        fresh.portable_drive = letter
        equal(fresh.list(data)[1].workspace, letter .. ":\\Logs")
        assert(config.load(data, true))
        assert(config.load(data))
        equal(native.fs_read(path), raw)
    end
    assert(fs.mkdirs(util.join(data, "CONTEXT\\C")))
    assert(config.load(data))
    equal(native.fs_read(path), raw)
end)

-- Resolve valid local and packed references while keeping unsafe paths out of file operations.
--@param none Uses synthetic SHA-1 names and a private repository.
--@return nil No return value.
--@effect Writes HEAD, refs and packed-refs below the temporary installation.
--@error Raises if an ordinary name is rejected or a malformed reference is followed.
test("Git branches with Unicode and punctuation", function()
    local git = require("yaca.git")
    local root = util.join(scratch, "branches")
    local base = util.join(root, ".git")
    local head, digest = util.join(base, "HEAD"), ("a"):rep(40)
    assert(fs.mkdirs(util.join(base, "refs\\heads\\codex")))
    assert(fs.mkdirs(util.join(base, "objects")))
    for _, name in ipairs({ "现场", "test+ui", "v1.0", "feat@2" }) do
        local ref = "refs/heads/codex/" .. name
        assert(native.fs_write(head, "ref: " .. ref .. "\n"))
        assert(native.fs_write(util.join(base, ref), digest .. "\n"))
        equal(assert(git.open(root)).branch, "codex/" .. name)
    end
    assert(native.fs_write(util.join(base, "packed-refs"), digest .. " refs/heads/修复+2\n"))
    assert(native.fs_write(head, "ref: refs/heads/修复+2\n"))
    equal(assert(git.open(root)).head, digest)
    for _, name in ipairs({ "../HEAD", "codex//现场", "codex\\现场", "bad:ref", ".hidden", "conflict.lock", "a@{b" }) do
        local ref = "refs/heads/" .. name
        assert(native.fs_write(util.join(base, "packed-refs"), digest .. " " .. ref .. "\n"))
        assert(native.fs_write(head, "ref: " .. ref .. "\n"))
        assert(not git.open(root), name)
    end
end)

-- Compare the result of an implicit exclusion with a deliberate search of a named directory.
--@param none Uses one synthetic log in a normally excluded directory.
--@return nil No return value.
--@effect Creates a private dependency directory and runs two direct searches.
--@error Rejects an unqualified negative result or a lost explicitly requested match.
test("search identifies excluded subtrees", function()
    local root = util.join(scratch, "exclusion")
    assert(fs.mkdirs(util.join(root, "node_modules")))
    assert(native.fs_write(util.join(root, "node_modules\\only.log"), "probe-937"))
    local broad, failed = tools.search.run({ workspace = root }, { query = "probe-937" })
    assert(not failed and broad:find("partial search") and broad:find("node_modules"), broad)
    local direct, err = tools.search.run({ workspace = root }, { query = "probe-937", path = "node_modules" })
    assert(not err and direct:find("only.log:1: probe-937", 1, true), direct)
end)
