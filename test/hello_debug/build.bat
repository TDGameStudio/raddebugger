@echo off
:: Build hello_debug test program
:: Run from x64 Native Tools Command Prompt, or after calling vcvarsall.bat x64
cl /Zi /Od /nologo /Fe:hello_debug.exe hello_debug.c
if %errorlevel%==0 (
    echo [OK] hello_debug.exe built successfully
) else (
    echo [FAIL] build failed
    exit /b 1
)
