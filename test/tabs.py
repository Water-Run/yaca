# -*- coding: utf-8 -*-
# Author: WaterRun
# Date: 2026-12-12
# File: tabs.py
# Description: Drive two independent native conversation tabs against an isolated loopback model, including a background approval, a second draft and tab overflow.

from __future__ import print_function
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time

from agent_transport import Endpoint, stream
from btw import Concurrent, expect
from context_files import files, messages
from window import click, find, idle, text, ui


# @class TabsEndpoint Local fixture that holds the first turn until a second document is active.
class TabsEndpoint(Endpoint):
    # Dispatch a scripted command batch or a distinct final answer to the appropriate chat.
    #@param self TabsEndpoint Local POST handler.
    #@return None No return value.
    #@effect Records the model's visible tools and replies only to the loopback client.
    #@error Raises if either conversation gets another tab's user text or tool outcomes.
    def do_POST(self):
        server = self.server
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])).decode("utf-8"))
        users = [item["content"] for item in body["messages"] if item["role"] == "user"]
        tools = [tool["function"]["name"] for tool in body["tools"]]
        assert len(users) == 1, users
        first = users[0] == "FIRST"
        if first and not server.started.is_set():
            server.started.set()
            server.release.wait(25)
            payload = stream("openai", False, False)
        else:
            assert users[0] in ("FIRST", "SECOND")
            payload = stream("openai", True, False).replace(b"verified", b"FIRST_DONE" if first else b"SECOND_DONE")
        server.history.append((users[0], tools))
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


# Exercise real foreground/background routing, late approvals, draft retention and close behavior.
#@param proc Popen Isolated application process.
#@param server Concurrent Scripted local server.
#@param root str Private workspace for settings and generated contexts.
#@return None No return value.
#@effect Opens multiple pages and denies the only write request.
#@error Raises on stale focus, accidental execution, dropped text or a message appearing in the wrong file.
def exercise(proc, server, root):
    main = find(proc)
    first = find(proc, main, u"Edit")
    text(first, u"FIRST")
    click(proc, main, u"Send")
    assert server.started.wait(8)
    click(proc, main, u"New chat")
    second = find(proc, main, u"Edit")
    assert second != first
    click(proc, main, u"Readonly")
    text(second, u"SECOND")
    click(proc, main, u"Send")
    assert "FIRST" not in expect(proc, main, "SECOND_DONE")
    text(second, u"unsent second draft")
    server.release.set()
    pending = u"Approval needed · FIRST"
    find(proc, main, u"Button", pending)
    assert ui.IsWindowEnabled(main) and text(second) == u"unsent second draft"
    assert u"SECOND" in text(main)
    click(proc, main, pending)
    approval = find(proc, title=u"Approval needed")
    click(proc, approval, u"Deny")
    idle(main)
    assert "SECOND" not in expect(proc, main, "FIRST_DONE")
    assert not os.path.isfile(os.path.join(root, "proof.txt"))
    assert ui.PostMessageW(main, 273, 1204, None)
    permissions = find(proc, title=u"Permissions")
    find(proc, permissions, u"Static", u"Std")
    click(proc, main, u"SECOND")
    click(proc, main, u"Permissions")
    assert find(proc, title=u"Permissions") == permissions
    find(proc, permissions, u"Static", u"Readonly")
    find(proc, permissions, u"Static", u"Blocked", index=3)
    assert ui.PostMessageW(main, 273, 1006, None)
    time.sleep(0.2)
    click(proc, main, u"SECOND")
    assert text(find(proc, main, u"Edit")) == u"unsent second draft"
    assert len(server.history) == 3
    for who, tools in server.history:
        assert ("write" in tools) == (who == "FIRST"), (who, tools)
    saved = files(os.path.join(root, "__yaca__"))
    assert len(saved) == 2
    for path in saved:
        history = messages(path)
        assert history[-1]["content"] == history[0]["content"] + "_DONE", history
    text(second, u"")
    assert ui.MoveWindow(main, 0, 0, 560, 480, 1)
    for index in range(8):
        click(proc, main, u"New chat")
        deadline = time.time() + 4
        expected = u"Start" if index == 0 else u"Start %d" % (index + 1)
        while expected not in text(main) and time.time() < deadline:
            time.sleep(0.05)
        assert expected in text(main)
    assert u"Start 8" in text(main)
    click(proc, main, u"Next tab")
    assert u"FIRST" in text(main)
    click(proc, main, u"Previous tab")
    assert u"Start 8" in text(main)
    for _ in range(8):
        assert ui.PostMessageW(main, 273, 1006, None)
        time.sleep(0.08)
    assert u"SECOND" in text(main)
    assert ui.PostMessageW(main, 16, 0, None)
    deadline = time.time() + 6
    while proc.poll() is None and time.time() < deadline:
        time.sleep(0.04)
    assert proc.poll() == 0


# Run the tab fixture outside any existing installation.
#@param exe str Audited program path.
#@return None No return value.
#@effect Creates two synthetic conversations and removes only its own temporary files on exit.
#@error Propagates setup errors and failed expectations after releasing the server and private process.
def main(exe):
    root = tempfile.mkdtemp(prefix="yaca-tabs-")
    server = Concurrent(("127.0.0.1", 0), TabsEndpoint)
    server.started, server.release, server.history = threading.Event(), threading.Event(), []
    worker = threading.Thread(target=server.serve_forever, args=(0.05,))
    worker.start()
    proc = None
    try:
        app = os.path.join(root, "yaca.exe")
        shutil.copyfile(exe, app)
        data = os.path.join(root, "__yaca__")
        os.mkdir(data)
        with open(os.path.join(data, "config.ini"), "wb") as output:
            output.write(("[Updates]\r\nAutomatic=0\r\n[Interface]\r\nLanguage=en\r\nTheme=dark\r\n"
                          "[Model]\r\nName=fixture\r\nEndpoint=http://127.0.0.1:%d/test\r\n" %
                          server.server_port).encode("ascii"))
        proc = subprocess.Popen([app, root], cwd=root)
        exercise(proc, server, root)
        print("Tabs: independent live tasks, live permission inspector, delayed approval, XML, drafts, overflow and closing PASS")
    finally:
        server.release.set()
        server.shutdown()
        worker.join()
        server.server_close()
        if proc is not None and proc.poll() is None:
            proc.kill()
            proc.wait()
        shutil.rmtree(root)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "build/out/yaca.exe")
