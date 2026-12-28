--[[
Author: WaterRun
Date: 2026-12-29
File: connection.lua
Description: Verify which requests share a connection, when a kept connection is given up, when a lost request may be sent again, which failures are reported as never sent, and the web module of the lua tool. Uses a private loopback listener only.
]]

local test, equal = ...
local driver = require("yaca.test")
local native = require("yaca.native")
local sched = require("yaca.sched")
local http = require("yaca.http")
local model = require("yaca.model")

local OPEN = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"

-- Run a scheduled body against a listener on a message loop.
--@param body function Test steps receiving the loopback port.
--@return nil No return value.
--@effect Opens the listener for the duration of the body and installs the event dispatcher.
--@error Raises the body's failure after closing the listener.
local function drive(body)
    local failure
    local port = driver.listen()
    -- Leave the loop after the last step.
    --@param none No arguments.
    --@return nil No return value.
    --@effect Posts the quit message.
    local function run()
        body(port)
        native.ui_quit(0)
    end
    -- Remember a failure and leave the loop.
    --@param message string Diagnostic with a traceback.
    --@return nil No return value.
    --@effect Posts the quit message.
    local function failed(message)
        failure = message
        native.ui_quit(1)
    end
    native.ui_init()
    native.events_set_handler(sched.dispatch)
    sched.spawn(run, failed)
    native.ui_run()
    driver.finish()
    if failure then error(failure, 0) end
end

-- Send one request without waiting for it, so the test can play the server.
--@param port integer Loopback port.
--@param body string Request text, which identifies it.
--@param keep boolean|nil Allow a kept connection.
--@return table Record with the worker id, filled with response and failure when the request ends.
--@effect Starts a second coroutine.
local function send(port, body, keep)
    local record = {}
    -- Store both results and wake the test.
    --@param none Uses the captured request.
    --@return nil No return value.
    --@effect Yields until the response ends.
    local function run()
        record.response, record.failure, record.partial = http.request({ url = "http://127.0.0.1:" .. port .. "/", method = "POST",
            body = body, keep = keep, timeout_ms = 5000,
            -- Remember the worker, so that a test can cancel it.
            --@param id integer Worker identifier.
            --@return nil No return value.
            --@effect Stores the identifier.
            on_start = function(id) record.id = id end,
            -- Count body data delivered to the caller.
            --@param chunk string Response bytes.
            --@return nil No return value.
            --@effect Adds the bytes to the record.
            on_data = keep == "stream" and function(chunk) record.data = (record.data or "") .. chunk end or nil })
        record.ended = true
        if record.waiting then sched.wake(record) end
    end
    sched.spawn(run)
    return record
end

-- Wait until a request sent earlier has ended.
--@param record table Record returned by send.
--@return table|nil Response, or nil after a failure.
--@return string|nil Failure text.
--@effect Yields to the message loop.
local function finish(record)
    record.waiting = true
    if not record.ended then sched.wait(record) end
    return record.response, record.failure
end

-- Answer a request and require that its client received the reply.
--@param record table Record returned by send.
--@param peer integer Server side of the connection.
--@param reply string Complete response.
--@param open boolean|nil Leave the server side open.
--@return nil No return value.
--@effect Sends the reply and yields until the client has it.
--@error Raises for a failed request.
local function answer(record, peer, reply, open)
    assert(driver.respond(peer, reply, open))
    local response, failure = finish(record)
    assert(response, failure)
    equal(response.body, "ok")
end

