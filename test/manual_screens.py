# -*- coding: utf-8 -*-
# Author: WaterRun
# Date: 2026-12-12
# File: manual_screens.py
# Description: Capture bilingual manual illustrations from private copies of the Windows executable with a fixed log and an isolated loopback model.

from __future__ import print_function
import ctypes as c
import context_files
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid

from agent_transport import Endpoint, HTTPServer
from window import close_page, click, find, hwnd, idle, send, text, ui

LOG = (b"08:30:00  INFO   Backup started\r\n"
       b"08:30:04  ERROR  Access denied: D:\\Archive\\orders.zip\r\n"
       b"08:30:05  INFO   Backup stopped\r\n")
EXAMPLES = {
    "zh": {
        "workspace": u"更改目录", "connection": u"模型与连接", "test": u"测试连接", "cancel": u"取消",
        "send": u"发送", "approval": u"需要你的确认",
        "deny": u"拒绝", "history": u"打开对话", "appearance": u"外观",
        "save": u"保存", "side": u"随问  .ask", "close": u"关闭",
        "inspect": u"请读 backup.log，查明备份失败的原因。",
        "reply": (u"## 备份因访问被拒绝而中止\n"
                  u"第 2 行显示，08:30:04 访问 \u0060D:\\Archive\\orders.zip\u0060 时被拒绝。"
                  u"一秒后，备份任务停止。\n\n"
                  u"**建议先核对运行账号。** 计划任务使用的账号可能与你登录时使用的账号不同。"
                  u"日志没有说明是目录还是文件拒绝了访问。"),
        "question": u"我能在这个目录里新建文件，为什么备份还是失败了？",
        "answer": (u"你新建文件时用的是当前登录账号。备份可能由另一个账号运行。\n\n"
                   u"即使是同一个账号，能新建文件也不一定能覆盖已有的 orders.zip。"
                   u"先查看计划任务的运行账号，再检查压缩包本身的权限。"),
        "write": u"把诊断结果写入当前目录的 summary.txt。",
        "summary": u"08:30:04  访问 D:\\Archive\\orders.zip 被拒绝。\n请核对备份任务的运行账号和目标文件的权限。",
        "denied": u"未写入 summary.txt。原日志保持不变。",
    },
    "en": {
        "workspace": u"Workspace", "connection": u"Model and connection", "test": u"Test connection", "cancel": u"Cancel",
        "send": u"Send", "approval": u"Approval needed",
        "deny": u"Deny", "history": u"Open conversation", "appearance": u"Appearance",
        "save": u"Save", "side": u"Side question  .ask", "close": u"Close",
        "inspect": u"Read backup.log. Why did the backup fail?",
        "reply": (u"## The backup stopped after an access error\n"
                  u"Line 2 shows that access to \u0060D:\\Archive\\orders.zip\u0060 was denied at 08:30:04. "
                  u"The job stopped one second later.\n\n"
                  u"**Check which account runs the job.** It may differ from your sign-in account. "
                  u"The log does not say whether the folder or the file denied access."),
        "question": u"I can create files in that folder. Why did the backup fail?",
        "answer": (u"You created the file under your own account. The backup may run under a different account.\n\n"
                   u"Even the same account may be able to create files but not replace an existing orders.zip. "
                   u"Check the account on the scheduled task, then the permissions on the archive itself."),
        "write": u"Save the diagnosis as summary.txt in this folder.",
        "summary": u"08:30:04  Access denied to D:\\Archive\\orders.zip.\nCheck the backup account and permissions on the archive.",
        "denied": u"Nothing was written to summary.txt. The original log is unchanged.",
    },
}


# @class ExampleModel Returns a fixed narrative for the screenshot workspace, without using a real service.
class ExampleModel(Endpoint):
    # Reply to a settings test, main task or .ask question over the local interface.
    #@param self ExampleModel Connection to the isolated yaca process.
    #@return None No return value.
    #@effect Reads the request and writes one complete stream with at most one tool request.
    #@error Raises if the transcript departs from the expected sequence.
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])).decode("utf-8"))
        last = body["messages"][-1]
        words = self.server.words
        name, args = None, {}
        if "tools" not in body:
            answer = "OK" if last["content"] == "ping" else words["answer"]
        elif last["role"] == "tool" and last["tool_call_id"] == "read_log":
            assert "Access denied" in last["content"]
            answer = words["reply"]
        elif last["role"] == "tool":
            assert "denied" in last["content"]
            answer = words["denied"]
        elif last["content"] == words["inspect"]:
            name, args = "read", {"path": "backup.log"}
        else:
            assert last["content"] == words["write"]
            name, args = "write", {"path": "summary.txt", "content": words["summary"]}
        if name:
            call = {"index": 0, "id": name + "_log", "type": "function",
                    "function": {"name": name, "arguments": json.dumps(args)}}
            delta = {"tool_calls": [call]}
        else:
            delta = {"content": answer}
        choice = {"delta": delta, "finish_reason": "tool_calls" if name else "stop"}
        payload = ("data: " + json.dumps({"choices": [choice]}) + "\n\ndata: [DONE]\n\n").encode("ascii")
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


