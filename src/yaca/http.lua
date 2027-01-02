--[[
Author: WaterRun
Date: 2026-12-26
File: http.lua
Description: HTTP requests from scheduled coroutines over the native worker-thread client, plus URL/proxy parsing and an incremental Server-Sent Events parser for streamed model replies.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")

local M = {}

M.USER_AGENT = "yaca/1.0"

-- Split an http(s) URL into its parts.
--@param url string Absolute URL such as https://api.example.com/v1/chat/completions.
--@return table|nil Parts with scheme, host, port, path and tls, or nil when invalid.
--@return string|nil Error description when invalid.
function M.parse_url(url)
    url = tostring(url or "")
    if url:find("[%c%s]") then return nil, "the address contains unescaped whitespace or control bytes" end
    local scheme, rest = url:match("^(%a[%w+.-]*)://(.+)$")
    if not scheme then return nil, "the address must start with http:// or https://" end
    scheme = scheme:lower()
    if scheme ~= "http" and scheme ~= "https" then return nil, "only http and https addresses are supported" end
    local authority, path = rest:match("^([^/?#]+)(.*)$")
    if not authority then return nil, "the address has no host" end
    authority = authority:gsub("^.*@", "")
    local host, suffix
    if authority:sub(1, 1) == "[" then
        host, suffix = authority:match("^%[([^%[%]]+)%](.*)$")
    else
        host, suffix = authority:match("^([^:%[%]]+)(.*)$")
    end
    if not host then return nil, "invalid or missing host" end
    if #host > 255 then return nil, "host name is too long" end
    local port = scheme == "https" and 443 or 80
    if suffix ~= "" then
        port = tonumber(suffix:match("^:([0-9]+)$") or "")
        if not port or port < 1 or port > 65535 then return nil, "invalid port" end
    end
    path = path:gsub("#.*$", "")
    if path == "" or path:sub(1, 1) == "?" then path = "/" .. path end
    return { scheme = scheme, host = host, port = port, path = path, tls = scheme == "https" }
end

-- Parse a proxy setting such as http://127.0.0.1:7890, https://proxy:8443, socks5://name:password@proxy:1080,
-- 127.0.0.1:7890 or name:password@proxy:8080.
--@param value string|nil Proxy setting. Empty or nil follows Windows, the word direct uses no proxy.
--@return table|boolean|nil Host, port, kind, user, pass and auth, a table with only direct set, false for malformed
-- settings, or nil to follow Windows.
function M.parse_proxy(value)
    if not value or value:match("^%s*$") then return nil end
    value = value:match("^%s*(.-)%s*$")
    if value:lower() == "direct" then return { direct = true } end
    if value:find("[%c%s]") then return false end
    local scheme, rest = value:match("^([%a][%w+.-]*)://(.*)$")
    if not scheme then scheme, rest = "http", value end
    scheme = scheme:lower()
    local defaults = { http = 80, https = 443, socks5 = 1080 }
    if not defaults[scheme] then return false end
    local userinfo, hostport = rest:match("^(.*)@([^@]+)$")
    if not userinfo then
        if rest:find("@", 1, true) then return false end
        hostport = rest
    end
    if hostport:find("[/?#]") then return false end
    local host, port
    if hostport:sub(1, 1) == "[" then
        host, port = hostport:match("^%[([^%[%]]+)%]:([0-9]+)$")
        if not host or not host:match("^[%x%.]+$") then return false end
    else
        host, port = hostport:match("^([^:%[%]]+):([0-9]+)$")
        if not host then
            host = hostport:match("^([^:%[%]]+)$")
            port = host and tostring(defaults[scheme])
        end
    end
    port = tonumber(port)
    if not host or host == "" or #host > 255 or not port or port < 1 or port > 65535 then return false end
    local user, pass = "", ""
    if userinfo then
        if userinfo == "" then return false end
        local decoded, at = {}, 1
        while at <= #userinfo do
            local char = userinfo:sub(at, at)
            if char == "%" then
                local hex = userinfo:sub(at + 1, at + 2)
                if #hex ~= 2 or not hex:match("^%x%x$") then return false end
                decoded[#decoded + 1] = string.char(tonumber(hex, 16))
                at = at + 3
            else
                decoded[#decoded + 1] = char
                at = at + 1
            end
        end
        decoded = table.concat(decoded)
        if decoded:find("%c") then return false end
        local colon = decoded:find(":", 1, true)
        if not colon then return false end
        user, pass = decoded:sub(1, colon - 1), decoded:sub(colon + 1)
        if (scheme == "socks5" and (#user > 255 or #pass > 255)) or #decoded > 512 or user == "" then return false end
    end
    local proxy = { kind = scheme, host = host, port = port }
    if userinfo then proxy.user, proxy.pass = user, pass end
    if scheme == "http" or scheme == "https" then
        if userinfo then proxy.auth = native.base64(user .. ":" .. pass) end
    end
    return proxy
end

-- Build the raw bytes of an HTTP/1.1 request.
--@param parts table Parsed URL.
--@param method string Request method.
--@param headers table Array of {name, value} pairs.
--@param body string|nil Request body.
--@param proxy table|nil Configured proxy with a host; plain HTTP requests use an absolute target. The worker completes
-- the target itself for the proxy of Windows.
--@param keep boolean|nil Ask the server to leave the connection open for another request.
--@return string Request bytes.
local function build_request(parts, method, headers, body, proxy, keep)
    local host = parts.host:find(":", 1, true) and ("[" .. parts.host .. "]") or parts.host
    if (parts.tls and parts.port ~= 443) or (not parts.tls and parts.port ~= 80) then
        host = host .. ":" .. parts.port
    end
    local tunnel = proxy and proxy.kind ~= "socks5"
    local lines = {
        method .. " " .. (tunnel and not parts.tls and ("http://" .. host) or "") .. parts.path .. " HTTP/1.1",
        "Host: " .. host,
        "Accept-Encoding: identity",
        "Connection: " .. (keep and "keep-alive" or "close"),
    }
    if tunnel and proxy.auth and not parts.tls then lines[#lines + 1] = "Proxy-Authorization: Basic " .. proxy.auth end
    local agent = false
    for _, pair in ipairs(headers or {}) do
        agent = agent or pair[1]:lower() == "user-agent"
        lines[#lines + 1] = pair[1]:gsub("[\r\n:]", "") .. ": " .. tostring(pair[2]):gsub("[\r\n]", "")
    end
    if not agent then lines[#lines + 1] = "User-Agent: " .. M.USER_AGENT end
    if body then lines[#lines + 1] = "Content-Length: " .. #body end
    return table.concat(lines, "\r\n") .. "\r\n\r\n" .. (body or "")
end

-- Parse a raw response head into a lower-cased header map.
--@param head string Status line and header lines separated by CRLF.
--@return table Header values by lower-case name.
local function parse_headers(head)
    local headers = {}
    for line in head:gmatch("[^\r\n]+") do
        local name, value = line:match("^([^:]+):%s*(.*)$")
        if name then headers[name:lower()] = value end
    end
    return headers
end

-- Requests whose caller is still waiting, by worker id. Each entry releases that caller early.
local active = {}

-- Cancel a request and release its caller without waiting for the worker to notice.
-- A worker blocked in a name lookup or between socket polls would otherwise delay the next request.
--@param id integer Worker identifier passed to on_start.
--@return nil No return value.
--@effect Stops further callbacks at once. The caller resumes with "cancelled" from the message loop,
-- never inside this call.
function M.cancel(id)
    native.http_cancel(id)
    local release = active[id]
    active[id] = nil
    if release then release() end
end

-- Perform a request from inside a scheduled coroutine.
--@param options table url, method, headers, body, timeout_ms, optional connect_ms, max_bytes, proxy, on_start(id), on_head(status, headers) and on_data(chunk).
-- With keep, a request to the same service within a short time reuses the open connection. With truncate, a body beyond
-- max_bytes ends there instead of failing. Without proxy, the settings of Windows decide. See parse_proxy.
--@return table|nil Response with status, headers and body; successful streamed bodies stay empty. Its truncated field is
-- true when the body goes on.
--@return string|nil Error description on failure, "cancelled" after a cancel.
--@return table|nil Partial response on worker failure, including any buffered error body. Its unsent field is true
-- when the network failed quickly, before any part of the request was sent. Its lost field is true when the
-- connection broke or expired, possibly after the service had received the request.
--@effect Opens a network connection on a worker thread and yields until the response ends.
function M.request(options)
    local parts, err = M.parse_url(options.url)
    if not parts then return nil, err end
    local proxy = options.proxy
    if proxy == false then return nil, "Invalid HTTP proxy." end
    local automatic = proxy == nil
    if proxy and proxy.direct then proxy = nil end
    local id, start_err = native.http_start({
        host = parts.host,
        port = parts.port,
        tls = parts.tls,
        request = build_request(parts, options.method or "GET", options.headers, options.body, proxy, options.keep),
        keep = options.keep,
        timeout_ms = options.timeout_ms or 300000,
        connect_ms = options.connect_ms,
        proxy_host = proxy and proxy.host or nil,
        proxy_port = proxy and proxy.port or nil,
        proxy_auth = proxy and proxy.auth or nil,
        proxy_kind = proxy and proxy.kind or nil,
        proxy_user = proxy and proxy.user or nil,
        proxy_pass = proxy and proxy.pass or nil,
        proxy_auto = automatic,
    })
    if not id then return nil, start_err end
    if options.on_start then options.on_start(id) end
    local response = { status = 0, headers = {} }
    local chunks, received, overflow = {}, 0, false
    local key = "http:" .. id
    -- Detach this request from its worker and let the caller continue on the next dispatch.
    --@param none Captures the request's wait key.
    --@return nil No return value.
    --@effect Keeps a silent sink until the worker reports its end, so no late event reaches other handlers.
    active[id] = function()
        -- Discard everything a retired worker still delivers.
        --@param event table Late native http event.
        --@return nil No return value.
        --@effect Removes itself after the final event.
        sched.on("http", id, function(event)
            if event.type == "done" or event.type == "error" then sched.off("http", id) end
        end)
        -- Resume outside the button or key handler that cancelled the request.
        --@param none Captures the request's wait key.
        --@return nil No return value.
        --@effect Wakes the caller with a cancellation.
        sched.after(1, function() sched.wake(key, false, "cancelled") end)
    end
    -- Collect head and body events for this request and wake the caller when it ends.
    --@param event table Native http event.
    --@return nil No return value.
    sched.on("http", id, function(event)
        if event.type == "head" then
            response.status = event.number
            response.headers = parse_headers(event.data or "")
            if options.on_head then options.on_head(response.status, response.headers) end
        elseif event.type == "data" then
            if overflow then return end
            received = received + #event.data
            if options.max_bytes and received > options.max_bytes then
                overflow = true
                chunks[#chunks + 1] = event.data:sub(1, options.max_bytes - received - 1)
                native.http_cancel(id)
            elseif options.on_data and response.status >= 200 and response.status < 300 then
                options.on_data(event.data)
            else
                chunks[#chunks + 1] = event.data
            end
        elseif event.type == "done" then
            sched.off("http", id)
            active[id] = nil
            sched.wake(key, true)
        elseif event.type == "error" then
            sched.off("http", id)
            active[id] = nil
            response.unsent = event.number == 1 or nil
            response.lost = event.number == 2 or nil
            sched.wake(key, false, event.data or "network error")
        end
    end)
    local ok, failure = sched.wait(key)
    if overflow and not options.truncate then return nil, "response exceeds size limit" end
    response.body, response.truncated = table.concat(chunks), overflow or nil
    if not ok and not overflow then return nil, failure, response end
    return response
end

-- Create an incremental Server-Sent Events parser.
--@param on_event function Called as on_event(event_name, data) for each complete event.
--@return function Feed function taking the next chunk of bytes.
function M.sse_parser(on_event)
    local parts, data_lines, event_name, first, cr = {}, {}, nil, true, false
    -- Consume one complete field without deleting prefixes from a large shared buffer.
    --@param line string One logical line with its delimiter removed.
    --@return nil No return value.
    --@effect Publishes an event on a blank line and resets the per-event fields.
    local function accept(line)
        if first then first = false line = line:gsub("^\239\187\191", "") end
        if line == "" then
            if #data_lines > 0 then
                on_event(event_name and event_name ~= "" and event_name or "message", table.concat(data_lines, "\n"))
            end
            event_name, data_lines = nil, {}
        elseif line:sub(1, 1) ~= ":" then
            local field, value = line:match("^([^:]*):? ?(.*)$")
            if field == "event" then event_name = value
            elseif field == "data" then data_lines[#data_lines + 1] = value end
        end
    end
    -- Honor CR, LF and split CRLF delimiters, joining each fragmented line only once.
    --@param chunk string Bytes received from the HTTP worker.
    --@return nil No return value.
    --@effect Retains an unfinished suffix and forwards all complete records.
    local function feed(chunk)
        if chunk == "" then return end
        local pos = cr and chunk:byte(1) == 10 and 2 or 1
        cr = false
        while pos <= #chunk do
            local stop = chunk:find("[\r\n]", pos)
            if not stop then
                parts[#parts + 1] = chunk:sub(pos)
                break
            end
            local line = chunk:sub(pos, stop - 1)
            if #parts > 0 then
                parts[#parts + 1] = line
                line, parts = table.concat(parts), {}
            end
            accept(line)
            pos = stop + 1
            if chunk:byte(stop) == 13 then
                if chunk:byte(pos) == 10 then pos = pos + 1
                elseif pos > #chunk then cr = true end
            end
        end
    end
    return feed
end

return M
