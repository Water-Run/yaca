# Actual Windows IA64 verification
Tested 2027-01-02, Microsoft Windows Server 2008 R2 IA64 evaluation WinPE 6.1.7601 under upstream qemu-system-ia64 11.0.50, 1 emulated Itanium2 CPU and 2GiB RAM. Network disconnected; no credentials, external service or agent tool action invoked. This is a genuine target architecture OS/kernel and ABI, not a full Server installation or physical hardware.

- 248/248 selected Lua/MbedTLS/zlib/PCRE2/SQLite/libarchive/LPeg/Expat/md4c/libyaml/native application units cross-compiled as IA64 COFF. Native Microsoft link succeeded without unresolved symbols.
- The initial build failed Windows SxS activation (14001): upstream manifest specified x86. IA64-specific manifest fixed executable and Common-Controls identity to ia64. Actual resource rebuilt; no SxS bypass used.
- console executable actual command --version printed "yaca 1.0 ia64", exit 0.
- GUI executable actually launched the upstream New chat window with menus, workspaces, input, welcome screen and unconfigured model. No external model invoked. It opened the isolated X:\YACA_TEST\workspace; data isolated X:\YACA_TEST\data.
- PE signature machine IMAGE_FILE_MACHINE_IA64 (0x200), PE32+ 0x20b, OS/subsystem Win6.1. GUI IMAGE_SUBSYSTEM_WINDOWS_GUI, console IMAGE_SUBSYSTEM_WINDOWS_CUI; not x86/x64.
- Final GUI imports only KERNEL32.dll, USER32.dll, GDI32.dll, ADVAPI32.dll, SHELL32.dll, ole32.dll, COMCTL32.dll, WS2_32.dll. No vendor CRT SDK files included.
- Exact test console SHA256 2de39a1999fa4dba96ebc849b4a1bfacfbc35b9465b4272f175975cb4e0bd8c3
- Exact test GUI SHA256 a9efda8029d2126d38544de7ce8b4f33309db8a8438d66b92630d9d379da6eb0
- Embedded source generated reproducibly from clean upstream Lua source + IA64-only labeling, verified byte identical to tested generated embedded.c SHA256 b9666233ff527ebfc7e391201e054d5b751ec37bdf53efe77a8fb1e4c81f2f60.
- Port-specific resource script generates byte-identical tested .res SHA256 ff1ab093bd053e39852662adf6aa8ec5c7cb02505a1e73d4e508f5cc579d2518.

Only startup/version/UI verification is claimed. Full agent operation, actual HTTPS/TLS service, UI feature suite, installed Server OS and physical hardware were not tested; the current binary does not imply support for earlier IA64 NT releases. No Microsoft SDK, OS image, WIM, ISO, vendor tooling or credentials in this commit.


## Follow-up source-layout review (2027-01-02)

The verified startup commit was retained; only its final source layout was
reorganised. No new VM was booted for this refactor. The baseline ordinary
tools/build.lua, tools/cross.lua, tools/deps.lua, tools/package_release.lua,
native/yaca.rc, native/yaca.manifest, src/ and test/ are byte-identical to
3c5dad8. The only shared source diff is local variable name small to small_bitmap
in native/ui.c. Compiled both versions with the same installed i686 GCC,
same isolated source/dependency arguments: both succeeded, 853,951-byte
COFF objects; stripped source/debug metadata produces byte-identical objects.
This is a translation-unit regression, not a new full standard x86 release.

Re-generated all 101 embedded modules and the actual SDK resource. Both
SHA-256 values match the real prior IA64 test above exactly. Recompiled the
moved launcher and CRT files with the existing IA64 Clang; machine 0x0200 and
all object section contents plus raw relocation bytes match the previously
verified object files. Relinked using read-only unchanged objects, newly built
entry/CRT objects, and the regenerated resource with Microsoft IA64 link.
The new PE32+ GUI is 21,556,736 bytes, SHA-256
e3bdd2f9171d48fbc910fff306e2dbfd841daf9aa7328efa723502e163c11f6b.
Under the same sorted response-file link order, a baseline-only relink and
the refactor relink have identical .text, .rdata, .pdata, .sdata, .tls,
.data, .rsrc and .reloc section bytes; .srdata differs by 19 bytes and PE
timestamps differ. Neither new link was started in a target guest. Prior
actual target proof remains tied to its exact original hashes.

Repository comment checker, default full LuaInstaller packaging, full unit
suite, and target desktop regression have not been run for this refactor.
This branch is suitable for architectural review, not a claim of release
qualification. The prior target screenshots are retained outside this change.
