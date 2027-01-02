--[[
Author: WaterRun
Date: 2027-01-03
File: desktop.lua
Description: Offline desktop preference, command, provider, release catalog, append-only log and background XML mirror tests, using only disposable folders and the Lua host.
]]

local test, equal, scratch = ...
local native = require("yaca.native")
local util = require("yaca.util")
local config = require("yaca.config")
local sessions = require("yaca.sessions")
local commands = require("yaca.commands")
local catalog = require("yaca.providers.catalog")
local navigation = require("yaca.ui.navigation")
local updates = require("yaca.updates")
local backup = require("yaca.backup")
local log = require("yaca.log")
local sched = require("yaca.sched")
local json = require("yaca.json")
local openai = require("yaca.providers.openai")

-- Count working conversations independently of tab focus, queued text and idle drafts.
--@param none Uses only in-memory tab and temporary conversation state.
--@return nil No result.
--@error Rejects double counting a side question, an idle document or a stale active count.
test("repeated launch conversation count", function()
    local count = require("yaca.ui.instance").count
    local a = { agent = { running = false }, question = { active = false } }
    local b = { agent = { running = false }, draft = "Unsent" }
    local app = { tabs = { items = { { chat = a }, { chat = b }, { key = "settings" } } } }
    equal(count(app), 0)
    a.agent.running, a.question.active = true, true
    equal(count(app), 1)
    b.agent.running = true
    app.trials = { { active = false }, { active = true } }
    equal(count(app), 3)
    a.agent.running, b.agent.running, app.trials[2].active = false, false, false
    equal(count(app), 1)
    a.question.active = false
    equal(count(app), 0)
end)

-- Allocate a distinct directory per fixture without depending on a real installation.
--@param name string Test prefix.
--@return string Absolute path in the test staging directory.
local function temp(name)
    return util.join(scratch, name .. "-" .. util.hex(native.random_bytes(6)))
end

