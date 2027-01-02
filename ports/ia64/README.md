# Windows IA64 experimental native port
Base: yaca 1.0 / 3c5dad8b5c7409f9795bfcb759397e1ea2c15474. This branch adds a separate Windows Itanium build, not x86 emulation. Ordinary x86 source/build behavior remains unchanged except a local variable name in native/ui.c conflicting with old SDK RPC macros.

## Requirements
- WSL with Python 3, curl, tar, unzip, patch.
- IA64-capable LLVM fork from sjljeh/llvm-project, release 20261222.1, commit d1bab072e8453e7d582dcbb491a38d780aa168d0. Ordinary LLVM without this backend cannot build IA64 COFF.
- Authorized local VS2010 IA64 compiler/linker libraries and Windows SDK 7.0A IA64 headers/import libraries. No SDK, OS images or vendor CRT DLLs are included.
- WSL environment variables YACA_IA64_CLANG (path to clang executable), YACA_IA64_VC_INCLUDE and YACA_IA64_SDK_INCLUDE (WSL paths). For resource step on Windows the include variables need Windows paths; set YACA_IA64_RC to SDK rc.exe.

## Reproduction
1. python3 ports/ia64/fetch-ia64.py downloads and verifies pinned source inputs from tools/deps.lua. This independent launcher uses the legacy Microsoft CRT, so LuaInstaller and MinGW CRT build are not needed.
2. python3 ports/ia64/build-ia64.py. All 248 selected native/dependency translation units must compile. O0 retained because optimized IA64 unwind generation has not been validated. Do not use --retry after changing source/toolchain.
3. python3 ports/ia64/embed-ia64.py, then bash ports/ia64/build-launcher.sh. The embedding retains all 101 Lua modules and IA64-only labels. Verified embedded.c SHA256 b9666233ff527ebfc7e391201e054d5b751ec37bdf53efe77a8fb1e4c81f2f60 (LF checkout).
4. On Windows, set resource variables above, run python ports\ia64\build-resources.py. Run ports\ia64\link-ia64.cmd and ports\ia64\link-ia64-gui.cmd; standard VS2010/SDK7 paths are used, adjust if needed. Native linker target /MACHINE:IA64 /SUBSYSTEM:CONSOLE,6.01 or WINDOWS,6.01. Outputs in build\ia64.
5. Test console yaca-ia64.exe --version. Start GUI yaca-ia64-gui.exe --data <isolated writable folder> <isolated workspace>. No model credentials needed to open the GUI. Use only local fixtures for testing. Real coding-agent actions and network/API keys are not required for this verification.

Old CRT C99 wrappers, public battery API declarations adapted from the MinGW-w64 runtime header (see upstream notices/license) and actual SDK COM identifiers missing from the IA64 UUID library are supplied. Native application, GUI, TLS, database, archive/markdown/parser modules remain real. Source licenses remain in upstream LICENSE and THIRD_PARTY_NOTICES.rst; all build outputs and downloaded libraries are ignored.
