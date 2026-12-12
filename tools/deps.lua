--[[
Author: WaterRun
Date: 2026-12-12
File: deps.lua
Description: Pinned third-party inputs of the yaca build. Every archive is verified by SHA-256 before use; luainstaller is pinned by tag and commit.
]]

return {
    lua = {
        version = "5.5.1",
        url = "https://www.lua.org/ftp/lua-5.5.1.tar.gz",
        file = "lua-5.5.1.tar.gz",
        sha256 = "1c4b4068d67061f2a2231ad2b5422e77acea1487ea9890f6320af614f4373dce",
        directory = "lua-5.5.1",
        license = "MIT",
    },
    mbedtls = {
        version = "3.6.7",
        url = "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-3.6.7/mbedtls-3.6.7.tar.bz2",
        file = "mbedtls-3.6.7.tar.bz2",
        sha256 = "a7e8bcbec0e6f761b4af24f25677626b35f762f68eef79c08677a363212d11f6",
        directory = "mbedtls-3.6.7",
        patch = "third_party/patches/mbedtls-3.6.7-winxp.patch",
        patch_sha256 = "500c30ccad77f5e33d95c2241b97b6f879dcc1525de6c58b0456fbdd9c6dd4f2",
        license = "Apache-2.0 OR GPL-2.0-or-later",
    },
    cacert = {
        version = "2026-08-13",
        url = "https://curl.se/ca/cacert-2026-08-13.pem",
        file = "cacert-2026-08-13.pem",
        sha256 = "f66dff1bdf8f96060b8177976f8b7d9254bc89bc4db933d769f7384d28480bc9",
        license = "MPL-2.0",
    },
    luainstaller = {
        version = "1.8.5",
        url = "https://github.com/Water-Run/luainstaller.git",
        tag = "v1.8.5",
        commit = "90387c76276231a96851dc1a75e629ee6d381aa5",
        directory = "luainstaller-1.8.5",
        license = "LGPL-3.0",
    },
}
