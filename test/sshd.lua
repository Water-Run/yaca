--[[
Author: WaterRun
Date: 2026-12-14
File: sshd.lua
Description: Loopback check of the temporary SSH server with the Windows OpenSSH client: a command over exec with the right password and the host key fingerprint, rejection of a wrong password, and a shell with and without a pseudo terminal. The server binds 127.0.0.1 only, so no firewall prompt appears. Run with build\host\lua.exe test\sshd.lua from the repository root.
]]

package.path = "src/?.lua;" .. package.path
local native = require("yaca.native")
local sshd = require("yaca.sshd")
local util = require("yaca.util")

local passed, failed = 0, 0

-- Record and print one named check.
--@param name string Check name.
--@param ok boolean True when the check passed.
--@param detail any Diagnostic printed on failure.
--@return nil No return value.
--@effect Updates the counters and writes to standard output.
local function check(name, ok, detail)
    if ok then
        passed = passed + 1
        print("ok    " .. name)
    else
        failed = failed + 1
        print("FAIL  " .. name .. "\n" .. tostring(detail))
    end
end

-- Locate the Windows OpenSSH client, reaching the 64-bit System32 from this 32-bit host through Sysnative.
--@param none Uses SystemRoot.
--@return string|nil Absolute client path, or nil when the client is not installed.
local function find_client()
    local root = os.getenv("SystemRoot") or "C:\\Windows"
    for _, folder in ipairs({ "Sysnative", "System32" }) do
        local path = root .. "\\" .. folder .. "\\OpenSSH\\ssh.exe"
        if native.fs_stat(path) then return path end
    end
    return nil
end

-- Wait without a sleep primitive by polling the monotonic clock.
--@param ms integer Delay in milliseconds.
--@param done function|nil Returns true to stop waiting early.
--@return nil No return value.
local function wait(ms, done)
    local start = native.now_ms()
    while (native.now_ms() - start) & 0xffffffff < ms do
        if done and done() then return end
        os.execute("ping -n 1 -w 100 127.0.0.1 >NUL")
    end
end

-- Run the client non-interactively with an askpass script and collect its merged output.
--@param client string Path of ssh.exe.
--@param askpass string Path of a .cmd file that prints the password.
--@param options string Additional client options, port, account and remote command.
--@param input string|nil File fed to the client's standard input, NUL when absent.
--@return string Client output including its error stream.
--@return integer|nil Client exit code.
--@return integer Elapsed milliseconds.
--@effect Starts the client process through cmd.exe.
local function run(client, askpass, options, input)
    local command = table.concat({
        'set "SSH_ASKPASS=' .. askpass .. '"', 'set "SSH_ASKPASS_REQUIRE=force"', 'set "DISPLAY=yaca"',
        '"' .. client .. '" -o StrictHostKeyChecking=no -o UserKnownHostsFile=NUL -o GlobalKnownHostsFile=NUL'
            .. ' -o PreferredAuthentications=password -o PubkeyAuthentication=no -o ConnectTimeout=20 '
            .. options .. ' < "' .. (input or "NUL") .. '" 2>&1' }, " & ")
    local start = native.now_ms()
    local pipe = assert(io.popen(command, "r"))
    local output = pipe:read("a")
    local _, _, code = pipe:close()
    return output, code, (native.now_ms() - start) & 0xffffffff
end

local client = find_client()
if not client then
    print("skip  Windows OpenSSH client not installed")
    os.exit(0)
end

local temp = util.join(os.getenv("TEMP") or ".", "yaca-sshd-" .. util.hex(native.random_bytes(6)))
assert(native.fs_mkdir(temp, true))
local settings = { data_dir = temp }
local user, password = "yaca-test", sshd.generate()
local good, bad = util.join(temp, "good.cmd"), util.join(temp, "bad.cmd")
local plain, terminal = util.join(temp, "plain.txt"), util.join(temp, "terminal.txt")
assert(native.fs_write(good, "@echo " .. password .. "\r\n"))
assert(native.fs_write(bad, "@echo wrong" .. password .. "\r\n"))
assert(native.fs_write(plain, "echo yaca-shell-%OS%\r\nexit 7\r\n"))
assert(native.fs_write(terminal, "echo yaca-pty-%OS%\rexit 5\r"))

check("generated password", #password == 12 and not password:find("[^%w]") and not password:find("[01IOl]"), password)
check("no host key before the first start", sshd.fingerprint(settings) == nil)

local port, ok, err
for _ = 1, 5 do
    port = 40000 + (string.unpack("<I2", native.random_bytes(2)) % 20000)
    ok, err = sshd.start(settings, port, user, password, true)
    if ok then break end
end
check("start", ok, err)
local state = sshd.status()
check("status running", state.running and state.port == port and state.sessions == 0, state.last_error)
check("fingerprint format", state.fingerprint:match("^SHA256:[%w+/]+$") and #state.fingerprint == 50, state.fingerprint)
check("host key stored", native.fs_stat(util.join(temp, "sshd_host_key")) ~= nil)
check("fingerprint from file", sshd.fingerprint(settings) == state.fingerprint)
local again = { sshd.start(settings, port, user, password, true) }
check("second start refused", again[1] == nil and again[2] ~= nil, again[2])

local target = " -p " .. port .. " " .. user .. "@127.0.0.1 "
local output, code = run(client, good, "-v -n" .. target .. '"echo yaca-ok & ver"')
check("exec runs the command", output:find("yaca-ok", 1, true) ~= nil and code == 0, output)
check("client saw the host key", output:find(state.fingerprint, 1, true) ~= nil, output)
local version = output:match("(Microsoft Windows %[[^\r\n]*)")
if version then print("      remote: " .. version) end

local elapsed
output, code, elapsed = run(client, bad, "-o LogLevel=ERROR -n" .. target .. '"echo yaca-ok"')
check("wrong password rejected", not output:find("yaca-ok", 1, true) and code ~= 0, output)
check("failed attempts are delayed", elapsed >= 2000, elapsed)

output, code = run(client, good, "-o LogLevel=ERROR -T" .. target, plain)
check("shell without a terminal", output:find("yaca-shell-Windows_NT", 1, true) ~= nil and code == 7, output)

output, code = run(client, good, "-o LogLevel=ERROR -tt" .. target, terminal)
check("shell with a terminal", output:find("yaca-pty-Windows_NT", 1, true) ~= nil and code == 5, output)

-- Wait until the server has closed every session.
--@param none Reads the native status.
--@return boolean True when no connection remains.
wait(5000, function() return sshd.status().connections == 0 end)
state = sshd.status()
check("sessions closed", state.connections == 0 and state.sessions == 0, state.connections)
check("stop", sshd.stop() == true and not sshd.status().running)

for _, name in ipairs({ "good.cmd", "bad.cmd", "plain.txt", "terminal.txt", "sshd_host_key" }) do
    native.fs_remove(util.join(temp, name))
end
native.fs_remove(temp)
print(string.format("sshd: %d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
