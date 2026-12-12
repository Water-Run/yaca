#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-12
# File: agent_transport.py
# Description: Exercises both packaged agent protocols on loopback, including retries, interrupted streams and persisted tool results. Compatible with Python 2.7 on Server 2008.

from __future__ import print_function
import glob
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading

try:
    from http.server import BaseHTTPRequestHandler, HTTPServer
except ImportError:
    from BaseHTTPServer import BaseHTTPRequestHandler, HTTPServer


# Produce deterministic SSE events for a tool batch or a final answer.
#@param protocol str Model protocol selected for this process.
#@param final bool Whether the model has already received both tool results.
#@param cut bool Whether to end the stream before the terminal event.
#@return bytes Encoded events with split JSON tool arguments and fixed call ids.
def stream(protocol, final, cut):
    events = []
    calls = [("write", {"path": "proof.txt", "content": "YACA_OK"}), ("read", {"path": "proof.txt"})]
    if final:
        if protocol == "openai":
            events.append({"choices": [{"delta": {"content": "verified"}}]})
        else:
            events.append({"type": "content_block_delta", "index": 0,
                           "delta": {"type": "text_delta", "text": "verified"}})
    else:
        for index, (name, args) in enumerate(calls):
            identifier = "call_" + name
            encoded = json.dumps(args)
            if protocol == "openai":
                for part in [{"index": index, "id": identifier, "function": {"name": name, "arguments": encoded[:5]}},
                             {"index": index, "function": {"arguments": encoded[5:]}}]:
                    events.append({"choices": [{"delta": {"tool_calls": [part]}}]})
            else:
                events.append({"type": "content_block_start", "index": index,
                               "content_block": {"type": "tool_use", "id": identifier, "name": name, "input": {}}})
                for fragment in (encoded[:5], encoded[5:]):
                    events.append({"type": "content_block_delta", "index": index,
                                   "delta": {"type": "input_json_delta", "partial_json": fragment}})
                events.append({"type": "content_block_stop", "index": index})
    if not cut:
        if protocol == "openai":
            events.append({"choices": [{"delta": {}, "finish_reason": "stop" if final else "tool_calls"}]})
        else:
            events.append({"type": "message_delta", "delta": {"stop_reason": "end_turn" if final else "tool_use"}})
            events.append({"type": "message_stop"})
    return "".join("data: " + json.dumps(event) + "\n\n" for event in events).encode("ascii")


# @class Endpoint Records each request and returns only the two hard-coded scratch-file operations.
class Endpoint(BaseHTTPRequestHandler):
    # Silence the standard HTTP server request log for this test.
    #@param self Endpoint Active loopback handler.
    #@param fmt str Unused logging template.
    #@param ... tuple Unused logging fields.
    #@return None No return value.
    def log_message(self, fmt, *args):
        pass

    # Simulate a transient failure after the tool batch, an authorization failure or a broken stream.
    #@param self Endpoint Active loopback handler.
    #@return None No return value.
    #@effect Retains the decoded request and sends an HTTP response.
    #@error Propagates invalid fixture requests and socket errors to the server.
    def do_POST(self):
        server = self.server
        server.requests.append(json.loads(self.rfile.read(int(self.headers["Content-Length"])).decode("utf-8")))
        attempt = len(server.requests)
        status = 200
        if server.case == "auth":
            status = 401
        elif server.case == "retry" and attempt == 2:
            status = 503
        body = stream(server.protocol, attempt > 1, server.case == "cut") if status == 200 else b'{"error":"test"}'
        self.send_response(status)
        self.send_header("Content-Type", "text/event-stream" if status == 200 else "application/json")
        self.send_header("Content-Length", str(len(body)))
        if status == 503:
            self.send_header("Retry-After", "1")
        self.end_headers()
        self.wfile.write(body)


# Validate the two protocol-specific wire results and the corresponding saved session.
#@param server HTTPServer Fixture with three recorded requests after a successful retry.
#@param directory str Workspace of the self-test process.
#@return None No return value.
#@error Raises on a replayed action, missing result, duplicate user request or mismatched session.
def verify(server, directory):
    assert len(server.requests) == 3 and server.requests[1] == server.requests[2], server.requests
    messages = server.requests[2]["messages"]
    if server.protocol == "openai":
        results = messages[-2:]
        ids = [result["tool_call_id"] for result in results]
    else:
        results = messages[-1]["content"]
        ids = [result["tool_use_id"] for result in results]
    assert ids == ["call_write", "call_read"] and "YACA_OK" in results[1]["content"], results
    with open(os.path.join(directory, "proof.txt"), "rb") as source:
        assert source.read() == b"YACA_OK"
    files = glob.glob(os.path.join(directory, "data", "sessions", "*.json"))
    assert len(files) == 1
    with open(files[0], "rb") as source:
        saved = json.loads(source.read().decode("utf-8"))["messages"]
    assert len(saved) == 5 and saved[-1]["content"] == "verified", saved
    assert [record["tool_call_id"] for record in saved[2:4]] == ids


# Run one bounded child against a private loopback server in a fresh temporary directory.
#@param exe str Absolute path of the packaged executable.
#@param protocol str OpenAI or Anthropic protocol key.
#@param case str Retry, authorization or truncated response scenario.
#@return None No return value.
#@effect Runs yaca, reads its reports, stops the server and removes only the private workspace.
#@error Raises for a timeout, unexpected HTTP requests, incorrect status or unexpected file changes.
def check(exe, protocol, case):
    server = HTTPServer(("127.0.0.1", 0), Endpoint)
    server.requests, server.protocol, server.case = [], protocol, case
    endpoint = "http://127.0.0.1:%d/test" % server.server_port
    directory = tempfile.mkdtemp(prefix="yaca-agent-")
    worker = threading.Thread(target=server.serve_forever, args=(0.05,))
    worker.start()
    try:
        report = os.path.join(directory, "agent.txt")
        child = subprocess.Popen([exe, "--selftest-agent", endpoint, protocol, directory, report], cwd=directory)
        guard = threading.Timer(30, child.kill)
        guard.start()
        try:
            status = child.wait()
        finally:
            guard.cancel()
            guard.join()
        with open(report, "rb") as source:
            text = source.read()
        if case == "retry":
            assert status == 0 and b"approvals=1" in text and b"notice retrying" in text, text
            verify(server, directory)
        else:
            assert status == 1 and len(server.requests) == 1 and b"approvals=0" in text, text
            assert (b"HTTP 401" if case == "auth" else b"before the reply was complete") in text, text
            assert not os.path.exists(os.path.join(directory, "proof.txt"))
        print(protocol, case, "PASS", len(server.requests), "requests")
    finally:
        server.shutdown()
        server.server_close()
        worker.join()
        shutil.rmtree(directory)


if __name__ == "__main__":
    executable = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "build/out/yaca.exe")
    for provider in ("openai", "anthropic"):
        for scenario in ("retry", "auth", "cut"):
            check(executable, provider, scenario)
