--[[
Author: WaterRun
Date: 2027-01-02
File: web.lua
Description: Check the pure-Lua parts of web search and page extraction, including URL resolution, readable conversion, provider choice, settings persistence and tool switches.
]]

local test, equal, scratch = ...
local config = require("yaca.config")
local native = require("yaca.native")
local tools = require("yaca.agent.tools")
local util = require("yaca.util")
local web = require("yaca.web")

-- Collect the offered model-facing tool names for one settings value.
--@param settings table|nil Live preferences passed to the registry.
--@return string Space-separated tool names in registry order.
--@error Raises when the registry refuses the settings.
local function offered(settings)
    local names = {}
    for _, definition in ipairs(tools.definitions("standard", nil, {}, settings)) do
        names[#names + 1] = definition.name
    end
    return table.concat(names, " ")
end

-- Relate redirects and page links to the address that supplied them.
--@param none Uses string inputs only.
--@return nil No return value.
--@error Rejects wrong origins, lost paths or unsafe schemes.
test("web address resolution", function()
    local base = "https://example.com/docs/guide/page.html?x=1#top"
    equal(web.resolve_url(base, "other.html"), "https://example.com/docs/guide/other.html")
    equal(web.resolve_url(base, "../img/a.png"), "https://example.com/docs/img/a.png")
    equal(web.resolve_url(base, "/root"), "https://example.com/root")
    equal(web.resolve_url(base, "//cdn.example.net/a.js"), "https://cdn.example.net/a.js")
    equal(web.resolve_url(base, "?y=2"), "https://example.com/docs/guide/page.html?y=2")
    equal(web.resolve_url(base, "#section"), "https://example.com/docs/guide/page.html?x=1#section")
    equal(web.resolve_url(base, "https://other.example/x"), "https://other.example/x")
    equal(web.resolve_url(base, ""), base)
    equal(web.resolve_url(base, "mailto:a@example.com"), nil)
    equal(web.resolve_url(base, "javascript:alert(1)"), nil)
    equal(web.resolve_url("not a url", "page"), nil)
end)

-- Convert representative markup without leaking scripts or metadata.
--@param none Uses an inline HTML document.
--@return nil No return value.
--@error Rejects leftover tags, scripts, unresolved relative links or unescaped entities.
test("web readable conversion", function()
    local html = "<html><head><title>T</title><style>.x{color:red}</style></head><body>"
        .. "<!-- hidden --><script>alert('no')</script><h1>Hello &amp; bye</h1>"
        .. "<p>See <a href='/next?q=1'>next</a> and <strong>bold</strong> <em>soft</em>.</p>"
        .. "<pre>a &lt; b\n  keep</pre><ul><li>one</li></ul></body></html>"
    local markdown = web.readable(html, "https://example.com/a/b", true)
    assert(markdown:find("# Hello & bye", 1, true), markdown)
    assert(markdown:find("[next](https://example.com/next?q=1)", 1, true), markdown)
    assert(markdown:find("```\na < b\nkeep\n```", 1, true), markdown)
    assert(markdown:find("- one", 1, true), markdown)
    assert(not markdown:find("alert", 1, true) and not markdown:find("color:red", 1, true), markdown)
    assert(not markdown:find("hidden", 1, true) and not markdown:find("<p", 1, true) and not markdown:find("<a", 1, true), markdown)
    local plain = web.readable(html, "https://example.com/a/b", false)
    assert(plain:find("Hello & bye", 1, true), plain)
    assert(not plain:find("**", 1, true), plain)
    assert(not plain:find("# Hello", 1, true) and not plain:find("](http", 1, true), plain)
    equal(web.readable("", "https://example.com/", true), "")
end)

-- Choose providers from explicit settings and configured keys.
--@param none Uses synthetic settings tables only.
--@return nil No return value.
--@error Rejects wrong precedence or remote fallback outside auto mode.
test("web provider selection", function()
    equal(web.search_engine({}), "anysearch")
    equal(web.search_engine({ web_engine = "tavily" }), "tavily")
    equal(web.search_engine({ web_engine = "auto", web_tavily_key = "t" }), "tavily")
    equal(web.search_engine({ web_engine = "auto", web_anysearch_key = "a", web_tavily_key = "t" }), "anysearch")
    equal(web.search_engine({ web_engine = "anysearch", web_tavily_key = "t" }), "anysearch")
    equal(web.search_engine({ web_engine = "auto", web_tavily_protected = "win1:00" }), "tavily")
    equal(web.remote_engine({}, false), "jina")
    equal(web.remote_engine({ web_anysearch_key = "a", web_tavily_key = "t", web_jina_key = "j" }, false), "anysearch")
    equal(web.remote_engine({ web_tavily_key = "t", web_jina_key = "j" }, false), "tavily")
    equal(web.remote_engine({ web_jina_key = "j" }, false), "jina")
    equal(web.remote_engine({ web_anysearch_protected = "win1:00" }, false), "anysearch")
    equal(web.remote_engine({ web_tavily_protected = "pw2:00" }, false), "tavily")
    equal(web.remote_engine({ web_jina_protected = "pw2:00" }, false), "jina")
    equal(web.remote_engine({ web_remote = "jina", web_jina_key = "j" }, false), nil)
    equal(web.remote_engine({ web_remote = "jina", web_jina_key = "j" }, true), "jina")
    equal(web.remote_engine({ web_remote = "off", web_anysearch_key = "a" }, false), nil)
    equal(web.remote_engine({ web_remote = "auto" }, true), nil)
end)

-- Report stored key state and refuse locked or invalid protected records instead of falling back to plain text.
--@param none Uses synthetic settings tables only.
--@return nil No return value.
--@error Rejects wrong state labels or a token returned from a broken protected record.
test("web key protection states", function()
    equal(web.key_state({}, "anysearch"), "none")
    equal(web.token({}, "anysearch"), "")
    equal(web.key_state({ web_anysearch_key = "plain-key" }, "anysearch"), "plain")
    equal(web.token({ web_anysearch_key = "plain-key" }, "anysearch"), "plain-key")
    assert(web.has_key({ web_anysearch_protected = "win1:00" }, "anysearch"))
    local locked = "pw2:" .. string.rep("ab", 80)
    equal(web.key_state({ web_tavily_protected = locked }, "tavily"), "locked")
    local value, err = web.token({ web_tavily_protected = locked }, "tavily")
    equal(value, nil)
    assert(err and err:find("Unlock it in Settings > Web", 1, true), err)
    equal(web.key_state({ web_jina_protected = "bogus" }, "jina"), "invalid")
    value, err = web.token({ web_jina_protected = "bogus" }, "jina")
    equal(value, nil)
    assert(err and err:find("unsupported protected format", 1, true), err)
    equal(web.secret_row({ web_tavily_key = "plain-key" }, "tavily").endpoint, "https://api.tavily.com")
end)

-- Reject bad inputs before any network request is attempted.
--@param none Uses invalid inputs only.
--@return nil No return value.
--@error Rejects empty queries, bad schemes or embedded credentials.
test("web input validation", function()
    local settings = { web_remote = "off" }
    local result, err = web.search(settings, "   ")
    equal(result, nil)
    assert(err and err:find("empty", 1, true), err)
    for _, url in ipairs({ "", "ftp://example.com/a", "file:///C:/a", "https://user:pass@example.com/", "https://exa mple.com/" }) do
        local page, problem = web.fetch(settings, url)
        equal(page, nil)
        assert(type(problem) == "string" and #problem > 0, url)
    end
    local page, problem = web.fetch({ web_remote = "off" }, "https://example.com/" .. string.rep("a", 4001))
    equal(page, nil)
    assert(problem:find("4000", 1, true), problem)
end)

-- Keep new [Web] preferences through a save and reload, with safe defaults.
--@param none Uses a fresh scratch configuration path.
--@return nil No return value.
--@error Rejects lost keys, wrong defaults or broken switches.
test("web settings persistence", function()
    local path = util.join(scratch, "web-" .. util.hex(native.random_bytes(4)) .. ".ini")
    local settings = assert(config.load(path))
    equal(settings.web_search, true)
    equal(settings.web_fetch, true)
    equal(settings.web_engine, "auto")
    equal(settings.web_remote, "auto")
    equal(settings.web_proxy, nil)
    equal(settings.proxy, "")
    equal(settings.web_anysearch_key, "")
    equal(settings.web_tavily_key, "")
    equal(settings.web_jina_key, "")
    equal(settings.web_anysearch_protected, "")
    equal(settings.web_tavily_protected, "")
    equal(settings.web_jina_protected, "")
    equal(settings.web_anysearch_hint, "")
    equal(settings.web_tavily_hint, "")
    equal(settings.web_jina_hint, "")
    settings.web_search = false
    settings.web_engine = "tavily"
    settings.web_remote = "jina"
    settings.proxy = "127.0.0.1:7890"
    settings.web_anysearch_key = "a-key"
    settings.web_tavily_key = "t-key"
    settings.web_jina_key = "j-key"
    assert(config.save(settings))
    local loaded = assert(config.load(path))
    equal(loaded.web_search, false)
    equal(loaded.web_fetch, true)
    equal(loaded.web_engine, "tavily")
    equal(loaded.web_remote, "jina")
    equal(loaded.web_proxy, nil)
    equal(loaded.proxy, "127.0.0.1:7890")
    equal(loaded.web_anysearch_key, "a-key")
    equal(loaded.web_tavily_key, "t-key")
    equal(loaded.web_jina_key, "j-key")
    loaded.web_anysearch_key, loaded.web_anysearch_protected, loaded.web_anysearch_hint = "", "win1:" .. string.rep("ab", 16), "office key"
    loaded.web_tavily_key, loaded.web_tavily_protected = "", "pw2:" .. string.rep("cd", 16)
    assert(config.save(loaded))
    local protected = assert(config.load(path))
    equal(protected.web_anysearch_key, "")
    equal(protected.web_anysearch_protected, "win1:" .. string.rep("ab", 16))
    equal(protected.web_anysearch_hint, "office key")
    equal(protected.web_tavily_key, "")
    equal(protected.web_tavily_protected, "pw2:" .. string.rep("cd", 16))
    equal(web.key_state(protected, "anysearch"), "windows")
    local ambiguous = assert(config.load(path))
    ambiguous.web_jina_key, ambiguous.web_jina_protected = "plain", "win1:" .. string.rep("ef", 8)
    local saved = config.save(ambiguous)
    equal(saved, nil)
    local invalid = assert(config.load(path))
    invalid.web_anysearch_protected = "bogus"
    saved = config.save(invalid)
    equal(saved, nil)
    os.remove(path)
end)

-- Offer both tools by default and hide only the switched-off tool.
--@param none Uses the standard registry without shells.
--@return nil No return value.
--@error Rejects missing tools or a switch that removes the other tool.
test("web tool switches", function()
    local both = offered({})
    assert(both:find("web_search", 1, true) and both:find("web_fetch", 1, true), both)
    local no_search = offered({ web_search = false })
    assert(not no_search:find("web_search", 1, true) and no_search:find("web_fetch", 1, true), no_search)
    local no_fetch = offered({ web_fetch = false })
    assert(no_fetch:find("web_search", 1, true) and not no_fetch:find("web_fetch", 1, true), no_fetch)
    local none = offered({ web_search = false, web_fetch = false })
    assert(not none:find("web_search", 1, true) and not none:find("web_fetch", 1, true), none)
end)
