--[[
Author: WaterRun
Date: 2026-12-30
File: updates.lua
Description: Check published stable yaca releases over the built-in HTTPS transport. No API keys, model settings, workspace or remote executable URLs are transmitted or used.
]]

local http = require("yaca.http")
local json = require("yaca.json")
local sched = require("yaca.sched")
local native = require("yaca.native")
local t = require("yaca.i18n").t
local M = { URL = "https://api.github.com/repos/Water-Run/yaca/releases/latest" }

-- Ask GitHub, also after the project or its owner has been given another name.
--@param options table Request for http.request.
--@return table|nil Response, nil for a transport failure.
--@effect Yields for each request. Follows at most three redirections, none of which may leave the server.
local function fetch(options)
    for _ = 1, 3 do
        local response = http.request(options)
        local target = response and response.status >= 301 and response.status <= 308 and response.headers.location
        if not target or target:sub(1, 23) ~= "https://api.github.com/" then return response end
        options.url = target
    end
    return http.request(options)
end

-- Read the UTC timestamp supplied by GitHub without relying on the local time zone or DST.
--@param value string|nil RFC 3339 UTC timestamp in whole seconds.
--@return integer|nil Seconds since 1970, or nil for absent or invalid dates.
local function utc(value)
    if type(value) ~= "string" then return nil end
    local year, month, day, hour, minute, second = value:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)Z$")
    if not year then return nil end
    year, month, day = tonumber(year), tonumber(month), tonumber(day)
    hour, minute, second = tonumber(hour), tonumber(minute), tonumber(second)
    if year < 1970 or year > 2999 or hour > 23 or minute > 59 or second > 59 then return nil end
    local leap = year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0)
    local lengths = { 31, leap and 29 or 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
    if not lengths[month] or day < 1 or day > lengths[month] then return nil end
    local prior = year - 1
    local days = (year - 1970) * 365 + prior // 4 - prior // 100 + prior // 400 - 477 + day - 1
    for i = 1, month - 1 do days = days + lengths[i] end
    return ((days * 24 + hour) * 60 + minute) * 60 + second
end

-- Compare release publication and local packaging independently of semantic version precedence.
--@param items table|nil Public release records, including previews.
--@param packed integer|nil Timestamp embedded in the executable, absent for the development host.
--@return string Localized signed difference or the ordinary release list heading.
function M.difference(items, packed)
    local latest
    for _, item in ipairs(items or {}) do
        if item.time and (not latest or latest.time < item.time) then latest = item end
    end
    if not latest or not packed then return t("versions") end
    local delta = latest.time - packed
    if delta == 0 then return t("published_same", latest.tag) end
    local n = math.abs(delta) // 60
    local age = n == 0 and t("short_interval") or n < 60 and t("interval_minutes", n)
        or n < 1440 and t("interval_hours", n // 60, n % 60)
        or t("interval", n // 1440, (n // 60) % 24, n % 60)
    return t(delta > 0 and "published_later" or "published_earlier", latest.tag, age)
end

-- Parse a stable major.minor version with an optional lowercase tag prefix.
--@param value any Local version or release tag.
--@return table|nil Two decimal components or nil for pre-releases and invalid tags.
local function version(value)
    if type(value) ~= "string" then return nil end
    local a, b = value:match("^v?(%d+)%.(%d+)$")
    if not a then return nil end
    for _, part in ipairs({ a, b }) do
        if #part > 5 or tonumber(part) > 65535 or part:match("^0%d") then return nil end
    end
    return { tonumber(a), tonumber(b) }
end

-- Compare stable versions numerically, treating malformed cached values as unavailable.
--@param remote string Candidate GitHub tag.
--@param installed string Local version.
--@return boolean True only for an upgrade.
function M.newer(remote, installed)
    local a, b = version(remote), version(installed)
    if not a or not b then return false end
    return a[1] > b[1] or a[1] == b[1] and a[2] > b[2]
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
    if state.busy or state.list_busy then return t("update_busy") end
    if state.list_error then return t(state.list_error) end
    if state.error == "update_empty" and state.versions and #state.versions > 0 then return t("update_previews") end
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
            local time = utc(entry.published_at)
            result[#result + 1] = { tag = entry.tag_name, preview = entry.prerelease,
                time = time, date = time and entry.published_at:sub(1, 10) or "" }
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
        local response = fetch({ url = M.URL:gsub("/latest$", "?per_page=30"), method = "GET",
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
--@effect Starts a worker and caches the verified version in memory for this run only.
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
        local known = settings.latest
        if latest or reason == "update_empty" then settings.latest = latest or "" end
        if latest and latest ~= known and M.newer(latest, state.current) then require("yaca.sound").play("update") end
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
        local response = fetch({ url = M.URL, method = "GET", timeout_ms = 12000,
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

-- Defer the startup check until the main window is responsive.
--@param state table Active window's update state.
--@return nil No return value.
--@effect Arms a single timer for this process unless automatic checks are disabled.
function M.schedule(state)
    local settings = state.settings
    if not settings.automatic or state.cancel or state.closed then return end
    -- Recheck the setting in case the user opened the update dialog before the timer fired.
    --@param none Uses the live window settings.
    --@return nil No return value.
    --@effect Starts the check if still due.
    state.cancel = sched.after(1600, function()
        state.cancel = nil
        if settings.automatic and not state.versions and not state.error then M.check(state) end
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
