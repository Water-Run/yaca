--[[
Author: WaterRun
Date: 2026-12-22
File: deps.lua
Description: Pinned third-party inputs of the yaca build. Every archive is verified by SHA-256 before use; luainstaller is pinned by tag and commit.
]]

return {
    mingw_crt = {
        version = "14.0.0.r777.g38da246f8",
        commit = "38da246f8b5ba7bf4a8c7f01fca63febd2de53a1",
        url = "https://codeload.github.com/mingw-w64/mingw-w64/tar.gz/38da246f8",
        file = "mingw-crt-38da246f8.tar.gz",
        directory = "mingw-w64-38da246f8",
        sha256 = "2aceda4f2c664b6e5629db7ff220ce86d8b8c1fdeb3f2d1290c4e7236ba6fa46",
        license = "ZPL-2.1 AND LicenseRef-gdtoa",
    },
    zlib = {
        version = "1.4",
        url = "https://github.com/madler/zlib/releases/download/v1.4/zlib-1.4.tar.gz",
        file = "zlib-1.4.tar.gz",
        directory = "zlib-1.4",
        sha256 = "02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584",
        license = "Zlib",
    },
    stb = {
        version = "2.34",
        url = "https://raw.githubusercontent.com/nothings/stb/1da9ade1e66195252114f5da497f244704a6c58d/stb_image.h",
        file = "stb_image-2.34.h",
        sha256 = "dfc2aadda6295f67f677587773f25e5bf8c8ad427ed0db7c518525c91e72e020",
        license = "MIT OR Unlicense",
    },
    libarchive = {
        version = "3.8.11",
        url = "https://github.com/libarchive/libarchive/releases/download/v3.8.11/libarchive-3.8.11.tar.gz",
        file = "libarchive-3.8.11.tar.gz",
        directory = "libarchive-3.8.11",
        sha256 = "900fe9fc7237c2b04f090f3c3648de8fe597525771f5035016537ce2d667d12b",
        license = "BSD-2-Clause",
    },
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
    expat = {
        version = "2.11.0",
        url = "https://github.com/libexpat/libexpat/releases/download/R_2_11_0/expat-2.11.0.tar.gz",
        file = "expat-2.11.0.tar.gz",
        sha256 = "b3e3fcbb629e4d357a9cc0af5b146b85959bcf1cefe87e529d2c0a9234be737f",
        directory = "expat-2.11.0",
        license = "MIT",
    },
    md4c = {
        version = "0.6.0",
        url = "https://codeload.github.com/mity/md4c/tar.gz/refs/tags/v0.6.0",
        file = "md4c-0.6.0.tar.gz",
        sha256 = "4d151298125a81da3b2efa2e0eed8bdb7a9318569804e4fa4d7a2375ab83ef70",
        directory = "md4c-0.6.0",
        license = "MIT",
    },
    -- 3.53.4 is the final release line with Windows XP support. 3.54.0 and later require Vista.
    sqlite = {
        version = "3.53.4",
        url = "https://www.sqlite.org/2026/sqlite-amalgamation-3530400.zip",
        file = "sqlite-amalgamation-3530400.zip",
        sha256 = "1e71ddf93849c6a6ecf58b827c0692073d2dd7ee40196158068f7b29f422e87d",
        directory = "sqlite-amalgamation-3530400",
        license = "blessing",
    },
    lpeg = {
        version = "1.1.0",
        url = "https://www.inf.puc-rio.br/~roberto/lpeg/lpeg-1.1.0.tar.gz",
        file = "lpeg-1.1.0.tar.gz",
        sha256 = "4b155d67d2246c1ffa7ad7bc466c1ea899bbc40fef0257cc9c03cecbaed4352a",
        directory = "lpeg-1.1.0",
        license = "MIT",
    },
    -- The 8-bit interpreter only: no JIT, no DFA matcher, no POSIX wrapper. The digest matches the
    -- asset digest GitHub publishes for the release.
    pcre2 = {
        version = "10.49",
        url = "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.49/pcre2-10.49.tar.gz",
        file = "pcre2-10.49.tar.gz",
        sha256 = "929f0b20e62879252a15886b06c89f1edef61a363cbd5826fb041080a5e557ae",
        directory = "pcre2-10.49",
        license = "BSD-3-Clause",
    },
    -- Only the reader, scanner and event parser are linked; documents are built by the binding.
    libyaml = {
        version = "0.2.5",
        url = "https://pyyaml.org/download/libyaml/yaml-0.2.5.tar.gz",
        file = "yaml-0.2.5.tar.gz",
        sha256 = "c642ae9b75fee120b2d96c712538bd2cf283228d2337df2cf2988e3c02678ef4",
        directory = "yaml-0.2.5",
        license = "MIT",
    },
    cacert = {
        version = "2026-08-13",
        url = "https://curl.se/ca/cacert-2026-08-13.pem",
        file = "cacert-2026-08-13.pem",
        sha256 = "f66dff1bdf8f96060b8177976f8b7d9254bc89bc4db933d769f7384d28480bc9",
        license = "MPL-2.0",
    },
    luainstaller = {
        version = "1.9.1",
        url = "https://github.com/Water-Run/luainstaller.git",
        tag = "v1.9.1",
        commit = "97452437f1fda01aec2b13190be686f3e4bfd101",
        directory = "luainstaller-1.9.1",
        license = "LGPL-3.0",
    },
}
