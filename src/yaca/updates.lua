--[[
Author: WaterRun
Date: 2026-12-12
File: updates.lua
Description: Check published stable yaca releases over the built-in HTTPS transport. No API keys, model settings, workspace or remote executable URLs are transmitted or used.
]]

local http = require("yaca.http")
local json = require("yaca.json")
local config = require("yaca.config")
local sched = require("yaca.sched")
local native = require("yaca.native")
local t = require("yaca.i18n").t
local M = { URL = "https://api.github.com/repos/Water-Run/yaca/releases/latest" }

-- Parse a stable three-part version with an optional lowercase tag prefix.
--@param value any Local version or release tag.
--@return table|nil Three decimal components or nil for pre-releases and invalid tags.
local function version(value)
    if type(value) ~= "string" then return nil end
    local a, b, c = value:match("^v?(%d+)%.(%d+)%.(%d+)$")
    if not a then return nil end
    for _, part in ipairs({ a, b, c }) do
        if #part > 5 or tonumber(part) > 65535 or part:match("^0%d") then return nil end
    end
    return { tonumber(a), tonumber(b), tonumber(c) }
end

-- Compare stable versions numerically, treating malformed cached values as unavailable.
--@param remote string Candidate GitHub tag.
--@param installed string Local version.
--@return boolean True only for an upgrade.
function M.newer(remote, installed)
    local a, b = version(remote), version(installed)
    if not a or not b then return false end
    for i = 1, 3 do
        if a[i] ~= b[i] then return a[i] > b[i] end
    end
    return false
end

-- Read an untrusted release response, accepting only a published release with an uploaded program.
--@param response table|nil Bounded HTTP response, nil for transport failure.
--@return string|nil Stable version without the tag prefix.
--@return string|nil Translation key explaining an unavailable result.
function M.parse(response)
    if not response then return nil, "update_failed" end
    if response.status == 404 then return nil, "update_empty" end
    if response.status ~= 200 then return nil, "update_failed" end
    local release = json.decode(response.body or "")
    if not json.is_object(release) or release.draft ~= false or release.prerelease ~= false
        or not version(release.tag_name) or type(release.assets) ~= "table" then return nil, "update_invalid" end
    for _, asset in ipairs(release.assets) do
        if json.is_object(asset) and asset.name == "yaca.exe" and asset.state == "uploaded"
            and type(asset.size) == "number" and asset.size > 0 then
            return (release.tag_name:gsub("^v", ""))
        end
    end
    return nil, "update_invalid"
end

-- Return the status for a manual check or an idle notification.
--@param state table Update state associated with this window.
--@return string Localized display text.
function M.status(state)
    if state.busy then return t("update_busy") end
    if state.error then return t(state.error) end
    if M.newer(state.settings.latest, state.current) then return t("update_available", state.settings.latest) end
    if version(state.settings.latest) then return t("update_current", state.settings.latest) end
    return t("update_idle")
end

-- Notify the main view and an optional open update dialog of a state transition.
--@param state table Window's update state.
--@return nil No return value.
--@effect Refreshes live windows only.
local function notify(state)
    if state.closed then return end
    if state.display then state.display() end
    state.changed()
end