-- Consecutive model requests share one connection; other requests and closing replies do not.
--@param none No arguments.
--@return nil No return value.
--@effect Exchanges five short messages on loopback.
--@error Raises when a request uses the wrong connection.
test("kept connection carries the next request", function()
    -- Follow each request from the server side.
    --@param port integer Loopback port.
    --@return nil No return value.
    --@error Raises at the first wrong connection.
    drive(function(port)
        local first = send(port, "one", true)
        local peer, head, body = driver.request(4000)
        assert(peer and head:find("\r\nConnection: keep-alive\r\n", 1, true) and body == "one", head)
        answer(first, peer, OPEN, true)

        local second = send(port, "two", true)
        local same, _, text = driver.request(4000, peer)
        assert(same == peer and text == "two", "the second request did not reuse the connection")
        -- A request that arrives while the connection is busy needs its own.
        local third = send(port, "three", true)
        local other, _, words = driver.request(4000)
        assert(other and other ~= peer and words == "three", "a busy connection was shared")
        answer(third, other, OPEN)
        answer(second, peer, OPEN, true)

        local plain = send(port, "four")
        local own, header = driver.request(4000)
        assert(own and own ~= peer and header:find("\r\nConnection: close\r\n", 1, true), header)
        answer(plain, own, OPEN)

        local fifth = send(port, "five", true)
        assert(driver.request(4000, peer) == peer, "an idle connection was not reused")
        answer(fifth, peer, "HTTP/1.1 200 OK\r\nConnection: Close\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nok\r\n0\r\n\r\n", true)
        local sixth = send(port, "six", true)
        local fresh = driver.request(4000)
        assert(fresh and fresh ~= peer, "the client kept a connection the server wanted closed")
        answer(sixth, fresh, OPEN)
    end)
end)

-- A server may drop an idle connection at any time. Only a request that met such a connection is sent again.
--@param none No arguments.
--@return nil No return value.
--@effect Closes loopback connections at three different moments.
--@error Raises when a request is lost, repeated without need or reported as unsent.
test("lost connection is replaced without repeating work", function()
    -- Close the connection before, during and after reuse.
    --@param port integer Loopback port.
    --@return nil No return value.
    --@error Raises at the first wrong recovery.
    drive(function(port)
        local first = send(port, "one", true)
        local peer = driver.request(4000)
        answer(first, peer, OPEN)
        local second = send(port, "two", true)
        local next_peer, _, body = driver.request(4000)
        assert(next_peer and body == "two", "a closed connection was not replaced")
        answer(second, next_peer, OPEN, true)

        -- The server gives up the connection at the moment the next request arrives.
        local third = send(port, "three", true)
        assert(driver.request(4000, next_peer) == next_peer)
        driver.respond(next_peer, "")
        local again, _, text = driver.request(4000)
        assert(again and text == "three", "the request was not sent again")
        -- This connection is new. A silent close may follow real work and must not repeat it.
        driver.respond(again, "")
        local response, failure = finish(third)
        assert(not response and failure:find("without a complete response head", 1, true), failure)
        assert(not third.partial.unsent, "a sent request was reported as unsent")
        assert(not driver.request(300), "an accepted request was repeated")

        -- Any received byte also rules out a second attempt.
        local fourth = send(port, "four", true)
        local kept = driver.request(4000)
        answer(fourth, kept, OPEN, true)
        local fifth = send(port, "five", true)
        assert(driver.request(4000, kept) == kept)
        driver.respond(kept, "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\npart")
        response, failure = finish(fifth)
        assert(not response and failure:find("before the response ended", 1, true), failure)
        assert(not driver.request(300), "an interrupted reply was requested again")
    end)
end)

-- A request that never left may be retried by the agent; anything later may not.
--@param none No arguments.
--@return nil No return value.
--@effect Connects to a closed loopback port and to a server that hangs up.
--@error Raises when the retry delay does not match the failure.
test("connection failure before sending is transient", function()
    -- Compare both failures through the model layer.
    --@param port integer Loopback port.
    --@return nil No return value.
    --@error Raises for a wrong retry delay.
    drive(function(port)
        local connection = { protocol = "openai", endpoint = "http://127.0.0.1:1/v1", name = "m", api_key = "k", timeout_ms = 3000 }
        local messages = { { role = "user", content = "hello" } }
        local reply, failure, delay = model.complete(connection, "s", messages, {}, {})
        assert(not reply and failure:find("cannot connect", 1, true), failure)
        equal(delay, 0)
        local record = {}
        -- Ask a server that reads the request and hangs up.
        --@param none Uses the captured connection.
        --@return nil No return value.
        --@effect Yields until the request ends.
        local function ask()
            connection.endpoint = "http://127.0.0.1:" .. port .. "/v1"
            record.reply, record.failure, record.delay = model.complete(connection, "s", messages, {}, {})
            record.ended = true
            if record.waiting then sched.wake(record) end
        end
        sched.spawn(ask)
        driver.respond(assert(driver.request(4000)), "")
        finish(record)
        -- No tool of the lost reply has run, so this request may be repeated as well.
        assert(not record.reply and record.failure and record.delay == 0, tostring(record.failure))
    end)
end)

