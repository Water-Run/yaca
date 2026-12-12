#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-12
# File: btw.py
# Description: Checks real modeless side questions against a delayed main reply and two concurrent loopback protocol fixtures.

from __future__ import print_function
import context_files
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time

try:
    from socketserver import ThreadingMixIn
except ImportError:
    from SocketServer import ThreadingMixIn

from agent_transport import HTTPServer, Endpoint, stream
from window import ui, find, text, click, children


# @class Concurrent Allows a main request to stay open while testing side requests.
class Concurrent(ThreadingMixIn, HTTPServer):
    daemon_threads = True


# @class SideEndpoint Returns only fixed, local test payloads and records the submitted messages.
class SideEndpoint(Endpoint):
    # Hold the main stream open, cancel the first question and try a tool on the second.
    #@param self SideEndpoint The local client's request handler.
    #@return None No return value.
    #@effect Records requests and writes streamed replies with bounded waits.
    #@error Propagates malformed requests to the test HTTP server.
    def do_POST(self):
        server = self.server
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])).decode("utf-8"))
        server.requests.append(body)
        wire = json.dumps(body["messages"])
        parts = stream(server.protocol, True, False).split(b"\n\n", 1)
        head = parts[0] + b"\n\n"
        if "tools" in body:
            head = head.replace(b"verified", b"MAIN_PENDING")
            tail = parts[0].replace(b"verified", b"MAIN_FINISHED") + b"\n\n" + parts[1]
            gate = server.main
        elif "SIDE_CANCEL" in wire:
            head = head.replace(b"verified", b"SIDE_STARTED")
            tail = parts[1]
            gate = server.cancelled
        elif "SIDE_TOOL" in wire:
            head, tail, gate = stream(server.protocol, False, False), b"", None
        else:
            head = head.replace(b"verified", b"SIDE_ANSWER")
            tail, gate = parts[1], None
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(head) + len(tail)))
        self.end_headers()
        self.wfile.write(head)
        self.wfile.flush()
        if gate:
            gate.wait(28)
        if gate is not server.cancelled:
            self.wfile.write(tail)


# Wait for text to appear in the independently rendered answer or main transcript.
#@param proc Popen Test process.
#@param owner int Window containing a RichEdit child.
#@param marker unicode Expected text.
#@return unicode Complete text of the matching window.
#@error Raises on timeout or unexpected exit.
def expect(proc, owner, marker):
    deadline = time.time() + 7
    sample = ""
    while time.time() < deadline and proc.poll() is None:
        pages = children(proc, owner, u"YacaWindow")
        for frame in pages or [owner]:
            rich = ui.FindWindowExW(frame, None, u"RICHEDIT50W", None) or ui.FindWindowExW(frame, None, u"RichEdit20W", None)
            if rich:
                sample = text(rich)
                if marker in sample:
                    return sample
        time.sleep(0.04)
    raise AssertionError((marker, sample))


# Verify independent cancellation, no tool execution and no persisted side messages.
#@param proc Popen Private yaca instance.
#@param server Concurrent Running loopback server with two release events.
#@param root str Private portable installation directory.
#@return None No return value.
#@effect Sends two commands from the main editor and questions from the modeless window.
#@error Raises if a side question interrupts the main task or modifies the workspace or session.
def interact(proc, server, root):
    main = find(proc)
    editor = find(proc, main, u"Edit")
    time.sleep(0.35)
    text(editor, u"PRIMARY_USER")
    click(proc, main, u"Send")
    expect(proc, main, u"MAIN_PENDING")
    text(editor, u".ask SIDE_CANCEL")
    click(proc, main, u"Send")
    side = find(proc, title=u"Side question  .ask")
    expect(proc, side, u"SIDE_STARTED")
    assert ui.IsWindowEnabled(main)
    click(proc, side, u"Stop")
    server.cancelled.set()
    side_input = find(proc, side, u"Edit")
    text(side_input, u"SIDE_TOOL")
    click(proc, side, u"Ask")
    expect(proc, side, u"No action was taken")
    assert not os.path.exists(os.path.join(root, "proof.txt"))
    text(side_input, u"SIDE_ONLY")
    click(proc, side, u"Ask")
    expect(proc, side, u"SIDE_ANSWER")
    assert "SIDE_" not in expect(proc, main, u"MAIN_PENDING")
    assert len(server.requests) == 4
    for request in server.requests[1:]:
        assert "tools" not in request
        wire = json.dumps(request["messages"])
        assert "PRIMARY_USER" in wire and "MAIN_PENDING" in wire
        assert "SIDE_STARTED" not in wire and "SIDE_ANSWER" not in wire
    assert ui.PostMessageW(side, 16, 0, None)
    server.main.set()
    expect(proc, main, u"MAIN_FINISHED")
    files = context_files.files(os.path.join(root, "__yaca__"))
    assert len(files) == 1
    with open(files[0], "rb") as source:
        saved = source.read()
    history = context_files.messages(files[0])
    assert len(history) == 2 and "MAIN_FINISHED" in history[-1]["content"]
    assert b"SIDE_" not in saved and b"/btw" not in saved
    assert ui.PostMessageW(main, 16, 0, None)
    deadline = time.time() + 6
    while proc.poll() is None and time.time() < deadline:
        time.sleep(0.05)
    assert proc.poll() == 0, "application did not close normally"


# Run the same independent side-question scenario with one provider.
#@param exe str Product executable to copy.
#@param protocol str Provider name.
#@return None No return value.
#@effect Starts a private server, runs the test application and removes only the generated fixture.
#@error Propagates assertion and setup errors after cleanup.
def check(exe, protocol):
    root = tempfile.mkdtemp(prefix="yaca-btw-")
    server = Concurrent(("127.0.0.1", 0), SideEndpoint)
    server.main, server.cancelled = threading.Event(), threading.Event()
    server.protocol, server.requests = protocol, []
    thread = threading.Thread(target=server.serve_forever, args=(0.05,))
    thread.start()
    proc = None
    try:
        app = os.path.join(root, "yaca.exe")
        shutil.copyfile(exe, app)
        data = os.path.join(root, "__yaca__")
        os.mkdir(data)
        with open(os.path.join(data, "config.ini"), "wb") as out:
            out.write(("[Updates]\r\nAutomatic=0\r\n[Interface]\r\nLanguage=en\r\nTheme=dark\r\n[Model]\r\nProtocol=%s\r\n"
                       "Name=fixture\r\nEndpoint=http://127.0.0.1:%d/test\r\n" %
                       (protocol, server.server_port)).encode("ascii"))
        proc = subprocess.Popen([app, root], cwd=root)
        interact(proc, server, root)
        print(protocol, "concurrent /btw, cancellation, tool rejection and session isolation PASS")
    finally:
        server.main.set()
        server.cancelled.set()
        server.shutdown()
        thread.join()
        server.server_close()
        if proc is not None:
            if proc.poll() is None:
                proc.kill()
            proc.wait()
        # Windows may release the just-exited image a little later than the process handle.
        for attempt in range(10):
            try:
                shutil.rmtree(root)
                break
            except OSError:
                if attempt == 9:
                    raise
                time.sleep(0.1)


if __name__ == "__main__":
    for provider in ("openai", "anthropic"):
        check(sys.argv[1] if len(sys.argv) > 1 else "build/out/yaca.exe", provider)
