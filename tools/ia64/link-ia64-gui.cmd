@echo off
rem Author: WaterRun
rem Date: 2027-01-02
rem File: link-ia64-gui.cmd
rem Description: Link the experimental IA64 Windows GUI executable.
call "C:\Program Files (x86)\Microsoft Visual Studio 10.0\VC\bin\vcvars32.bat"
set "VC=C:\Program Files (x86)\Microsoft Visual Studio 10.0\VC"
set "SDK=C:\Program Files (x86)\Microsoft SDKs\Windows\v7.0A"
set "PATH=%VC%\bin\x86_ia64;%VC%\bin;%PATH%"
set "LIB=%VC%\lib\ia64;%SDK%\Lib\IA64"
cd /d "%~dp0..\..\build\ia64"
"%VC%\bin\x86_ia64\link.exe" /nologo /MACHINE:IA64 /SUBSYSTEM:WINDOWS,6.01 /OUT:yaca-ia64-gui.exe /MAP:yaca-ia64-gui.map obj\*.obj yaca.res kernel32.lib user32.lib gdi32.lib advapi32.lib shell32.lib ole32.lib oleaut32.lib uuid.lib comctl32.lib comdlg32.lib ws2_32.lib winmm.lib crypt32.lib psapi.lib shlwapi.lib version.lib libcmt.lib