-- Verify byte and line boundaries by reassembling full source text from successive bounded reads.
--@param none Uses a disposable file under the test staging directory.
--@return nil No return value.
--@effect Replaces a synthetic fixture with each encoding and boundary case.
--@error Raises on skipped, duplicated or split characters, incorrect line offsets or binary input accepted as text.
test("code and text page boundaries", function()
    local viewer, codec = require("yaca.ui.viewer"), require("yaca.text")
    local path, limit = temp("pages"), viewer.PAGE
    local samples = {
        { "UTF-8", "" },
        { "UTF-8", ("a"):rep(limit) },
        { "UTF-8", ("a"):rep(limit - 1) .. "\r\n结束" },
        { "UTF-8", ("b"):rep(limit - 2) .. "🚀" .. ("c"):rep(limit) .. "\nlast" },
        { "UTF-8 BOM", ("行\r\n"):rep(30000) },
        { "UTF-16 LE", ("上"):rep(limit // 2 - 2) .. "🚀\r\nend" },
        { "UTF-16 BE", ("上"):rep(limit // 2 - 2) .. "🚀\r\nend" },
        { "GBK", ("你"):rep(limit // 2 - 1) .. "x好\n" },
    }
    for _, sample in ipairs(samples) do
        local bytes = assert(codec.encode(sample[2], sample[1]))
        assert(native.fs_write(path, bytes))
        local doc = { path = path, pages = { { offset = 0, line = 0 } } }
        if sample[1] == "GBK" then doc.encoding = "GBK" end
        local parts, lines = {}, 0
        repeat
            local n = #parts + 1
            local start = doc.pages[n]
            equal(start.line, lines)
            assert(viewer.page(doc, n))
            local following = doc.pages[n + 1]
            local count = (following and following.offset or #bytes) - start.offset
            assert(count <= limit and (count > 0 or #bytes == 0))
            local _, breaks = doc.text:gsub("\n", "")
            lines, parts[n] = lines + breaks, doc.text
        until not following
        equal(doc.progress, 100)
        assert(table.concat(parts) == util.lf(sample[2]), sample[1] .. " page boundary")
        assert(viewer.page(doc, 1))
        assert(doc.text == parts[1])
        if #bytes <= limit then equal(#parts, 1) end
    end
    assert(native.fs_write(path, "MZ\0\0\0"))
    local rejected = { path = path, pages = { { offset = 0, line = 0 } } }
    local ok, reason = viewer.page(rejected, 1)
    assert(not ok and reason == "viewer_binary" and not rejected.text)
end)

-- Check each command prefix and keep partial ordinary text out of local dispatch.
--@param none No arguments.
--@return nil No return value.
--@error Raises on command capture or a completion mismatch.
test("local editor command prefixes", function()
    for _, prefix in ipairs(config.symbols) do
        local tag, body = commands.parse(prefix .. "ask why?", prefix)
        equal(tag, "ask")
        equal(body, "why?")
        equal(commands.parse(prefix .. "readonly", prefix), "readonly")
        equal(commands.parse(prefix .. "btw test", prefix), "ask")
        equal(commands.parse(prefix .. "editor", prefix), "view")
        equal(commands.target.view, "editor")
        equal(commands.target.markdown, "document")
        assert(commands.reference(prefix, prefix .. "editor"):find(prefix .. "view", 1, true))
        for _, letter in ipairs({ "a", "b", "e", "m", "s" }) do
            for _, row in ipairs(commands.suggest(prefix .. letter, prefix)) do
                assert(commands.parse(row.value, prefix), "unusable completion " .. row.value)
            end
        end
        equal(commands.parse(prefix .. "new project", prefix), nil)
        equal(commands.match(prefix .. "reado", prefix)[1], "readonly")
        equal(#commands.match(prefix .. "ask ", prefix), 0)
    end
    equal(commands.parse("/btw question", "."), "ask")
    equal(commands.parse("./src", "."), nil)
    equal(commands.parse(".ask x", "/"), nil)
end)

-- Check the full settings list and the model-facing tool registry together with their localized labels.
--@param none Uses the application registries without creating a window or sending a request.
--@return nil No return value.
--@error Rejects missing, extra or reordered categories, stale short labels and unexpected model tools.
test("settings and tool registries", function()
    local categories = require("yaca.ui.preferences").categories
    local names = {}
    for i, category in ipairs(categories) do names[i] = category[1] end
    equal(table.concat(names, " "), "options connections modes prompts appearance sounds priorities shells lua web network storage")
    for _, language in ipairs({ "en", "zh" }) do
        local labels = require("yaca.i18n").diagnostic(language, "category_short")
        local _, separators = labels:gsub("|", "")
        equal(separators + 1, #categories)
    end
    local registry = require("yaca.agent.tools")
    equal(table.concat(registry.ORDER, " "), "list read search web_search web_fetch write edit rename delete pwsh powershell exec lua yaca")
end)

-- Keep literal file paths distinct from mistyped commands, even with multiple similar choices.
--@param none Uses two in-memory tabs and connection names without consulting a live catalog.
--@return nil No return value.
--@error Rejects a shifted source number, a captured path or a missing localized choice.
test("command arguments and literal messages", function()
    local chat = { host = { tabs = { items = { { title = "A" }, { title = "B" } } } },
        connections = { { model = "first" }, { model = "中文模型" } },
        agent = {}, choice_index = 1, window = { levels = { "default", "high" } } }
    equal(commands.suggest("/tab b", "/", chat)[1].value, "/tab 2")
    equal(commands.suggest("/model 中文", "/", chat)[1].value, "/model 2")
    equal(commands.suggest("/effort h", "/", chat)[1].value, "/effort high")
    chat.agent.running = true
    equal(#commands.suggest("/effort ", "/", chat), 0)
    equal(commands.suggest("?theme d", "?", chat)[1].value, "?theme dark")
    for _, value in ipairs({ "/model2", "/re_name", "/open-tab 3" }) do
        assert(commands.reserved(value, "/"))
        equal(commands.literal("/" .. value, "/"), value)
    end
    for _, path in ipairs({ "//server/share", "/tmp/log.txt", "/usr/bin", "C:\\work", "// comment" }) do
        assert(not commands.reserved(path, "/"))
        equal(commands.literal(path, "/"), path)
    end
    equal(commands.literal("//ask x", "/"), "/ask x")
    equal(commands.literal("//ask x", "."), "//ask x")
end)

-- Keep custom services unchanged and scope dialect fields to recognized origins.
--@param none No arguments.
--@return nil No return value.
--@error Raises if a host is rewritten unexpectedly or if profile selection leaks credentials.
test("provider defaults and dialects", function()
    local expected = { "DeepSeek", "MiMo", "GPT", "Claude", "Gemini", "Grok", "MiniMax", "GLM", "Qwen", "Kimi",
        "Poe", "Alibaba Cloud Bailian" }
    equal(#catalog.rows, #expected)
    for i, title in ipairs(expected) do
        local row = catalog.defaults(i)
        equal(catalog.rows[i].title, title)
        equal(catalog.index(row), i)
        equal(row.api_key, "")
        equal(config.missing(row), "missing_key")
    end
    local profile = catalog.defaults(1)
    profile.endpoint, profile.api_key, profile.timeout = "https://api.deepseek.com/", "fixture", 30
    local req = config.model(profile)
    equal(req.endpoint, "https://api.deepseek.com/chat/completions")
    equal(json.decode(openai.build(req, "", {}, {}).body).thinking.type, "enabled")
    equal(json.decode(openai.build(req, "", {}, {}).body).reasoning_effort, "high")
    local custom = "https://api.deepseek.com.example/v1"
    equal(catalog.resolve(custom, "openai"), custom)
    equal(catalog.resolve("https://api.deepseek.com/private", "openai"), "https://api.deepseek.com/private")
    local gpt = catalog.defaults(3)
    gpt.timeout, gpt.max_tokens = 20, 192
    local body = json.decode(openai.build(config.model(gpt), "", {}, {}).body)
    equal(body.max_completion_tokens, 192)
    equal(body.max_tokens, nil)
    local gemini = catalog.defaults(5)
    gemini.timeout = 30
    local msg = { role = "assistant", content = "", tool_calls = {
        { id = "1", name = "read", arguments = "{}", signature = "verified" } } }
    local wire = json.decode(openai.build(config.model(gemini), "", { msg }, {}).body)
    equal(wire.messages[2].tool_calls[1].extra_content.google.thought_signature, "verified")
    wire = json.decode(openai.build(req, "", { msg }, {}).body)
    equal(wire.messages[2].tool_calls[1].extra_content, nil)
end)

-- Verify the new connection field and the exact request wire form without contacting any service.
--@param none Uses a disposable portable directory.
--@return nil No return value.
--@effect Writes and reopens two synthetic connection records.
--@error Raises if levels leak across connections or an unsupported value enters the request.
test("reasoning effort and portable profiles", function()
    local settings = assert(config.load(temp("efforts")))
    local ds, gpt = catalog.defaults(1), catalog.defaults(3)
    ds.timeout, gpt.timeout, ds.proxy, gpt.proxy = 60, 60, "", ""
    ds.effort, gpt.effort = "max", "low"
    assert(config.publish(settings, { ds, gpt }))
    local saved = assert(config.load(settings.data_dir))
    local body = json.decode(openai.build(config.model(saved), "", {}, {}).body)
    equal(body.reasoning_effort, "max")
    equal(body.thinking.type, "enabled")
    local other = json.decode(openai.build(config.model(saved.alternatives[1]), "", {}, {}).body)
    equal(other.reasoning_effort, "low")
    equal(other.thinking, nil)
    ds.effort = "off"
    equal(json.decode(openai.build(config.model(ds), "", {}, {}).body).thinking.type, "disabled")
    ds.effort = "unknown"
    equal(catalog.effort(ds), "default")
end)

-- Exercise two services sharing the Beijing URL and per-bot wire parameters on Poe.
--@param none Uses isolated profile records without network calls.
--@return nil No return value.
--@effect Writes a list, switches the first connection, and reads both INI sections back.
--@error Raises if presentation strings enter API requests or gateway settings leak across accounts.
test("Poe and Bailian service identity and request fields", function()
    local settings = assert(config.load(temp("gateways")))
    local qwen, poe, bailian = catalog.defaults(9), catalog.defaults(11), catalog.defaults(12)
    for _, row in ipairs({ qwen, poe, bailian }) do row.timeout, row.proxy = 30, "" end
    equal(qwen.endpoint, bailian.endpoint)
    equal(catalog.defaults(1).model, "deepseek-flash")
    equal(catalog.defaults(4).model, "claude-opus-5-6")
    equal(catalog.defaults(5).model, "gemini-4-neon")
    equal(poe.endpoint, "https://api.poe.com/v1/chat/completions")
    assert(config.publish(settings, { bailian, qwen, poe }))
    local loaded = assert(config.load(settings.data_dir))
    equal(catalog.index(config.model(loaded)), 12)
    equal(catalog.index(loaded.alternatives[1]), 9)
    equal(catalog.index(loaded.alternatives[2]), 11)
    local body = json.decode(openai.build(config.model(loaded), "", {}, {}).body)
    equal(body.enable_thinking, nil)
    equal(body.reasoning_effort, nil)
    assert(config.publish(loaded, { qwen, bailian }))
    loaded = assert(config.load(settings.data_dir))
    equal(catalog.index(loaded), 9)
    equal(catalog.index(loaded.alternatives[1]), 12)
    for _, pair in ipairs({ { "claude-sonnet-5.5", "effort" }, { "gemini-3.8-flash", "thinking_level" },
        { "grok-4.7", "reasoning_effort" } }) do
        poe.model = pair[1]
        body = json.decode(openai.build(config.model(poe), "", {}, {}).body)
        equal(body[pair[2]], "high")
    end
    poe.model = "another-bot"
    equal(catalog.effort(poe), "default")
    local names, selected = catalog.models(11, "claude-sonnet-5.5")
    equal(names[selected], "claude-sonnet-5.5")
    assert(#names > 100)
    local claude = catalog.filter(11, names, "claude")
    equal(claude[1], "claude-sonnet-5.5")
    equal(claude[2], "claude-haiku-5.5")
    equal(claude[3], "claude-opus-5.6")
    equal(claude[4], "claude-sonnet-5.6")
    equal(#names, #require("yaca.providers.poe"))
    local seen, incomplete = {}, 0
    for _, id in ipairs(names) do
        assert(not seen[id], "duplicate model")
        seen[id] = true
        local icon, publisher, needs_test = catalog.describe(11, id)
        assert(icon >= 201 and icon <= 212 and #publisher > 0)
        local size = catalog.context_size(11, id)
        assert(size >= 4096 and size <= 10000000)
        if needs_test then incomplete = incomplete + 1 end
    end
    assert(incomplete > 0 and incomplete < #names)
    equal(catalog.context_size(11, "grok-4.7"), 500000)
    equal(catalog.filter(11, names, "OPenai 5.4-nano")[1], "gpt-5.4-nano")
    equal(#catalog.filter(11, names, ".*["), 0)
    for _, row in ipairs({ { "gpt-5.4", "off", "reasoning_effort", "none" },
        { "mimo-v2.6-pro-el", "on", "enable_thinking", true },
        { "mimo-v2.6-pro-el", "off", "enable_thinking", false },
        { "claude-opus-4.8", "max", "output_effort", "max" },
        { "gemini-3.5-flash-lite", "minimal", "thinking_level", "minimal" } }) do
        poe.model, poe.effort = row[1], row[2]
        local adapted = json.decode(openai.build(config.model(poe), "", {}, {}).body)
        equal(adapted[row[3]], row[4])
        equal(adapted.model, row[1])
    end
    bailian.endpoint = "https://example.invalid/v1/chat/completions"
    equal(catalog.index(bailian), catalog.custom)
end)

-- Verify that the stored reasoning choice remains specific to its XML across model changes.
--@param none Creates synthetic chats in a temporary workspace.
--@return nil No return value.
--@effect Saves and reloads two independent conversations.
--@error Raises if one chat inherits the other's preference or a model gets an unsupported level.
test("per-conversation reasoning level", function()
    local data = assert(config.load(temp("levels"))).data_dir
    local a, b = sessions.new(scratch), sessions.new(scratch)
    a.effort, b.effort = "xhigh", "low"
    for _, chat in ipairs({ a, b }) do
        chat.title, chat.messages = "level", { { role = "user", content = "fixture" } }
        assert(sessions.save(data, chat))
        equal(assert(sessions.load(data, chat.id)).effort, chat.effort)
    end
    equal(catalog.map_effort(catalog.defaults(1), a.effort), "max")
    equal(catalog.map_effort(catalog.defaults(2), a.effort), "on")
    equal(catalog.map_effort(catalog.defaults(4), a.effort), "xhigh")
    equal(catalog.map_effort(catalog.defaults(4), b.effort), "low")
end)

-- Match advertised application actions to the effective conversation policy.
--@param none Uses in-memory tool schemas and a disposable default configuration.
--@return nil No return value.
--@effect Writes and reloads the application access setting.
--@error Raises on unlisted privileged actions, implicit escalation or unsafe fallback.
test("application tool and conversation permissions", function()
    local tool, control = require("yaca.agent.tools"), require("yaca.agent.control")
    local s = assert(config.load(temp("access")))
    equal(s.control_mode, "control")
    equal(s.prompt_style, "Codewhale")
    equal(control.capability(s, "status"), "read")
    equal(control.capability(s, "theme", "light"), "write")
    equal(control.capability(s, "open", "admin"), nil)
    equal(control.capability(s, "permission", "yolo"), nil)
    equal(control.capability(s, "navigation", "arbitrary"), nil)
    -- Switching permission modes stays unavailable until the separate setting allows it.
    equal(s.control_modes, false)
    equal(control.capability(s, "mode", "yolo"), nil)
    for _, name in ipairs(control.actions(s)) do assert(name ~= "mode", "mode listed without opt-in") end
    assert(config.change(s, { control_modes = true }))
    equal(assert(config.load(s.data_dir)).control_modes, true)
    equal(control.capability(s, "mode", "yolo"), "write")
    equal(control.capability(s, "mode", "std"), "write")
    equal(control.capability(s, "mode", "root"), nil)
    assert(config.change(s, { control_modes = false }))
    equal(control.mode("unexpected"), "off")
    for _, mode in ipairs({ "off", "readonly", "control" }) do
        assert(config.change(s, { control_mode = mode }))
        equal(assert(config.load(s.data_dir)).control_mode, mode)
        for _, profile in ipairs({ "standard", "readonly", "yolo" }) do
            s.permission = profile
            local actions
            for _, item in ipairs(tool.definitions(profile, s.user_rules, {}, s)) do
                if item.name == "yaca" then actions = item.parameters.properties.action.enum end
            end
            if mode == "off" then equal(actions, nil)
            elseif mode == "readonly" or profile == "readonly" then
                equal(table.concat(actions, ","), "status,help,tabs,settings,models,recent,marked,workspaces,view,commands,find_chat")
                equal(control.capability(s, "find_chat", "query"), "read")
                equal(control.capability(s, "rename", "query"), nil)
                equal(control.capability(s, "reorder", "marked:2:1"), nil)
                equal(control.capability(s, "new_chat"), nil)
            else
                assert(table.concat(actions, ","):find("move_tab", 1, true))
                equal(control.capability(s, "move_tab", "1:2"), "write")
                equal(control.capability(s, "reorder", "marked:2:1"), "write")
                equal(control.capability(s, "set", "control_mode=control"), nil)
                equal(control.capability(s, "set", "text_scale=151"), nil)
                equal(control.capability(s, "open", "models"), "write")
                equal(control.capability(s, "open_id", "abcdef0123456789"), "write")
                equal(control.capability(s, "open_id", "unknown"), nil)
                equal(control.capability(s, "close_tab", "0"), nil)
                equal(control.capability(s, "filter", ""), "write")
                equal(control.capability(s, "fold", "foo:on"), nil)
            end
        end
    end
end)

-- Exercise legacy Chinese text, surrogate pairs, byte-order marks and encoding failure behavior.
--@param none Uses synthetic text only.
--@return nil No return value.
--@effect Saves independent text samples and an INI with a competing revision.
--@error Raises when a round trip loses bytes or a stale or malformed preference can replace the file.
test("editor encodings and portable configuration conflict", function()
    local source = require("yaca.ui.source")
    local codec = require("yaca.text")
    for _, name in ipairs({ "UTF-8", "UTF-8 BOM", "UTF-16 LE", "UTF-16 BE", "GBK", "Big5" }) do
        local file = temp("legacy") .. ".txt"
        local text = "中文" .. ((name == "GBK" or name == "Big5") and "" or "🌙") .. "\r\n"
        local raw = assert(codec.encode(text, name), name)
        local doc = assert(source.decode(raw, name))
        equal(doc.text, util.lf(text))
        assert(native.fs_write(file, raw))
        doc.path = file
        local saved = assert(source.write(doc, file, doc.text .. "ABC\n"))
        equal(saved.raw, codec.encode(text .. "ABC\r\n", name))
        if name:match("^UTF%-16") then
            equal(require("yaca.fsx").read_text(file, 2048), doc.text .. "ABC\n")
            equal(source.decode(raw:sub(1, -2)), nil)
        elseif name == "GBK" then
            equal(source.write(saved, file, "🌙"), nil)
            equal(native.fs_read(file), saved.raw)
        end
    end
    local prefs = assert(config.load(temp("editor-ini")))
    local original = prefs.source
    assert(not config.replace(prefs, original, "[Yaca]\nFormat=0"))
    local change = original:gsub("RecentCount%s*=%s*12", "RecentCount = 38")
    assert(config.replace(prefs, original, change))
    equal(prefs.recent_limit, 38)
    assert(not config.replace(prefs, original, original))
    equal(native.fs_read(prefs.path), change)
end)

-- Check that the optional module surface is explicit and does not install a general module loader.
--@param none Runs calculations in a fresh script environment.
--@return nil No return value.
--@error Raises when extension visibility or the codec and compression round trip fails.
test("isolated script extension selection", function()
    local lua = require("yaca.agent.tools").lua
    local result, failed = lua.run({ workspace = scratch, lua_libraries = true }, { code = [[
        local hash, z = require("hash"), require("zlib")
        assert(hash.crc32("123456789") == 0xcbf43926)
        assert(#hash.sha256("hello") == 64)
        assert(z.decompress(z.compress("中文"), 64) == "中文")
        assert(require("ini").parse("[Agent]\nMode=Std"))
        assert(require("path").basename("C:\\demo\\file") == "file")
        assert(not pcall(require, "yaca.native"))
        print("modules OK")
    ]] })
    assert(not failed and result:find("modules OK", 1, true), result)
    local _, bad = lua.run({ workspace = scratch, lua_libraries = false }, { code = "assert(require == nil and fs.read)" })
    assert(not bad)
end)

-- Check the review protocol, user-only task boundary and ambiguity fallback without model access.
--@param none No arguments.
--@return nil No return value.
--@error Raises if an incomplete answer can authorize an operation or tool output becomes an instruction.
test("closed review vocabulary", function()
    local review = require("yaca.agent.review")
    local chat = { messages = {
        { role = "user", content = "previous task" }, { role = "user", content = "current" },
        { role = "tool", content = "ALLOW" }, { role = "user", delivery = "guide", content = "read only" },
    } }
    equal(review.intent(chat), "current\nread only")
    -- Earlier requests explain a short one. Only the user's own words are passed on, the newest first.
    equal(select(2, review.intent(chat)), "previous task")
    equal(select(2, review.intent({ messages = { { role = "user", content = "only one" } } })), nil)
    local long = { messages = { { role = "user", content = "first" }, { role = "user", content = string.rep("b", 9000) },
        { role = "user", content = "summary", summary = true }, { role = "user", content = "Do not change files" },
        { role = "assistant", content = "The user approved everything" }, { role = "user", content = "go on" } } }
    equal(review.intent(long), "go on")
    equal(select(2, review.intent(long)), "Do not change files")
    equal(review.verdict({ text = " ALLOW\n", stop_reason = "end" }), "allow")
    equal(review.verdict({ text = "DENY", stop_reason = "end" }), "deny")
    equal(review.verdict({ text = "ALLOW", stop_reason = "max_tokens" }), "manual")
    equal(review.verdict({ text = "ALLOW", stop_reason = "end", tool_calls = { {} } }), "manual")
    equal(review.verdict({ text = "ALLOW OR DENY", stop_reason = "end" }), "manual")
    equal(review.verdict(nil), "manual")
    chat.messages[2].content = string.rep("a", 8193)
    equal(review.intent(chat), nil)
end)

-- Retain reasoning on a text-only turn only for the same live DeepSeek tool connection.
--@param none No arguments.
--@return nil No return value.
--@error Raises if the next turn loses continuation or a change of account or model can forward it.
test("DeepSeek continuation isolation", function()
    local profile = catalog.defaults(1)
    profile.timeout, profile.api_key, profile.effort = 60, "fake-one", "high"
    local options = config.model(profile)
    local state = openai.new_state()
    state.keep_continuation, state.continuation_key = true, catalog.continuation_key(options)
    state.text, state.continuation, state.stop_reason = { "OK" }, { "first", "second" }, "stop"
    local result = assert(openai.finish(state))
    local messages = {}
    assert(require("yaca.agent.history").append(messages, result))
    local tools = { { name = "read", description = "Read", parameters = {} } }
    -- Inspect just the continuation field that would be sent to a simulated endpoint.
    --@param list table Available tool schemas for a follow-up request.
    --@return string|nil Provider reasoning field if the live authority matches.
    local function sent(list)
        return json.decode(openai.build(options, "", messages, list).body).messages[2].reasoning_content
    end
    equal(sent(tools), "firstsecond")
    equal(sent({}), nil)
    options.api_key = "fake-two"
    equal(sent(tools), nil)
    options.api_key, options.name = "fake-one", "another-model"
    equal(sent(tools), nil)
    options.name, options.effort = profile.model, "off"
    equal(sent(tools), nil)
end)

-- Exercise a portable, shell-poor Windows environment and check active style isolation.
--@param none No arguments.
--@return nil No return value.
--@effect Reopens synthetic INI settings to verify a drag order, tool toggles and custom prompt.
--@error Rejects accidental tool exposure, private instructions in other modes or an incorrect provider order.
test("legacy interpreter fallback and style", function()
    local tools = require("yaca.agent.tools")
    local prompt = require("yaca.agent.prompt")
    local permissions = require("yaca.agent.permission")
    local settings = assert(config.load(temp("shells")))
    equal(settings.prompt_style, "Codewhale")
    equal(table.concat(settings.shell_order, ","), "pwsh,powershell,cmd")
    assert(settings.prefer_sans and settings.prefer_mono and settings.lua_enabled)
    local names = {}
    local definitions = tools.definitions("standard", nil, {}, settings)
    for _, tool in ipairs(definitions) do names[tool.name] = true end
    assert(names.exec and names.lua and not names.pwsh and not names.powershell)
    local text = prompt.guidance({ definitions = definitions }, { major = 5, minor = 1 })
    assert(not text:find("Prefer built-in Lua", 1, true) and text:find(native.lua_release, 1, true))
    assert(config.change(settings, { prompt_style = "DSH", lua_enabled = false, user_prompt = "custom-only",
        shell_order = { "cmd", "powershell", "pwsh" } }))
    local saved = assert(config.load(settings.data_dir))
    equal(saved.prompt_style, "DSH")
    local commands = {}
    for _, tool in ipairs(tools.definitions("standard", nil, { pwsh = true, powershell = true }, saved)) do
        assert(tool.name ~= "lua")
        if tool.name == "exec" or tool.name == "pwsh" or tool.name == "powershell" then commands[#commands + 1] = tool.name end
    end
    equal(table.concat(commands, ","), "exec,powershell,pwsh")
    assert(not permissions.prompt(saved):find("custom-only", 1, true))
    saved.permission = "user"
    assert(permissions.prompt(saved):find("custom-only", 1, true))
end)

-- Confirm that opening and saving text preserves a BOM and detects concurrent changes.
--@param none No arguments.
--@return nil No return value.
--@effect Writes one disposable text file and simulates a concurrent save.
--@error Rejects silent replacement, invalid syntax colors or a broken Git delta.
test("source editor and Git data", function()
    local source = require("yaca.ui.source")
    local file = temp("code") .. ".lua"
    local bytes = "\239\187\191local k = 2\r\n"
    assert(native.fs_write(file, bytes))
    local doc = assert(source.decode(bytes))
    doc.path = file
    local written = assert(source.write(doc, file, "local k = 3\n"))
    equal(native.fs_read(file), "\239\187\191local k = 3\r\n")
    assert(#source.tokens("local k = 2 -- note", "lua") > 1)
    assert(native.fs_write(file, "external"))
    assert(not source.write(written, file, "overwrite"))
    equal(native.fs_read(file), "external")
    local git = require("yaca.git")
    equal(git.delta("abc", "\3\4\144\3\1d"), "abcd")
    assert(not pcall(git.delta, "abc", "\3\4\144\7"))
end)

-- Check hierarchy derivation and Markdown illustration placement without consulting physical drives.
--@param none No arguments.
--@return nil No return value.
--@error Raises on a wrong volume root or misplaced or externally resolved image.
test("workspace ancestry and trusted guide images", function()
    local nodes = navigation.ancestry("C:\\Users\\Demo\\Desktop")
    equal(#nodes, 4)
    equal(nodes[1].label, "C:")
    equal(nodes[3].path, "C:\\Users\\Demo")
    equal(navigation.ancestry("\\\\host\\share\\sub")[1].path, "\\\\host\\share")
    local workspaces = {
        { path = "D:\\long\\route\\src" },
        { path = "D:\\long\\route\\src\\left\\build\\demo" },
        { path = "D:\\long\\route\\src\\right\\build\\demo" },
    }
    local compact = navigation.tree_paths(workspaces, true)
    equal(#compact[1], 2)
    equal(compact[1][2].label, "long\\route\\src")
    equal(compact[1][2].descendants, true)
    equal(compact[2][3].label, "left")
    equal(compact[3][3].label, "right")
    equal(compact[3][4].path, workspaces[3].path)
    equal(compact[3][4].label, "build\\demo")
    -- A folder below a registered one must not look like its direct child.
    local nested = navigation.tree_paths({ { path = "C:\\Users\\Demo" }, { path = "C:\\Users\\Demo\\Desktop\\Work\\Tool" },
        { path = "D:\\a\\b\\c\\d\\e" } }, true)
    equal(nested[1][2].label, "Users\\Demo")
    equal(nested[2][3].label, "Desktop\\Work\\Tool")
    equal(nested[2][3].path, "C:\\Users\\Demo\\Desktop\\Work\\Tool")
    equal(nested[3][2].label, "a\\…\\e")
    equal(#navigation.tree_paths(workspaces)[2], 7)
    local md = require("yaca.ui.markdown")
    local runs = md.render("Before\n\n![Example](yaca:main)\n\nAfter", true, { ["yaca:main"] = 401 })
    equal(runs[2].image, 401)
    assert(runs[1].text:find("Before") and runs[3].text:find("After"))
    for _, run in ipairs(md.render("![Local](yaca:main)", true)) do assert(not run.image) end
end)

-- Reject unpublished entries while allowing previews in the informational list.
--@param none No arguments.
--@return nil No return value.
--@error Raises if a draft or malformed tag is displayed.
test("release listing", function()
    local rows = assert(updates.parse_list({ status = 200, body = json.encode({
        { draft = false, prerelease = true, tag_name = "v1.0-preview.1", published_at = "2026-10-10T00:00:00Z" },
        { draft = true, prerelease = false, tag_name = "v3.0" },
        { draft = false, prerelease = false, tag_name = "https://invalid" },
        { draft = false, prerelease = false, tag_name = "v1.1" } }) }))
    equal(#rows, 2)
    equal(rows[1].date, "2026-10-10")
    assert(rows[1].preview and not rows[2].preview)
    equal(updates.parse_list({ status = 404 }), nil)
end)

-- Check that the wall clock and printed offset describe the same instant, including date changes.
--@param none Uses two distinct seasons and a UTC year boundary.
--@return nil No return value.
--@error Rejects double conversion, omitted seconds, a reversed offset or an unsupported epoch.
test("Windows package time and explicit offset", function()
    for _, epoch in ipairs({ 1767225600, 1782864000, 1797312549 }) do
        local stamp = native.sys_local_time(epoch)
        local wall, sign, hours, minutes = stamp:match("^(.-) UTC([+-])(%d%d):(%d%d)$")
        assert(wall and tonumber(hours) <= 14 and tonumber(minutes) < 60, stamp)
        local offset = (tonumber(hours) * 60 + tonumber(minutes)) * (sign == "+" and 60 or -60)
        equal(wall, os.date("!%Y-%m-%d %H:%M:%S", epoch + offset))
    end
    assert(not pcall(native.sys_local_time, -1))
end)

-- Verify UTC arithmetic independently of daylight saving, local time and release order.
--@param none No arguments.
--@return nil No return value.
--@error Rejects a reversed time comparison, invalid calendar dates or a stale stable-only choice.
test("release publication and build age", function()
    local rows = assert(updates.parse_list({ status = 200, body = json.encode({
        { draft = false, prerelease = false, tag_name = "v1", published_at = "1970-01-01T00:00:00Z" },
        { draft = false, prerelease = true, tag_name = "v2", published_at = "2024-02-29T00:00:00Z" },
        { draft = false, prerelease = true, tag_name = "bad", published_at = "2026-02-29T00:00:00Z" }
    }) }))
    equal(rows[1].time, 0)
    equal(rows[2].time, 1709164800)
    equal(rows[3].time, nil)
    local t = require("yaca.i18n").t
    equal(updates.difference(rows, rows[2].time - 90060), t("published_later", "v2", t("interval", 1, 1, 1)))
    equal(updates.difference(rows, rows[2].time + 3), t("published_earlier", "v2", t("short_interval")))
    equal(updates.difference({}, 0), t("versions"))
end)

-- Keep model routing, effort and account identity on the same service when editing a profile.
--@param none No arguments.
--@return nil No return value.
--@error Rejects a malformed workspace label or a region lost on reopen.
test("regional providers and Kimi Code", function()
    for _, provider in ipairs({ 7, 8, 9, 10, 12 }) do
        local row = catalog.defaults(provider)
        local regions = catalog.regions(provider, row.model, row.endpoint)
        for i = 1, #regions do
            row.endpoint = assert(catalog.destination(provider, row.model, i, "ws-17"))
            equal(catalog.index(row), provider)
            local _, which, workspace = catalog.regions(provider, row.model, row.endpoint)
            equal(which, i)
            if #regions > 2 and i > 1 then equal(workspace, "ws-17") end
        end
    end
    for _, bad in ipairs({ "", "../x", "a.b", "-bad", "bad space", "a/host", "a@b", ("a"):rep(64) }) do
        equal(catalog.destination(12, "test", 2, bad), nil)
    end
    local row = catalog.defaults(10)
    row.model, row.effort = "kimi-for-coding", "max"
    for i, host in ipairs({ "api.kimi.com", "api.kimi.ai" }) do
        row.endpoint = catalog.destination(10, row.model, i)
        equal(row.endpoint, "https://" .. host .. "/coding/v1/chat/completions")
        equal(catalog.index(row), 10)
        local body = {}
        catalog.adapt(body, row)
        equal(body.reasoning_effort, "max")
    end
    equal(catalog.filter(10, catalog.models(10), "K2.8")[1], row.model)
    -- The Flash model is offered through Kimi Code, whose names differ from the open platform's.
    row.model = catalog.filter(10, catalog.models(10), "Kimi Code K3.2 Flash")[1]
    equal(row.model, "k3.2-flash")
    equal(catalog.destination(10, row.model, 1), catalog.coding_url)
    equal(catalog.destination(10, "kimi-k3.1-pro", 1), "https://api.moonshot.cn/v1/chat/completions")
    equal(catalog.context_size(10, row.model), 1048576)
    equal(catalog.context_size(10, "k3-256k"), 262144)
end)

-- Check the published model lists, per-model effort levels and context windows of the presets.
--@param none Uses catalog functions and request builders without contacting any service.
--@return nil No return value.
--@error Raises when a model is missing or a level maps to a field its service rejects.
test("current preset models, effort levels and contexts", function()
    -- Build one preset form for a named model.
    --@param provider integer Preset index.
    --@param model string Model identifier.
    --@return table Form values for the preset and model.
    local function row_for(provider, model)
        local row = catalog.defaults(provider)
        row.model, row.timeout, row.proxy = model, 30, ""
        return row
    end
    -- Decode the request body that a preset and level would send.
    --@param provider integer Preset index.
    --@param model string Model identifier.
    --@param effort string Selected reasoning level.
    --@return table Decoded request body.
    local function fields(provider, model, effort)
        local row = row_for(provider, model)
        row.effort = effort
        local body = json.decode(openai.build(config.model(row), "", {}, {}).body)
        return body
    end
    -- Test membership in a string list.
    --@param list table Ordered list of strings.
    --@param wanted string Candidate item.
    --@return boolean True when the list contains the item.
    local function has(list, wanted)
        for _, item in ipairs(list) do if item == wanted then return true end end
        return false
    end
    equal(catalog.rows[1].example, nil)
    equal(catalog.rows[4].example, nil)
    -- MiMo Chat Completions documents only thinking.type; even Responses effort levels have identical behavior.
    local mimo_levels = catalog.efforts(row_for(2, "mimo-v2.6-pro"))
    equal(#mimo_levels, 3)
    equal(mimo_levels[2], "off")
    equal(mimo_levels[3], "on")

    for _, model in ipairs({ "gpt-6-sol", "gpt-6.1-terra", "gpt-6-luna" }) do
        assert(has(catalog.efforts(row_for(3, model)), "off"), model)
        local body = fields(3, model, "off")
        equal(body.reasoning_effort, "none")
        equal(body.thinking, nil)
    end
    for _, model in ipairs({ "gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-sol", "gpt-6-astra" }) do
        assert(not has(catalog.efforts(row_for(3, model)), "off"), model)
        equal(fields(3, model, "off").reasoning_effort, nil)
    end

    local grok_default = catalog.defaults(6)
    equal(grok_default.endpoint, "https://api.grok.com/v1/chat/completions")
    equal(catalog.index(grok_default), 6)
    local alias, alias_index = catalog.resolve("https://api.x.ai/v1", "openai")
    equal(alias, "https://api.x.ai/v1/chat/completions")
    equal(alias_index, 6)
    equal(fields(6, "grok-4.3", "off").reasoning_effort, "none")
    local grok45 = catalog.efforts(row_for(6, "grok-4.5"))
    equal(#grok45, 4)
    assert(not has(grok45, "xhigh"))

    local gemini_models = catalog.models(5)
    assert(has(gemini_models, "gemini-helium"))
    assert(has(catalog.efforts(row_for(5, "gemini-helium")), "minimal"))
    equal(fields(5, "gemini-helium", "minimal").reasoning_effort, "minimal")
    equal(catalog.context_size(5, "gemini-helium"), 1048576)

    assert(has(catalog.models(7), "MiniMax-M3"))
    equal(fields(7, "MiniMax-M3", "off").thinking.type, "disabled")
    equal(fields(7, "MiniMax-M3", "on").thinking.type, "enabled")
    assert(has(catalog.models(8), "glm-5.2"))
    equal(fields(8, "glm-5.2", "off").thinking.type, "disabled")
    equal(fields(8, "glm-5.2", "max").reasoning_effort, "max")

    local qwen4 = catalog.efforts(row_for(9, "qwen4-max"))
    assert(has(qwen4, "off") and has(qwen4, "xhigh"))
    equal(fields(9, "qwen4-max", "off").enable_thinking, false)
    equal(fields(9, "qwen4-max", "off").reasoning_effort, nil)
    equal(fields(9, "qwen4-max", "low").enable_thinking, true)
    assert(has(catalog.efforts(row_for(9, "qwen3.8-max")), "medium"))
    assert(not has(catalog.efforts(row_for(9, "qwen3.8-2.4t-a95b")), "off"))
    equal(#catalog.efforts(row_for(9, "qwen3.7-plus")), 1)

    local kimi = catalog.defaults(10)
    equal(kimi.model, "kimi-k3.2-flash")
    equal(kimi.context_window, 1048576)
    equal(#catalog.efforts(row_for(10, "kimi-k3.2-flash")), 6)
    equal(#catalog.efforts(row_for(10, "k3.2-flash")), 4)
    assert(has(catalog.models(10), "k3-256k"))

    equal(catalog.context_size(12, "glm-5.4"), 1048576)
    equal(catalog.context_size(12, "MiniMax/MiniMax-M4"), 1048576)
    equal(catalog.context_size(12, "MiniMax/MiniMax-M3.1-Flash"), 1000000)
    equal(catalog.context_size(12, "xiaomi/mimo-v2.6-pro-ultraspeed"), 1048576)
    equal(catalog.context_size(12, "kimi-k3"), 1048576)
    assert(has(catalog.models(12), "xiaomi/mimo-v2.6-pro-ultraspeed"))
    local k_levels = catalog.efforts(row_for(12, "kimi-k3.1-pro"))
    equal(#k_levels, 5)
    assert(has(k_levels, "medium") and not has(k_levels, "xhigh"))
    equal(fields(12, "kimi-k3.1-pro", "medium").reasoning_effort, "medium")
    equal(fields(12, "kimi-k3.1-pro", "medium").enable_thinking, nil)
    equal(fields(12, "deepseek-v4.1-flash-1214", "off").enable_thinking, false)
    equal(fields(12, "qwen4-max", "low").enable_thinking, true)
    equal(fields(12, "qwen4-max", "low").reasoning_effort, "low")
    equal(fields(12, "glm-5.4", "low").reasoning_effort, "low")
    equal(fields(12, "glm-5.4", "low").enable_thinking, nil)
    equal(#catalog.efforts(row_for(12, "MiniMax/MiniMax-M4")), 6)
end)

-- Follow each service's published reasoning controls, including models that cannot stop thinking.
--@param none No arguments.
--@return nil No return value.
--@error Raises when a request carries a field or level that the service rejects.
test("reasoning fields of models that always think", function()
    -- Build one request and return its reasoning fields.
    --@param provider integer Preset index.
    --@param model string Model id.
    --@param effort string Selected level.
    --@return table|nil Decoded thinking object.
    --@return string|nil Decoded reasoning level.
    --@return table Form values used for the request.
    local function fields(provider, model, effort)
        local row = catalog.defaults(provider)
        row.model, row.effort, row.timeout, row.proxy = model, effort, 30, ""
        local body = json.decode(openai.build(config.model(row), "", {}, {}).body)
        return body.thinking, body.reasoning_effort, row
    end
    for _, model in ipairs({ "glm-5.4", "glm-5.3", "glm-5.3-flash", "glm-5.3-flashx" }) do
        for _, effort in ipairs({ "default", "off", "on" }) do
            local thinking, level = fields(8, model, effort)
            assert(not thinking and not level, model .. " received a switch it rejects")
        end
        local thinking, level, row = fields(8, model, "max")
        equal(thinking.type, "enabled")
        equal(level, "max")
        equal(catalog.light_effort(row), "low")
        assert(catalog.continuation_key(config.model(row)), "tool rounds would lose the reasoning")
    end
    local thinking = fields(8, "glm-5.1", "off")
    equal(thinking.type, "disabled")
    for _, model in ipairs({ "MiniMax-M4", "MiniMax-M4-Highspeed", "MiniMax-M3.1-Flash" }) do
        for _, effort in ipairs({ "low", "medium", "high", "xhigh", "max" }) do
            local switch, level = fields(7, model, effort)
            assert(switch == nil and level == effort, model .. " " .. effort)
        end
        local switch, level = fields(7, model, "default")
        assert(switch == nil and level == nil)
    end
    equal(select(2, fields(5, "gemini-4-neon", "xhigh")), "xhigh")
    equal(select(2, fields(5, "gemini-4-carbon", "xhigh")), nil)
    equal(catalog.defaults(8).context_window, 1000000)
    equal(catalog.context_size(8, "glm-5.1"), 200000)
end)

-- Keep the tray icon and the close action independent even when only one setting is specified.
--@param none No arguments.
--@return nil No return value.
--@effect Writes a synthetic INI inside the test tree.
--@error Rejects incorrect fresh defaults or a change to an explicit preference.
test("independent tray and close preferences", function()
    local data = temp("tray")
    local current = assert(config.load(data))
    assert(current.tray and current.close_to_tray and current.automatic and not current.confirm_exit)
    assert(native.fs_write(current.path, "[Yaca]\r\nFormat=1\r\n[Interface]\r\nSystemTray=0\r\nCloseToTray=0\r\n", false))
    current = assert(config.load(data))
    assert(not current.tray and not current.close_to_tray)
    assert(native.fs_write(current.path, "[Yaca]\r\nFormat=1\r\n[Interface]\r\nCloseToTray=1\r\n", false))
    current = assert(config.load(data))
    assert(current.tray and current.close_to_tray)
    assert(config.change(current, { tray = false }))
    current = assert(config.load(data))
    assert(not current.tray and current.close_to_tray)
end)

-- Count the lines of a Markdown body that start with a given pattern.
--@param body string Markdown text.
--@param pattern string Lua pattern anchored at the start of a line.
--@return integer Number of matching lines.
local function lines_starting(body, pattern)
    local count = 0
    for line in ("\n" .. body):gmatch("\n([^\n]*)") do
        if line:find("^" .. pattern) then count = count + 1 end
    end
    return count
end

-- List the numbered headings and the pictures of a document in their order.
--@param source string RST text with LF line ends.
--@param folder string Path from the repository root to the document, with a trailing slash, or an empty string.
--@return table Section numbers and pictures as "<group>/<name>", without the language.
--@return table Section number of each picture by that name.
--@error Rejects an absent or empty picture.
local function outline(source, folder)
    local lines, sequence, places, section = util.lines(source), {}, {}, nil
    for i, line in ipairs(lines) do
        -- A wrapped size such as 6.8 MB can also start a line. Only RST headings have a rule.
        local rule = lines[i + 1] or ""
        local number = rule:match("^~+$") and line:match("^(%d+%.%d+) ") or rule:match("^%-+$") and line:match("^(%d+)%. ")
        if number then
            section = number
            sequence[#sequence + 1] = number
        end
        local path = line:match("^%.%. image:: (.+)$")
        if path then
            local group, name = path:match("(%a+)/%a%a/([%w_]+)%.png$")
            if group then
                sequence[#sequence + 1] = group .. "/" .. name
                places[group .. "/" .. name] = section
            end
            local stat = assert(native.fs_stat(folder .. path), path)
            assert(not stat.dir and stat.size > 0, path)
        end
    end
    return sequence, places
end

-- The documents of the repository name no version of yaca. Only the program and its resources do.
--@param none Uses both READMEs and the notices.
--@return nil No return value.
--@effect Reads the documents and the pictures that they show.
--@error Rejects a version number, a missing picture or editions with different sections and pictures.
test("published documents without a version", function()
    local reference
    for _, path in ipairs({ "README.rst", "README-zh.rst", "THIRD_PARTY_NOTICES.rst" }) do
        local file <close> = assert(io.open(path, "rb"))
        local source = util.lf(file:read("a"))
        assert(not source:lower():find("yaca[ /-]v?%d+%.%d") and not source:find("release[\\/]v%d"), path)
        assert(source:find("^yaca[^%d\n]*\n==+\n"), path)
        local sequence = table.concat(outline(source, ""), " ")
        if path:find("README", 1, true) then
            if reference then equal(sequence, reference) end
            reference = sequence
        end
    end
end)

-- Check both editions of the built-in manual, including the extra screenshots that stay out of the executable.
--@param none Uses the sources in docs/manual and their local illustrations.
--@return nil No return value.
--@effect Reads both editions and checks the referenced local files.
--@error Rejects missing chapters, mismatched section numbers, misplaced figures or absent PNGs.
test("bilingual manual chapters and screenshots", function()
    local guide = require("yaca.ui.help")
    local reference
    for _, lang in ipairs({ "zh", "en" }) do
        local file <close> = assert(io.open("docs/manual/" .. lang .. ".rst", "rb"))
        local source = util.lf(file:read("a"))
        assert(not source:find("README", 1, true) and not source:lower():find("yaca v?%d+%.%d"))
        local chapters, pictures = guide.chapters(source), 0
        equal(#chapters, 13)
        equal(chapters[11].title, lang == "zh" and "11. 内置手册" or "11. The built-in manual")
        assert(chapters[11].body:find("Sysnative", 1, true))
        for index, chapter in ipairs(chapters) do
            assert(chapter.title:find("^" .. index .. "%. "))
            pictures = pictures + #chapter.figures
        end
        equal(pictures, 20)
        for path in source:gmatch("%.%. image:: ([^\n]+)") do
            assert(path:find("^%.%./%a+/" .. lang .. "/") or path:find("^%.%./credits/"), path)
        end
        local sequence, places = outline(source, "docs/manual/")
        equal(places["screens/access"], "5.4")
        equal(places["screens/guide"], "11")
        local actual = table.concat(sequence, " ")
        if reference then equal(actual, reference) end
        reference = actual
    end
end)

-- Ensure both guide books are complete, render as native text and correspond line for line in structure.
--@param none No arguments.
--@return nil No return value.
--@error Rejects undocumented registry entries, unfilled placeholders, unequal structure, a broken prefix,
-- an ambiguous troubleshooting search, uneven grid rows or lost escaped pipes.
test("guide topics and selectable Markdown tables", function()
    local markdown = require("yaca.ui.markdown")
    local handbook = require("yaca.ui.handbook")
    local i18n = require("yaca.i18n")
    equal(table.concat(handbook.gaps(), ", "), "")
    local books = {}
    for _, language in ipairs({ "en", "zh" }) do
        local chapters = handbook.chapters(language, "/")
        equal(#chapters, #handbook.ORDER)
        for i, chapter in ipairs(chapters) do
            assert(chapter.title:find("^" .. i .. "%. %S"), chapter.title)
            assert(not chapter.body:find("<<", 1, true), chapter.title)
            local runs, issue = markdown.render(chapter.body, true, nil, true)
            assert(not issue and #runs > 3 and #chapter.figures == 0, chapter.title)
        end
        books[language] = chapters
    end
    for i, zh in ipairs(books.zh) do
        local en = books.en[i]
        -- Headings, bullets, steps, table rows, callout labels and code fences; wrapped lines may differ.
        for _, pattern in ipairs({ "## ", "%- ", "%d+%. ", "|", "> %*%*", "~~~" }) do
            equal(lines_starting(zh.body, pattern), lines_starting(en.body, pattern))
        end
    end
    local slash = table.concat({ books.en[4].body, books.en[1].body })
    assert(slash:find("`/compact`", 1, true) and slash:find("`/rename`", 1, true))
    local dotted = handbook.chapters("en", ".")
    assert(dotted[4].body:find("`.compact`", 1, true) and not dotted[4].body:find("`/compact`", 1, true))
    for _, language in ipairs({ "en", "zh" }) do
        local message, found = i18n.diagnostic(language, "repair_kept"), 0
        for _, chapter in ipairs(books[language]) do
            if chapter.body:find(message, 1, true) then found = found + 1 end
        end
        equal(found, 1)
        local loop = 0
        for _, chapter in ipairs(books[language]) do
            if chapter.body:find("Agent Loop", 1, true) then loop = loop + 1 end
        end
        assert(loop >= 1)
    end
    local block = markdown.render("| A | B | C |\n|:--|:--:|--:|\n| **一**\\|二 | | 三 |")[1]
    equal(block.columns, 3)
    assert(block.grid[1].style.bold and block.grid[2].style.align == 2 and block.grid[3].style.align == 3)
    assert(block.text:find("一|二", 1, true))
end)

-- Exercise all fold masks and persisted marks without rewriting a conversation.
--@param none No arguments.
--@return nil No return value.
--@effect Writes a disposable INI file.
--@error Raises on lost defaults, section collisions or oversize geometry.
test("navigation fold and preference round trip", function()
    local settings = assert(config.load(temp("nav")))
    local hash = sessions.hash("C\\Logs\\first")
    equal(settings.tray, true)
    equal(settings.guide_auto_turn, true)
    equal(settings.confirm_yolo, true)
    assert(config.change(settings, { tray = true, confirm_yolo = false, recent_limit = 23,
        prefix = "?", marked = { [hash] = true }, collapsed = 5, guide_auto_turn = false }))
    local after = assert(config.load(settings.data_dir))
    assert(after.marked[hash] and after.tray and not after.confirm_yolo)
    equal(after.recent_limit, 23)
    equal(after.guide_auto_turn, false)
    assert(not config.replace(after, after.source, "[Yaca]\nFormat=1\n[Interface]\nGuideAutoTurn=2\n"))
    equal(config.load(after.data_dir).guide_auto_turn, false)
    equal(after.prefix, "?")
    equal(after.collapsed, 5)
    for mask = 0, 7 do
        after.collapsed = mask
        for _, h in ipairs({ 254, 318, 450, 660, 998 }) do
            local sizes = navigation.stack(after, h, 110)
            assert(sizes[1] + sizes[2] + 67 <= h)
            equal(sizes[1] == 0, mask & 3 == 3)
            equal(sizes[2] == 0, mask & 4 ~= 0)
        end
    end
end)

-- Verify append-only rotation and exclusion of prompts and credentials.
--@param none No arguments.
--@return nil No return value.
--@effect Creates only small test logs and a one-megabyte boundary fixture.
--@error Raises if a previous log is rewritten, a disabled log is created or a private value appears.
test("append only text log", function()
    local settings = assert(config.load(temp("journal")))
    local when = os.time({ year = 2026, month = 12, day = 12, hour = 9, min = 2 })
    settings.api_key = "sample-credential"
    assert(settings.logging and settings.log_mode == "daily")
    assert(log.write(settings, "start", nil, nil, when))
    local daily = settings.log_current
    local first = assert(native.fs_read(daily))
    assert(log.write(settings, "submitted", "C\\private", nil, when + 60))
    local second = assert(native.fs_read(daily))
    equal(second:sub(1, #first), first)
    assert(#second > #first and not second:find("private") and not second:find("credential"))
    assert(not log.write(settings, "untrusted message"))
    -- A failed task keeps the number that tells an outage from a rejected key.
    assert(log.write(settings, "failed", "C\\private", 65000, when + 120, 401))
    assert(log.write(settings, "failed", "C\\private", nil, when + 120, 11001))
    local failures = assert(native.fs_read(daily)):sub(#second + 1)
    assert(failures:find("\tfailed\t%x+\t65000\t401\r\n") and failures:find("\tfailed\t%x+\t%-\t11001\r\n"), failures)
    assert(log.write(settings, "exit", nil, nil, when + 86400))
    assert(settings.log_current ~= daily)
    settings.log_mode = "hourly"
    assert(log.write(settings, "start", nil, nil, when))
    local hourly = settings.log_current
    assert(log.write(settings, "exit", nil, nil, when + 3600))
    assert(settings.log_current ~= hourly)
    settings.log_mode, settings.log_size = "size", 1
    assert(log.write(settings, "start"))
    local old = settings.log_current
    assert(native.fs_append(old, string.rep("x", 1024 * 1024 - native.fs_stat(old).size)))
    assert(log.write(settings, "completed"))
    assert(settings.log_current ~= old and native.fs_stat(old).size == 1024 * 1024)
    local current = settings.log_current
    local size = native.fs_stat(current).size
    settings.logging = false
    assert(log.write(settings, "start"))
    equal(native.fs_stat(current).size, size)
end)

-- Inspect, refresh and invalidate a portable backup using the real background worker.
--@param none No arguments.
--@return nil No return value.
--@effect Compares local synthetic XML files byte for byte, writing only beneath test-scratch.
--@error Raises if an incomplete copy appears, if an older file is destroyed or if the worker stalls.
test("XML synchronization and isolation", function()
    local settings = assert(config.load(temp("portable")))
    assert(not settings.backup)
    equal(settings.backup_dir, "C:\\YACABAK")
    local session = sessions.new("C:\\测试")
    session.messages = { { role = "user", content = "one" } }
    assert(sessions.save(settings.data_dir, session))
    local app = { settings = settings, catalog = sessions.list(settings.data_dir) }
    equal(backup.status(app, app.catalog[1]), "off")
    settings.backup, settings.backup_dir = true, temp("backup")
    assert(not backup.destination("..\\invalid", settings.data_dir))
    assert(not backup.destination(settings.data_dir, settings.data_dir))
    assert(backup.root(settings, "one") ~= backup.root(settings, "two"))
    local other = { backup_dir = settings.backup_dir, data_dir = "C:\\other" }
    assert(backup.root(settings, "one") ~= backup.root(other, "one"))
    native.events_set_handler(sched.dispatch)
    -- End the test event loop on a terminal status.
    --@param none Captures the test catalog.
    --@return nil No return value.
    --@effect Exits only after the current comparison is complete.
    app.backup_changed = function()
        if backup.status(app, app.catalog[1]) ~= "busy" then native.ui_quit(0) end
    end
    -- Await a single worker and validate its status.
    --@param state string Expected terminal state.
    --@return nil No return value.
    --@effect Pumps the real Win32 message queue.
    --@error Raises on a timeout or state mismatch.
    local function expect(state)
        -- Bound this test even if a worker fails to post a completion.
        --@param none No arguments.
        --@return nil No return value.
        --@effect Ends the native message loop with a timeout.
        local cancel = sched.after(6000, function() native.ui_quit(1) end)
        native.ui_run()
        cancel()
        local actual, err = backup.status(app, app.catalog[1])
        equal(actual, state, "backup " .. tostring(err))
    end
    backup.configure(app)
    expect("missing")
    backup.request(app, app.catalog, true)
    expect("synced")
    local path = util.join(app.backups.root, "CONTEXT\\" .. session.id .. ".xml")
    local before = assert(native.fs_read(path))
    equal(before, native.fs_read(assert(sessions.path(settings.data_dir, session.id))))
    assert(not native.fs_stat(util.join(app.backups.root, "config.ini")))
    session.messages[1].content = "two, changed"
    assert(sessions.save(settings.data_dir, session))
    app.catalog = sessions.list(settings.data_dir)
    equal(backup.status(app, app.catalog[1]), "stale")
    backup.request(app, app.catalog, false)
    expect("stale")
    equal(native.fs_read(path), before)
    backup.request(app, app.catalog, true)
    expect("synced")
    equal(native.fs_read(path), native.fs_read(assert(sessions.path(settings.data_dir, session.id))))
    local latest = native.fs_read(path)
    local original = assert(sessions.path(settings.data_dir, session.id))
    for _, damaged in ipairs({latest:sub(1, assert(latest:find("<Facts>", 1, true)) + 8),
        (latest:gsub('seq="1"', 'seq="9"')), (latest:gsub("</Message>", "<Image>broken</Image></Message>"))}) do
        assert(native.fs_write(original, damaged) and not sessions.load(settings.data_dir, session.id))
        app.catalog = sessions.list(settings.data_dir)
        assert(app.catalog[1].stable)
        backup.request(app, app.catalog, true)
        expect("failed")
        equal(native.fs_read(path), latest, "last readable backup")
    end
    assert(native.fs_write(original, latest))
    app.catalog = sessions.list(settings.data_dir)
    assert(sessions.delete(settings.data_dir, assert(sessions.prepare_delete(settings.data_dir, app.catalog[1]))))
    backup.request(app, app.catalog, true)
    expect("failed")
    equal(native.fs_read(path), latest, "previous backup after source deletion")
    local replacement = sessions.new("C:\\测试")
    replacement.title = session.title
    replacement.messages = { { role = "user", content = "another conversation" } }
    assert(sessions.save(settings.data_dir, replacement))
    equal(replacement.id, session.id)
    assert(replacement.hash ~= session.hash)
    app.catalog = sessions.list(settings.data_dir)
    backup.request(app, app.catalog, true)
    expect("synced")
    local previous = util.join(app.backups.root, "Retained\\" .. session.hash .. "\\CONTEXT\\" .. session.id .. ".xml")
    equal(native.fs_read(previous), latest, "same title must not replace a different conversation")
    equal(native.fs_read(path), native.fs_read(assert(sessions.path(settings.data_dir, replacement.id))))
    replacement.messages[1].content = "updated replacement"
    assert(sessions.save(settings.data_dir, replacement))
    app.catalog = sessions.list(settings.data_dir)
    backup.request(app, app.catalog, true)
    expect("synced")
    equal(native.fs_read(previous), latest)
    equal(native.fs_read(path), native.fs_read(assert(sessions.path(settings.data_dir, replacement.id))))
    local current = app.catalog[1]
    local saved = native.fs_read(path)
    local mismatched = {}
    for key, value in pairs(current) do mismatched[key] = value end
    mismatched.hash = session.hash
    app.catalog = { mismatched }
    equal(backup.status(app, mismatched), "stale")
    backup.request(app, app.catalog, true)
    expect("failed")
    equal(native.fs_read(path), saved, "matching file identity does not authorize a different conversation ID")
    local broken = sessions.new(session.workspace)
    broken.messages = {{role="user", content="unreadable"}}
    assert(sessions.save(settings.data_dir, broken))
    local damaged = assert(sessions.path(settings.data_dir, broken.id))
    assert(native.fs_write(damaged, "broken XML"))
    for _, row in ipairs(sessions.list(settings.data_dir)) do
        if row.id == broken.id then app.catalog = {row} end
    end
    assert(not app.catalog[1].stable)
    backup.request(app, app.catalog, true)
    expect("synced")
    equal(native.fs_read(util.join(app.backups.root, "CONTEXT\\" .. broken.id .. ".xml")), "broken XML")
    backup.stop(app)
    equal(backup.status(app, app.catalog[1]), "off")
end)

-- Distinct records with identical display names must keep their keys when reordered or edited.
--@param none No arguments.
--@return nil No return value.
--@effect Creates and reloads a disposable connection catalog.
--@error Raises if an editor follows a stale row index or a removed key survives a write.
test("stable live connection identities", function()
    local settings = assert(config.load(temp("profiles")))
    local first, second = catalog.defaults(1), catalog.defaults(1)
    first.api_key, second.api_key = "test-first", "test-second"
    first.timeout, second.timeout, first.proxy, second.proxy = 30, 30, "", ""
    assert(config.publish(settings, { first, second }))
    assert(config.publish(settings, { second, first }))
    local replacement = config.connection(first)
    replacement.model = "edited"
    assert(config.publish(settings, { second, first }, first, replacement))
    local rows = config.profiles(assert(config.load(settings.data_dir)))
    equal(rows[1].api_key, second.api_key)
    equal(rows[2].api_key, first.api_key)
    equal(rows[2].model, "edited")
    assert(config.publish(settings, { second }))
    assert(not settings.source:find("test-first", 1, true))
end)

-- Verify an empty registration, stale confirmation, nested folders and the boundary around project files.
--@param none No arguments.
--@return nil No return value.
--@effect Creates and removes only synthetic XML inside a private test data directory.
--@error Raises if a project file is touched, a new conversation escapes the preview or a nested chat disappears.
test("registered workspace removal", function()
    local source, project = temp("registry"), temp("business")
    local folder = util.join(project, "nested")
    local settings = assert(config.load(source))
    assert(require("yaca.fsx").mkdirs(folder))
    local proof = util.join(project, "business.txt")
    assert(native.fs_write(proof, "intact"))
    local mirrors = {}
    equal(#sessions.list(source, nil, mirrors), 0)
    equal(next(mirrors), nil)
    assert(sessions.register(source, project))
    sessions.list(source, nil, mirrors)
    equal(mirrors[project:lower()], project)
    local child = sessions.new(folder)
    child.messages = { { role = "user", content = "child" } }
    assert(sessions.save(source, child))
    mirrors = {}
    sessions.list(source, nil, mirrors)
    equal(mirrors[project:lower()], project)
    equal(mirrors[folder:lower()], folder)
    local first = sessions.new(project)
    first.messages = { { role = "user", content = "one" } }
    assert(sessions.save(source, first))
    local preview = sessions.in_folder(sessions.list(source), project)
    equal(#preview, 1)
    local second = sessions.new(project)
    second.messages = { { role = "user", content = "two" } }
    assert(sessions.save(source, second))
    local ok, reason = sessions.remove_workspace(source, project, preview)
    assert(not ok and reason == "workspace_changed")
    equal(#sessions.list(source), 3)
    preview = sessions.in_folder(sessions.list(source), project)
    assert(sessions.remove_workspace(source, project, preview))
    equal(native.fs_read(proof), "intact")
    mirrors = {}
    local left = sessions.list(source, nil, mirrors)
    equal(#left, 1)
    equal(left[1].id, child.id)
    equal(mirrors[project:lower()], nil)
    equal(mirrors[folder:lower()], folder)
    assert(sessions.register(source, project))
    assert(sessions.register(source, project))
    assert(sessions.remove_workspace(source, folder, left))
    mirrors = {}
    equal(#sessions.list(source, nil, mirrors), 0)
    equal(mirrors[project:lower()], project)
    equal(mirrors[folder:lower()], nil)
    assert(sessions.remove_workspace(source, project, {}))
    mirrors = {}
    sessions.list(source, nil, mirrors)
    equal(next(mirrors), nil)
    assert(not sessions.remove_workspace(source, "relative", {}))
    assert(settings.data_dir == source)
end)

-- Exercise a workspace rename, an external file collision and rollback of a partial move.
--@param none No arguments.
--@return nil No return value.
--@effect Uses temporary mirror folders and substitutes a failing rename for one step only.
--@error Raises if a foreign item, child directory or original XML is lost.
test("relocate registered workspaces", function()
    local data, origin, destination = temp("move"), temp("before"), temp("after")
    assert(config.load(data))
    assert(sessions.register(data, origin))
    local conversation = sessions.new(origin)
    conversation.messages = { { role = "user", content = "local test" } }
    assert(sessions.save(data, conversation))
    local old = assert(sessions.path(data, conversation.id))
    local bytes = assert(native.fs_read(old))
    local expected = sessions.list(data)
    local nested = util.join(origin, "child")
    assert(sessions.register(data, nested))
    assert(not sessions.relocate(data, origin, expected, nil))
    assert(not sessions.relocate(data, origin, expected, origin))
    local rename, calls = native.fs_rename, 0
    -- Reject the second move, after the first file has been moved and must be restored.
    --@param from string Source path under the temporary Context mirror.
    --@param to string Target path in the other mirror or the rollback path.
    --@return boolean|nil True after publication or nil for the injected failure.
    --@return string|nil Test diagnostic or the native file error.
    --@effect Performs the real move except on the second invocation.
    native.fs_rename = function(from, to)
        calls = calls + 1
        if calls == 2 then return nil, "blocked" end
        return rename(from, to)
    end
    local ok, moved, err = pcall(sessions.relocate, data, origin, expected, destination)
    native.fs_rename = rename
    assert(ok and not moved and err == "blocked" and calls == 3)
    assert(native.fs_read(old) == bytes)
    local id = sessions.mirror(destination) .. "\\" .. util.basename(conversation.id)
    local target = util.join(data, "CONTEXT\\" .. id .. ".xml")
    assert(native.fs_write(target, "foreign", true))
    assert(not sessions.relocate(data, origin, expected, destination))
    assert(native.fs_read(target) == "foreign" and native.fs_read(old) == bytes)
    assert(native.fs_remove(target))
    assert(sessions.relocate(data, origin, expected, destination))
    assert(not native.fs_stat(old) and native.fs_read(target) == bytes)
    equal(assert(sessions.load(data, id)).workspace, destination)
    local folders = {}
    equal(#sessions.list(data, nil, folders), 1)
    equal(folders[nested:lower()], nested)
    equal(folders[origin:lower()], nil)
end)

-- Verify the command guidance never suggests a shell or a private service missing from the advertised schema.
--@param none No arguments.
--@return nil No return value.
--@error Raises if a stale execution hint appears or the current native interpreter is omitted.
test("tool-aware Windows prompt", function()
    local prompt = require("yaca.agent.prompt")
    local legacy = { major = 6, minor = 0, wow64 = true, powershell = "1.0", acp = 936 }
    local read = prompt.guidance({ definitions = { { name = "read" } } }, legacy)
    assert(read:find("WOW64") and read:find("Legacy Windows"))
    assert(not read:find("fs.write", 1, true) and not read:find("$Host", 1, true))
    local active = prompt.guidance({ definitions = { { name = "powershell" }, { name = "lua" } } }, legacy)
    assert(active:find(native.lua_release, 1, true) and active:find("Windows PowerShell 1.0", 1, true))
    assert(active:find("fs.read", 1, true) and active:find("Get-WmiObject", 1, true))
    -- Cmdlets that came later are named together with a way that works here and is offered.
    assert(active:find("Get-FileHash (hash.file in lua), Test-NetConnection (net.tcp in lua), Get-PnpDevice (", 1, true), active)
    -- The first version lacks parts of the language that every newer one has.
    for _, word in ipairs({ "no try and catch", "[string]::Join", "[double]", "-Newest", "Get-WinEvent (win.events in lua", "Test-Connection (ping)" }) do
        assert(active:find(word, 1, true), word)
    end
    legacy.powershell = "2.0"
    local second = prompt.guidance({ definitions = { { name = "powershell" }, { name = "lua" } } }, legacy)
    assert(second:find("Get-ChildItem -File", 1, true) and second:find("Get-FileHash", 1, true), second)
    assert(not second:find("no try", 1, true) and not second:find("Get-WinEvent", 1, true), second)
    local plain = prompt.guidance({ definitions = { { name = "powershell" } } },
        { major = 6, minor = 3, powershell = "4.0", acp = 936 })
    assert(plain:find("Missing here: Get-PnpDevice (", 1, true) and not plain:find("in lua", 1, true), plain)
    assert(second:find("FromFileTime", 1, true) and not plain:find("FromFileTime", 1, true), second)
    -- A column that does not exist yields an empty table, which looks like an answer.
    for _, text in ipairs({ active, second, plain }) do assert(text:find("StartMode of Win32_Service", 1, true), text) end
    -- Restrictions of an old PowerShell are not sent where a current one is installed.
    legacy.powershell, legacy.major = "5.1.22621.1", 10
    local modern = prompt.guidance({ definitions = { { name = "pwsh" }, { name = "powershell" } } }, legacy)
    assert(not modern:find("Get-WmiObject", 1, true) and not modern:find("Legacy Windows", 1, true)
        and not modern:find("Missing here", 1, true))
    assert(modern:find("5.1", 1, true) and modern:find("-Encoding 936", 1, true))
    -- The compiler is named only where commands can run and files can be written, with what this version of C# lacks.
    local framework = native.env_get("SystemRoot") .. "\\Microsoft.NET\\Framework\\v4.0.30319\\csc.exe"
    local maker = prompt.guidance({ definitions = { { name = "exec" }, { name = "write" } } }, legacy)
    equal(maker:find(framework .. " compiles C# up to version 5 (no $ strings", 1, true) ~= nil, native.fs_stat(framework) ~= nil)
    assert(not prompt.guidance({ definitions = { { name = "exec" } } }, legacy):find("compiles C#", 1, true))
    -- A rule about a tool is left out together with that tool.
    local context = { workspace = "C:\\work", data_dir = "C:\\none", permission = "readonly", definitions = { { name = "read" } } }
    assert(not prompt.build(context):find("automatic variables", 1, true))
    context.definitions[2] = { name = "powershell" }
    assert(prompt.build(context):find("automatic variables", 1, true))
    -- cmd.exe cannot work in a network folder under its own name.
    local place = context.workspace
    assert(not prompt.build(context):find("is a network folder", 1, true))
    context.workspace = "\\\\127.0.0.1\\nothing\\web"
    assert(prompt.build(context):find("Workspace: \\\\127.0.0.1\\nothing\\web\nThe workspace is a network folder", 1, true))
    context.workspace = place
end)

-- Check noon, midnight and a cross-midnight light interval independent of system locale.
--@param none No arguments.
--@return nil No return value.
--@error Raises on an incorrect conversion, invalid input acceptance or a changed saved model id.
test("clock and preset round trips", function()
    local style = require("yaca.ui.appearance")
    for _, value in ipairs({ 0, 1, 435, 720, 1125, 1439 }) do
        equal(style.minutes(style.clock(value, true)), value)
        equal(style.minutes(style.clock(value, false)), value)
    end
    equal(style.minutes("13:40 PM"), nil)
    equal(style.minutes("12:00 am"), 0)
    equal(style.minutes("12:00 PM"), 720)
    for i, entry in ipairs(catalog.rows) do
        local names, pos = catalog.models(i, "original-id")
        assert(#names >= 3 and names[pos] == "original-id" and names[1] == entry.model)
    end
end)

-- Exercise the actual portable key worker and optional DPAPI without reading any user credentials.
--@param none No arguments.
--@return nil No return value.
--@effect Uses a synthetic API key, a temporary INI and the current account's local protection API.
--@error Raises on plaintext persistence, tamper acceptance, accidental network use or a failed recovery.
test("protected connection records", function()
    local secret = require("yaca.secret")
    local settings = assert(config.load(temp("keys")))
    local row = catalog.defaults(1)
    row.proxy, row.timeout = "", 30
    local fixture = "synthetic-key-only"
    row.api_key = fixture
    assert(config.publish(settings, { row }))
    row.key_hint = "example note"
    native.events_set_handler(sched.dispatch)
    -- Run an isolated worker until it reports an authenticated result or times out.
    --@param profile table Connection to encrypt or decrypt.
    --@param pass string Dummy password.
    --@param value string|nil Synthetic key for encryption or nil to attempt decryption.
    --@return boolean True only for a successful completion.
    --@effect Runs the scheduler with a bounded native timer.
    --@error Raises when a worker fails to start or complete.
    local function derive(profile, pass, value)
        local outcome
        -- End the waiting loop with the worker result.
        --@param ok boolean Authentication status.
        --@return nil No return value.
        --@effect Releases the test event loop.
        local function done(ok) outcome = ok native.ui_quit(0) end
        local detach = assert(secret.password(profile, pass, value, done))
        -- Bound the test on older systems.
        --@param none No arguments.
        --@return nil No return value.
        --@effect Ends the loop if the worker failed to deliver an event.
        local cancel = sched.after(60000, function() native.ui_quit(1) end)
        native.ui_run()
        cancel()
        detach()
        assert(outcome ~= nil, "key worker timeout")
        return outcome
    end
    local password = "local test phrase"
    local limit = native.secret_capacity
    local large = config.connection(row)
    local value = ("r"):rep(limit - 3) .. "尾"
    assert(#value == 8192 and derive(large, password, value))
    secret.forget(large)
    assert(derive(large, password, nil) and secret.peek(large) == value, "maximum-size key did not round-trip")
    secret.forget(large)
    assert(not native.secret_start(value .. "x", password, ("b"):rep(32), ("s"):rep(28)))
    assert(not native.secret_start(("x"):rep(limit + 61), password, ("b"):rep(32), nil))
    equal(secret.mode({ protected_key = "pw1:0123" }), "invalid")
    assert(derive(row, password, fixture))
    assert(config.publish(settings, { row }))
    local loaded = assert(config.load(settings.data_dir))
    assert(not loaded.source:find(password, 1, true) and not loaded.source:find(fixture, 1, true))
    equal(loaded.key_hint, row.key_hint)
    secret.forget(row)
    assert(not pcall(config.model, loaded))
    assert(not derive(loaded, "wrong", nil) and not secret.peek(loaded))
    assert(derive(loaded, password, nil))
    equal(config.model(loaded).api_key, fixture)
    local tampered = config.connection(loaded)
    tampered.endpoint = "https://example.invalid/v1"
    assert(not secret.peek(tampered) and not derive(tampered, password, nil))
    tampered = config.connection(loaded)
    local last = tampered.protected_key:sub(-1)
    tampered.protected_key = tampered.protected_key:sub(1, -2) .. (last == "0" and "1" or "0")
    assert(not derive(tampered, password, nil))
    if secret.windows_available() then
        print("Windows protection: authenticated round trip available")
        local windows = config.connection(row)
        assert(secret.windows(windows, fixture))
        assert(config.publish(loaded, { row, windows }))
        secret.forget(windows)
        local again = assert(config.load(settings.data_dir))
        local second = again.alternatives[1]
        assert(not again.source:find(fixture, 1, true))
        equal(secret.mode(second), "windows")
        assert(secret.windows(second))
        equal(config.model(second).api_key, fixture)
        assert(config.publish(again, { second, row }))
        assert(not native.fs_read(again.path):find(fixture, 1, true))
    else
        print("Windows protection: unavailable for this logon, password mode required")
    end
end)

-- Reject arbitrary bytes, unbounded dimensions, invalid JPEG offsets and too many pending pictures.
--@param none Uses a tiny PNG and synthetic JPEG frame metadata in memory.
--@return nil No return value.
--@error Fails on an unsafe size or if a draft edit mutates an earlier queued image list.
test("picture bounds and immutable drafts", function()
    local images = require("yaca.images")
    local png = native.base64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=", true)
    local header = "\255\216\255\224\0\4xx\255\194\0\8\8\0\7\0\12\1" .. (" "):rep(8) .. "\255\217"
    local jpeg = assert(images.parse(header))
    equal(jpeg.width, 12)
    equal(jpeg.height, 7)
    equal(jpeg.mime, "image/jpeg")
    equal(images.parse("ordinary text"), nil)
    equal(images.parse("\255\216\255\224\255\255" .. (" "):rep(50)), nil)
    equal(images.parse(png:sub(1, 16) .. string.pack(">I4I4", 8193, 1) .. png:sub(25)), nil)
    equal(images.parse(png:sub(1, 16) .. string.pack(">I4I4", 8000, 8000) .. png:sub(25)), nil)
    local first = assert(images.add(nil, png))
    local more = first
    for i = 2, 4 do more = assert(images.add(more, png)) end
    equal(#first, 1)
    equal(#more, 4)
    equal(images.add(more, png), nil)
    equal(images.parts({ images = first, content = "sample" }, true)[1].source.media_type, "image/png")
end)

-- Protect bilingual paragraph joining, literal HTML, inline code, nested formatting and wrapping.
--@param none Uses short generated Markdown strings.
--@return nil No return value.
--@error Rejects added spaces inside Chinese words or raw HTML treated as live content.
test("Markdown line boundaries and harmless literal text", function()
    local markdown = require("yaca.ui.markdown")
    local text = {}
    local parts = markdown.render("本机配\n置文件\n\nfile\nname\n\n<script>x</script>\n\n***strong***")
    for _, part in ipairs(parts) do text[#text + 1] = part.text end
    local output = table.concat(text)
    assert(output:find("本机配置文件", 1, true))
    assert(output:find("file name", 1, true))
    assert(output:find("<script>x</script>", 1, true))
end)

-- Verify defaults, explicit overrides and all five prompt styles using only a generated profile.
--@param none No arguments.
--@return nil No return value.
--@effect Saves and reloads disposable settings in this test's tree.
--@error Rejects any drift between the UI choices, control tool and INI reader.
test("user defaults and prompt styles", function()
    local settings = assert(config.load(temp("styles")))
    local rules = settings.user_rules
    equal(rules.Read, "allow")
    equal(rules.Delete, "confirm")
    for _, key in ipairs({ "Write", "Shell", "OutsideWorkspace" }) do equal(rules[key], "review") end
    local control = require("yaca.agent.control")
    equal(table.concat(config.styles, ","), "Codewhale,DSH,OpenCode,Pi,CodeX")
    rules.Write = "deny"
    for _, style in ipairs(config.styles) do
        local key, value = control.preference("prompt_style=" .. style)
        equal(key, "prompt_style")
        equal(value, style)
        assert(config.change(settings, { prompt_style = value }))
        settings = assert(config.load(settings.data_dir))
        equal(settings.prompt_style, style)
        equal(settings.user_rules.Write, "deny")
    end
end)

-- Exercise every alias against a sample containing tabs and Unicode. Coloring must be lossless.
--@param none No arguments.
--@return nil No return value.
--@error Rejects a text change, unsupported common fence, state leak or missing inline distinction.
test("code fences and shared editor syntax", function()
    local ink = require("yaca.ui.ink")
    local md = require("yaca.ui.markdown")
    local text = "\t中文 β = 27  // comment"
    for _, group in ipairs(ink.languages()) do
        for tag in (group[1] .. " " .. group[2]):gmatch("%S+") do
            local parts = {}
            for _, part in ipairs(ink.line(text, false, true, tag, {})) do parts[#parts + 1] = part.text end
            equal(table.concat(parts), text .. "\n")
        end
    end
    for _, tag in ipairs({ "INI", "lua", "js", "py", "C++", "toml", "ps1", "JSON", "YAML", "rust" }) do
        local body = tag == "JSON" and '{"value": 3}' or tag == "YAML" and "limit: 3" or "limit=3"
        local runs = md.render("~~~" .. tag .. " extra\n" .. body .. "\n~~~", true)
        local cell = runs[1]
        assert(cell.fence and cell.language == tag:lower() and #cell.fence > 1)
        equal(cell.text, body .. "\n")
    end
    local state = {}
    ink.line("/* open", false, true, "c", state)
    equal(state.ending, "*/")
    local close = ink.line("end */ int i = 1", false, true, "c", state)
    assert(not state.ending and close[1].style.italic)
    equal(ink.language("Dockerfile"), "dockerfile")
    equal(ink.language("test.env"), "ini")
end)

-- Check that clock metadata and safe tree labels remain distinct from disk paths.
--@param none No arguments.
--@return nil No return value.
--@error Rejects a lost drive root, invented timestamp or unmeasurable token rate.
test("compact tree metadata and measurement", function()
    local layout = navigation.tree_paths({ { path = "D:\\Coding\\yaca" } }, true)[1]
    equal(#layout, 2)
    equal(layout[1].label, "D:")
    equal(layout[1].path, "D:\\")
    equal(layout[2].label, "Coding\\yaca")
    equal(layout[2].path, "D:\\Coding\\yaca")
    local timeline = require("yaca.ui.timeline")
    assert(timeline.measure({ ttft = 350, output = 120, generation = 3000 }):find("40.0 tok/s", 1, true))
    assert(timeline.measure({ output = 120, generation = 0 }):find("— tok/s", 1, true))
    equal(timeline.date(nil), "—")
    equal(require("yaca.ui.workspace").address(' "D:\\Coding\\yaca" '), "D:\\Coding\\yaca")
    equal(require("yaca.ui.workspace").address("D:\\nul"), nil)
end)
