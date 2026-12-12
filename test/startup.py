#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-12
# File: startup.py
# Description: Verify recovery prompts, archive contents, portable defaults, reopening a saved workspace and cancelling elevation in a private installation.

from __future__ import print_function
import os
import shutil
import subprocess
import sys
import tempfile
import time

import context_files
from window import ui, click, find, text, idle


# Wait for the test process to close without touching another running copy.
#@param process Popen Private application process.
#@param status int Expected exit code.
#@return None No return value.
#@error Raises when the process fails to close or reports an unexpected status.
def closed(process, status):
    timeout = time.time() + 6
    while process.poll() is None and time.time() < timeout:
        time.sleep(0.05)
    assert process.poll() == status, process.poll()


# Prepare stale synthetic data and exercise declining and accepting recovery on the real GUI.
#@param exe str Path to the packaged application.
#@return None No return value.
#@effect Runs isolated copies, selects only test-owned prompts and removes the disposable data after exit.
#@error Raises on silent file changes, lost data, missing controls or an incomplete reopen.
def main(exe):
    root = tempfile.mkdtemp(prefix="yaca-startup-")
    proc = None
    try:
        app = os.path.join(root, "yaca.exe")
        shutil.copyfile(exe, app)
        data = os.path.join(root, "__yaca__")
        old = os.path.join(data, "sessions")
        os.makedirs(old)
        original = b"; preserve this text\r\n[Interface]\r\nLanguage=en\r\n[Updates]\r\nAutomatic=0\r\n"
        ini = os.path.join(data, "config.ini")
        with open(ini, "wb") as out:
            out.write(original)
        sample = os.path.join(old, "former.dat")
        with open(sample, "wb") as out:
            out.write(b"unrelated file")
        for answer in (7, 6):
            proc = subprocess.Popen([app, root], cwd=root)
            prompt = find(proc, kind=u"#32770")
            assert ui.PostMessageW(prompt, 273, answer, None)
            if answer == 7:
                closed(proc, 1)
                assert sorted(os.listdir(data)) == ["config.ini", "sessions"]
                with open(ini, "rb") as settings:
                    assert settings.read() == original
        main_window = find(proc)
        assert os.path.exists(os.path.join(data, "CONTEXT"))
        archive = os.path.join(data, "Archive")
        copies = os.listdir(archive)
        assert len(copies) == 1
        with open(os.path.join(archive, copies[0], "sessions", "former.dat"), "rb") as source:
            assert source.read() == b"unrelated file"
        with open(ini, "rb") as source:
            settings = source.read()
            assert b"; preserve this text" in settings and b"DefaultMode = Std" in settings
        assert ui.PostMessageW(main_window, 273, 1210, None)
        ssh = find(proc, title=u"SSH connection")
        for index, value in [(0, u"fixture"), (1, u"127.0.0.1"), (3, u"test-user"),
                             (4, u"SHA256:" + u"A" * 43), (6, u"TEST-ONLY-SECRET")]:
            text(find(proc, ssh, u"Edit", index=index), value)
            time.sleep(0.05)
        assert ui.PostMessageW(main_window, 273, 1006, None)
        deadline = time.time() + 6
        while ui.IsWindow(ssh) and time.time() < deadline:
            time.sleep(0.04)
        assert not ui.IsWindow(ssh), "SSH form is still open"
        idle(main_window)
        with open(ini, "rb") as source:
            snapshot = source.read()
        assert b"Alias = fixture" in snapshot and b"TEST-ONLY-SECRET" not in snapshot
        assert ui.PostMessageW(main_window, 16, 0, None)
        closed(proc, 0)
        context_files.fixture(data, root, "Reopen")
        proc = subprocess.Popen([app, "--reopen", root, "Reopen"], cwd=root)
        main_window = find(proc)
        time.sleep(0.3)
        assert u"Reopen" in text(main_window)
        assert ui.PostMessageW(main_window, 273, 1016, None)
        permissions = find(proc, title=u"Windows privileges")
        button = find(proc, permissions, u"Button", u"Restart as administrator")
        if ui.IsWindowEnabled(button):
            click(proc, permissions, u"Restart as administrator")
            question = find(proc, kind=u"#32770", title=u"Restart as administrator")
            assert ui.PostMessageW(question, 273, 7, None)
            idle(main_window)
            assert proc.poll() is None
            print("Elevation cancelled before invoking the shell")
        else:
            assert ui.PostMessageW(main_window, 273, 1006, None)
            print("Elevation disabled for administrator")
        assert ui.PostMessageW(main_window, 16, 0, None)
        closed(proc, 0)
        print("Recovery cancel, archive, defaults, SSH secret exclusion and saved workspace reopen PASS")
    finally:
        if proc is not None and proc.poll() is None:
            proc.kill()
            proc.wait()
        shutil.rmtree(root)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "build/out/yaca.exe")
