--[[
Author: WaterRun
Date: 2027-01-02
File: web.lua
Description: Web search and page extraction for the agent tools. Local fetch reads static HTTP responses; optional remote extract services render scripts and return readable text when configured.
]]

local http = require("yaca.http")
local json = require("yaca.json")
local regex = require("yaca.agent.scriptlib.regex")
local secret = require("yaca.secret")
local text = require("yaca.text")
local util = require("yaca.util")
local M = {}

M.ENGINES = { "auto", "anysearch", "tavily" }
M.REMOTES = { "off", "auto", "jina", "anysearch", "tavily" }
M.FETCH_FORMATS = { "markdown", "text", "html" }
M.USER_AGENT = "yaca/1.0"
M.RESULT_LIMIT = 10
M.REMOTE_TIMEOUT = 45000
M.LOCAL_TIMEOUT = 25000
M.MAX_PAGE_BYTES = 2097152
M.MAX_API_BYTES = 4194304
M.FALLBACK_CHARS = 300

-- Web provider credential fields. Each service has its own origin so an envelope cannot be moved to another service.
M.KEYS = {
    anysearch = { key = "web_anysearch_key", protected = "web_anysearch_protected", hint = "web_anysearch_hint",
        endpoint = "https://api.anysearch.com", label = "AnySearch" },
    tavily = { key = "web_tavily_key", protected = "web_tavily_protected", hint = "web_tavily_hint",
        endpoint = "https://api.tavily.com", label = "Tavily" },
    jina = { key = "web_jina_key", protected = "web_jina_protected", hint = "web_jina_hint",
        endpoint = "https://r.jina.ai", label = "Jina Reader" },
}

local named = {
    amp = "&", lt = "<", gt = ">", quot = "\"", apos = "'", nbsp = " ", ensp = " ", emsp = " ", thinsp = " ",
    mdash = "—", ndash = "–", hellip = "…", ldquo = "“", rdquo = "”", lsquo = "‘", rsquo = "’",
    middot = "·", bull = "•", copy = "©", reg = "®", trade = "™", euro = "€", pound = "£", yen = "¥",
    times = "×", divide = "÷", rarr = "→", larr = "←", uarr = "↑", darr = "↓", harr = "↔",
    laquo = "«", raquo = "»", deg = "°", plusmn = "±", sect = "§", para = "¶", micro = "µ",
}

-- Find one request header without depending on its spelling.
--@param headers table Array of name and value pairs.
--@param name string Header name in any case.
--@return string|nil Header value when present.
local function header_get(headers, name)
    for _, item in ipairs(headers) do
        if item.name:lower() == name:lower() then return item.value end
    end
end

