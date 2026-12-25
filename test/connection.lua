--[[
Author: WaterRun
Date: 2026-12-25
File: connection.lua
Description: Verify which requests share a connection, when a kept connection is given up, when a lost request may be sent again and which failures are reported as never sent. Uses a private loopback listener only.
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
        assert(not record.reply and record.failure and record.delay == nil, tostring(record.failure))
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
