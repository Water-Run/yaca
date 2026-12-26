--[[
Author: WaterRun
Date: 2026-12-26
File: http.lua
Description: The lua tool's http module: web pages and downloads over yaca's own TLS, which does not depend on what this version of Windows supports. Downloads go to a partial file and continue after an interruption. Pages can be reduced to readable text or a list of links.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")
local util = require("yaca.util")
local fsx = require("yaca.fsx")
local client = require("yaca.http")
local regex = require("yaca.agent.scriptlib.regex")

local M = {}

-- Largest body kept in memory unless the script sets another limit.
local MEMORY = 16 * 1024 * 1024
-- Bytes collected before a download is written to disk.
local BLOCK = 256 * 1024
-- Seconds before each further attempt while no new data arrives.
local WAITS = { 1, 2, 5, 10 }
local KNOWN = { headers = true, method = true, body = true, file = true, timeout = true, limit = true, proxy = true }

-- Run network work to its end inside a script, which has no message loop of its own.
--@param body function Work that waits through the scheduler.
--@return ... any Results of body.
--@effect Delivers queued events until the work has ended.
--@error Raises the failure of body.
local function await(body)
    local results, failure
    -- Keep the results for the waiting script.
    --@param none Uses the enclosing body.
    --@return nil No return value.
    local function run() results = table.pack(body()) end
    -- Keep the diagnostic of a failed run.
    --@param message string Traceback.
    --@return nil No return value.
    local function failed(message) failure = message end
    native.events_set_handler(sched.dispatch)
    io.stdout:flush()
    sched.spawn(run, failed)
    while not results and not failure do native.events_wait(500) end
    if failure then error(failure, 0) end
    return table.unpack(results, 1, results.n)
end

-- Suspend network work for a moment.
--@param seconds number Delay.
--@return nil No return value.
--@effect Yields to the event loop.
local function pause(seconds)
    -- Continue the waiting work.
    --@param none A script performs one request at a time, so the key is fixed.
    --@return nil No return value.
    local function resume() sched.wake("script-pause") end
    sched.after(math.floor(seconds * 1000), resume)
    sched.wait("script-pause")
end

-- Percent-encode one byte.
--@param char string One byte.
--@return string %XX escape.
local function percent(char)
    return string.format("%%%02X", char:byte())
end

-- Combine a link with the address of the page that contains it.
--@param base string Absolute address of the page.
--@param link string Absolute or relative link.
--@return string Absolute address, or the link itself for schemes such as mailto.
local function join(base, link)
    link = util.trim(link):gsub("[^\33-\126]", percent)
    if link:find("^%a[%w+.%-]*:") then return link end
    local scheme, authority, path = base:match("^(%a[%w+.%-]*:)(//[^/?#]*)([^?#]*)")
    if not scheme then return link end
    if path == "" then path = "/" end
    if link:sub(1, 2) == "//" then return scheme .. link end
    if link == "" or link:sub(1, 1) == "#" then return base:gsub("#.*$", "") .. link end
    if link:sub(1, 1) == "?" then return scheme .. authority .. path .. link end
    local target, rest = link:match("^([^?#]*)(.*)$")
    if target:sub(1, 1) ~= "/" then target = (path:match("^(.*/)") or "/") .. target end
    local parts = {}
    for part in target:gmatch("[^/]+") do
        if part == ".." then parts[#parts] = nil
        elseif part ~= "." then parts[#parts + 1] = part end
    end
    local folder = target:find("/%.?%.?$") and #parts > 0 and "/" or ""
    return scheme .. authority .. "/" .. table.concat(parts, "/") .. folder .. rest
end

-- Choose the proxy for one address: the one named by the script, otherwise the one set in Windows.
--@param parts table Parsed address.
--@param choice string|boolean|nil "host:port", false for a direct connection, nil for the Windows setting.
--@return table|nil Host and port, or nil for a direct connection.
--@effect Reads the Internet settings of this account.
--@error Raises for a malformed choice.
local function proxy_for(parts, choice)
    if choice == false then return nil end
    if choice ~= nil then
        local proxy = client.parse_proxy(tostring(choice))
        if not proxy then error("http: proxy must be \"host:port\" or false", 0) end
        return proxy
    end
    local key = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings"
    if native.script_reg(key, "ProxyEnable") ~= 1 then return nil end
    local server = native.script_reg(key, "ProxyServer")
    local host = parts.host:lower()
    if type(server) ~= "string" or host == "localhost" or host == "::1" or host:find("^127%.") then return nil end
    for pattern in tostring(native.script_reg(key, "ProxyOverride") or ""):lower():gmatch("[^;%s]+") do
        if pattern == "<local>" and not host:find(".", 1, true) or util.glob_match(host, pattern) then return nil end
    end
    if server:find("=", 1, true) then server = (";" .. server):match(";%s*" .. parts.scheme .. "=([^;]+)") end
    return server and client.parse_proxy(server) or nil
end

-- Follow redirects until a service answers.
--@param url string Absolute address.
--@param options table method, headers, body, timeout, limit and proxy of the script.
--@param extra table|nil Additional headers as {name, value} pairs, and the on_head, on_data and on_start callbacks.
--@return table|nil Response with status, headers, body and the final url.
--@return string|nil Failure description.
--@return table|nil Partial response of a failed connection.
--@effect Sends one request for each address in turn.
--@error Raises for a malformed proxy.
local function exchange(url, options, extra)
    local method, body = (options.method or (options.body and "POST" or "GET")):upper(), options.body
    local origin
    url = url:gsub("[^\33-\126]", percent)
    for _ = 1, 11 do
        local parts, problem = client.parse_url(url)
        if not parts then return nil, problem end
        local place = parts.scheme .. "://" .. parts.host:lower() .. ":" .. parts.port
        origin = origin or place
        local headers, agent = {}, false
        for name, value in pairs(options.headers or {}) do
            local lower = tostring(name):lower()
            agent = agent or lower == "user-agent"
            -- Credentials belong to the service they were given for, and never to its unencrypted address.
            if origin == place or lower ~= "authorization" and lower ~= "cookie" then
                headers[#headers + 1] = { tostring(name), value }
            end
        end
        if not agent then headers[#headers + 1] = { "User-Agent", "Mozilla/5.0 (compatible; " .. client.USER_AGENT .. ")" } end
        table.move(extra or {}, 1, #(extra or {}), #headers + 1, headers)
        local proxy = proxy_for(parts, options.proxy)
        local response, failure, partial = client.request({ url = url, method = method, headers = headers, body = body,
            proxy = proxy, timeout_ms = math.floor(1000 * (tonumber(options.timeout) or 60)), max_bytes = options.limit,
            on_start = extra and extra.on_start, on_head = extra and extra.on_head, on_data = extra and extra.on_data })
        if not response then
            if proxy and partial and partial.unsent then
                failure = failure .. " (through the proxy " .. proxy.host .. ":" .. proxy.port .. "; proxy=false connects directly)"
            end
            return nil, failure, partial
        end
        local target = response.status >= 301 and response.status <= 308 and response.headers.location
        if not target then
            response.url = url
            return response
        end
        url = join(url, target)
        if response.status < 304 and method ~= "HEAD" then method, body = "GET", nil end
    end
    return nil, "too many redirects"
end

-- Download to a partial file beside the target, going on where an earlier attempt or script stopped.
--@param url string Absolute address.
--@param path string Resolved target file.
--@param options table Options of the script.
--@param print function Script output, used for a progress line about every 30 seconds.
--@return table|nil Response with status, headers, url, file and size.
--@return string|nil Failure description. The partial file remains when the service had begun to send it.
--@effect Creates path.part and a note with its origin, and replaces the target only with a complete file.
--@error Raises for a malformed proxy.
local function download(url, path, options, print)
    local part, note = path .. ".part", path .. ".part.txt"
    local stalled, best, reported = 0, 0, native.now_ms()
    local old = native.fs_stat(path)
    if old and old.dir then return nil, path .. " is a folder" end
    local ready, reason = fsx.mkdirs(util.dirname(path))
    if not ready then return nil, tostring(reason) end
    while true do
        local stat = native.fs_stat(part)
        local from, tag = (native.fs_read(note, 8192) or ""):match("^([^\n]+)\n([^\n]+)$")
        local offset = stat and from == url and stat.size or 0
        local written, total, broken, request = offset, nil, nil, nil
        local blocks, held = {}, 0
        -- Move the collected bytes to the partial file.
        --@param none Uses the enclosing blocks.
        --@return nil No return value.
        --@effect Appends to the file, or records why that failed.
        local function flush()
            if held == 0 or broken then return end
            local ok, err = native.fs_append(part, table.concat(blocks))
            if ok then written, blocks, held = written + held, {}, 0 else broken = tostring(err) end
        end
        local extra = {}
        if offset > 0 then extra[1], extra[2] = { "Range", "bytes=" .. offset .. "-" }, { "If-Range", tag } end
        -- Remember the request so that a failed write can end it.
        --@param id integer Worker identifier.
        --@return nil No return value.
        extra.on_start = function(id) request = id end
        -- Decide whether the service continues the partial file or starts again.
        --@param status integer HTTP status.
        --@param headers table Response headers by lower-case name.
        --@return nil No return value.
        --@effect Removes an outdated partial file and notes the version being received.
        extra.on_head = function(status, headers)
            if status < 200 or status > 299 then return end
            local length = tonumber(headers["content-length"])
            if status == 206 then
                local first, size = (headers["content-range"] or ""):match("^bytes (%d+)%-%d+/(%d+)")
                total = tonumber(size)
                if tonumber(first) ~= offset then broken = "the service sent another part of the file than requested" end
                return
            end
            written, total = 0, length
            native.fs_remove(part)
            native.fs_remove(note)
            -- Only a strong validator proves later that the file is still the same.
            local version = headers.etag and not headers.etag:find("^W/") and headers.etag or headers["last-modified"]
            if version then native.fs_write(note, url .. "\n" .. version) end
        end
        -- Collect one piece of the file.
        --@param bytes string Next bytes.
        --@return nil No return value.
        --@effect Writes full blocks, reports progress and ends the request after a failed write.
        extra.on_data = function(bytes)
            if broken then return end
            blocks[#blocks + 1], held = bytes, held + #bytes
            if held >= BLOCK then flush() end
            if ((native.now_ms() - reported) & 0xffffffff) >= 30000 then
                reported = native.now_ms()
                print(util.format_size(written + held) .. (total and " of " .. util.format_size(total) or "") .. " received")
                io.stdout:flush()
            end
            if broken and request then client.cancel(request) end
        end
        local response, failure, partial = exchange(url, options, extra)
        flush()
        if broken then return nil, broken end
        if response and response.status == 416 and offset > 0 then
            native.fs_remove(part)
            native.fs_remove(note)
        elseif response and (response.status < 200 or response.status > 299) then
            return nil, "HTTP " .. response.status .. " from " .. response.url
        elseif response and (not total or written == total) then
            -- An empty file has no partial file.
            if written == 0 then native.fs_write(part, "") end
            if native.fs_stat(path) then native.fs_remove(path) end
            local ok, err = native.fs_rename(part, path)
            if not ok then return nil, tostring(err) .. ". The complete download is " .. part end
            native.fs_remove(note)
            return { status = response.status, headers = response.headers, url = response.url, file = path, size = written }
        else
            -- Without a validator every attempt starts again, so only a new record counts as progress.
            stalled = written > best and 1 or stalled + 1
            best = math.max(best, written)
            failure = failure or "the connection closed early"
            if not (response or partial and (partial.lost or partial.unsent)) or not WAITS[stalled] then
                local kept = native.fs_stat(part)
                return nil, failure .. (kept and kept.size > 0 and ". " .. util.format_size(kept.size) .. (total and " of "
                    .. util.format_size(total) or "") .. " are kept in " .. part .. "; the same call continues from there" or "")
            end
            pause(WAITS[stalled])
        end
    end
end

-- Request a page into memory, repeating a request that the network lost.
--@param url string Absolute address.
--@param options table Options of the script.
--@return table|nil Response with status, headers, body and url. An HTTP error status is still a response.
--@return string|nil Failure description.
--@effect Sends the request up to three times when that cannot repeat an action.
--@error Raises for a malformed proxy.
local function fetch(url, options)
    local attempt = 0
    while true do
        local response, failure, partial = exchange(url, options)
        if response then return response end
        attempt = attempt + 1
        local method = (options.method or (options.body and "POST" or "GET")):upper()
        local repeatable = partial and (partial.unsent or partial.lost and (method == "GET" or method == "HEAD"))
        if not repeatable or attempt > 2 then return nil, failure end
        pause(WAITS[attempt])
    end
end

local entities = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " ", copy = "©", reg = "®", hellip = "…",
    mdash = "—", ndash = "–", laquo = "«", raquo = "»", ldquo = "“", rdquo = "”", lsquo = "‘", rsquo = "’", middot = "·",
    bull = "•", times = "×", deg = "°", yen = "¥", ensp = " ", emsp = " ", thinsp = " " }

-- Decode one character reference.
--@param name string Reference without "&" and ";".
--@return string|nil Character, or nil to leave an unknown reference as it is.
local function character(name)
    local code = name:match("^#(%d+)$") or name:match("^#[xX](%x+)$")
    if not code then return entities[name] end
    code = tonumber(code, name:find("^#[xX]") and 16 or 10)
    return code and code > 0 and code < 0x110000 and not (code >= 0xD800 and code < 0xE000) and utf8.char(code) or nil
end

-- Build the functions that turn pages into text.
--@param decode function Decoder of the text module.
--@return function text(response or string) returning readable text.
--@return function links(response or string[, base]) returning a list of {text, url}.
local function readers(decode)
    local hidden = regex.compile([[<!--.*?-->|<(script|style|noscript|svg|template|iframe)\b.*?</\1\s*>]], "is")
    local broken = regex.compile([[</?(?:p|div|br|tr|table|h[1-6]|ul|ol|dl|dt|dd|section|article|header|footer|main|nav|aside|form|pre|blockquote|hr|option|title|figure|figcaption)\b[^>]*>]], "i")
    local item, cell = regex.compile([[<li\b[^>]*>]], "i"), regex.compile([[</t[dh]\s*>]], "i")
    local tag = regex.compile([[</?[a-z!?][^>]*>]], "i")
    local anchor = regex.compile([[<a\b[^>]*?\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))[^>]*>(.*?)</a\s*>]], "is")
    -- Decode a body with the character set named by its header or its first lines.
    --@param source table|string Response, or page source.
    --@return string UTF-8 text with LF line ends.
    --@return string Content type, or an empty string.
    --@error Raises for another argument type.
    local function decoded(source)
        local body = type(source) == "table" and source.body or source
        if type(body) ~= "string" then error("http: expected a response with a body, or page source", 3) end
        local kind = type(source) == "table" and source.headers and source.headers["content-type"] or ""
        local charset = kind:match("[Cc]harset%s*=%s*[\"']?([%w_%-]+)")
            or body:sub(1, 4096):match("[Cc][Hh][Aa][Rr][Ss][Ee][Tt]%s*=%s*[\"']?([%w_%-]+)")
        local ok, text = pcall(decode, body, charset)
        if not ok or not text then ok, text = true, decode(body) or util.valid_utf8(body) end
        return (text:gsub("\r\n?", "\n")), kind:lower()
    end
    -- Remove the markup from a piece of a page.
    --@param text string HTML without scripts and comments.
    --@return string Plain text with a line for each block.
    local function plain(text)
        text = text:gsub("[ \t\n]+", " ")
        text = cell:gsub(item:gsub(broken:gsub(text, "\n"), "\n- "), "\t")
        text = tag:gsub(text, ""):gsub("&(#?%w+);", character)
        return util.trim((text:gsub("\194\160", " "):gsub(" *\n *", "\n"):gsub("  +", " "):gsub("\n%-%s*\n", "\n"):gsub("\n\n\n+", "\n\n")))
    end
    -- Return the readable text of a page. Text that is not HTML is only decoded.
    --@param source table|string Response, or page source.
    --@return string UTF-8 text.
    --@error Raises for another argument type.
    local function text(source)
        local body, kind = decoded(source)
        if not kind:find("html", 1, true) and (kind ~= "" or not body:find("<%a")) then return body end
        return plain(hidden:gsub(body, " "))
    end
    -- List the links of a page in document order.
    --@param source table|string Response, or page source.
    --@param base string|nil Address of the page source, taken from a response.
    --@return table Entries {text, url} with absolute addresses, each address once.
    --@error Raises for another argument type.
    local function links(source, base)
        local body = hidden:gsub((decoded(source)), " ")
        base = base or type(source) == "table" and source.url or ""
        local found, seen = {}, {}
        for double, single, bare, label in anchor:gmatch(body) do
            local target = util.trim((double or single or bare):gsub("&(#?%w+);", character))
            local url = join(base, target)
            if not seen[url] and not target:find("^#") and not target:lower():find("^javascript:") then
                seen[url] = true
                found[#found + 1] = { text = plain(label):gsub("%s+", " "), url = url }
            end
        end
        return found
    end
    return text, links
end

-- Create the module for one script.
--@param resolve function|nil Resolves paths against the workspace.
--@param print function|nil Script output.
--@param decode function|nil Decoder of the text module.
--@return table get, text, links and join.
function M.new(resolve, print, decode)
    local api = { join = join }
    api.text, api.links = readers(decode)
    -- Request an address with the GET method unless the options say otherwise.
    --@param url string Absolute http or https address.
    --@param options table|nil headers, method, body, file, timeout in seconds without data, limit in bytes and proxy.
    --@return table|nil Response with status, headers, url and body, or file and size for a download.
    --@return string|nil Failure description.
    --@effect Opens network connections, and writes the file named by the options.
    --@error Raises for an unknown option, an invalid path or a malformed proxy.
    api.get = function(url, options)
        options = options or {}
        if type(url) ~= "string" or type(options) ~= "table" then error("http.get expects an address and an options table", 2) end
        for name in pairs(options) do
            if not KNOWN[name] then error("http.get: unknown option " .. tostring(name), 2) end
        end
        local path = options.file and resolve(options.file)
        local copy = {}
        for name, value in pairs(options) do copy[name] = value end
        copy.limit = not path and (options.limit or MEMORY) or nil
        -- Perform the request inside the scheduler.
        --@param none Uses the enclosing arguments.
        --@return table|nil Response.
        --@return string|nil Failure description.
        --@effect Uses the network and the file system.
        local function work()
            if path then return download(url, path, copy, print) end
            return fetch(url, copy)
        end
        return await(work)
    end
    return api
end

return M