# Capture the full window at native resolution using Windows GDI and the system PNG encoder.
#@param handle int HWND of the private program's main window or a dialog.
#@param path str Destination PNG file inside the requested output directory.
#@return None No return value.
#@effect Asks the program to paint its own window into memory, then writes the PNG without overlays.
#@ownership Restores the selected bitmap and releases GDI and GDI+ resources before returning.
#@error Raises on failure to render the window or to encode the image.
def capture(handle, path):
    time.sleep(0.4)
    gdi, plus = c.windll.gdi32, c.windll.gdiplus
    ui.GetWindowRect.argtypes = [hwnd, hwnd]
    ui.PrintWindow.argtypes = [hwnd, hwnd, c.c_uint]
    ui.GetDC.argtypes = [hwnd]
    ui.GetDC.restype = hwnd
    ui.ReleaseDC.argtypes = [hwnd, hwnd]
    for func, types in [(gdi.CreateCompatibleDC, [hwnd]), (gdi.CreateCompatibleBitmap, [hwnd, c.c_int, c.c_int]),
                        (gdi.SelectObject, [hwnd, hwnd])]:
        func.restype, func.argtypes = hwnd, types
    gdi.DeleteObject.argtypes = gdi.DeleteDC.argtypes = [hwnd]
    rect = (c.c_long * 4)()
    if not ui.GetWindowRect(handle, c.byref(rect)):
        raise RuntimeError("window unavailable")
    screen = ui.GetDC(None)
    dc = gdi.CreateCompatibleDC(screen)
    bitmap = gdi.CreateCompatibleBitmap(screen, rect[2] - rect[0], rect[3] - rect[1])
    previous = gdi.SelectObject(dc, bitmap)
    image, token = hwnd(), hwnd()
    startup = (hwnd * 4)(1, 0, 0, 0)
    encoder = c.create_string_buffer(uuid.UUID("557cf406-1a04-11d3-9a73-0000f81ef32e").bytes_le)
    try:
        if not previous or not ui.PrintWindow(handle, dc, 0):
            raise RuntimeError("PrintWindow failed")
        gdi.SelectObject(dc, previous)
        if plus.GdiplusStartup(c.byref(token), c.byref(startup), None):
            raise RuntimeError("GDI+ startup failed")
        if plus.GdipCreateBitmapFromHBITMAP(hwnd(bitmap), None, c.byref(image)):
            raise RuntimeError("could not read the window bitmap")
        if plus.GdipSaveImageToFile(image, c.c_wchar_p(os.path.abspath(path) + u""), encoder, None):
            raise RuntimeError("could not save " + path)
    finally:
        if image.value:
            plus.GdipDisposeImage(image)
        if token.value:
            plus.GdiplusShutdown(token)
        gdi.SelectObject(dc, previous)
        gdi.DeleteObject(bitmap)
        gdi.DeleteDC(dc)
        ui.ReleaseDC(None, screen)


# Open one dialog by its real menu command and wait for its expected caption.
#@param proc Popen Private test executable.
#@param main int Main window.
#@param command int Command id from yaca.ui.window.
#@param title unicode Dialog title in the selected language.
#@return int Owned dialog handle.
#@effect Posts a command to the private application and waits for the controls.
#@error Raises if the dialog fails to open.
def dialog(proc, main, command, title):
    if not ui.PostMessageW(main, 273, command, None):
        raise RuntimeError("menu command failed")
    return find(proc, title=title)


