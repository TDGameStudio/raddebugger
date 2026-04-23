@echo off
REM build.bat - Build debug_vars test program
REM Usage: build.bat  (from x64 Native Tools Command Prompt or with vcvars64 set up)

cl /Zi /Od /Fe:debug_vars.exe debug_vars.c /link /DEBUG:FULL
if errorlevel 1 (
    echo BUILD FAILED
    exit /b 1
)
echo BUILD OK: debug_vars.exe
