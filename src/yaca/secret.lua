--[[
Author: WaterRun
Date: 2026-12-12
File: secret.lua
Description: Versioned connection key envelopes. Only plaintext profiles populate ApiKey. Decrypted credentials live in a process-local cache tied to the protected blob and service authority.
]]

local native = require("yaca.native")
local util = require("yaca.util")
local http = require("yaca.http")
local sched = require("yaca.sched")
local M = {}
local active = {}
local windows_usable

-- Return the storage mode of a connection without attempting decryption.
--@param row table Saved profile.
--@return string plain, windows, password or invalid.
function M.mode(row)
    local data = row.protected_key or ""
    if data == "" then return "plain" end
    if data:match("^win1:%x+$") then return "windows" end
    if data:match("^pw[12]:%x+$") then return "password" end
    return "invalid"
end

-- Derive additional authenticated data from the service origin and format, independent of row ordering.
--@param row table Current endpoint and optional nonsecret hint.
--@param method string Protection method.
--@return string|nil Binary digest or nil if the endpoint cannot be resolved.
local function binding(row, method)
    local url = http.parse_url(row.endpoint)
    if not url then return nil end
    return native.sha256(table.concat({ "yaca-key-v1", method, url.scheme, url.host:lower(), url.port,
        method == "password" and (row.key_hint or "") or "" }, "\0"))
end

-- Decode two hexadecimal digits from a protected blob.
--@param digits string Hexadecimal byte.
--@return string One binary byte.
local function byte(digits) return string.char(tonumber(digits, 16)) end

-- Extract a bounded binary blob without treating malformed or unknown versions as a plaintext fallback.
--@param row table Persisted record.
--@return string|nil Original encrypted bytes.
local function payload(row)
    local text = (row.protected_key or ""):match("^%w+:(%x+)$")
    if not text or #text > 65536 or #text % 2 ~= 0 then return nil end
    return (text:gsub("%x%x", byte))
end

-- Compute a private lookup id. Reusing ciphertext with a different host never hits the cache.
--@param row table Connection record.
--@return string Binary lookup key.
local function identity(row)
    return native.sha256((binding(row, M.mode(row)) or "") .. (row.protected_key or ""))
end

-- Return an authorized key for the current process, without performing I/O.
--@param row table Requested profile.
--@return string|nil API key, empty for an anonymous service, nil when locked.
function M.peek(row)
    if M.mode(row) == "plain" then return row.api_key or "" end
    return active[identity(row)]
end

-- Remove a decrypted credential after its owner is replaced or deleted.
--@param row table Profile to forget.
--@return nil No return value.
--@effect Releases the process-local reference.
function M.forget(row)
    if row.protected_key and row.protected_key ~= "" then active[identity(row)] = nil end
end

-- Tell whether a password-protected key is still locked in this run.
--@param row table Saved profile.
--@return boolean True for a password record whose key has not been unlocked yet.
function M.locked(row)
    return M.mode(row) == "password" and active[identity(row)] == nil
end

-- Check the current logon session with a nonsecret round trip, since a service token may lack a usable profile.
--@param none No arguments.
--@return boolean True only when the current user can both seal and open a test value.
--@effect Performs at most one trial per process. No real key is used.
function M.windows_available()
    if windows_usable == nil then
        local test = "yaca local key storage"
        local digest = native.sha256(test)
        local encrypted = native.secret_windows() and native.secret_windows(test, digest, false)
        windows_usable = not not (encrypted and native.secret_windows(encrypted, digest, true) == test)
    end
    return windows_usable
end

-- Protect an API key with the current Windows account or unlock its verified value.
--@param row table Candidate or loaded record.
--@param key string|nil Plaintext for protection, nil for unlocking.
--@return boolean True if the operation succeeded.
--@effect On successful protection replaces ApiKey in the candidate; on success caches the credential in RAM.
function M.windows(row, key)
    local digest = binding(row, "windows")
    local input = key or payload(row)
    if not digest or not input or input == "" or (not key and M.mode(row) ~= "windows") then return false end
    local value = native.secret_windows(input, digest, not key)
    if not value then return false end
    if key then row.api_key, row.protected_key, row.key_hint = "", "win1:" .. util.hex(value), "" end
    active[identity(row)] = key or value
    return true
end

-- Encrypt or open one portable record using the asynchronous PBKDF2 and authenticated cipher worker.
--@param row table Private candidate for encryption or immutable profile for unlocking.
--@param password string User-entered UTF-8 password.
--@param key string|nil API key for encryption or nil to open an existing blob.
--@param done function Receives success, and on failure the reason when the record tells it: "password" for a
-- wrong password, "damaged" for a correct password with altered or foreign key data. Never the key itself.
--@return function|nil Cancellation callback or nil on immediate validation failure.
--@effect Publishes a new envelope only on success. Passwords are never assigned to profile fields.
function M.password(row, password, key, done)
    local count = utf8.len(password or "")
    if not count or count < 3 or count > 36 then return nil end
    local input = key or payload(row)
    local digest = binding(row, "password")
    local entropy = key and native.random_bytes(28) or nil
    if not digest or not input or (key and not entropy) or (not key and M.mode(row) ~= "password") then return nil end
    -- New records use the v2 envelope, whose check value separates a wrong password from damaged data.
    local checked = key ~= nil or (row.protected_key or ""):sub(1, 4) == "pw2:"
    local id = native.secret_start(input, password, digest, entropy, checked)
    if not id then return nil end
    -- Stop receiving worker notifications after user cancellation or retirement.
    --@param none Uses the unique job id.
    --@return nil No return value.
    --@effect Discards an eventual result while allowing the worker to wipe its private buffers.
    local function detach() sched.off("secret", id) end
    -- A failed password or a modified record must never reach the HTTP layer.
    --@param event table Worker completion with an authenticated output on success.
    --@return nil No return value.
    --@effect Stores a verified credential only in this process and finishes the requesting dialog.
    sched.on("secret", id, function(event)
        detach()
        if event.type ~= "done" or not event.data then
            done(false, (event.type == "password" or event.type == "damaged") and event.type or nil)
            return
        end
        if key then row.api_key, row.protected_key = "", "pw2:" .. util.hex(event.data) end
        active[identity(row)] = key or event.data
        done(true)
    end)
    return detach
end

return M
