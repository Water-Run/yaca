--[[
Author: WaterRun
Date: 2026-12-23
File: checkpoints.lua
Description: Exercise cooperative XML encoding, worker commits, stale revisions, inserts and cancellation on the real scheduler.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local sched = require("yaca.sched")
local loop = require("yaca.agent.loop")
local model = require("yaca.model")
local sessions = require("yaca.sessions")
local f = require("test.fixture")

-- Consume an unused notification from the actual loop.
--@param ... any Snapshot data ignored by the headless UI.
--@return nil No return value.
local function ignore(...)
end

-- Keep a short UI timer running while a full history is committed.
--@param root string Disposable workspace owned by the fixture.
--@param data string Private data folder containing synthetic XML only.
--@return nil No return value.
--@effect Writes and reopens multiple generations, substitutes model decisions and drives a live timer.
--@error Fails on a lost callback, overwritten newer generation, unexpected request or unpaired result.
local function exercise(root, data)
    local session = sessions.new(root)
    session.title = "Worker sample"
    local row = string.rep("Long tool result & ordinary text. ", 800)
    for i = 1, 400 do
        session.messages[i] = { role = i % 2 == 1 and "user" or "assistant", content = row .. i }
    end
    session.facts = session.messages
    session.messages = { { role = "user", summary = true, content = "sample" },
        { role = "assistant", content = "ok" }, session.facts[399], session.facts[400] }
    assert(sessions.save(data, session))
    local stale = assert(sessions.load(data, session.id))
    local yields = 0
    -- Force suspension with a live Expat stack while reading the large synthetic conversation.
    --@param none Captures the yield counter.
    --@return nil No value.
    --@effect Dispatches pending native messages on the first three block boundaries.
    local function pause()
        if yields < 3 then yields = yields + 1 sched.tick() end
    end
    local resumed = assert(sessions.load(data, session.id, pause))
    assert(yields == 3 and resumed.revision == stale.revision and #resumed.facts == 400)
    resumed = nil
    -- Cancel with an open element so the reader must release the file and parser before a new save.
    --@param none Uses the current scheduled coroutine.
    --@return nil Never returns normally.
    --@effect Suspends at a block boundary.
    --@error Simulates an abandoned document selection.
    local function abandon()
        sched.tick()
        error("cancelled", 0)
    end
    local cancelled, why = sessions.load(data, session.id, abandon)
    assert(not cancelled and why == "cancelled")
    local tick, pulses, longest, cancel = native.now_ms(), 0, 0
    local previous = tick
    -- Observe real message-loop opportunities without forcing a synchronous paint.
    --@param none Uses the local measurement counters.
    --@return nil No return value.
    --@effect Records elapsed time and rearms the single timer.
    local function pulse()
        local now = native.now_ms()
        longest = math.max(longest, (now - previous) & 0xffffffff)
        previous, pulses = now, pulses + 1
        cancel = sched.after(10, pulse)
    end
    pulse()
    assert(sessions.save(data, session, nil, true))
    cancel()
    longest = math.max(longest, (native.now_ms() - previous) & 0xffffffff)
    print("checkpoint ms", (native.now_ms() - tick) & 0xffffffff, "timer samples", pulses - 1, "max gap ms", longest)
    assert(pulses > 1 and session.generation == 2)
    local ok, err = sessions.save(data, stale, nil, true)
    assert(not ok and err:find("changed") and stale.generation == 1)
    local verified = assert(sessions.load(data, session.id))
    assert(verified.generation == 2 and verified.revision == session.revision and #verified.facts == 400)
    local calls, errors = 0, {}
    -- Accept only the inserted message, which must precede the next network decision.
    --@param settings table Model settings derived from the fixture.
    --@param system string Generated system prompt.
    --@param messages table Live model view.
    --@param definitions table Advertised tools.
    --@param hooks table Scheduler callbacks for the active request.
    --@return table Final synthetic assistant response.
    --@effect Counts decisions without opening a socket.
    --@error Rejects a request made before saving the inserted message.
    model.complete = function(settings, system, messages, definitions, hooks)
        calls = calls + 1
        assert(messages[#messages].delivery == "insert")
        return { text = "finished", tool_calls = {} }
    end
    -- Wake the outer test after the last XML lock has been released.
    --@param busy boolean Whether the inner turn is running.
    --@return nil No return value.
    --@effect Resumes the outer waiting coroutine only on completion.
    local function busy(busy)
        if not busy then sched.wake("turn-finished") end
    end
    -- Preserve internal errors for the assertions following the scheduled turn.
    --@param text string Reported agent error.
    --@return nil No return value.
    --@effect Appends to the local error list.
    local function failed(text) errors[#errors + 1] = text end
    local agent = loop.new({ data_dir = data, permission = "readonly", context_window = 128000,
        max_steps = 8, timeout = 10, proxy = "", protocol = "openai" }, session,
        { yield_batch = true, on_busy = busy, on_notice = ignore, on_assistant_end = ignore, on_error = failed })
    assert(loop.submit(agent, "original") and agent.saving)
    assert(loop.steer(agent, "replacement", "insert"))
    sched.wait("turn-finished")
    assert(calls == 1 and #errors == 0, errors[1])
    assert(loop.submit(agent, "cancel before request") and agent.saving)
    loop.cancel(agent)
    sched.wait("turn-finished")
    local saved = assert(sessions.load(data, session.id))
    assert(calls == 1 and #errors == 0 and saved.state == "stopped" and #saved.facts == 404, errors[1])
    assert(saved.facts[402].delivery == "insert" and saved.facts[403].content == "finished")
end

-- Run the complete storage scenario inside the native event loop.
--@param none Uses the private test entry point.
--@return nil No return value.
--@effect Removes the disposable fixture before exiting the message loop.
--@error Propagates failures to the coroutine error handler.
local function run()
    f.case("Checkpoint conflict, insertion and stop", exercise)
    native.ui_quit(0)
end

-- Report a failed coroutine and end the test with a nonzero result.
--@param message string Scheduler traceback.
--@return nil No return value.
--@effect Writes a diagnostic and requests termination.
local function abort(message)
    io.stderr:write(message, "\n")
    native.ui_quit(1)
end

native.ui_init()
native.events_set_handler(sched.dispatch)
sched.spawn(run, abort)
os.exit(native.ui_run())
