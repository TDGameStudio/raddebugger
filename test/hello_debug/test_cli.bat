@echo off
setlocal enabledelayedexpansion
:: ============================================================
::  Integration test: raddbg --cli + hello_debug.exe
::  Run from: x64 Native Tools Command Prompt
::  Usage:    test_cli.bat
:: ============================================================
set RADDBG=..\..\build\raddbg.exe
set TARGET=hello_debug.exe
set PASS=0
set FAIL=0
set TOTAL=0

echo ============================================
echo  raddbg --cli integration test
echo  target: %TARGET%
echo ============================================
echo.

:: --- Pre-check ---
if not exist %RADDBG% (
    echo [ERROR] %RADDBG% not found. Run build.bat in repo root first.
    exit /b 1
)
if not exist %TARGET% (
    echo [INFO] Building %TARGET%...
    call build.bat
    if not exist %TARGET% (
        echo [ERROR] Failed to build %TARGET%
        exit /b 1
    )
)

:: --- Kill any leftover raddbg ---
taskkill /f /im raddbg.exe >nul 2>nul
ping -n 2 127.0.0.1 >nul

:: ============================================================
:: TEST 1: CLI starts without crash
:: ============================================================
set /a TOTAL+=1
echo [TEST %TOTAL%] CLI starts without crash
start /b "" %RADDBG% --cli
ping -n 3 127.0.0.1 >nul
tasklist /fi "imagename eq raddbg.exe" 2>nul | findstr /i raddbg.exe >nul
if %errorlevel%==0 (
    echo   PASS
    set /a PASS+=1
) else (
    echo   FAIL: raddbg.exe not running
    set /a FAIL+=1
    goto :summary
)

:: Get PID
for /f "tokens=2" %%a in ('tasklist /fi "imagename eq raddbg.exe" /nh 2^>nul ^| findstr /i raddbg.exe') do (
    set CLI_PID=%%a
    goto :got_pid
)
:got_pid
echo   CLI PID: %CLI_PID%

:: ============================================================
:: TEST 2: IPC status command works
:: ============================================================
set /a TOTAL+=1
echo [TEST %TOTAL%] IPC status command
%RADDBG% --ipc --pid:%CLI_PID% status
if %errorlevel%==0 (
    echo   PASS
    set /a PASS+=1
) else (
    echo   FAIL: exit code %errorlevel%
    set /a FAIL+=1
)

:: ============================================================
:: TEST 3: IPC help command works
:: ============================================================
set /a TOTAL+=1
echo [TEST %TOTAL%] IPC help command
%RADDBG% --ipc --pid:%CLI_PID% help
if %errorlevel%==0 (
    echo   PASS
    set /a PASS+=1
) else (
    echo   FAIL: exit code %errorlevel%
    set /a FAIL+=1
)

:: ============================================================
:: TEST 4: Multiple rapid IPC commands don't crash
:: ============================================================
set /a TOTAL+=1
echo [TEST %TOTAL%] Rapid IPC commands (x5)
for /l %%i in (1,1,5) do (
    %RADDBG% --ipc --pid:%CLI_PID% status >nul 2>nul
)
tasklist /fi "imagename eq raddbg.exe" /fi "pid eq %CLI_PID%" 2>nul | findstr /i raddbg.exe >nul
if %errorlevel%==0 (
    echo   PASS: CLI still alive after 5 rapid commands
    set /a PASS+=1
) else (
    echo   FAIL: CLI crashed during rapid commands
    set /a FAIL+=1
)

:: ============================================================
:: TEST 5: CLI stays alive over time
:: ============================================================
set /a TOTAL+=1
echo [TEST %TOTAL%] CLI stays alive for 5 seconds
ping -n 6 127.0.0.1 >nul
tasklist /fi "imagename eq raddbg.exe" /fi "pid eq %CLI_PID%" 2>nul | findstr /i raddbg.exe >nul
if %errorlevel%==0 (
    echo   PASS
    set /a PASS+=1
) else (
    echo   FAIL: CLI died
    set /a FAIL+=1
)

:: ============================================================
:: Cleanup
:: ============================================================
:cleanup
echo.
echo [CLEANUP] Killing raddbg.exe...
taskkill /f /im raddbg.exe >nul 2>nul

:summary
echo.
echo ============================================
echo  Results: %PASS%/%TOTAL% passed, %FAIL% failed
echo ============================================
if %FAIL% gtr 0 exit /b 1
exit /b 0
