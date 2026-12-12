#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-12
# File: ssh_loopback.py
# Description: Private SSH protocol fixture. Only a fixed request is accepted and no command is actually executed.

import base64
import hashlib
import os
import socket
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

import paramiko


#@class Endpoint In-memory SSH test endpoint that recognizes a single synthetic request.
#@field received threading.Event Signals acceptance of the known request.
#@field client paramiko.RSAKey Public half of the disposable client key.
#@field attempts int Count of authentication requests on this connection.
class Endpoint(paramiko.ServerInterface):
    # Prepare the expected public key and request flag.
    #@param self Endpoint Test server instance.
    #@param client paramiko.RSAKey Ephemeral client identity.
    #@return None No return value.
    #@effect Creates per-session tracking state.
    def __init__(self, client):
        self.received = threading.Event()
        self.client = client
        self.attempts = 0

    # Accept only the synthetic password of the fixture.
    #@param self Endpoint Test server instance.
    #@param username str Requested test user.
    #@param password str Disposable fixture password.
    #@return int Paramiko authentication decision.
    #@effect Records the request count for the pin-mismatch check.
    def check_auth_password(self, username, password):
        self.attempts += 1
        valid = username == "fixture" and password == "fixture-only"
        return paramiko.AUTH_SUCCESSFUL if valid else paramiko.AUTH_FAILED

    # Compare the offered key with the one generated for this run.
    #@param self Endpoint Test server instance.
    #@param username str Requested test user.
    #@param key paramiko.PKey Presented public key.
    #@return int Paramiko authentication decision.
    #@effect Records a key attempt.
    def check_auth_publickey(self, username, key):
        self.attempts += 1
        valid = username == "fixture" and key.asbytes() == self.client.asbytes()
        return paramiko.AUTH_SUCCESSFUL if valid else paramiko.AUTH_FAILED

    # Restrict the server to a single session channel.
    #@param self Endpoint Test server instance.
    #@param kind str Channel kind.
    #@param chanid int Numeric channel identifier.
    #@return int Paramiko channel decision.
    def check_channel_request(self, kind, chanid):
        return paramiko.OPEN_SUCCEEDED if kind == "session" else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

    # Acknowledge a literal test message without running a program.
    #@param self Endpoint Test server instance.
    #@param channel paramiko.Channel Local test channel.
    #@param command bytes Fixed fixture message.
    #@return bool True for the one permitted message.
    #@effect Wakes the test responder.
    def check_channel_exec_request(self, channel, command):
        if command != b"fixture-message":
            return False
        self.received.set()
        return True


# Exchange up to three loopback sessions with the test-only client.
#@param sock socket.socket Bound localhost listener.
#@param host paramiko.RSAKey Ephemeral server key.
#@param client paramiko.RSAKey Ephemeral client key.
#@param sessions list Session records checked after the subprocess exits.
#@return None No return value.
#@effect Serves only the canned response, then closes the corresponding connection.
#@error Raises for an unexpected command or a transport error on the positive path.
def serve(sock, host, client, sessions):
    for i in range(3):
        try:
            conn, _ = sock.accept()
        except OSError:
            return
        endpoint = Endpoint(client)
        sessions.append(endpoint)
        transport = paramiko.Transport(conn)
        transport.add_server_key(host)
        try:
            transport.start_server(server=endpoint)
            channel = transport.accept(8)
            if i > 0:
                assert channel and endpoint.received.wait(5)
                channel.sendall(b"fixture response")
                channel.send_exit_status(0)
                channel.shutdown_write()
                channel.close()
                # Allow the peer to read the status and complete the SSH channel close handshake.
                transport.join(3)
        except (EOFError, OSError, paramiko.SSHException):
            if i > 0 and not endpoint.received.is_set():
                raise
        finally:
            transport.close()


# Verify host pinning and both authentication paths with fresh keys in a temporary folder.
#@param lua str Path to the private 32-bit host.
#@return None No return value.
#@effect Binds a loopback-only socket and removes the temporary test key on completion.
#@error Propagates command failure or a protocol mismatch.
def main(lua):
    host = paramiko.RSAKey.generate(2048)
    client = paramiko.RSAKey.generate(2048)
    pin = "SHA256:" + base64.b64encode(hashlib.sha256(host.asbytes()).digest()).decode("ascii").rstrip("=")
    sessions = []
    with tempfile.TemporaryDirectory() as folder, socket.socket() as sock:
        key = str(Path(folder) / "client.pem")
        client.write_private_key_file(key)
        sock.bind(("127.0.0.1", 0))
        sock.listen(1)
        sock.settimeout(15)
        server = threading.Thread(target=serve, args=(sock, host, client, sessions), daemon=True)
        server.start()
        subprocess.run([os.path.abspath(lua), "test/ssh.lua", str(sock.getsockname()[1]), pin, key],
                       check=True, timeout=45)
        server.join(4)
        assert len(sessions) == 3 and sessions[0].attempts == 0
        assert all(session.received.is_set() for session in sessions[1:])


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "build/host/lua.exe")