-- A cancelled request must not hold up the next one while its worker still waits for the server.
--@param none No arguments.
--@return nil No return value.
--@effect Cancels a request on a silent loopback server and lets the server answer afterwards.
--@error Raises when the caller waits for the worker or receives data after the cancellation.
test("cancelled request releases its caller at once", function()
    -- Measure from the cancellation to the caller's return.
    --@param port integer Loopback port.
    --@return nil No return value.
    --@error Raises for a late return or late data.
    drive(function(port)
        local worst = 0
        for round = 1, 5 do
            local record = send(port, "slow " .. round, "stream")
            local peer = assert(driver.request(4000))
            driver.respond(peer, "HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\n", true)
            -- Let the worker begin a fresh poll, so that its own notice would come much later.
            --@param none No arguments.
            --@return nil No return value.
            --@effect Resumes this test after the pause.
            sched.after(30, function() sched.wake("cancel-gap") end)
            sched.wait("cancel-gap")
            local tick = native.now_ms()
            http.cancel(record.id)
            assert(not record.ended, "the caller ran inside the cancellation")
            local response, failure = finish(record)
            worst = math.max(worst, (native.now_ms() - tick) & 0xffffffff)
            assert(not response and failure == "cancelled", failure)
            driver.respond(peer, "too late")
            assert(not record.data, "data arrived after the cancellation")
        end
        assert(worst < 120, "the caller waited " .. worst .. " ms")
    end)
end)

-- Run one script in a worker process, the way the lua tool does, while this test plays the server.
--@param port integer Loopback port, available to the script as PORT.
--@param folder string Workspace of the script.
--@param code string Script source.
--@param timeout integer|nil Seconds before the worker is stopped.
--@param seconds number|nil Time limit that the script knows of.
--@return table Record receiving text, failed and ended when the worker has finished.
--@effect Writes a small launcher into the folder and starts a process.
local function worker(port, folder, code, timeout, seconds)
    local tools, root = require("yaca.agent.tools"), native.fs_cwd()
    local launcher = "package.path = [[" .. root .. "\\src\\?.lua;]] .. package.path\n"
        .. "local tools = require('yaca.agent.tools')\nlocal function out(line) io.write(line, '\\n') io.flush() end\n"
        .. "local text, failed = tools.lua.run({ workspace = [[" .. folder .. "]], on_print = out, lua_seconds = "
        .. tostring(seconds) .. " }, { code = [==[local PORT = "
        .. port .. "\n" .. code .. "]==] })\nio.write(text) os.exit(failed and 1 or 0)\n"
    assert(native.fs_write(folder .. "\\worker.lua", launcher))
    local record = {}
    -- Decline a cancellation hook.
    --@param stop function|nil Hook installed by the tool.
    --@return nil No return value.
    local function ignore(stop) end
    -- Wait for the worker outside the serving coroutine.
    --@param none Uses the enclosing launcher.
    --@return nil No return value.
    --@effect Yields until the process ends.
    local function run()
        record.text, record.failed = tools.exec.run({ workspace = folder, set_canceller = ignore },
            { command = '"' .. root .. '\\build\\host\\lua.exe" worker.lua', timeout = timeout or 40 })
        record.ended = true
        if record.waiting then sched.wake(record) end
    end
    sched.spawn(run)
    return record
end

