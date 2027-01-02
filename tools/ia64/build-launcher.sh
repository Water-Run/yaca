#!/usr/bin/env bash
# Author: WaterRun
# Date: 2027-01-02
# File: build-launcher.sh
# Description: Compile the experimental IA64 entry point, embedded modules and CRT compatibility.
set -e
r=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
g=$r/build/ia64/gen
o=$r/build/ia64/obj
c="${YACA_IA64_CLANG:?set YACA_IA64_CLANG}"
vc="${YACA_IA64_VC_INCLUDE:?set YACA_IA64_VC_INCLUDE}"
sdk="${YACA_IA64_SDK_INCLUDE:?set YACA_IA64_SDK_INCLUDE}"
flags=(--target=ia64-pc-windows-msvc -std=c11 -fms-extensions -fms-compatibility-version=16.00 -O0 -DNDEBUG -D_WIN32_WINNT=0x0601 -DWINVER=0x0601 -D_CRT_SECURE_NO_WARNINGS -isystem "$vc" -isystem "$sdk" -I"$g/compat" -I"$r/build/ia64/deps/lua-5.5.1/src")
"$c" "${flags[@]}" -c "$r/native/ia64/launcher-ia64.c" -o "$o/launcher-ia64.obj"
"$c" "${flags[@]}" -c "$g/embedded.c" -o "$o/embedded.obj"
"$c" "${flags[@]}" -c "$r/native/ia64/crt-compat.c" -o "$o/crt-compat.obj"
