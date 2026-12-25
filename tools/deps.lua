--[[
Author: WaterRun
Date: 2026-12-26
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
        version = "3.8.12",
        url = "https://github.com/libarchive/libarchive/releases/download/v3.8.12/libarchive-3.8.12.tar.gz",
        file = "libarchive-3.8.12.tar.gz",
        directory = "libarchive-3.8.12",
        sha256 = "6f7a14d9988277aa115ef9b6c83a4aaae8e0ff0aa5861ed1e743dbd81f4d7454",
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
        version = "3.6.8",
        url = "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-3.6.8/mbedtls-3.6.8.tar.bz2",
        file = "mbedtls-3.6.8.tar.bz2",
        sha256 = "bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b",
        directory = "mbedtls-3.6.8",
        patch = "third_party/patches/mbedtls-3.6.8-winxp.patch",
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
    -- 3.53 is the final release line with Windows XP support. 3.54.0 and later require Vista. The project
    -- published no amalgamation for 3.53.5 to 3.53.7, which exist only as tags in its repository.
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
    -- asset digest GitHub publishes for the release. Release 10.50 skips a multi-line "^" at the position where
    -- a search continues after a line break, unless the newline is a fixed sequence. The patch restores it.
    pcre2 = {
        version = "10.50",
        url = "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.50/pcre2-10.50.tar.gz",
        file = "pcre2-10.50.tar.gz",
        sha256 = "6b82c13aec938cc8187e31d067277160ebd2262524c3ecd2dbf392511d623e4d",
        directory = "pcre2-10.50",
        patch = "third_party/patches/pcre2-10.50-line-start.patch",
        patch_sha256 = "5104b59a01e6c11a3617947ee7b36f9ca31e900b3f924913c7e1e3a8e1a829be",
        license = "BSD-3-Clause",
    },
    -- Only the reader, scanner and event parser are linked; documents are built by the binding.
    libyaml = {
        version = "0.2.7",
        url = "https://github.com/yaml/libyaml/releases/download/0.2.7/yaml-0.2.7.tar.gz",
        file = "yaml-0.2.7.tar.gz",
        sha256 = "0c39256b8be0fc689f5c7bfdea1bc9f3fb1fd648468fd3cc6fd375e09ffb6f13",
        directory = "yaml-0.2.7",
        license = "MIT",
    },
    cacert = {
        version = "2026-12-03",
        url = "https://curl.se/ca/cacert-2026-12-03.pem",
        file = "cacert-2026-12-03.pem",
        sha256 = "e356a5219f234da64b8589947e3a6f1ed9fc0906358c8d354d804bf3c0ff2f12",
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