-- Fetch pages and files the way a script does on a system whose own TLS is too old.
--@param none Uses a private listener and a disposable folder.
--@return nil No return value.
--@effect Starts four short worker processes that contact only the loopback listener.
--@error Rejects a lost redirect, a wrong character set, a damaged or restarted download, or a silent HTTP error.
test("script web pages and downloads", function()
    local folder = native.fs_full_path("build") .. "\\web-" .. native.now_ms()
    assert(native.fs_mkdir(folder))
    -- Serve every exchange of the four scripts in order.
    --@param port integer Loopback port.
    --@return nil No return value.
    --@effect Yields while each worker finishes.
    --@error Raises for an unexpected request or result.
    drive(function(port)
        -- Answer the next request.
        --@param wanted string Text the request line must contain.
        --@param status string Status code and reason.
        --@param headers string Header lines, each with CRLF.
        --@param body string Body bytes.
        --@param length integer|nil Announced length when it differs from the body.
        --@return string Request head.
        --@error Raises for a missing or different request.
        local function serve(wanted, status, headers, body, length)
            local peer, head = driver.request(15000)
            assert(peer, "no request for " .. wanted)
            assert(head:find(wanted, 1, true), head)
            driver.respond(peer, "HTTP/1.1 " .. status .. "\r\n" .. headers .. "Content-Length: " .. (length or #body)
                .. "\r\nConnection: close\r\n\r\n" .. body)
            return head
        end
        local record = worker(port, folder, [[
            local http = require("http")
            local r = assert(http.get("http://127.0.0.1:" .. PORT .. "/start?q=中 文", { headers = { Authorization = "secret" } }))
            print(r.status, r.url)
            print(http.text(r))
            for _, l in ipairs(http.links(r)) do print(l.text, l.url) end
            print(http.join("http://a/b/c/d?x#y", "../e/./f?g"), http.join("http://a/b/", "//h/i"), http.join("http://a", "?q"))
            local gone = http.get("http://127.0.0.1:" .. PORT .. "/gone")
            print(gone.status, gone.body)
            print(pcall(http.get, "http://127.0.0.1/", { files = "x" }))
            print(pcall(http.get, "http://127.0.0.1/", { body = 40 }))
            print(pcall(http.get, "http://127.0.0.1/", { headers = "x" }))]])
        local head = serve("GET /start?q=%E4%B8%AD%20%E6%96%87 ", "302 Found", "Location: /page/index.html\r\n", "moved")
        assert(head:find("Mozilla/5.0 (compatible; yaca/", 1, true) and head:find("Authorization: secret", 1, true), head)
        local page = "<html><head><meta charset=gb2312><title>\214\208\206\196</title><style>.x{}</style></head><body><!-- no -->"
            .. "<script>var a = '<p>hidden</p>';</script><h1>A &amp; B</h1><ul><li>one<li>two&#33;</ul><p>x&nbsp;<b>y</b>\n z</p>"
            .. "<a class=k href='next.html?a=1&amp;b=2'><i>Next</i> page</a><a href=\"#top\">top</a><a href=/abs>Abs</a></body></html>"
        serve("GET /page/index.html ", "200 OK", "Content-Type: text/html\r\n", page)
        serve("GET /gone ", "404 Not Found", "", "nothing here")
        finish(record)
        local base = "http://127.0.0.1:" .. port
        assert(not record.failed, record.text)
        assert(record.text:find("200\t" .. base .. "/page/index.html", 1, true), record.text)
        assert(record.text:find("中文\n\nA & B\n\n- one\n- two!\n\nx y z\nNext pagetopAbs", 1, true), record.text)
        assert(record.text:find("Next page\t" .. base .. "/page/next.html?a=1&b=2", 1, true), record.text)
        assert(record.text:find("Abs\t" .. base .. "/abs", 1, true) and not record.text:find("#top", 1, true), record.text)
        assert(record.text:find("http://a/b/e/f?g\thttp://h/i\thttp://a/?q", 1, true), record.text)
        assert(record.text:find("404\tnothing here", 1, true) and record.text:find("unknown option files", 1, true), record.text)
        assert(record.text:find("body must be a string, got a number. json.encode(value)", 1, true)
            and record.text:find("headers must be a table, got a string", 1, true), record.text)

        -- The connection breaks twice. The download goes on from the bytes already stored.
        local file = string.rep("0123456789abcdef", 40000)
        local download = [[
            local http = require("http")
            local r, why = http.get("http://127.0.0.1:" .. PORT .. "/big.bin", { file = "sub/big.bin" })
            print(r and r.size or why)]]
        record = worker(port, folder, download)
        head = serve("GET /big.bin ", "200 OK", 'ETag: "v1"\r\n', file:sub(1, 300000), #file)
        assert(not head:find("Range:", 1, true), head)
        local range = 'Content-Range: bytes 300000-' .. #file - 1 .. "/" .. #file .. "\r\n"
        head = serve("GET /big.bin ", "206 Partial Content", range, file:sub(300001, 500000), #file - 300000)
        assert(head:find("Range: bytes=300000-", 1, true) and head:find('If-Range: "v1"', 1, true), head)
        range = 'Content-Range: bytes 500000-' .. #file - 1 .. "/" .. #file .. "\r\n"
        serve("Range: bytes=500000-", "206 Partial Content", range, file:sub(500001))
        finish(record)
        assert(not record.failed and record.text:find(tostring(#file), 1, true), record.text)
        assert(native.fs_read(folder .. "\\sub\\big.bin") == file, "damaged download")
        assert(not native.fs_stat(folder .. "\\sub\\big.bin.part") and not native.fs_stat(folder .. "\\sub\\big.bin.part.txt"))

        -- An error page never replaces the file, and a new version of the file starts from the beginning.
        record = worker(port, folder, download)
        serve("GET /big.bin ", "403 Forbidden", "", "<html>no</html>")
        finish(record)
        assert(record.text:find("HTTP 403", 1, true) and native.fs_read(folder .. "\\sub\\big.bin") == file, record.text)
        assert(native.fs_write(folder .. "\\sub\\big.bin.part", "old bytes"))
        assert(native.fs_write(folder .. "\\sub\\big.bin.part.txt", base .. '/big.bin\n"v0"'))
        record = worker(port, folder, download)
        serve("Range: bytes=9-", "200 OK", 'ETag: "v2"\r\n', "new version")
        finish(record)
        assert(native.fs_read(folder .. "\\sub\\big.bin") == "new version", record.text)

        -- What a script printed before its time limit is part of the result.
        record = worker(port, folder, [[print("step one") require("http").get("http://127.0.0.1:" .. PORT .. "/slow")]], 3)
        assert(driver.request(15000))
        finish(record)
        assert(record.failed and record.text:find("step one", 1, true) and record.text:find("3 s time limit", 1, true), record.text)
    end)
end)

-- A script has to learn in time that a site does not answer, and why. It may ask several sites at once.
--@param none Uses a private listener and a disposable folder.
--@return nil No return value.
--@effect Starts five short worker processes that contact only the loopback listener.
--@error Rejects a repeated request to a silent site, a hidden reason, a lost result at the time limit, answers that are
-- out of order, and a page that was cut without a word.
test("script web requests that fail or run together", function()
    local folder = native.fs_full_path("build") .. "\\web-" .. native.now_ms()
    assert(native.fs_mkdir(folder))
    -- Play the silent, the slow and the working site in turn.
    --@param port integer Loopback port.
    --@return nil No return value.
    --@effect Yields while each worker finishes.
    --@error Raises for an unexpected request or result.
    drive(function(port)
        local start = 'local http, base = require("http"), "http://127.0.0.1:" .. PORT\n'
        local silence = "127.0.0.1 sent nothing for 1 s"
        -- One request for each call: the first reason is printed by the script, the second one is added.
        local record = worker(port, folder, start .. [[
            local t = os.clock()
            print(http.get(base .. "/silent", { timeout = 1 }))
            local r = http.get(base .. "/silent", { timeout = 1 })
            print(r and r.status or "none", os.clock() - t < 5)]])
        local first, second = assert(driver.request(15000)), assert(driver.request(15000))
        finish(record)
        assert(not driver.request(100), "a silent site was asked again")
        driver.respond(first, "")
        driver.respond(second, "")
        local text = record.text
        assert(not record.failed and text:find("nil\t" .. silence, 1, true) and text:find("none\ttrue", 1, true), text)
        assert(text:find("%[http%.get: " .. silence) and select(2, text:gsub("sent nothing", "")) == 2, text)

        -- Shortly before its time limit the script goes on without the answer. A download names what it has kept.
        record = worker(port, folder, start .. [[
            print(http.get(base .. "/file", { file = "part.bin" }))
            print(http.get(base .. "/late"))
            print("reached the end")]], 40, 3)
        first = assert(driver.request(15000))
        driver.respond(first, "HTTP/1.1 200 OK\r\nETag: \"v\"\r\nContent-Length: 5000\r\n\r\n" .. ("x"):rep(2048), true)
        finish(record)
        driver.respond(first, "")
        assert(not record.failed and record.text:find("the time limit of this script ended the download.", 1, true)
            and record.text:find("2.0 KB of 4.9 KB are kept in ", 1, true)
            and record.text:find("ended the request to 127.0.0.1", 1, true) and record.text:find("reached the end", 1, true), record.text)
        assert(not driver.request(100), "a request was sent although no time was left")

        -- All requests are under way before the first answer. A connection that breaks is tried again.
        record = worker(port, folder, start .. [[
            for index, r in ipairs(http.get_all({ base .. "/a", "ftp://127.0.0.1/", base .. "/b", base .. "/c" })) do
                print(index, r.status or r.error, r.body, r.url)
            end
            print(pcall(http.get_all, "http://127.0.0.1/"))
            print(pcall(http.get_all, { "http://127.0.0.1/" }, { file = "x" }))]])
        local peers = {}
        for _ = 1, 3 do
            local peer, head = driver.request(15000)
            peers[assert(head:match("GET /(%a) "), head)] = peer
        end
        driver.respond(peers.c, "HTTP/1.1 404 Not Found\r\nContent-Length: 4\r\n\r\ngone")
        driver.respond(peers.b, "HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\ntwo")
        driver.respond(peers.a, "")
        local peer, head = driver.request(15000)
        assert(peer and head:find("GET /a ", 1, true), head)
        driver.respond(peer, "HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\none")
        finish(record)
        text = record.text
        assert(not record.failed and text:find("1\t200\tone\t", 1, true) and text:find("3\t200\ttwo\t", 1, true)
            and text:find("4\t404\tgone\t", 1, true) and text:find("2\t[^\n]+\tnil\tftp://127.0.0.1/"), text)
        assert(text:find("expects a list of addresses", 1, true) and text:find("use http.get for a file", 1, true), text)

        -- A limit gives the beginning of a page, and the result says once that there was more.
        record = worker(port, folder, start .. [[
            for _, name in ipairs({ "/long", "/longer", "/short" }) do
                local r = http.get(base .. name, { limit = 5 })
                print(r.status, r.body, r.truncated)
            end]])
        for _, body in ipairs({ "abcdefghi", ("abcde"):rep(20000), "short" }) do
            driver.respond(assert(driver.request(15000)), "HTTP/1.1 200 OK\r\nContent-Length: " .. #body .. "\r\n\r\n" .. body)
        end
        finish(record)
        text = record.text
        assert(not record.failed and select(2, text:gsub("200\tabcde\ttrue\n", "")) == 2 and text:find("200\tshort\tnil", 1, true), text)
        assert(select(2, text:gsub("a page went on after the limit of 5", "")) == 1, text)

        -- A site that accepts the connection and then says nothing counts as one that cannot be reached.
        record = worker(port, folder, start .. [[
            local t = os.clock()
            print(http.get("https://127.0.0.1:" .. PORT .. "/", { timeout = 1 }))
            print(os.clock() - t < 3)]])
        finish(record)
        assert(record.text:find("no connection to 127.0.0.1 within 1 s", 1, true) and record.text:find("\ntrue", 1, true), record.text)
    end)
end)
