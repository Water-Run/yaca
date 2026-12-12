#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-12
# File: window.py
# Description: Exercises the real Windows controls of a private copy of yaca without a model or user settings. Runs on Python 2.7 and 3.

from __future__ import print_function
import ctypes as c
import context_files
import os
import shutil
import subprocess
import sys
import tempfile
import time

ui = c.windll.user32
if hasattr(ui, "SetProcessDPIAware"):
    ui.SetProcessDPIAware()
hwnd = c.c_void_p
ui.FindWindowExW.argtypes = [hwnd, hwnd, c.c_wchar_p, c.c_wchar_p]
ui.FindWindowExW.restype = hwnd
ui.GetWindowThreadProcessId.argtypes = [hwnd, c.POINTER(c.c_ulong)]
ui.SendMessageTimeoutW.argtypes = [hwnd, c.c_uint, c.c_size_t, hwnd, c.c_uint, c.c_uint, c.POINTER(c.c_size_t)]
ui.PostMessageW.argtypes = [hwnd, c.c_uint, c.c_size_t, hwnd]
ui.GetWindowLongW.argtypes = [hwnd, c.c_int]
ui.IsWindowEnabled.argtypes = [hwnd]
ui.MoveWindow.argtypes = [hwnd, c.c_int, c.c_int, c.c_int, c.c_int, c.c_int]
ui.GetDlgCtrlID.argtypes = [hwnd]


# Wait for a window owned by the test process or a specific child of one of its windows.
#@param proc Popen Private test program.
#@param parent int|None Parent handle, or None for a top-level window.
#@param kind unicode Win32 window class.
#@param title unicode|None Optional exact caption.
#@param index int Zero-based match among sibling controls.
#@return int Handle of the requested application window or child.
#@error Raises if the window is not available within the timeout.
def find(proc, parent=None, kind=u"YacaWindow", title=None, index=0):
    deadline = time.time() + 6
    while time.time() < deadline and proc.poll() is None:
        previous, count = None, 0
        while True:
            handle = ui.FindWindowExW(parent, previous, kind, title)
            if not handle:
                break
            pid = c.c_ulong()
            ui.GetWindowThreadProcessId(handle, c.byref(pid))
            if pid.value == proc.pid:
                if count == index:
                    return handle
                count += 1
            previous = handle
        time.sleep(0.04)
    raise AssertionError(("missing window", kind, title, index))


# Exchange a synchronous Win32 control message with a two-second upper bound.
#@param handle int Control owned by the private test process.
#@param message int Window message number.
#@param value int Integer first parameter.
#@param data c_void_p|None Optional pointer to a test-owned text buffer.
#@return int Unsigned message result.
#@effect May replace text or query the receiver's state.
#@error Raises on timeout or a destroyed control.
def send(handle, message, value=0, data=None):
    result = c.c_size_t()
    if not ui.SendMessageTimeoutW(handle, message, value, data, 2, 2000, c.byref(result)):
        raise RuntimeError("unresponsive control")
    return result.value


# Read or replace the complete text of a private edit control.
#@param handle int Native edit control.
#@param value unicode|None Replacement text, or None to read.
#@return unicode Text read or written.
#@effect Updates the edit control when value is supplied.
#@error Propagates control communication failures.
def text(handle, value=None):
    buf = c.create_unicode_buffer(4096 if value is None else value)
    send(handle, 13 if value is None else 12, len(buf), c.cast(buf, hwnd))
    return buf.value


# Post a button click without touching the system pointer or keyboard focus of other applications.
#@param proc Popen Test process.
#@param owner int Parent window.
#@param label unicode Button caption.
#@return None No return value.
#@effect Sends BM_CLICK to an enabled button and lets the event queue run.
#@error Raises for a missing, hidden or disabled action.
def click(proc, owner, label):
    button = find(proc, owner, u"Button", label)
    # The SSH desktop on Server 2008 is invisible even for correctly shown children.
    deadline = time.time() + 3
    while not (ui.GetWindowLongW(button, -16) & 0x10000000 and ui.IsWindowEnabled(button)):
        if time.time() >= deadline or proc.poll() is not None:
            raise AssertionError(("button did not become ready", label))
        time.sleep(0.03)
    assert ui.PostMessageW(button, 245, 0, None)
    time.sleep(0.15)


# Wait for the parent to regain control after a modal interaction.
#@param main int Private main window.
#@return None No return value.
#@error Raises when a modal dialog remains open.
def idle(main):
    deadline = time.time() + 5
    while not ui.IsWindowEnabled(main) and time.time() < deadline:
        time.sleep(0.04)
    assert ui.IsWindowEnabled(main), "owner still disabled"