# Check the saved answer and the return to idle before capturing or starting another task.
#@param proc Popen Private application.
#@param main int Main frame handle.
#@param data str Isolated __yaca__ directory.
#@param words dict Interface captions and reference answers.
#@param expected unicode Final text supplied by the local service.
#@return None No return value.
#@error Raises if the application exits or fails to finish the expected turn in time.
def wait_for_answer(proc, main, data, words, expected):
    button = find(proc, main, u"Button", words["workspace"])
    deadline = time.time() + 15
    while time.time() < deadline and proc.poll() is None:
        files = context_files.files(data)
        if len(files) == 1 and ui.IsWindowEnabled(button):
            last = context_files.messages(files[0])[-1]
            if last["role"] == "assistant" and last["content"] == expected:
                return
        time.sleep(0.1)
    raise RuntimeError("the example turn did not reach its final answer")


# Create a small handover note that illustrates native Markdown and diagnostic color roles.
#@param language str User interface language.
#@return unicode Markdown with an illustrative checklist, log excerpts and verification steps.
def example_document(language):
    if language == "zh":
        heading = u"# 备份任务检查\n\n**检查对象**　`orders.zip`　·　*每天 08:30 运行*\n\n"
        table = u"| 时间 | 步骤 | 结果 |\n|:---|:---|:---|\n| 08:30:00 | 启动计划任务 | 成功 |\n| 08:30:04 | 写入压缩包 | 拒绝访问 |\n\n"
        check = u"## 复查清单\n\n- [x] 核对日志时间\n- [ ] 确认任务的运行账号\n- [ ] 检查目标目录与现有文件的权限\n\n"
        note = u"> 先保留原始日志，再决定是否调整权限。\n\n"
    else:
        heading = u"# Backup review\n\n**Archive**   `orders.zip`   ·   *Daily at 08:30*\n\n"
        table = u"| Time | Step | Result |\n|:---|:---|:---|\n| 08:30:00 | Start scheduled task | Success |\n| 08:30:04 | Write archive | Access denied |\n\n"
        check = u"## Checklist\n\n- [x] Check the timestamp\n- [ ] Identify the task account\n- [ ] Check folder and file permissions\n\n"
        note = u"> Keep the original log before changing access rights.\n\n"
    sample = (u"```log\n08:30:00  OK       Task started\n08:30:02  INFO     Opening orders.zip\n"
              u"08:30:03  WARN     Retrying\n08:30:04  ERROR    Access denied\n"
              u"08:30:05  PENDING  Account review\n```\n")
    return heading + table + check + note + sample


