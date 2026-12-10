#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-10
# File: http_transport.py
# Description: Checks the packaged Windows HTTP client against loopback framing and proxy fixtures.

from __future__ import print_function
import os
import subprocess
import sys
import tempfile
import threading

try:
    from socketserver import StreamRequestHandler, TCPServer
except ImportError:  # The Server 2008 test machine has Python 2.7.
    from SocketServer import StreamRequestHandler, TCPServer


# @class Response Sends one predetermined wire response for the GET target supplied by yaca.
class Response(StreamRequestHandler):
    # Serve normal, interrupted, no-body and absolute-form HTTP requests.
    #@param self Response Loopback request handler.
    #@return None No return value.
    #@effect Reads request headers and writes one response before closing the connection.
    def handle(self):
        target = self.rfile.readline().split()[1]
        while self.rfile.readline() not in (b"\r\n", b"\n", b""):
            pass
        chunked = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: Chunked\r\n\r\n"
        responses = {
            b"/chunks": chunked + b"3;ext=yes\r\nabc\r\n3\r\ndef\r\n0\r\nX-Test: end\r\n\r\n",
            b"/cut": chunked + b"3\r\nabc\r\n0\r\n",
            b"/delimiter": chunked + b"3\r\nabcwrong\r\n0\r\n\r\n",
            b"/empty": b"HTTP/1.1 304 Not Modified\r\nContent-Length: 10\r\n\r\n",
            b"http://origin.invalid/probe": b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nproxy",
        }
        self.wfile.write(responses.get(target, b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n"))


# Run the shipping executable and verify the report and process exit code together.
#@param exe str Absolute path to yaca.exe.
#@param directory str Private test directory for the report.
#@param url str Request URL.
#@param expected_code int Expected process status.
#@param expected_text bytes Expected report fragment.
#@param proxy str|None Optional HTTP proxy address.
#@return None No return value.
#@effect Starts a bounded child process and removes its report after inspection.
#@error Raises on a missing report, a timeout, an unexpected exit code or a wrong response.
def check(exe, directory, url, expected_code, expected_text, proxy=None):
    report = os.path.join(directory, "result.txt")
    args = [exe, "--selftest-net", url, report]
    if proxy:
        args.append(proxy)
    process = subprocess.Popen(args, cwd=directory)
    guard = threading.Timer(40, process.kill)
    guard.start()
    try:
        code = process.wait()
        with open(report, "rb") as source:
            contents = source.read()
        if code != expected_code or expected_text not in contents:
            raise AssertionError((url, code, contents))
    finally:
        guard.cancel()
        guard.join()
        if os.path.isfile(report):
            os.remove(report)


# Exercise the packaged client; the optional argument selects the executable under test.
#@param none Reads sys.argv; the default executable is build/out/yaca.exe.
#@return None No return value.
#@effect Starts and closes a loopback server, runs six client processes and removes the test directory.
#@error Propagates network setup, client execution and assertion failures.
def main():
    exe = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "build/out/yaca.exe")
    directory = tempfile.mkdtemp(prefix="yaca-http-")
    try:
        server = TCPServer(("127.0.0.1", 0), Response)
        address = "http://127.0.0.1:%d" % server.server_address[1]
        worker = threading.Thread(target=server.serve_forever)
        worker.start()
        try:
            check(exe, directory, address + "/chunks", 0, b"body_head=abcdef")
            check(exe, directory, address + "/cut", 1, b"inside chunk trailers")
            check(exe, directory, address + "/delimiter", 1, b"missing chunk terminator")
            check(exe, directory, address + "/empty", 0, b"status=304\r\nbody_bytes=0")
            check(exe, directory, "http://origin.invalid/probe", 0, b"body_head=proxy", proxy=address)
        finally:
            server.shutdown()
            server.server_close()
            worker.join()
        check(exe, directory, address + "/closed", 1, b"cannot connect")
        print("HTTP transport: 6 passed")
    finally:
        os.rmdir(directory)


if __name__ == "__main__":
    main()