-- Replace or append one request header.
--@param headers table Array of name and value pairs.
--@param name string Header name.
--@param value string Header value.
--@return nil No return value.
local function header_set(headers, name, value)
    for _, item in ipairs(headers) do
        if item.name:lower() == name:lower() then item.value = value return end
    end
    headers[#headers + 1] = { name = name, value = value }
end

-- Remove one request header when its value must not cross an origin.
--@param headers table Array of name and value pairs.
--@param name string Header name.
--@return nil No return value.
local function header_remove(headers, name)
    for index = #headers, 1, -1 do
        if headers[index].name:lower() == name:lower() then table.remove(headers, index) end
    end
end

-- Compare the scheme, host and effective port of two addresses.
--@param left string Absolute URL.
--@param right string Absolute URL.
--@return boolean True when both addresses share an origin.
local function same_origin(left, right)
    local a, b = http.parse_url(left), http.parse_url(right)
    return a and b and a.scheme == b.scheme and a.host:lower() == b.host:lower() and a.port == b.port
end

-- Resolve a redirect or page link against the address that supplied it.
--@param base string Absolute URL of the source document.
--@param reference string Link or Location value.
--@return string|nil Absolute HTTP(S) URL, or nil for unsupported or invalid references.
function M.resolve_url(base, reference)
    local ref = util.trim(tostring(reference or ""))
    if ref == "" then return base end
    local scheme = ref:match("^(%a[%w+.-]*):")
    if scheme then
        scheme = scheme:lower()
        if scheme == "http" or scheme == "https" then return ref end
        return nil
    end
    local parts = http.parse_url(base)
    if not parts then return nil end
    local origin = base:match("^(%a[%w+.-]*://[^/?#]+)") or (parts.scheme .. "://" .. parts.host)
    if ref:sub(1, 2) == "//" then return parts.scheme .. ":" .. ref end
    if ref:sub(1, 1) == "/" then return origin .. ref end
    if ref:sub(1, 1) == "#" or ref:sub(1, 1) == "?" then
        local plain = base:gsub("#.*$", "")
        if ref:sub(1, 1) == "#" then return plain .. ref end
        return (plain:gsub("%?.*$", "")) .. ref
    end
    local path = parts.path:gsub("%?.*$", "")
    local directory = path:match("^(.*/)") or "/"
    local joined = directory .. ref
    local segments = {}
    for piece in joined:gmatch("[^/]+") do
        if piece == ".." then
            if #segments > 0 then table.remove(segments) end
        elseif piece ~= "." then
            segments[#segments + 1] = piece
        end
    end
    return origin .. "/" .. table.concat(segments, "/")
end

-- Perform one bounded HTTP exchange and follow ordinary redirects.
--@param url string Absolute HTTP(S) address.
--@param options table Method, headers, body, timeout_ms, max_bytes and truncate.
--@return table|nil Response with status, headers, body, truncated and final url.
--@return string|nil Error description.
--@effect Opens a network connection through the shared HTTP worker.
local function request(url, options)
    local headers = {}
    for _, item in ipairs(options.headers or {}) do
        headers[#headers + 1] = { name = item.name, value = item.value }
    end
    if not header_get(headers, "User-Agent") then header_set(headers, "User-Agent", M.USER_AGENT) end
    local method, body = options.method or "GET", options.body
    for _ = 1, 6 do
        -- The shared HTTP client expects positional {name, value} pairs in each header row.
        local wire = {}
        for index, item in ipairs(headers) do wire[index] = { item.name, item.value } end
        local response, err = http.request({ url = url, method = method, headers = wire, body = body,
            timeout_ms = options.timeout_ms or M.LOCAL_TIMEOUT, max_bytes = options.max_bytes or M.MAX_PAGE_BYTES,
            truncate = options.truncate == true, proxy = options.proxy })
        if not response then return nil, err or "network error" end
        local location = response.headers.location
        if (response.status == 301 or response.status == 302 or response.status == 303 or response.status == 307
            or response.status == 308) and location and location ~= "" then
            local next_url = M.resolve_url(url, location)
            if not next_url then return nil, "invalid redirect address" end
            if not same_origin(url, next_url) then
                header_remove(headers, "Authorization")
                header_remove(headers, "Cookie")
                header_remove(headers, "Proxy-Authorization")
            end
            if response.status == 303 or ((response.status == 301 or response.status == 302) and method == "POST") then
                method, body = "GET", nil
                header_remove(headers, "Content-Type")
                header_remove(headers, "Content-Length")
            end
            url = next_url
        else
            response.url = url
            return response
        end
    end
    return nil, "too many redirects"
end

-- Decode a JSON response body without raising.
--@param body string Raw response body.
--@return table|nil Decoded object or array.
--@return string|nil Error description.
local function decode_json(body)
    local ok, data = pcall(json.decode, body or "")
    if not ok then return nil, "service returned invalid JSON" end
    if type(data) ~= "table" then return nil, "service returned an unexpected response" end
    return data
end

-- Keep a snippet on one line and bound its length.
--@param value string|nil Provider text.
--@param limit integer Maximum characters.
--@return string Compact text, or an empty string.
local function compact(value, limit)
    if value == nil then return "" end
    local line = tostring(value):gsub("%s+", " ")
    line = util.trim(line)
    if limit and #line > limit then line = util.truncate(line, limit):gsub("%s+$", "") .. "…" end
    return line
end

-- Read a provider error message from common JSON shapes.
--@param data table|nil Parsed response.
--@param fallback string Text used when the body carries no message.
--@return string Diagnostic without an API key.
local function message(data, fallback)
    if type(data) == "table" then
        local detail = data.detail or data.error or data.message or data.msg
        if type(detail) == "table" then detail = detail.error or detail.message or detail.msg or detail[1] end
        if type(detail) == "table" then detail = detail.message or detail.error end
        if detail ~= nil then return compact(detail, 300) end
    end
    return compact(fallback, 300)
end

-- Build an HTTP error diagnosis with provider name and status.
--@param provider string Service label.
--@param response table HTTP response.
--@param data table|nil Parsed JSON error body.
--@param hint string|nil Extra text such as a no-key hint.
--@return string Diagnostic.
local function failure(provider, response, data, hint)
    local reason = message(data, "")
    local label = provider .. " HTTP " .. tostring(response.status)
    if response.status == 401 then label = label .. " (check the API key)" end
    if response.status == 402 then label = label .. " (quota or balance)" end
    if response.status == 429 then label = label .. " (rate limited)" end
    if hint and hint ~= "" then label = label .. " — " .. hint end
    if reason ~= "" then label = label .. ": " .. reason end
    return label
end

-- Build a private credential record compatible with the existing key envelope implementation.
--@param settings table Live preferences.
--@param id string Provider name from M.KEYS.
--@return table Record bound to the provider origin.
function M.secret_row(settings, id)
    local item = M.KEYS[id]
    local protected = util.trim(settings[item.protected] or "")
    return { endpoint = item.endpoint, protected_key = protected, key_hint = util.trim(settings[item.hint] or ""),
        api_key = protected == "" and util.trim(settings[item.key] or "") or "", model = item.label .. " API key" }
end

-- Tell whether a provider has any stored key, including one still locked.
--@param settings table Live preferences.
--@param id string Provider name from M.KEYS.
--@return boolean True when a plain or protected key is present.
function M.has_key(settings, id)
    local item = M.KEYS[id]
    return util.trim(settings[item.key] or "") ~= "" or util.trim(settings[item.protected] or "") ~= ""
end

-- Describe the stored state of one provider key for the settings page.
--@param settings table Live preferences.
--@param id string Provider name from M.KEYS.
--@return string none, plain, windows, open, locked or invalid.
function M.key_state(settings, id)
    local row = M.secret_row(settings, id)
    local mode = secret.mode(row)
    if mode == "plain" then return row.api_key == "" and "none" or "plain" end
    if mode == "password" then return secret.locked(row) and "locked" or "open" end
    return mode
end

-- Resolve one provider key for a request without ever falling back from a protected record to plain text.
--@param settings table Live preferences.
--@param id string Provider name from M.KEYS.
--@return string|nil Usable key, or an empty string when none is stored.
--@return string|nil Diagnostic when a stored record is invalid or locked.
--@effect May open a Windows-protected record for the current account, read the process-local unlocked cache or ask the user to unlock a password-protected record.
function M.token(settings, id)
    local item = M.KEYS[id]
    local row = M.secret_row(settings, id)
    local mode = secret.mode(row)
    if mode == "invalid" then
        return nil, item.label .. " API key uses an unsupported protected format. Replace it in Settings > Web."
    end
    if mode == "plain" then return row.api_key end
    local value = secret.peek(row)
    if value == nil and mode == "windows" and secret.windows(row) then value = secret.peek(row) end
    if value == nil and mode == "password" and settings and type(settings.unlock) == "function" then
        if settings.unlock(row) then value = secret.peek(row) end
    end
    if value == nil then
        if mode == "windows" then
            return nil, item.label .. " API key cannot be unlocked by this Windows account. Replace it in Settings > Web."
        end
        return nil, item.label .. " API key is locked. Unlock it in Settings > Web."
    end
    return value
end

-- Parse the shared network proxy with the same syntax as model requests.
--@param settings table Live preferences, including the shared proxy.
--@return table|boolean|nil Parsed proxy, a direct marker, false when invalid, or nil to follow Windows.
local function configured_proxy(settings)
    return http.parse_proxy(settings and settings.proxy)
end

-- Choose the search service from explicit selection or configured keys.
--@param settings table Live preferences.
--@return string "anysearch" or "tavily".
function M.search_engine(settings)
    local engine = settings.web_engine or "auto"
    if engine == "anysearch" or engine == "tavily" then return engine end
    if M.has_key(settings, "anysearch") then return "anysearch" end
    if M.has_key(settings, "tavily") then return "tavily" end
    return "anysearch"
end

-- Choose the remote extract service allowed by preferences, using keyless Jina Reader as the auto fallback.
--@param settings table Live preferences.
--@param explicit boolean True only for a mode that names one service.
--@return string|nil Provider name, or nil when auto fallback is disabled.
function M.remote_engine(settings, explicit)
    local mode = settings.web_remote or "auto"
    if explicit then
        if mode == "jina" or mode == "anysearch" or mode == "tavily" then return mode end
        return nil
    end
    if mode == "auto" then
        if M.has_key(settings, "anysearch") then return "anysearch" end
        if M.has_key(settings, "tavily") then return "tavily" end
        return "jina"
    end
end

-- Query AnySearch and normalise its rows.
--@param settings table Live preferences.
--@param query string Search query.
--@param count integer Requested result count.
--@return table|nil Result with engine and results.
--@return string|nil Error description.
local function anysearch_search(settings, query, count)
    local headers = { { name = "Accept", value = "application/json" }, { name = "Content-Type", value = "application/json" } }
    local token, key_err = M.token(settings, "anysearch")
    if token == nil then return nil, key_err end
    if token ~= "" then header_set(headers, "Authorization", "Bearer " .. token) end
    local response, err = request("https://api.anysearch.com/v1/search", { method = "POST", headers = headers,
        body = json.encode({ query = query, max_results = count }), timeout_ms = M.REMOTE_TIMEOUT, max_bytes = M.MAX_API_BYTES,
        proxy = configured_proxy(settings) })
    if not response then return nil, "AnySearch: " .. tostring(err) end
    local data, parse_err = decode_json(response.body)
    if response.status < 200 or response.status >= 300 then
        return nil, failure("AnySearch", response, data, parse_err)
    end
    if not data then return nil, "AnySearch: " .. tostring(parse_err) end
    if data.code and data.code ~= 0 then return nil, "AnySearch: " .. message(data, "request failed") end
    local source = type(data.data) == "table" and data.data.results or data.results
    if type(source) ~= "table" then return nil, "AnySearch returned no results field." end
    local results = {}
    for _, row in ipairs(source) do
        if type(row) == "table" and type(row.url) == "string" and #results < count then
            local snippet = row.snippet or row.content or row.description or ""
            results[#results + 1] = { title = compact(row.title or row.url, 300), url = compact(row.url, 2000),
                snippet = compact(snippet, 600), published = compact(row.published_at or row.published_date or "", 60) }
        end
    end
    return { engine = "anysearch", anonymous = token == "", results = results }
end

-- Query Tavily and normalise its rows.
--@param settings table Live preferences.
--@param query string Search query.
--@param count integer Requested result count.
--@return table|nil Result with engine and results.
--@return string|nil Error description.
local function tavily_search(settings, query, count)
    local token, key_err = M.token(settings, "tavily")
    if token == nil then return nil, key_err end
    if token == "" then return nil, "Tavily is selected but no API key is configured in Settings > Web." end
    local headers = { { name = "Accept", value = "application/json" }, { name = "Content-Type", value = "application/json" },
        { name = "Authorization", value = "Bearer " .. token } }
    local response, err = request("https://api.tavily.com/search", { method = "POST", headers = headers,
        body = json.encode({ query = query, max_results = count, search_depth = "basic" }),
        timeout_ms = M.REMOTE_TIMEOUT, max_bytes = M.MAX_API_BYTES, proxy = configured_proxy(settings) })
    if not response then return nil, "Tavily: " .. tostring(err) end
    local data, parse_err = decode_json(response.body)
    if response.status < 200 or response.status >= 300 then return nil, failure("Tavily", response, data, parse_err) end
    if not data then return nil, "Tavily: " .. tostring(parse_err) end
    if type(data.results) ~= "table" then return nil, "Tavily returned no results field." end
    local results = {}
    for _, row in ipairs(data.results) do
        if type(row) == "table" and type(row.url) == "string" and #results < count then
            results[#results + 1] = { title = compact(row.title or row.url, 300), url = compact(row.url, 2000),
                snippet = compact(row.content or row.snippet or "", 600), published = compact(row.published_date or "", 60) }
        end
    end
    return { engine = "tavily", anonymous = false, results = results }
end

-- Search the web through the selected provider.
--@param settings table Live preferences.
--@param query string Non-empty search query.
--@param count integer|nil Requested result count from 1 to 10.
--@return table|nil Normalised result with engine, query and results.
--@return string|nil Error description.
--@effect Sends the query to the selected online search service.
function M.search(settings, query, count)
    query = util.trim(query or "")
    if query == "" then return nil, "Search query is empty." end
    count = math.tointeger(count) or 5
    count = math.max(1, math.min(M.RESULT_LIMIT, count))
    local engine = M.search_engine(settings)
    local result, err
    if engine == "tavily" then result, err = tavily_search(settings, query, count)
    else result, err = anysearch_search(settings, query, count) end
    if result then
        result.query = query
        result.engine = engine
    end
    return result, err
end

-- Decode one numeric or named HTML entity found in text.
--@param name string Entity name without the leading ampersand and trailing semicolon.
--@return string Decoded character, or the original entity when it is unknown.
local function entity(name)
    if name:sub(1, 1) == "#" then
        local code = name:sub(2, 2):lower() == "x" and tonumber(name:sub(3), 16) or tonumber(name:sub(2))
        if code and code >= 32 and code <= 1114111 and not (code >= 55296 and code <= 57343) then
            local ok, character = pcall(utf8.char, code)
            if ok then return character end
        end
        return " "
    end
    return named[name:lower()] or named[name] or "&" .. name .. ";"
end

-- Decode numeric and named HTML entities in text.
--@param value string Text containing entities.
--@return string Decoded text.
local function entities(value)
    return (regex.gsub(value, [[&(#[xX][0-9a-fA-F]+|#[0-9]+|[A-Za-z][A-Za-z0-9]+);]], entity, nil, ""))
end

-- Remove markup from one HTML fragment.
--@param value string HTML fragment.
--@return string Plain text with entities decoded.
local function detag(value)
    return entities((regex.gsub(value, [[<[^>]*>]], "")))
end

-- Extract and clean the document title.
--@param html string Decoded HTML.
--@return string Title, or an empty string.
local function title_of(html)
    local heading = regex.match(html, [[(?is)<title\b[^>]*>(.*?)</title>]], 1)
    if not heading then return "" end
    return compact(detag(heading), 300)
end

-- Normalise whitespace in converted page text.
--@param value string Extracted content.
--@return string Text with consistent line endings and blank lines.
local function tidy(value)
    value = util.lf(value):gsub("[ \t\f\v]+", " ")
    value = value:gsub(" *\n *", "\n")
    value = value:gsub("\n\n\n+", "\n\n")
    return util.trim(value)
end

-- Strip executable and metadata sections before converting a page.
--@param html string Decoded HTML.
--@return string HTML without comments, scripts, styles, frames or document head.
local function clean(html)
    local value = regex.gsub(html, [[(?is)<!--.*?-->]], "")
    value = regex.gsub(value, [[(?is)<(script|style|noscript|template|svg|head)\b[^>]*>.*?</\1\s*>]], "")
    return value
end

-- Convert cleaned HTML into readable Markdown or plain text.
--@param html string Decoded HTML.
--@param base string Final document URL used to resolve links.
--@param markdown boolean True to keep headings, links and fenced code.
--@return string Extracted readable content.
function M.readable(html, base, markdown)
    local value = clean(html)
    local blocks = {}
    if markdown then
        -- Keep one preformatted block for restoration after whitespace cleanup.
        --@param inner string HTML inside the pre element.
        --@return string Placeholder line.
        --@effect Appends the fenced code block to blocks.
        local function keep_pre(inner)
            local code = util.trim(entities((regex.gsub(inner, [[<[^>]*>]], ""))))
            blocks[#blocks + 1] = "```\n" .. code .. "\n```"
            return "\n\nYACABLOCK" .. tostring(#blocks) .. "END\n\n"
        end
        -- Keep one inline code span for the final output.
        --@param inner string HTML inside the code element.
        --@return string Backtick-wrapped text, or an empty string.
        local function keep_code(inner)
            local code = compact(detag(inner), 400)
            return code ~= "" and ("`" .. code .. "`") or ""
        end
        -- Keep one link as Markdown only when its target resolves safely.
        --@param first string|nil Double-quoted href.
        --@param second string|nil Single-quoted href.
        --@param third string|nil Unquoted href.
        --@param inner string HTML inside the anchor element.
        --@return string Markdown link or plain label.
        local function keep_link(first, second, third, inner)
            local label = compact(detag(inner), 300)
            local href = first or second or third or ""
            local target = M.resolve_url(base, entities(href))
            if target and label ~= "" then return "[" .. label .. "](" .. compact(target, 2000) .. ")" end
            return label
        end
        -- Keep one heading as a Markdown heading of the same level.
        --@param level string Heading level from 1 to 6.
        --@param inner string HTML inside the heading element.
        --@return string Markdown heading.
        local function keep_heading(level, inner)
            return "\n\n" .. string.rep("#", tonumber(level)) .. " " .. compact(detag(inner), 500) .. "\n\n"
        end
        value = regex.gsub(value, [[(?is)<pre\b[^>]*>(.*?)</pre>]], keep_pre, nil, "")
        value = regex.gsub(value, [[(?is)<code\b[^>]*>(.*?)</code>]], keep_code, nil, "")
        value = regex.gsub(value, [[(?is)<a\b[^>]*?\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))[^>]*>(.*?)</a>]],
            keep_link, nil, "")
        value = regex.gsub(value, [[(?is)<(strong|b)\b[^>]*>(.*?)</\1\s*>]], "$2", nil, "")
        value = regex.gsub(value, [[(?is)<(em|i)\b[^>]*>(.*?)</\1\s*>]], "*$2*", nil, "")
        value = regex.gsub(value, [[(?is)<h([1-6])\b[^>]*>(.*?)</h\1\s*>]], keep_heading, nil, "")
        value = regex.gsub(value, [[(?is)<li\b[^>]*>]], "\n- ", nil, "")
    end
    value = regex.gsub(value, [[(?is)<(br|hr)\b[^>]*>]], "\n", nil, "")
    value = regex.gsub(value, [[(?is)</?(p|div|section|article|main|header|footer|nav|aside|blockquote|ul|ol|dl|dt|dd|table|thead|tbody|figure|figcaption)\b[^>]*>]], "\n\n", nil, "")
    value = regex.gsub(value, [[(?is)<(li|tr)\b[^>]*>]], "\n", nil, "")
    value = regex.gsub(value, [[(?is)</?(td|th)\b[^>]*>]], " | ", nil, "")
    value = regex.gsub(value, [[<[^>]+>]], "", nil, "")
    value = tidy(entities(value))
    for index, block in ipairs(blocks) do
        -- Escape percent signs so the replacement string is inserted literally.
        local escaped = block:gsub("%%", "%%%%")
        value = value:gsub("YACABLOCK" .. tostring(index) .. "END", escaped)
    end
    return tidy(value)
end

-- Derive a safe plain-text form of any HTML page.
--@param html string Decoded HTML.
--@param base string Final document URL used to resolve links.
--@param format string Requested format: markdown, text or html.
--@return string Readable text, or normalised HTML when requested.
local function page_text(html, base, format)
    if format == "html" then return util.lf(html) end
    return M.readable(html, base, format == "markdown")
end

-- Pick a canonical codec name from a Content-Type charset parameter.
--@param charset string|nil Header value.
--@return string|nil Codec known to yaca.text.
local function codec(charset)
    if not charset then return nil end
    local value = charset:lower():gsub("[\"']", "")
    if value:match("^utf%-?8") then return "UTF-8" end
    if value:match("^utf%-?16le") then return "UTF-16 LE" end
    if value:match("^utf%-?16be") then return "UTF-16 BE" end
    if value == "gb2312" or value == "gbk" or value == "gb18030" or value == "x-gbk" or value == "cp936" then return "GBK" end
    if value == "big5" or value == "big5-hkscs" or value == "cp950" then return "Big5" end
    if value == "us-ascii" then return "UTF-8" end
    local name = text.name(value)
    return name
end

-- Fetch and convert one page directly without any remote rendering.
--@param settings table Live preferences, including the shared network proxy.
--@param url string Absolute HTTP(S) address.
--@param format string markdown, text or html.
--@return table|nil Local result with title, content, status, kind and scripted fields.
--@return string|nil Error description.
--@effect Performs an HTTP GET through the shared worker.
local function local_fetch(settings, url, format)
    if #url > 4000 then return nil, "URL is longer than 4000 characters." end
    if not http.parse_url(url) then return nil, "Invalid URL. Use an absolute http:// or https:// address." end
    if url:match("^%a[%w+.-]*://[^/?#]*@") then return nil, "URLs with embedded credentials are not supported." end
    local response, err = request(url, { method = "GET", timeout_ms = M.LOCAL_TIMEOUT, max_bytes = M.MAX_PAGE_BYTES,
        truncate = true, proxy = configured_proxy(settings) })
    if not response then return nil, "HTTP request failed: " .. tostring(err) end
    if response.status < 200 or response.status >= 300 then return nil, "HTTP " .. tostring(response.status) .. " from server." end
    local headers = response.headers
    local content_type = headers["content-type"] or ""
    local mime = content_type:lower():match("^%s*([%w.+-]+/[%w.+-]+)") or ""
    local binary = mime:match("^image/") or mime:match("^audio/") or mime:match("^video/") or mime:match("^font/")
        or mime == "application/pdf" or mime == "application/zip" or mime == "application/octet-stream"
        or mime == "application/gzip" or mime == "application/x-tar" or mime == "application/msword"
        or mime == "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    if binary then return nil, "Unsupported binary content (" .. mime .. "). Only HTML and text pages are fetched locally." end
    local raw = response.body or ""
    if raw == "" then return nil, "The server returned an empty response." end
    local charset = content_type:match("[Cc][Hh][Aa][Rr][Ss][Ee][Tt]%s*=%s*\"?([^;\"%s]+)")
    local decoded, encoding = text.decode(raw, codec(charset))
    if not decoded then decoded, encoding = text.decode(raw) end
    if not decoded then return nil, "Could not decode the response text." end
    local html = mime == "text/html" or mime == "application/xhtml+xml" or mime == ""
        or decoded:lower():find("<html", 1, true) or decoded:lower():find("<!doctype html", 1, true)
    local final = response.url or url
    if not html then
        local content = util.trim(util.lf(decoded))
        return { url = final, title = "", content = content, format = format == "html" and "text" or format,
            status = response.status, kind = mime ~= "" and mime or "text/plain", truncated = response.truncated == true,
            encoding = encoding, bytes = #raw, scripted = false, source = "local" }
    end
    local content = page_text(decoded, final, format)
    return { url = final, title = title_of(decoded), content = content, format = format, status = response.status,
        kind = "html", truncated = response.truncated == true, encoding = encoding, bytes = #raw,
        scripted = decoded:lower():find("<script", 1, true) ~= nil, source = "local" }
end

-- Use Jina Reader to return page content as Markdown.
--@param settings table Live preferences.
--@param url string Target address.
--@return table|nil Remote result.
--@return string|nil Error description.
local function jina_fetch(settings, url)
    local headers = { { name = "Accept", value = "application/json" } }
    local token, key_err = M.token(settings, "jina")
    if token == nil then return nil, "Jina Reader: " .. tostring(key_err) end
    if token ~= "" then header_set(headers, "Authorization", "Bearer " .. token) end
    local response, err = request("https://r.jina.ai/" .. url, { method = "GET", headers = headers,
        timeout_ms = M.REMOTE_TIMEOUT, max_bytes = M.MAX_PAGE_BYTES, proxy = configured_proxy(settings) })
    if not response then return nil, "Jina Reader: " .. tostring(err) end
    if response.status < 200 or response.status >= 300 then
        local data = decode_json(response.body)
        return nil, failure("Jina Reader", response, data, "")
    end
    local data = decode_json(response.body)
    if data and type(data.data) == "table" then
        local item = data.data
        local content = item.content or item.text or ""
        if type(content) ~= "string" or util.trim(content) == "" then return nil, "Jina Reader returned no content." end
        return { title = compact(item.title or "", 300), url = tostring(item.url or url), content = util.lf(content),
            format = "markdown", status = response.status, source = "jina" }
    end
    local body = util.trim(util.lf(response.body or ""))
    if body == "" then return nil, "Jina Reader returned an empty response." end
    local heading = body:match("^#%s+([^\r\n]+)")
    return { title = heading and compact(heading, 300) or "", url = url, content = body, format = "markdown",
        status = response.status, source = "jina" }
end

-- Use AnySearch Extract to read a page, including pages that need rendering.
--@param settings table Live preferences.
--@param url string Target address.
--@return table|nil Remote result.
--@return string|nil Error description.
local function anysearch_fetch(settings, url)
    local token, key_err = M.token(settings, "anysearch")
    if token == nil then return nil, "AnySearch Extract: " .. tostring(key_err) end
    if token == "" then return nil, "AnySearch Extract needs an API key in Settings > Web." end
    local headers = { { name = "Accept", value = "application/json" }, { name = "Content-Type", value = "application/json" },
        { name = "Authorization", value = "Bearer " .. token } }
    local response, err = request("https://api.anysearch.com/v1/extract", { method = "POST", headers = headers,
        body = json.encode({ url = url }), timeout_ms = M.REMOTE_TIMEOUT, max_bytes = M.MAX_API_BYTES,
        proxy = configured_proxy(settings) })
    if not response then return nil, "AnySearch Extract: " .. tostring(err) end
    local data, parse_err = decode_json(response.body)
    if response.status < 200 or response.status >= 300 then return nil, failure("AnySearch Extract", response, data, parse_err) end
    if not data then return nil, "AnySearch Extract: " .. tostring(parse_err) end
    if data.code and data.code ~= 0 then return nil, "AnySearch Extract: " .. message(data, "request failed") end
    local item = type(data.data) == "table" and data.data or data
    local content = type(item.content) == "string" and item.content or ""
    if util.trim(content) == "" then return nil, "AnySearch Extract returned no content." end
    return { title = compact(item.title or "", 300), url = tostring(item.url or url), content = util.lf(content),
        format = "text", status = response.status, source = "anysearch" }
end

-- Use Tavily Extract to read a page as Markdown.
--@param settings table Live preferences.
--@param url string Target address.
--@return table|nil Remote result.
--@return string|nil Error description.
local function tavily_fetch(settings, url)
    local token, key_err = M.token(settings, "tavily")
    if token == nil then return nil, "Tavily Extract: " .. tostring(key_err) end
    if token == "" then return nil, "Tavily Extract needs an API key in Settings > Web." end
    local headers = { { name = "Accept", value = "application/json" }, { name = "Content-Type", value = "application/json" },
        { name = "Authorization", value = "Bearer " .. token } }
    local response, err = request("https://api.tavily.com/extract", { method = "POST", headers = headers,
        body = json.encode({ urls = { url }, extract_depth = "basic", format = "markdown" }),
        timeout_ms = M.REMOTE_TIMEOUT, max_bytes = M.MAX_API_BYTES, proxy = configured_proxy(settings) })
    if not response then return nil, "Tavily Extract: " .. tostring(err) end
    local data, parse_err = decode_json(response.body)
    if response.status < 200 or response.status >= 300 then return nil, failure("Tavily Extract", response, data, parse_err) end
    if not data then return nil, "Tavily Extract: " .. tostring(parse_err) end
    local item = type(data.results) == "table" and data.results[1] or nil
    if type(item) ~= "table" or type(item.raw_content) ~= "string" or util.trim(item.raw_content) == "" then
        local failed = type(data.failed_results) == "table" and data.failed_results[1] or nil
        local reason = type(failed) == "table" and message(failed, "extraction failed") or "no content returned"
        return nil, "Tavily Extract: " .. reason
    end
    return { title = compact(item.title or "", 300), url = tostring(item.url or url), content = util.lf(item.raw_content),
        format = "markdown", status = response.status, source = "tavily" }
end

-- Dispatch one named remote extraction service.
--@param provider string jina, anysearch or tavily.
--@param settings table Live preferences.
--@param url string Target address.
--@return table|nil Remote result.
--@return string|nil Error description.
local function remote_fetch(provider, settings, url)
    if provider == "jina" then return jina_fetch(settings, url) end
    if provider == "anysearch" then return anysearch_fetch(settings, url) end
    if provider == "tavily" then return tavily_fetch(settings, url) end
    return nil, "Unknown remote extract service."
end

-- Decide whether a thin scripted page should be retried through a remote renderer.
--@param result table Successful local result.
--@return boolean True for an HTML page with scripts and very little readable text.
local function thin(result)
    return result.kind == "html" and result.scripted and #result.content < M.FALLBACK_CHARS
end

-- Fetch one page locally, optionally falling back to a configured remote extractor.
--@param settings table Live preferences.
--@param url string Absolute HTTP(S) address.
--@param format string|nil markdown, text or html; defaults to markdown.
--@return table|nil Page result with title, url, content, format, source and optional notice.
--@return string|nil Error description.
--@effect Fetches the address over the network, and may send it to the configured extract service.
function M.fetch(settings, url, format)
    url = util.trim(url or "")
    format = format or "markdown"
    if format ~= "markdown" and format ~= "text" and format ~= "html" then format = "markdown" end
    if #url > 4000 then return nil, "URL is longer than 4000 characters." end
    if not http.parse_url(url) then return nil, "Invalid URL. Use an absolute http:// or https:// address." end
    if url:match("^%a[%w+.-]*://[^/?#]*@") then return nil, "URLs with embedded credentials are not supported." end
    local mode = settings.web_remote or "auto"
    local explicit = mode == "jina" or mode == "anysearch" or mode == "tavily"
    if explicit then
        local result, err = remote_fetch(mode, settings, url)
        if result then result.requested = url end
        return result, err
    end
    local local_result, local_err = local_fetch(settings, url, format)
    local provider = M.remote_engine(settings, false)
    if local_result then
        if format == "html" or mode == "off" or not provider or not thin(local_result) then return local_result end
        local remote, remote_err = remote_fetch(provider, settings, url)
        if remote then
            remote.fallback = true
            remote.requested = url
            return remote
        end
        local_result.notice = tostring(provider) .. " fallback failed: " .. tostring(remote_err)
        return local_result
    end
    if format == "html" or mode == "off" or not provider then return nil, local_err end
    local remote, remote_err = remote_fetch(provider, settings, url)
    if remote then
        remote.fallback = true
        remote.requested = url
        return remote
    end
    return nil, tostring(local_err) .. " (" .. tostring(provider) .. " fallback failed: " .. tostring(remote_err) .. ")"
end

return M
