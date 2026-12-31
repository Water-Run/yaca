--[[
Author: WaterRun
Date: 2027-01-01
File: sessions.lua
Description: Private XML contexts in a mirror of the workspace under __yaca__\CONTEXT. A logical path is the address, not a persistent session id. No separate index or credentials are stored.
]]

local native = require("yaca.native")
local media = require("yaca.media")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local context = require("yaca.context")
local xml = require("yaca.xml")
local sched = require("yaca.sched")

local M = {}
local catalog = {}

-- Reject traversal, aliases and non-file Win32 names before reading a stored or supplied address.
--@param part string One component in the mirror.
--@return boolean True for an ordinary directory or file stem.
local function valid(part)
    if part == "" or part:find('[%c<>:"/\\|?*]') or part:find("[ .]$") then return false end
    local base = part:match("^[^.]*"):upper():gsub(" +$", "")
    return not (base == "CON" or base == "NUL" or base == "AUX" or base == "PRN" or base:match("^COM%d$")
        or base:match("^LPT%d$") or base == "CONIN$" or base == "CONOUT$" or base == "CLOCK$"
        or base:match("^COM\194[\185\178\179]$") or base:match("^LPT\194[\185\178\179]$"))
end

-- Drive letter of the removable volume holding the data folder, or nil. Workspaces on that volume are
-- recorded under "~", so their chats are found again when the volume has another letter elsewhere.
M.portable_drive = nil