# Change the schedule and palette while the main window contains a live draft.
#@param proc Popen Private program.
#@param main int Main frame of the fixture.
#@param data str Temporary configuration folder.
#@return None No return value.
#@effect Tests a validation error, saves a cross-midnight interval and selects both manual modes.
#@error Raises when a rejected time closes the window, saving fails or fields do not reflect the mode.
def appearance(proc, main, data):
    for index, name in enumerate(("time", "light", "dark")):
        assert ui.PostMessageW(main, 273, 1205, None)
        dialog = find(proc, title=u"Appearance")
        combo = find(proc, dialog, u"ComboBox")
        start = find(proc, dialog, u"Edit")
        end = find(proc, dialog, u"Edit", index=1)
        assert send(combo, 0x147) == max(0, index - 1)
        if index == 0:
            assert text(start) == "07:15" and text(end) == "18:45"
            text(start, u"22:00")
            text(end, u"22:00")
            click(proc, dialog, u"Save")
            assert not ui.IsWindowEnabled(main)
            text(end, u"06:30")
            click(proc, dialog, u"Animate the yaca icon")
        else:
            assert text(start) == "22:00" and text(end) == "06:30"
            send(combo, 0x14E, index)
            assert ui.PostMessageW(dialog, 273, ui.GetDlgCtrlID(combo) + 65536, combo)
            time.sleep(0.15)
            assert not ui.IsWindowEnabled(start) and not ui.IsWindowEnabled(end)
        click(proc, dialog, u"Save")
        idle(main)
        with open(os.path.join(data, "config.ini"), "rb") as saved:
            config = saved.read().replace(b" ", b"")
        assert (b"Theme=" + name.encode("ascii")) in config and b"Animate=0" in config