-- Extract only displayable tag, publication date and channel. A preview never becomes an upgrade candidate.
--@param response table|nil Bounded reply to the anonymous releases query.
--@return table|nil Ordered release summaries, nil on failure.
--@return string|nil Translation key describing the failure.
function M.parse_list(response)
    if not response or response.status ~= 200 then return nil, "list_failed" end
    local entries = json.decode(response.body or "")
    if type(entries) ~= "table" or entries == json.null or json.is_object(entries) then return nil, "list_failed" end
    local result = {}
    for _, entry in ipairs(entries) do
        if json.is_object(entry) and entry.draft == false and type(entry.prerelease) == "boolean"
            and type(entry.tag_name) == "string" and #entry.tag_name <= 100 and entry.tag_name:match("^[%w%._%+%-]+$") then
            local date = type(entry.published_at) == "string" and entry.published_at:match("^%d%d%d%d%-%d%d%-%d%d")
            result[#result + 1] = { tag = entry.tag_name, preview = entry.prerelease, date = date or "" }
        end
    end
    return result
end

-- Refresh the public version list when the user visits the update page or checks again.
--@param state table Shared update state with an optional attached display.
--@return nil No return value.
--@effect Retrieves anonymous metadata from a fixed URL. Neither an asset nor a returned URL is opened.
function M.list(state)
    if state.closed or state.list_busy then return end
    state.list_busy, state.list_error = true, nil
    notify(state)
    -- Publish only validated tag information.
    --@param versions table|nil Release summaries.
    --@param reason string|nil Localized failure key.
    --@return nil No return value.
    --@effect Retires the list worker and updates the live display.
    local function done(versions, reason)
        state.list_busy, state.list_id, state.versions, state.list_error = false, nil, versions, reason
        notify(state)
    end
    -- Preserve the network id for application shutdown.
    --@param id integer HTTP request id.
    --@return nil No return value.
    --@effect Records the cancellable request.
    local function started(id) state.list_id = id end
    -- Request up to thirty recently published tags without attaching any model header or message.
    --@param none Uses the release source built into this program.
    --@return nil No return value.
    --@effect Yields until the bounded request completes.
    local function request()
        local response = http.request({ url = M.URL:gsub("/latest$", "?per_page=30"), method = "GET",
            headers = { { "Accept", "application/vnd.github+json" } }, timeout_ms = 12000, max_bytes = 1024 * 1024,
            proxy = http.parse_proxy(state.settings.proxy), on_start = started })
        done(M.parse_list(response))
    end
    -- Map internal failures to a local diagnostic.
    --@param message string Internal scheduler diagnostic.
    --@return nil No return value.
    --@effect Releases the busy state.
    local function failed(message) done(nil, "list_failed") end
    sched.spawn(request, failed)
end

-- Perform one bounded, anonymous GET through the existing HTTPS and proxy implementation.
--@param state table Update state shared by automatic and manual checks.
--@return boolean True when a request was scheduled.
--@effect Starts a worker and remembers the check date and last verified version in the portable INI.
function M.check(state)
    if state.busy or state.closed then return false end
    state.busy, state.error = true, nil
    notify(state)
    -- Finish the scheduled request without interrupting a conversation or approval dialog.
    --@param latest string|nil Parsed stable version.
    --@param reason string|nil Translation key on failure.
    --@return nil No return value.
    --@effect Releases the worker reference and stores only checked metadata.
    local function finish(latest, reason)
        state.id, state.busy, state.error = nil, false, reason
        if state.closed then return end
        local settings = state.settings
        settings.last_check = os.date("%Y-%m-%d")
        if latest or reason == "update_empty" then settings.latest = latest or "" end
        if not config.save(settings, false, true) then state.error = "update_save_failed" end
        notify(state)
    end
    -- Capture the worker id so exiting can cancel a slow TLS handshake.
    --@param id integer Native HTTP request identifier.
    --@return nil No return value.
    --@effect Records the update worker, independently of the active model call.
    local function started(id) state.id = id end
    -- Run the check asynchronously without any model request headers.
    --@param none Uses the fixed project endpoint and configured HTTP proxy.
    --@return nil No return value.
    --@effect Awaits HTTPS completion before painting a status.
    local function request()
        local response = http.request({ url = M.URL, method = "GET", timeout_ms = 12000,
            headers = { { "Accept", "application/vnd.github+json" } }, max_bytes = 1024 * 1024,
            proxy = http.parse_proxy(state.settings.proxy), on_start = started })
        finish(M.parse(response))
    end
    -- Convert unexpected scheduler failures to a local non-blocking status.
    --@param message string Internal diagnostic, excluded from the saved configuration.
    --@return nil No return value.
    --@effect Clears the busy state.
    local function failed(message) finish(nil, "update_failed") end
    sched.spawn(request, failed)
    return true
end

-- Defer automatic checks until the main window is responsive, at most once per local calendar day.
--@param state table Active window's update state.
--@return nil No return value.
--@effect Arms a timer unless the user has disabled checks or already checked today.
function M.schedule(state)
    local settings = state.settings
    if not settings.automatic or settings.last_check == os.date("%Y-%m-%d") then return end
    -- Recheck the setting in case the user opened the update dialog before the timer fired.
    --@param none Uses the live window settings.
    --@return nil No return value.
    --@effect Starts the check if still due.
    state.cancel = sched.after(1600, function()
        state.cancel = nil
        if settings.automatic and settings.last_check ~= os.date("%Y-%m-%d") then M.check(state) end
    end)
end

-- Stop any pending startup or network activity before destroying the main window.
--@param state table Window's update state.
--@return nil No return value.
--@effect Prevents late callbacks from reaching a destroyed window.
function M.stop(state)
    state.closed = true
    if state.cancel then state.cancel() end
    if state.id then native.http_cancel(state.id) end
    if state.list_id then native.http_cancel(state.list_id) end
end

return M