# Exercise a single language using a disposable portable data folder and the shared log.
#@param exe str Packaged executable to copy.
#@param workspace str New folder containing the example log only.
#@param destination str New directory receiving PNG files in this language.
#@param language str Interface language key.
#@param server HTTPServer Bound local model fixture.
#@return None No return value.
#@effect Exercises a second connection in a disposable profile, runs local requests and denies the proposed write.
#@error Raises on a missing window, an unexpected tool request or any capture failure.
def illustrate(exe, workspace, destination, language, server):
    words = EXAMPLES[language]
    server.words = words
    home = tempfile.mkdtemp(prefix="yaca-manual-")
    proc, main = None, None
    try:
        app = os.path.join(home, "yaca.exe")
        shutil.copyfile(exe, app)
        os.mkdir(destination)
        data = os.path.join(home, "__yaca__")
        os.mkdir(data)
        with open(os.path.join(data, "config.ini"), "wb") as config:
            config.write(("[Model]\r\nProtocol=openai\r\nName=local-chat\r\n"
                          "Endpoint=http://127.0.0.1:%d/v1/chat/completions\r\n"
                          "[Updates]\r\nAutomatic=0\r\n[Interface]\r\nLanguage=%s\r\nTheme=light\r\nAnimate=0\r\n"
                          "[Agent]\r\nDefaultMode=Std\r\n"
                          "[Permission.User]\r\nRead=allow\r\nWrite=confirm\r\nDelete=deny\r\n"
                          "Shell=deny\r\nOutsideWorkspace=deny\r\n" % (server.server_port, language)).encode("ascii"))
        sample = os.path.join(home, "backup.md")
        with open(sample, "wb") as output:
            output.write(example_document(language).encode("utf-8"))
        proc = subprocess.Popen([app, sample, workspace], cwd=home)
        viewer = find(proc, title=u"Markdown 查看器" if language == "zh" else u"Markdown viewer")
        time.sleep(0.4)
        main = find(proc)
        capture(main, os.path.join(destination, "markdown.png"))
        assert ui.PostMessageW(main, 273, 1006, None)
        time.sleep(0.2)
        idle(main)
        editor = find(proc, main, u"Edit")
        time.sleep(0.4)
        capture(main, os.path.join(destination, "start.png"))
        work = dialog(proc, main, 1003, u"工作目录" if language == "zh" else u"Workspaces")
        choose = find(proc, work, u"Button", u"使用此目录" if language == "zh" else u"Use this folder")
        deadline = time.time() + 6
        while not ui.IsWindowEnabled(choose) and time.time() < deadline:
            time.sleep(0.06)
        assert ui.IsWindowEnabled(choose)
        capture(main, os.path.join(destination, "workspace.png"))
        assert ui.PostMessageW(main, 273, 1006, None)
        time.sleep(0.2)
        options = dialog(proc, main, 1206, u"设置" if language == "zh" else u"Settings")
        # Verify the five visible rules in the order used by the manual's log analysis example.
        assert [send(find(proc, options, u"ComboBox", index=i), 0x147) for i in (0, 1, 3, 4, 5, 6, 7)] == [0, 0, 0, 1, 2, 2, 2]
        instructions = find(proc, options, u"Edit", index=1)
        text(instructions, u"修改前说明原因。" if language == "zh" else u"Explain each change before making it.")
        assert ui.PostMessageW(ui.GetParent(instructions), 273, ui.GetDlgCtrlID(instructions) + (0x300 << 16), instructions)
        capture(main, os.path.join(destination, "settings.png"))
        caption = u"发送优先级" if language == "zh" else u"Send priority"
        click(proc, options, caption)
        priority = find(proc, title=caption)
        capture(main, os.path.join(destination, "priorities.png"))
        close_page(main, priority)
        idle(options)
        close_page(main, options)
        idle(main)
        settings = dialog(proc, main, 1201, words["connection"])
        probe = find(proc, settings, u"Button", words["test"])
        click(proc, settings, words["test"])
        deadline = time.time() + 10
        while not text(probe).endswith(" ms") and time.time() < deadline:
            time.sleep(0.1)
        assert text(probe).endswith(" ms")
        capture(main, os.path.join(destination, "connection.png"))
        close_page(main, settings)
        idle(main)
        # Only the loopback model receives requests. The second row illustrates the selection of a second connection.
        connections = dialog(proc, main, 1209, u"模型连接" if language == "zh" else u"Model connections")
        click(proc, connections, u"新增" if language == "zh" else u"Add")
        second = find(proc, title=words["connection"])
        text(find(proc, second, u"Edit"), u"https://lab.example/v1/chat/completions")
        text(find(proc, second, u"Edit", index=1), u"lab-chat")
        close_page(main, second)
        idle(connections)
        models = find(proc, connections, u"ListBox")
        assert send(models, 0x18B) == 2
        send(models, 0x186, 1)
        assert ui.PostMessageW(ui.GetParent(models), 273, ui.GetDlgCtrlID(models) + 65536, models)
        time.sleep(0.15)
        capture(main, os.path.join(destination, "connections.png"))
        close_page(main, connections)
        idle(main)
        click(proc, main, u"Readonly")
        text(editor, words["inspect"])
        click(proc, main, words["send"])
        wait_for_answer(proc, main, data, words, words["reply"])
        assert ui.PostMessageW(main, 273, 1018, None)
        time.sleep(0.2)
        # Keep two real background documents open to show the tabbed shell and preserve a live chat.
        dialog(proc, main, 1206, u"设置" if language == "zh" else u"Settings")
        assert ui.PostMessageW(main, 273, 1001, None)
        time.sleep(0.3)
        click(proc, main, words["inspect"])
        deadline = time.time() + 5
        while words["inspect"] not in text(main) and time.time() < deadline:
            time.sleep(0.06)
        assert words["inspect"] in text(main)
        assert find(proc, main, u"Edit") == editor
        capture(main, os.path.join(destination, "main.png"))
        storage = dialog(proc, main, 1019, u"备份与日志" if language == "zh" else u"Backup and logs")
        capture(main, os.path.join(destination, "storage.png"))
        close_page(main, storage)
        ssh = dialog(proc, main, 1210, u"SSH 连接" if language == "zh" else u"SSH connection")
        capture(main, os.path.join(destination, "ssh.png"))
        close_page(main, ssh)
        reply = dialog(proc, main, 1106, u"Markdown 查看器" if language == "zh" else u"Markdown viewer")
        click(proc, reply, u"显示原文" if language == "zh" else u"Show source")
        assert ui.PostMessageW(main, 273, 1006, None)
        time.sleep(0.2)
        idle(main)
        text(editor, ".ask " + words["question"])
        click(proc, main, words["send"])
        side = find(proc, title=words["side"])
        find(proc, side, u"Static", u"答复完成" if language == "zh" else u"Answer received")
        capture(side, os.path.join(destination, "question.png"))
        assert ui.PostMessageW(side, 16, 0, None)
        time.sleep(0.15)
        click(proc, main, u"Std")
        text(editor, words["write"])
        click(proc, main, words["send"])
        approval = find(proc, title=words["approval"])
        assert "summary.txt" in text(find(proc, approval, u"Edit"))
        capture(approval, os.path.join(destination, "approval.png"))
        click(proc, approval, words["deny"])
        idle(main)
        wait_for_answer(proc, main, data, words, words["denied"])
        assert not os.path.exists(os.path.join(workspace, "summary.txt"))
        time.sleep(0.4)
        theme = dialog(proc, main, 1205, words["appearance"])
        combo = find(proc, theme, u"ComboBox")
        for index in (0, 2):
            send(combo, 0x14E, index)
            ui.PostMessageW(theme, 273, ui.GetDlgCtrlID(combo) + 65536, combo)
            time.sleep(0.2)
            if index == 0:
                capture(main, os.path.join(destination, "appearance.png"))
        close_page(main, theme)
        idle(main)
        capture(main, os.path.join(destination, "dark.png"))
        history = dialog(proc, main, 1002, words["history"])
        text(find(proc, history, u"Edit"), u"backup")
        rows = find(proc, history, u"ListBox")
        time.sleep(0.2)
        assert send(rows, 0x18B) == 1
        capture(main, os.path.join(destination, "history.png"))
        assert ui.PostMessageW(main, 273, 1006, None)
        time.sleep(0.2)
        idle(main)
        updates = dialog(proc, main, 1303, u"软件更新" if language == "zh" else u"Software updates")
        versions = find(proc, updates, u"ListBox")
        deadline = time.time() + 10
        while send(versions, 0x18B) < 2 and time.time() < deadline:
            time.sleep(0.1)
        capture(main, os.path.join(destination, "updates.png"))
        assert ui.PostMessageW(main, 273, 1006, None)
        time.sleep(0.2)
        idle(main)
        print(language, "sixteen screenshots captured")
    finally:
        if proc is not None:
            if main:
                ui.PostMessageW(main, 16, 0, None)
            deadline = time.time() + 5
            while proc.poll() is None and time.time() < deadline:
                time.sleep(0.05)
            if proc.poll() is None:
                proc.kill()
            proc.wait()
        # Older Windows may retain a short-lived directory handle after WaitForSingleObject.
        for attempt in range(30):
            try:
                shutil.rmtree(home)
                break
            except OSError as exc:
                if getattr(exc, "winerror", None) not in (5, 32, 145) or attempt == 29:
                    raise
                time.sleep(0.1)


# Run in an interactive Windows session, refusing to reuse a workspace or output directory.
#@param exe str Source yaca.exe path.
#@param workspace str Nonexistent directory for backup.log, shown in screenshots.
#@param output str Nonexistent directory for the two sets of PNGs.
#@return None No return value.
#@effect Binds a loopback endpoint, captures both language variants and removes only the example log and its empty folder.
#@error Propagates filesystem, loopback and capture failures after shutting down the fixture.
def run(exe, workspace, output):
    os.mkdir(output)
    server = HTTPServer(("127.0.0.1", 18180), ExampleModel)
    worker = threading.Thread(target=server.serve_forever, args=(0.1,))
    worker.start()
    try:
        os.mkdir(workspace)
        log = os.path.join(workspace, "backup.log")
        try:
            with open(log, "wb") as target:
                target.write(LOG)
            for language in ("zh", "en"):
                illustrate(exe, workspace, os.path.join(output, language), language, server)
        finally:
            if os.path.isfile(log):
                os.remove(log)
            os.rmdir(workspace)
    finally:
        server.shutdown()
        server.server_close()
        worker.join()


if __name__ == "__main__":
    run(os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2]), os.path.abspath(sys.argv[3]))