# Check first-run editing, form validation, recent history, filtering and deletion of the active file.
#@param proc Popen Isolated application process.
#@param data str Private portable data directory.
#@return None No return value.
#@effect Edits simulated settings, changes views, deletes only the selected fixture and closes yaca.
#@error Raises on an unexpected control state, a timeout or incorrect persistence.
def exercise(proc, data):
    main = find(proc)
    editor = find(proc, main, u"Edit")
    time.sleep(0.4)
    assert ui.IsWindowEnabled(main), "first run opened a blocking dialog"
    click(proc, main, u"Explore this workspace")
    draft = text(editor)
    assert u"Inspect this workspace" in draft
    click(proc, main, u"Send")
    dialog = find(proc, title=u"Model and connection")
    fields = [find(proc, dialog, u"Edit", index=i) for i in range(7)]
    text(fields[0], u"http://127.0.0.1:1/v1/chat/completions")
    text(fields[1], u"fixture")
    text(fields[2], u"temporary")
    assert send(fields[2], 0xD2) != 0
    click(proc, dialog, u"Show")
    assert send(fields[2], 0xD2) == 0
    text(fields[3], u"1024")
    click(proc, dialog, u"Save")
    assert not ui.IsWindowEnabled(main), "accepted a context below 4096"
    text(fields[3], u"8192")
    text(fields[2], u"")
    click(proc, dialog, u"Save")
    idle(main)
    assert text(editor) == draft
    appearance(proc, main, data)
    assert text(editor) == draft
    find(proc, main, u"Button", u"About")
    click(proc, main, u"Settings")
    options = find(proc, title=u"Settings")
    click(proc, options, u"Send priority")
    priority = find(proc, title=u"Send priority")
    rows = find(proc, priority, u"ListBox")
    row_height = send(rows, 0x1A1)
    assert send(rows, 0x18B) == 3 and 30 <= row_height <= 200
    for message, y, held in [(513, 1, 1), (512, 3, 1), (514, 5, 0)]:
        assert ui.PostMessageW(rows, message, held, (row_height * y // 2) * 65536 + 30)
        time.sleep(0.12)
    assert send(rows, 0x188) == 2
    click(proc, priority, u"Swap Enter and Shift+Enter")
    click(proc, priority, u"Save")
    idle(options)
    click(proc, options, u"Mode order")
    order = find(proc, title=u"Mode order")
    click(proc, order, u"Move down")
    click(proc, order, u"Save")
    idle(options)
    default = find(proc, options, u"ComboBox")
    send(default, 0x14E, 1)
    click(proc, options, u"Save")
    idle(main)
    assert ui.PostMessageW(main, 273, 1209, None)
    connections = find(proc, title=u"Model connections")
    click(proc, connections, u"Add")
    second = find(proc, title=u"Model and connection")
    click(proc, second, u"Show")
    assert not text(find(proc, second, u"Edit", index=2))
    text(find(proc, second, u"Edit"), u"http://127.0.0.1:2/v1/chat/completions")
    text(find(proc, second, u"Edit", index=1), u"second model")
    click(proc, second, u"Save")
    idle(connections)
    click(proc, connections, u"Move up")
    click(proc, connections, u"Save")
    idle(main)
    find(proc, main, u"Button", u"second model")
    find(proc, main, u"Button", u"STD")
    find(proc, main, u"Button", u"User")
    click(proc, main, u"Yolo")
    prompt = find(proc, kind=u"#32770", title=u"Yolo")
    assert ui.PostMessageW(prompt, 273, 7, None)
    time.sleep(0.2)
    click(proc, main, u"Readonly")
    assert ui.PostMessageW(main, 273, 1204, None)
    scope = find(proc, title=u"Permissions")
    find(proc, scope, u"Static", u"Blocked", index=2)
    find(proc, scope, u"Static", u"Blocked", index=3)
    find(proc, scope, u"Button", u"Restart as administrator")
    click(proc, scope, u"Close")
    idle(main)
    assert ui.PostMessageW(main, 273, 1303, None)
    updates = find(proc, title=u"Software updates")
    auto = u"Check automatically on the first launch each day"
    assert send(find(proc, updates, u"Button", auto), 240) == 0
    click(proc, updates, auto)
    click(proc, updates, auto)
    click(proc, updates, u"Close")
    idle(main)
    assert ui.PostMessageW(main, 273, 1002, None)
    history = find(proc, title=u"Open conversation")
    query = find(proc, history, u"Edit")
    rows = find(proc, history, u"ListBox")
    for needle, count in [(u"absent", 0), (u"beta", 1)]:
        text(query, needle)
        time.sleep(0.15)
        assert send(rows, 0x18B) == count
    click(proc, history, u"Open")
    idle(main)
    assert u"Beta" in text(main) and not text(editor)
    text(editor, u"Beta draft")
    assert ui.PostMessageW(main, 273, 1001, None)
    time.sleep(0.2)
    assert text(editor) == draft
    click(proc, main, u"All chats")
    history = find(proc, title=u"Open conversation")
    text(find(proc, history, u"Edit"), u"beta")
    time.sleep(0.15)
    click(proc, history, u"Open")
    idle(main)
    assert text(editor) == u"Beta draft"
    click(proc, main, u"All chats")
    history = find(proc, title=u"Open conversation")
    text(find(proc, history, u"Edit"), u"beta")
    time.sleep(0.15)
    click(proc, history, u"Delete")
    confirm = find(proc, kind=u"#32770", title=u"Delete")
    # The message box orders its icon and label differently across Windows versions.
    label = ui.FindWindowExW(confirm, None, u"Static", None)
    while label and u"Beta" not in text(label):
        label = ui.FindWindowExW(confirm, label, u"Static", None)
    assert label, "confirmation does not identify the selected session"
    assert ui.PostMessageW(confirm, 273, 6, None)
    time.sleep(0.3)
    click(proc, history, u"Cancel")
    idle(main)
    assert ui.MoveWindow(main, 10, 10, 560, 490, 1)
    time.sleep(0.25)
    assert not ui.GetWindowLongW(find(proc, main, u"Button", u"All chats"), -16) & 0x10000000
    assert ui.GetWindowLongW(editor, -16) & 0x10000000
    assert ui.PostMessageW(main, 273, 1302, None)
    guide = find(proc, title=u"Quick guide")
    click(proc, guide, u"Close")
    idle(main)
    assert ui.PostMessageW(main, 16, 0, None)
    deadline = time.time() + 5
    while proc.poll() is None and time.time() < deadline:
        time.sleep(0.05)
    assert proc.poll() == 0, "unexpected exit"
    assert [os.path.basename(path) for path in context_files.files(data)] == ["Alpha.xml"]
    with open(os.path.join(data, "config.ini"), "rb") as source:
        settings = source.read()
    assert b"Priority = insert,queue,guide" in settings and b"ReverseEnter = 1" in settings
    assert b"ModeOrder = readonly,standard,yolo,user" in settings
    assert b"DefaultMode = Readonly" in settings and b"8192" in settings and b"temporary" not in settings


# Prepare a throwaway portable installation with a fresh configuration and two known conversations.
#@param exe str Path of the packaged executable.
#@return None No return value.
#@effect Creates and removes a temporary directory and runs a private copy of yaca.
#@error Propagates setup and verification failures after stopping the private process.
def main(exe):
    root = tempfile.mkdtemp(prefix="yaca-window-")
    proc = None
    try:
        app = os.path.join(root, "yaca.exe")
        shutil.copyfile(exe, app)
        data = os.path.join(root, "__yaca__")
        os.makedirs(data)
        with open(os.path.join(data, "config.ini"), "wb") as output:
            output.write(b"[Updates]\r\nAutomatic=0\r\n[Interface]\r\nLanguage=en\r\n")
        for title in ("Alpha", "Beta"):
            context_files.fixture(data, root, title)
        proc = subprocess.Popen([app, root], cwd=root)
        exercise(proc, data)
        print("Window: input drag, modes, connection priority, settings, permissions, updates, history and layout PASS")
    finally:
        if proc is not None and proc.poll() is None:
            proc.kill()
            proc.wait()
        shutil.rmtree(root)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "build/out/yaca.exe")