-- Map the selected Windows volume and folder to the historical relative Context tree.
--@param workspace string Absolute drive or UNC directory.
--@return string|nil Relative directory with a canonical drive letter, or "~" for the data's own removable
-- volume, or nil for unsupported names.
function M.mirror(workspace)
    local path = util.normalize(workspace)
    if path:sub(1, 8):upper() == "\\\\?\\UNC\\" then path = "\\\\" .. path:sub(9)
    elseif path:sub(1, 4) == "\\\\?\\" then path = path:sub(5) end
    if not util.is_absolute(path) then return nil end
    path = util.canonical(path)
    local drive, tail = path:match("^(%a):\\(.*)$")
    local root = drive and drive:upper() or "UNC"
    if drive and root == M.portable_drive then root = "~" end
    local segments = { root }
    for part in (tail or path):gmatch("[^\\]+") do
        if not valid(part) then return nil end
        segments[#segments + 1] = part
    end
    if not drive and #segments < 3 then return nil end
    return table.concat(segments, "\\")
end

-- Decode an exact mirror address. The parent directory is the authority for the workspace.
--@param id string Relative path beneath CONTEXT without the .xml extension.
--@return string|nil Canonical workspace, or nil for a malformed address.
--@return string|nil File stem when valid.
function M.location(id)
    local parent, stem = id:match("^(.+)\\([^\\]+)$")
    if not parent or not valid(stem) then return nil end
    local drive, tail = parent:match("^([A-Z])\\(.*)$")
    local path
    if (parent == "~" or parent:sub(1, 2) == "~\\") and M.portable_drive then
        path = M.portable_drive .. ":\\" .. (parent == "~" and "" or parent:sub(3))
    elseif parent:match("^[A-Z]$") then path = parent .. ":\\"
    elseif drive then path = drive .. ":\\" .. tail
    elseif parent:sub(1, 4) == "UNC\\" then path = "\\\\" .. parent:sub(5)
    else return nil end
    if M.mirror(path) ~= parent then return nil end
    return util.canonical(path), stem
end

-- Describe an orphan mirror with a label that cannot be mistaken for a Windows path.
--@param id string Relative XML address with the file stem.
--@return string|nil Display group for relocation only, or nil for normal or invalid addresses.
function M.detached(id)
    local letter, rest = id:match("^([A-Z~])\\(.+)$")
    if not letter or (letter ~= M.portable_drive and not (letter == "~" and not M.portable_drive)) then return nil end
    if rest:sub(1, 1) == "\\" or rest:sub(-1) == "\\" or rest:find("\\\\", 1, true) then return nil end
    for part in rest:gmatch("[^\\]+") do if not valid(part) then return nil end end
    return "<" .. letter .. ">:\\" .. (rest:match("^(.*)\\") or "")
end

-- Derive a transient lookup key for drafts and unreadable files without a valid saved identifier.
--@param id string Relative Context path without extension.
--@return string Short SHA-256 lookup value, recalculated after a move or rename.
function M.hash(id)
    return util.hex(native.sha256("/" .. id:gsub("\\", "/") .. ".xml")):sub(1, 16):upper()
end

-- Normalize a title to one safe Windows file stem. Never use user text as a directory.
--@param title string Proposed name or the first message.
--@return string Safe, UTF-8 bounded stem, or an empty string when there is no useful name.
function M.stem(title)
    local value = util.trim(util.valid_utf8(title):gsub("[%c]+", " "):gsub('[<>:"/\\|?*]+', " "))
    value = value:gsub("%s+", " "):gsub("[ .]+$", ""):gsub("%.[Xx][Mm][Ll]$", ""):gsub("[ .]+$", "")
    value = value:gsub("sk%-%w%w%w%w%w%w%w%w[%w_%-]+", "[key]")
    value = util.truncate(value, 158):gsub("[ .]+$", "")
    if value == "" then return "" end
    if not valid(value) then value = "_" .. value end
    return value
end

-- Allocate an in-memory name without reserving a disk file until the first message.
--@param workspace string Absolute Windows workspace.
--@return string Relative future address, or a draft-only name on an unsupported root.
--@effect Obtains a short random label from Windows.
local function address(workspace)
    local suffix = util.hex(native.random_bytes(4) or tostring(os.time())):upper()
    return (M.mirror(workspace) or "") .. "\\draft-" .. suffix
end

-- Create a draft. No empty context is written on startup.
--@param workspace string Absolute workspace folder.
--@return table New in-memory conversation with no persistent grants.
--@effect Reads random bytes for its temporary name.
function M.new(workspace)
    local now = os.time()
    return { id = address(workspace), title = "", workspace = workspace, created = now, updated = now,
        messages = {}, usage = { input = 0, output = 0 } }
end

-- A deep workspace can exceed MAX_PATH when mirrored beside the executable.
--@param directory string Absolute portable data root, without relative segments.
--@return string Explicit Win32 filesystem path for the internal mirror only.
local function physical(directory)
    directory = util.normalize(directory)
    if directory:sub(1, 4) == "\\\\?\\" then return directory end
    if directory:match("^%a:\\") then return "\\\\?\\" .. directory end
    if directory:sub(1, 2) == "\\\\" then return "\\\\?\\UNC\\" .. directory:sub(3) end
    return directory
end

-- Resolve a validated path without crossing a directory link in the portable data tree.
--@param directory string Portable data folder.
--@param id string Context mirror address.
--@param create boolean Whether to create missing mirror directories.
--@param detached boolean|nil Permit a validated orphan source, for an explicit relocation or deletion only.
--@param spelling boolean|nil Resolve stored directory names for a new or reopened chat.
--@return string|nil Full XML file path on success.
--@return string|nil Failure reason.
--@return string|nil Mirror directory using the on-disk spelling when requested.
--@effect May create directories one at a time, verifying each component.
local function resolve(directory, id, create, detached, spelling)
    if not media.attached(directory) then return nil, media.error() end
    local workspace, name = M.location(id)
    local mirror = workspace and M.mirror(workspace)
    if detached and not create and M.detached(id) then mirror, name = id:match("^(.+)\\([^\\]+)$") end
    if not mirror then return nil, "invalid Context address" end
    local parent = physical(directory)
    local components = spelling and {}
    local root = native.fs_stat(parent)
    if not root or not root.dir or root.reparse then return nil, "invalid data directory" end
    for part in ("CONTEXT\\" .. mirror):gmatch("[^\\]+") do
        parent = util.join(parent, part)
        local info = native.fs_stat(parent, spelling)
        if not info and create then
            local made, why = native.fs_mkdir(parent)
            if not made then return nil, why end
            info = native.fs_stat(parent, spelling)
        end
        if not info or not info.dir or info.reparse then return nil, "unavailable Context directory: " .. parent end
        if components then components[#components + 1] = info.name end
    end
    local path = util.join(parent, name .. ".xml")
    local info = native.fs_stat(path)
    if info and (info.dir or info.reparse) then return nil, "invalid Context file: " .. path end
    return path, nil, components and table.concat(components, "\\", 2)
end

-- Return the checked path of an existing XML for a user-requested desktop operation.
--@param directory string Portable data folder.
--@param id string Conversation address.
--@return string|nil Normal Windows path or nil if the file or its parent is unavailable.
--@return string|nil Diagnostic on failure.
function M.path(directory, id)
    local path, err = resolve(directory, id, false)
    if not path or not native.fs_stat(path) then return nil, err or "XML unavailable" end
    return util.join(directory, "CONTEXT\\" .. id .. ".xml")
end

local registration = ".yaca-workspace"
local signature = "yaca workspace 1\r\n"

-- Distinguish an explicit workspace from a directory used only to reach a nested workspace.
--@param path string Exact registration file inside a checked Context mirror.
--@param entry table Directory entry or file information.
--@return boolean True only for the small registration file written by this program.
--@effect Reads at most one byte more than the signature and never follows a directory link.
local function registered(path, entry)
    return not entry.dir and not entry.reparse and entry.size == #signature
        and native.fs_read(path, #signature + 1) == signature
end

-- Keep an explicitly selected folder visible even when only its children have conversations.
--@param directory string Portable data directory.
--@param workspace string Absolute Windows working directory, already checked by the asynchronous picker.
--@return boolean|nil True if the directory is registered.
--@return string|nil Path diagnostic.
--@effect Writes a fixed marker inside the mirror, with no path, conversation or user data.
function M.register(directory, workspace)
    local mirror = M.mirror(workspace)
    if not mirror then return nil, "Invalid workspace" end
    local path, err = resolve(directory, mirror .. "\\workspace-check", true)
    if not path then return nil, err end
    local marker = util.join(util.dirname(path), registration)
    -- Serialize explicit registration with conversation saves and removal of the same mirror.
    --@param none Captures the verified marker path.
    --@return boolean|nil True for an existing or newly published registration.
    --@return string|nil Conflict or write error.
    --@effect Never replaces a foreign file at the reserved name.
    local function add()
        local entry = native.fs_stat(marker)
        if not entry then return native.fs_write(marker, signature, true) end
        if registered(marker, entry) then return true end
        return nil, "workspace_changed"
    end
    return native.fs_locked(util.join(physical(directory), "CONTEXT\\.workspace-lock"), add)
end

-- Build a deletion preview restricted to this directory's own messages. Children are independent workspaces.
--@param list table Current XML catalog.
--@param workspace string Selected workspace.
--@return table Matching summaries from the currently displayed generation.
function M.in_folder(list, workspace)
    local result = {}
    for _, item in ipairs(list) do
        if not item.transient and item.workspace:lower() == workspace:lower() then result[#result + 1] = item end
    end
    return result
end

-- Recognize only the fixed eight-byte random suffix emitted by a rename transaction.
--@param name string Leaf filename.
--@return string|nil Original XML stem or nil for unrelated files.
local function staged(name)
    local stem, token = name:match("^(.+)%.xml%.rename%-(%x+)$")
    if token and #token == 16 and valid(stem) then return stem end
end

-- Retire superseded stages before their published successors leave this directory.
--@param directory string Active profile, rechecked before each removal.
--@param parent string Physical folder protected by the workspace lock.
--@param files table Current directory entries.
--@param selected table Map of confirmed stable identifiers to their current XML paths.
--@param revision string|nil For single deletion, the exact revision selected before confirmation.
--@return boolean|nil True when no earlier generation can be restored after this operation.
--@return string|nil Conflict or cleanup diagnostic, leaving the published file intact.
--@effect Removes only fully decoded, strictly older generations of selected conversations.
local function retire_stages(directory, parent, files, selected, revision)
    for _, entry in ipairs(files) do
        local stem = staged(entry.name)
        if stem and not entry.dir and not entry.reparse then
            local path = util.join(parent, entry.name)
            local head, _, identity, stamp = native.fs_read_at(path, 0, 8192)
            if not head then return nil, "workspace_changed" end
            local valid_header, header = pcall(context.header, head)
            local live = valid_header and selected[header.hash]
            if live then
                local read, root, digest = pcall(xml.read, path)
                local loaded, current, current_digest = pcall(xml.read, live)
                if not read or not loaded or revision and current_digest ~= revision then return nil, "workspace_changed" end
                local ok, old = pcall(context.decode, root)
                local verified, published = pcall(context.decode, current)
                if not ok or not verified or old.name ~= stem or old.hash ~= header.hash
                    or old.hash ~= published.hash or old.created ~= published.created
                    or published.name .. ".xml" ~= util.basename(live)
                    or old.generation >= published.generation then return nil, "workspace_changed" end
                if not media.attached(directory) then return nil, media.error() end
                local removed, reason = native.fs_remove_revision(path, digest, identity .. stamp)
                if not removed then return nil, reason end
            end
        end
    end
    return true
end

-- Capture independent revisions for just the saved direct children shown in a workspace prompt.
--@param directory string Active profile root.
--@param workspace string Selected registered path or detached group label.
--@param list table Current catalog or navigation rows including possible empty tabs.
--@param relocating boolean True only when explicitly reassigning a workspace.
--@return table|nil Complete selection or nil if any file cannot be bound.
--@return string|nil Conflict key for the workspace dialog.
--@effect Reads all selected revisions before showing the prompt and invalidates obsolete entries.
function M.prepare_workspace(directory, workspace, list, relocating)
    local rows = M.in_folder(list, workspace)
    for i, item in ipairs(rows) do
        local selection, reason = M.prepare_delete(directory, item, relocating and item.detached)
        if not selection then return nil, reason == "delete_changed" and "workspace_changed" or reason end
        selection.hash = item.hash
        rows[i] = selection
    end
    return rows
end

-- Move or remove just the XMLs that matched the confirmation. Nested workspaces remain independent.
--@param directory string Portable installation data directory.
--@param workspace string Exact workspace to retire, never passed as a filesystem deletion target.
--@param expected table Saved selections from the prompt or immediate noninteractive catalog entries.
--@param destination string|nil A different verified project directory for reassociation, nil for deletion.
--@return boolean|nil True on completion.
--@return string|nil Failure key or Windows diagnostic.
--@effect Moves only verified entries inside Context, with no-overwrite and reverse rollback under the mirror lock.
local function retire_workspace(directory, workspace, expected, destination)
    local mirror = M.mirror(workspace)
    local detached = not mirror and destination and expected[1] and M.detached(expected[1].id) == workspace
    if detached then mirror = expected[1].id:match("^(.+)\\[^\\]+$") end
    if not mirror then return nil, "workspace_invalid" end
    local probe, reason = resolve(directory, mirror .. "\\workspace-check", false, detached)
    if not probe then return nil, reason end
    local parent = util.dirname(probe)
    local root = util.join(physical(directory), "CONTEXT")
    if not util.is_within(parent, root) or parent == root then return nil, "workspace_invalid" end
    local target = destination and M.mirror(destination)
    if destination and (not target or target:lower() == mirror:lower()) then return nil, "workspace_invalid" end
    local confirmed, moved = {}, {}
    for _, item in ipairs(expected) do
        local source = detached and M.detached(item.id) or M.location(item.id)
        if not source or source:lower() ~= workspace:lower() or confirmed[item.id] then return nil, "workspace_changed" end
        local snapshot, reason = item, nil
        if not item.selection then snapshot, reason = M.prepare_delete(directory, item, detached) end
        if not snapshot then return nil, reason == "delete_changed" and "workspace_changed" or reason end
        confirmed[item.id] = snapshot
    end
    -- Restore already staged files if the catalog changes before publication.
    --@param failure string Reason to report to the caller.
    --@return nil Always indicates a failed deletion.
    --@return string Original failure or rollback error.
    --@effect Restores original names without replacing concurrent files.
    local function rollback(failure)
        for i = #moved, 1, -1 do
            local record = moved[i]
            local ok, err = native.fs_rename(record.staging, record.path)
            if not ok then failure = tostring(err) .. "\n" .. record.staging end
        end
        return nil, failure
    end
    -- Hold the shared directory lock while checking and publishing the selected generation.
    --@param none Captures the confirmed directory and set of files.
    --@return boolean|nil True after the confirmed XML files were moved or removed.
    --@return string|nil Detailed conflict or I/O error.
    --@effect Rejects links and never traverses sub-workspaces for deletion.
    local function remove()
        local files, err = native.fs_list(parent)
        if not files then return nil, err end
        local paths, selected, checks = {}, {}, {}
        for _, entry in ipairs(files) do
            if not entry.dir and entry.name:lower():match("%.xml$") then
                local item = confirmed[mirror .. "\\" .. entry.name:sub(1, -5)]
                local path = util.join(parent, entry.name)
                if not item or entry.reparse or item.stamp ~= entry.stamp or item.size ~= entry.size
                    or not native.fs_check_revision(path, item.revision, item.selection) then
                    catalog[path] = nil
                    return nil, fsx.differs(path, "workspace_changed")
                end
                paths[#paths + 1], checks[path] = path, item
                if item.stable then selected[item.hash] = path end
            end
        end
        if #paths ~= #expected then return nil, "workspace_changed" end
        local marker = util.join(parent, registration)
        local entry = native.fs_stat(marker)
        if entry and registered(marker, entry) then
            local identity = native.fs_identity(marker)
            if not identity then return nil, "workspace_changed" end
            checks[marker] = { revision = native.sha256(signature), selection = identity .. entry.stamp }
            paths[#paths + 1] = marker
        end
        local folder
        if target then
            local checked, failure = resolve(directory, target .. "\\workspace-check", true)
            if not checked then return nil, failure end
            folder = util.dirname(checked)
            if folder == root or not util.is_within(folder, root) then return nil, "workspace_invalid" end
            for _, source in ipairs(paths) do
                if native.fs_stat(util.join(folder, util.basename(source))) then return nil, "workspace_collision" end
            end
        end
        local cleared, issue = retire_stages(directory, parent, files, selected)
        if not cleared then return nil, issue end
        for _, path in ipairs(paths) do
            local check = checks[path]
            local staging = folder and util.join(folder, util.basename(path))
                or path .. ".remove-" .. util.hex(native.random_bytes(8))
            -- Move a single file only under its normal writer lock.
            --@param none Uses the validated mirror filename.
            --@return boolean|nil True on a successful move.
            --@return string|nil System error.
            --@effect Verifies the selected bytes under the file lock, journals the move and checks the new name.
            local function stage()
                catalog[path] = nil
                if not media.attached(directory) or not native.fs_check_revision(path, check.revision, check.selection) then
                    return nil, fsx.differs(path, "workspace_changed")
                end
                local renamed, failure = native.fs_rename(path, staging)
                if not renamed then return nil, failure end
                moved[#moved + 1] = { path = path, staging = staging, check = check }
                if not native.fs_check_revision(staging, check.revision, check.selection) then
                    return nil, "workspace_changed"
                end
                return true
            end
            local ok, why = native.fs_locked(path .. ".yaca-lock", stage)
            if not ok then return rollback(why) end
        end
        if not folder then
            while #moved > 0 do
                local item = moved[#moved]
                local ok, why = native.fs_remove_revision(item.staging, item.check.revision, item.check.selection)
                if not ok then return rollback(why) end
                moved[#moved] = nil
            end
        elseif #paths == 0 then
            local ok, why = native.fs_write(util.join(folder, registration), signature, true)
            if not ok then return nil, why end
        end
        local cursor = parent
        while cursor ~= root and util.is_within(cursor, root) do
            local entries = native.fs_list(cursor)
            if not entries or #entries ~= 0 then break end
            local ok, why = native.fs_remove(cursor)
            if not ok then
                if cursor == parent and not folder then return nil, why end
                break
            end
            cursor = util.dirname(cursor)
        end
        return true
    end
    return native.fs_locked(util.join(root, ".workspace-lock"), remove)
end

-- Retire one confirmed workspace, leaving projects and external backups intact.
--@param directory string Portable data directory.
--@param workspace string Original workspace.
--@param expected table Direct conversation summaries from the displayed generation.
--@return boolean|nil True after a successful removal.
--@return string|nil Conflict or filesystem diagnostic.
--@effect Removes the corresponding mirror files only.
function M.remove_workspace(directory, workspace, expected)
    xml.release(util.join(physical(directory), "CONTEXT"), true)
    return retire_workspace(directory, workspace, expected)
end

-- Reassociate a renamed or moved workspace while preserving conversation filenames and contents.
--@param directory string Portable data directory.
--@param workspace string Original workspace.
--@param expected table Confirmed direct conversation summaries.
--@param destination string Path chosen in the asynchronous directory browser.
--@return boolean|nil True after publication in the new mirror.
--@return string|nil Conflict or filesystem diagnostic.
--@effect Moves private mirror entries only. Neither project directory is a file operation target.
function M.relocate(directory, workspace, expected, destination)
    if type(destination) ~= "string" or destination == "" then return nil, "workspace_invalid" end
    xml.release(util.join(physical(directory), "CONTEXT"), true)
    return retire_workspace(directory, workspace, expected, destination)
end

-- Tell a conversation file that another program has open for a moment from a lasting failure.
--@param message any Diagnostic of a failed save.
--@return boolean True when the same save may succeed a little later. A file marked read-only does not change by waiting.
function M.held(message)
    if tostring(message):find("marked read-only", 1, true) then return false end
    local number = tonumber(tostring(message):match("Windows %a*%s*(%d+)"))
    return number == 5 or number == 32 or number == 33 or number == 1224
end

-- Save a live turn to a known filename without blocking the event loop on file I/O.
--@param directory string Private conversation root.
--@param session table Single-writer conversation, stable until this coroutine resumes.
--@param name string Existing verified file stem.
--@param generation integer Successor to the durable generation.
--@param now integer UTC update timestamp.
--@param ref string Persistent conversation identifier.
--@return boolean|nil True after the native worker has committed the replacement.
--@return string|nil Diagnostic for an invalid path, lock conflict, encoding or I/O failure.
--@effect Yields between encoding blocks and while verifying, hashing and flushing the file.
local function checkpoint(directory, session, name, generation, now, ref)
    local document = {}
    for k, v in pairs(session) do document[k] = v end
    document.title, document.hash = name, ref
    -- The window repaints and takes a Stop between blocks of the immutable history, before any writer lock.
    local ok, bytes = pcall(context.encode, document, name, generation, now, sched.slices(), true)
    if not ok then return nil, tostring(bytes) end
    local path
    -- Resolve again after any yields and secure the per-file lock before releasing the mirror.
    --@param none Uses the frozen id, bytes and expected revision.
    --@return integer|nil Worker identifier, or nil if the operation could not start.
    --@return string|nil Diagnostic from the path resolver or native writer.
    --@effect Launches a worker owning a private copy of the encoded generation.
    local function launch()
        local problem
        path, problem = resolve(directory, document.id, false)
        if not path then return nil, problem end
        xml.release(path)
        return native.fs_checkpoint(path, bytes, document.revision)
    end
    if not media.attached(directory) then return nil, media.error() end
    local job, err = native.fs_locked(util.join(physical(directory), "CONTEXT\\.workspace-lock"), launch)
    if not job then return nil, err end
    bytes = nil
    local event = sched.wait("commit:" .. job)
    if event.type == "verify" and not M.held(("Windows %d"):format(event.number)) then
        return nil, "Context changed or was removed. Reopen it before continuing."
    end
    if event.type ~= "saved" then
        local info = event.number == 5 and native.fs_stat(path)
        return nil, ("Context %s failed (Windows error %d): %s%s"):format(event.type, event.number,
            native.text_error(event.number), info and info.readonly and " (the file is marked read-only)" or "")
    end
    session.updated, session.title, session.name, session.hash = now, name, name, ref
    session.generation, session.revision = generation, event.data
    session.unsaved = nil
    session.state = context.status(document)
    catalog[path] = nil
    return true
end

-- Save one complete generation. First writes and explicit renames resolve a safe title under the mirror lock.
--@param data_dir string Absolute portable data directory.
--@param session table In-memory session with its last published revision fingerprint.
--@param requested string|nil Explicit rename. Other saves keep the current address.
--@param background boolean|nil Permit yielding for existing unchanged addresses in a scheduled UI turn.
--@param expected table|nil Closed history row and revision selected before the rename dialog opened.
--@return boolean|nil True on successful publication.
--@return string|nil Failure diagnostic, or rename_cleanup when publication succeeded but an earlier stage remains.
--@effect Serializes under a writer lock, optionally awaiting a worker. Updates the generation only after commit.
function M.save(data_dir, session, requested, background, expected)
    if #session.messages == 0 then return true end
    if not media.attached(data_dir) then return nil, media.error() end
    local id, old = session.id, session.id
    local parent, previous = M.location(id)
    local fork = not parent or M.mirror(parent) ~= M.mirror(session.workspace)
    if expected and (not requested or fork or expected.id ~= id or expected.revision ~= session.revision
        or expected.hash ~= session.hash or expected.generation ~= session.generation) then
        return nil, "rename_changed"
    end
    if fork then id = address(session.workspace) end
    local generation = fork and 1 or (session.generation or 0) + 1
    local now = math.max(os.time(), session.updated)
    local base = requested or session.title
    if not requested and (not base or base == "") then base = session.messages[1].content or "" end
    local name = (generation == 1 or requested) and M.stem(base) or previous
    if name == "" then
        if requested then return nil, "invalid_title" end
        name = os.date("Chat %Y-%m-%d %H-%M-%S", session.created)
    end
    local directory = M.mirror(session.workspace)
    if not directory then return nil, "Invalid workspace" end
    if background and generation > 1 and not requested and session.revision
        and directory .. "\\" .. name == old and coroutine.isyieldable() then
        return checkpoint(data_dir, session, name, generation, now, session.hash)
    end
    local prior, err, stored = resolve(data_dir, id, generation == 1, false, generation == 1)
    if not prior then return nil, err end
    xml.release(prior)
    local workspace = session.workspace
    if stored and stored ~= directory then
        local actual = M.location(stored .. "\\workspace-check")
        if not actual or native.fs_identity(actual) ~= native.fs_identity(workspace) then
            return nil, "workspace_collision"
        end
        directory, workspace = stored, actual
    end
    local path, revision
    local ref = generation > 1 and session.hash or util.hex(native.random_bytes(8)):upper()
    -- Refuse to overwrite another window's newer generation or an unrelated file.
    --@param none Uses the validated target and expected revision.
    --@return boolean|nil True on atomic commit, nil on a conflict or I/O failure.
    --@return string|nil Failure diagnostic or a warning about the previous file after a successful rename.
    --@effect Checks the previous generation under the lock and publishes the complete replacement.
    local function publish()
        local selection = expected and expected.selection
        if expected then
            if not native.fs_check_revision(prior, expected.revision, expected.selection) then
                catalog[prior] = nil
                return nil, fsx.differs(prior, "rename_changed")
            end
        elseif generation > 1 and requested then
            local digest, original = native.fs_snapshot(prior)
            if not digest or digest ~= session.revision then return nil, fsx.differs(prior, "rename_changed") end
            selection = original
        elseif generation > 1 then
            local success, _, previous = pcall(xml.read, prior, true)
            if not success or previous ~= session.revision then
                return nil, fsx.differs(prior, "Context changed or was removed. Reopen it before continuing.")
            end
        end
        local candidate, serial = name, 1
        while true do
            id = directory .. "\\" .. candidate
            local dest, issue = resolve(data_dir, id, false)
            if not dest then return nil, issue end
            path = dest
            if (generation > 1 and id:lower() == old:lower()) or not native.fs_stat(path) then break end
            if requested then return nil, "title_taken" end
            serial = serial + 1
            if serial > 10000 then return nil, "title_taken" end
            candidate = name .. " (" .. serial .. ")"
        end
        local document = {}
        for k, v in pairs(session) do document[k] = v end
        document.title, document.hash = candidate, ref
        local ok, bytes = pcall(context.encode, document, candidate, generation, now)
        if not ok then return nil, tostring(bytes) end
        revision = native.sha256(bytes)
        if generation == 1 or id == old then return native.fs_write(path, bytes, generation == 1, session.revision, selection) end
        local stage = prior .. ".rename-" .. util.hex(native.random_bytes(8))
        if not selection or not native.fs_check_revision(prior, session.revision, selection) then
            catalog[prior] = nil
            return nil, fsx.differs(prior, "rename_changed")
        end
        local staged, why = native.fs_rename(prior, stage)
        if not staged then return nil, why end
        local written, problem
        if native.fs_check_revision(stage, session.revision, selection) then
            written, problem = native.fs_write(path, bytes, true)
        else
            catalog[prior], problem = nil, "rename_changed"
        end
        if not written then
            local restored, failure = native.fs_rename(stage, prior)
            if not restored then return nil, tostring(failure) .. "\n" .. stage end
            return nil, problem
        end
        if not native.fs_remove_revision(stage, session.revision, selection) then return true, "rename_cleanup" end
        return true
    end
    -- Serialize with a confirmed directory removal so no session can appear during its commit.
    --@param none Uses the current Context root and selected XML.
    --@return boolean|nil True when the XML was published.
    --@return string|nil Lock or publication error, or a warning about a retained rename stage.
    --@effect Keeps the per-file lock while the global mirror lock is held.
    local function guarded() return native.fs_locked(prior .. ".yaca-lock", publish) end
    local saved, reason = native.fs_locked(util.join(physical(data_dir), "CONTEXT\\.workspace-lock"), guarded)
    if not saved then return nil, reason end
    session.id, session.updated = id, now
    session.workspace = workspace
    session.title, session.name, session.hash = util.basename(id), util.basename(id), ref
    session.generation, session.revision = generation, revision
    session.unsaved = nil
    session.state = context.status(session)
    catalog[prior], catalog[path] = nil, nil
    return true, reason
end

-- Open XML by its mirror address. Unknown formats never enter the agent loop.
--@param data_dir string Absolute portable data directory.
--@param id string Relative context address.
--@param progress function|nil Cooperative progress callback used only by scheduled readers.
--@return table|nil Verified conversation with a directory-derived workspace.
--@return string|nil Error for a missing, malformed or unsupported document.
--@effect Reads one bounded XML file without executing recorded operations.
function M.load(data_dir, id, progress)
    local path, err, stored = resolve(data_dir, id, false, false, true)
    if not path then return nil, err end
    id = stored .. "\\" .. util.basename(id)
    local parsed, root, digest = pcall(xml.read, path, false, progress)
    if not parsed then return nil, tostring(root) end
    local ok, record = pcall(context.decode, root, progress)
    if not ok then return nil, "Invalid Context XML: " .. tostring(record) end
    local workspace, name = M.location(id)
    if record.name ~= name then return nil, "Context name does not match its filename" end
    record.id, record.workspace, record.revision = id, workspace, digest
    return record
end

-- Read an entire validated chat on a scheduled coroutine, allowing the UI to process pending events.
--@param directory string Profile root captured at selection.
--@param id string Relative mirror address of the selected document.
--@param cancelled function Returns true if the operation no longer owns this selection.
--@return table|nil Loaded conversation or nil on failure or cancellation.
--@return string|nil Diagnostic from the reader, including a cancelled operation.
--@effect Borrows a file handle during parsing and yields between complete blocks without a writer lock.
function M.load_scheduled(directory, id, cancelled)
    local rest = sched.slices()
    -- Give control back to the message pump only when a time slice has elapsed.
    --@param none Uses the current owner and time slice.
    --@return nil No value.
    --@effect May yield to the scheduler.
    --@error Stops the reader when its owner has gone away, closing its input and parser.
    local function progress()
        rest()
        if cancelled() then error("cancelled", 0) end
    end
    return M.load(directory, id, progress)
end

-- Recover a missing original only if the entire sibling set rules out another published generation.
--@param directory string Active profile, checked again under the mirror lock.
--@param parent string Physical folder holding the staged XML.
--@return table|nil New directory listing, nil on contention or ambiguity.
--@effect Restores valid, unambiguous XMLs without replacing files or deleting unrelated stages.
local function recover_renames(directory, parent)
    -- Recheck disk state after serializing with writers, renames and workspace removal.
    --@param none Uses the enclosing physical mirror and profile.
    --@return table|nil Current directory listing, nil if a sibling cannot be identified safely.
    --@effect Validates complete staged documents and moves only uniquely identifiable originals.
    local function restore()
        if not media.attached(directory) then return nil end
        local current = native.fs_list(parent)
        if not current then return nil end
        local used, names, candidates = {}, {}, {}
        for _, entry in ipairs(current) do
            local stem = staged(entry.name)
            local path = util.join(parent, entry.name)
            if stem and not entry.dir and not entry.reparse then
                local valid_header, header = pcall(context.header, native.fs_read(path, 8192) or "")
                if valid_header and header.name == stem then
                    local read, root = pcall(xml.read, path)
                    if not read then return nil end
                    local ok, item = pcall(context.decode, root)
                    if ok and item.hash == header.hash and item.name == stem then
                        if candidates[item.hash] then used[item.hash] = true end
                        names[stem] = (names[stem] or 0) + 1
                        candidates[item.hash] = { from = path, stem = stem }
                    end
                end
            elseif entry.name:lower():sub(-4) == ".xml" and (not entry.dir or entry.reparse) then
                if entry.reparse then return nil end
                local ok, item = pcall(context.header, native.fs_read(path, 8192) or "")
                if not ok then return nil end
                if item.hash then used[item.hash] = true end
            end
        end
        for hash, entry in pairs(candidates) do
            local to = util.join(parent, entry.stem .. ".xml")
            if not used[hash] and names[entry.stem] == 1 and not native.fs_stat(to) and media.attached(directory) then
                native.fs_rename(entry.from, to)
            end
        end
        return (native.fs_list(parent))
    end
    local lock = util.join(physical(directory), "CONTEXT\\.workspace-lock")
    return (native.fs_locked(lock, restore))
end

-- Remove unfinished copies that a forced end or a power failure left between writing and renaming.
--@param parent string Folder of conversations.
--@param names string[] Files whose name has the form of such a copy.
--@param now integer|nil Current time in epoch seconds, by default the clock.
--@return integer Number of removed files.
--@effect Deletes a copy only if it is older than ten minutes and the process named in it no longer runs. The conversation
-- itself is a complete file at any time and is not touched.
function M.sweep(parent, names, now)
    local alive, removed = {}, 0
    local running = native.script_processes()
    if not running then return 0 end
    for _, process in ipairs(running) do alive[process.pid] = true end
    for _, name in ipairs(names) do
        local pid = name:match("^~yaca%-(%x%x%x%x%x%x%x%x)%-%x%x%x%x%x%x%x%x%.tmp$")
        local path = util.join(parent, name)
        local info = pid and not alive[tonumber(pid, 16)] and native.fs_stat(path)
        if info and not info.dir and not info.reparse and (now or os.time()) - info.mtime > 600 and native.fs_remove(path) then
            removed = removed + 1
        end
    end
    return removed
end

-- Build the disposable catalog from the mirror. Ignore locks, archive directories and links.
--@param data_dir string Portable data folder.
--@param limit integer|nil Maximum displayed rows.
--@param folders table|nil Optional index of explicit registrations and directories with XML.
--@param cooperate function|nil Optional yield point for the startup reader. Never called while holding a file lock.
--@return table Ordered summaries with the exact relative address of each XML.
--@effect Reads up to 8192 bytes per ordinary XML. Checks interrupted rename stages before restoring them.
-- Removes unfinished copies of earlier runs.
function M.list(data_dir, limit, folders, cooperate)
    if not media.attached(data_dir) then return {} end
    local root = util.join(physical(data_dir), "CONTEXT")
    local info = native.fs_stat(root)
    if not info or info.reparse or not info.dir then return {} end
    local result, stack, fresh = {}, { "" }, {}
    while #stack > 0 do
        if cooperate then cooperate(#result) end
        if cooperate and not media.attached(data_dir) then return {} end
        local relative = table.remove(stack)
        local parent = util.join(root, relative)
        local entries = native.fs_list(parent)
        local workspace = M.location(relative .. "workspace-check")
        local detached = not workspace and M.detached(relative .. "workspace-check")
        workspace = workspace or detached
        if workspace and entries then
            for _, entry in ipairs(entries) do
                if not entry.dir and not entry.reparse and staged(entry.name) then
                    entries = recover_renames(data_dir, parent) or entries
                    break
                end
            end
        end
        local key = workspace and workspace:lower()
        local left = {}
        for _, entry in ipairs(entries or {}) do
            if not entry.dir and os.time() - (entry.mtime or 0) > 600 and entry.name:find("^~yaca%-%x+%-%x+%.tmp$") then
                left[#left + 1] = entry.name
            end
        end
        if #left > 0 then M.sweep(parent, left) end
        for i, entry in ipairs(entries or {}) do
            if cooperate and i % 8 == 0 then cooperate(#result) end
            if not entry.reparse then
                if entry.dir and valid(entry.name) then
                    stack[#stack + 1] = relative .. entry.name .. "\\"
                elseif key and not detached and folders and entry.name == registration and registered(util.join(parent, entry.name), entry) then
                    folders[key] = workspace
                elseif key and not entry.dir and entry.name:sub(-4):lower() == ".xml" then
                    local name = entry.name:sub(1, -5)
                    if valid(name) then
                        local id = relative .. name
                        if folders then folders[key] = workspace end
                        local path = util.join(parent, entry.name)
                        local cached = catalog[path]
                        local passing = false
                        if not cached or cached.workspace ~= workspace or cached.stamp ~= entry.stamp or cached.size ~= entry.size then
                            local head, _, identity = native.fs_read_at(path, 0, 8192)
                            passing = not head
                            local ok, meta = pcall(context.header, head or "")
                            cached = { id = id, workspace = workspace, detached = not not detached,
                                hash = ok and meta.hash or M.hash(id), identity = identity,
                                generation = ok and meta.generation or nil,
                                stable = ok and meta.hash ~= nil, size = entry.size, elapsed = ok and meta.elapsed or nil,
                                created = ok and meta.created or nil, finished = ok and meta.finished or nil,
                                stamp = entry.stamp, title = ok and meta.title or name, updated = ok and meta.updated or entry.mtime,
                                state = not ok and "unreadable" or meta.state or "saved" }
                        end
                        -- A file that another program has open is read again next time. Its stamp would not change.
                        if not passing then fresh[path] = cached end
                        result[#result + 1] = cached
                    end
                end
            end
        end
    end
    catalog = fresh
    table.sort(result, M.newer)
    if limit then for i = #result, limit + 1, -1 do result[i] = nil end end
    return result
end

-- Filter conversation titles, path hashes and paths with literal, ASCII case-insensitive matching.
--@param list table Session summaries in display order.
--@param query string Text typed in the history search field.
--@return table Matching summaries in their original order.
function M.filter(list, query)
    local needle = util.trim(query):lower()
    local result = {}
    for _, item in ipairs(list) do
        if item.title:lower():find(needle, 1, true) or item.workspace:lower():find(needle, 1, true)
            or (item.hash and item.hash:lower() == needle) then
            result[#result + 1] = item
        end
    end
    return result
end

-- Order session summaries newest first.
--@param left table First summary.
--@param right table Second summary.
--@return boolean True when left is newer, using the id as a stable tie-breaker.
function M.newer(left, right)
    if left.updated == right.updated then return left.id > right.id end
    return left.updated > right.updated
end

-- Bind a displayed row to one revision before confirming a change or queueing an unreadable backup.
--@param data_dir string Active profile directory.
--@param item table Catalog row with the original identity, stamp, size and optional stable identifier.
--@param detached boolean|nil Allow a validated detached mirror, for an explicit relocation or deletion.
--@return table|nil Independent selection with a digest even for malformed XML.
--@return string|nil Failure reason if the selected file cannot be verified.
--@effect Reads a bounded header and streams the revision without holding locks across the prompt.
function M.prepare_delete(data_dir, item, detached)
    local path, reason = resolve(data_dir, item.id, false, detached)
    if not path then return nil, reason end
    local head, size, identity, stamp = native.fs_read_at(path, 0, 8192)
    if not head or not identity or identity ~= item.identity or stamp ~= item.stamp or size ~= item.size then
        catalog[path] = nil
        return nil, fsx.differs(path, "delete_changed")
    end
    local ok, header = pcall(context.header, head)
    if ok ~= item.stable or ok and (header.hash ~= item.hash or header.generation ~= item.generation) then
        catalog[path] = nil
        return nil, fsx.differs(path, "delete_changed")
    end
    local read, _, revision = pcall(xml.read, path, true)
    if not read or item.revision and item.revision ~= revision then
        catalog[path] = nil
        return nil, fsx.differs(path, "delete_changed")
    end
    return { id = item.id, hash = ok and header.hash or nil, revision = revision, selection = identity .. stamp,
        stable = ok, generation = item.generation, stamp = stamp, size = size, detached = detached or nil }
end

-- Delete just the confirmed revision, following the publisher's lock order.
--@param data_dir string Active profile directory.
--@param expected table File selection returned by prepare_delete.
--@return boolean|nil True after the selected XML was removed.
--@return string|nil Conflict or file error.
--@effect Retires earlier stages, removes the verified file and invalidates its cached row.
function M.delete(data_dir, expected)
    local original, reason = resolve(data_dir, expected.id, false, expected.detached)
    if not original then return nil, reason end
    -- Serialize the directory scan with rename, relocation and removal of the whole workspace.
    --@param none Uses the original profile and selection.
    --@return boolean|nil True when the per-file removal succeeded.
    --@return string|nil Lock, path or version failure.
    --@effect Resolves the original name under lock and acquires its writer lock.
    local function guarded()
        local path, err = resolve(data_dir, expected.id, false, expected.detached)
        if not path then return nil, err end
        -- Check earlier versions before unlinking the only live address.
        --@param none Captures the confirmed XML and both held locks.
        --@return boolean|nil True after removal of the selected revision.
        --@return string|nil Conflict or I/O diagnostic.
        --@effect Removes verified files only and discards the potentially stale catalog entry.
        local function remove()
            xml.release(path)
            catalog[path] = nil
            if expected.hash then
                local parent = util.dirname(path)
                local files, failure = native.fs_list(parent)
                if not files then return nil, failure end
                local ok, why = retire_stages(data_dir, parent, files, { [expected.hash] = path }, expected.revision)
                if not ok then return nil, why end
            end
            if not media.attached(data_dir) then return nil, media.error() end
            return native.fs_remove_revision(path, expected.revision, expected.selection)
        end
        return native.fs_locked(path .. ".yaca-lock", remove)
    end
    return native.fs_locked(util.join(physical(data_dir), "CONTEXT\\.workspace-lock"), guarded)
end

return M
