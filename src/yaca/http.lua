--[[
Author: WaterRun
Date: 2026-12-12
File: http.lua
Description: HTTP requests from scheduled coroutines over the native worker-thread client, plus URL/proxy parsing and an incremental Server-Sent Events parser for streamed model replies.
]]

local native = require("yaca.native")
local sched = require("yaca.sched")

local M = {}

M.USER_AGENT = "yaca/1.0.0"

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
    local port = scheme == "https" and 443 or 80
    if suffix ~= "" then
        port = tonumber(suffix:match("^:([0-9]+)$") or "")
        if not port or port < 1 or port > 65535 then return nil, "invalid port" end
    end
    path = path:gsub("#.*$", "")
    if path == "" or path:sub(1, 1) == "?" then path = "/" .. path end
    return { scheme = scheme, host = host, port = port, path = path, tls = scheme == "https" }
end

-- Parse an HTTP proxy setting such as http://127.0.0.1:7890 or 127.0.0.1:7890.
--@param value string|nil Proxy setting; empty or nil means no proxy.
--@return table|nil Proxy with host and port, or nil when unset or invalid.
function M.parse_proxy(value)
    if not value or value:match("^%s*$") then return nil end
    value = value:match("^%s*(.-)%s*$")
    if not value:find("://", 1, true) then value = "http://" .. value end
    local parts = M.parse_url(value)
    if not parts or parts.scheme ~= "http" then return nil end
    return { host = parts.host, port = parts.port }
end

-- Build the raw bytes of an HTTP/1.1 request.
--@param parts table Parsed URL.
--@param method string Request method.
--@param headers table Array of {name, value} pairs.
--@param body string|nil Request body.
--@param proxy table|nil Configured proxy; plain HTTP requests use an absolute target.
--@return string Request bytes.
local function build_request(parts, method, headers, body, proxy)
    local host = parts.host:find(":", 1, true) and ("[" .. parts.host .. "]") or parts.host
    if (parts.tls and parts.port ~= 443) or (not parts.tls and parts.port ~= 80) then
        host = host .. ":" .. parts.port
    end
    local lines = {
        method .. " " .. (proxy and not parts.tls and ("http://" .. host) or "") .. parts.path .. " HTTP/1.1",
        "Host: " .. host,
        "User-Agent: " .. M.USER_AGENT,
        "Accept-Encoding: identity",
        "Connection: close",
    }
    for _, pair in ipairs(headers or {}) do
        lines[#lines + 1] = pair[1] .. ": " .. tostring(pair[2]):gsub("[\r\n]", "")
    end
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

-- Perform a request from inside a scheduled coroutine.
--@param options table url, method, headers, body, timeout_ms, optional max_bytes, proxy, on_start(id), on_head(status, headers) and on_data(chunk).
--@return table|nil Response with status, headers and body; successful streamed bodies stay empty.
--@return string|nil Error description on failure, "cancelled" after a cancel.
--@return table|nil Partial response on worker failure, including any buffered error body.
--@effect Opens a network connection on a worker thread and yields until the response ends.
function M.request(options)
    local parts, err = M.parse_url(options.url)
    if not parts then return nil, err end
    local proxy = options.proxy
    local id, start_err = native.http_start({
        host = parts.host,
        port = parts.port,
        tls = parts.tls,
        request = build_request(parts, options.method or "GET", options.headers, options.body, proxy),
        timeout_ms = options.timeout_ms or 300000,
        proxy_host = proxy and proxy.host or nil,
        proxy_port = proxy and proxy.port or nil,
    })
    if not id then return nil, start_err end
    if options.on_start then options.on_start(id) end
    local response = { status = 0, headers = {} }
    local chunks, received, overflow = {}, 0, false
    local key = "http:" .. id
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
                native.http_cancel(id)
            elseif options.on_data and response.status >= 200 and response.status < 300 then
                options.on_data(event.data)
            else
                chunks[#chunks + 1] = event.data
            end
        elseif event.type == "done" then
            sched.off("http", id)
            sched.wake(key, true)
        elseif event.type == "error" then
            sched.off("http", id)
            sched.wake(key, false, event.data or "network error")
        end
    end)
    local ok, failure = sched.wait(key)
    if overflow then return nil, "response exceeds size limit" end
    response.body = table.concat(chunks)
    if not ok then return nil, failure, response end
    return response
end

-- Create an incremental Server-Sent Events parser.
--@param on_event function Called as on_event(event_name, data) for each complete event.
--@return function Feed function taking the next chunk of bytes.
function M.sse_parser(on_event)
    local buffer, event_name, data_lines = "", nil, {}
    -- Consume bytes and emit every event completed by them.
    --@param chunk string Next bytes of the stream.
    --@return nil No return value.
    local function feed(chunk)
        buffer = buffer .. chunk
        while true do
            local stop = buffer:find("\n", 1, true)
            if not stop then break end
            local line = buffer:sub(1, stop - 1):gsub("\r$", "")
            buffer = buffer:sub(stop + 1)
            if line == "" then
                if #data_lines > 0 then on_event(event_name or "message", table.concat(data_lines, "\n")) end
                event_name, data_lines = nil, {}
            elseif line:sub(1, 1) ~= ":" then
                local field, value = line:match("^([^:]*):?%s?(.*)$")
                if field == "event" then
                    event_name = value
                elseif field == "data" then
                    data_lines[#data_lines + 1] = value
                end
            end
        end
    end
    return feed
end

return M
