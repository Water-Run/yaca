# Third-party notices

`yaca.exe` contains code from the projects below. Exact versions and source
hashes are pinned in [tools/deps.lua](tools/deps.lua).

| Component | Version | License | Use |
|---|---|---|---|
| [Lua](https://www.lua.org/) | 5.5.1 | MIT | Runtime for the application |
| [Mbed TLS](https://www.trustedfirmware.org/projects/mbed-tls/) | 3.6.7 | Apache-2.0 | TLS 1.2/1.3 for HTTPS; patched to use CryptoAPI on Windows XP ([patch](third_party/patches/mbedtls-3.6.7-winxp.patch)) |
| [Mozilla CA certificates](https://curl.se/docs/caextract.html) | 2026-08-13 | MPL-2.0 | Trusted root certificates for HTTPS |
| [luainstaller](https://github.com/Water-Run/luainstaller) | 1.8.3 | LGPL-3.0 | Build tool; its generated launcher starts the program |
| [MinGW-w64](https://www.mingw-w64.org/) runtime and libgcc | GCC 16 | ZPL / GCC Runtime Library Exception | C runtime startup code linked into the executable |

The full license texts are available from each project. yaca itself is
licensed under GPL-3.0; see [LICENSE](LICENSE).
