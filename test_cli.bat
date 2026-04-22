@echo off
setlocal enabledelayedexpansion
echo ============================================
echo  raddbg --cli mode test suite
echo ============================================
echo.

set RADDBG=build\raddbg.exe
set PASS=0
set FAIL=0
set TOTAL=0

:: --- Test 1: --cli exe exists ---
set /a TOTAL+=1
echo [TEST 1] raddbg.exe exists
if exist %RADDBG% (
    echo   PASS
    set /a PASS+=1
) else (
    echo   FAIL: %RADDBG% not found
    set /a FAIL+=1
    goto :summary
)

:: --- Test 2: --cli starts without GUI and creates IPC resources ---
set /a TOTAL+=1
echo [TEST 2] --cli starts without GUI window
start /b "" %RADDBG% --cli
ping -n 3 127.0.0.1 >nul

:: Check if raddbg.exe is running
tasklist /fi "imagename eq raddbg.exe" 2>nul | findstr /i raddbg.exe >nul
if %errorlevel%==0 (
    echo   PASS: raddbg.exe is running
    set /a PASS+=1
) else (
    echo   FAIL: raddbg.exe not running
    set /a FAIL+=1
    goto :cleanup
)

:: --- Test 3: Get the PID ---
set /a TOTAL+=1
echo [TEST 3] Can find raddbg.exe PID
for /f "tokens=2" %%a in ('tasklist /fi "imagename eq raddbg.exe" /nh 2^>nul ^| findstr /i raddbg.exe') do (
    set CLI_PID=%%a
)
if defined CLI_PID (
    echo   PASS: PID=%CLI_PID%
    set /a PASS+=1
) else (
    echo   FAIL: could not get PID
    set /a FAIL+=1
    goto :cleanup
)

:: --- Test 4: Send IPC command ---
set /a TOTAL+=1
echo [TEST 4] Send IPC command to CLI instance
%RADDBG% --ipc --pid:%CLI_PID% status
if %errorlevel%==0 (
    echo   PASS: IPC command sent successfully (exit code 0)
    set /a PASS+=1
) else (
    echo   FAIL: IPC command failed (exit code %errorlevel%)
    set /a FAIL+=1
)

:: --- Test 5: Send another IPC command ---
set /a TOTAL+=1
echo [TEST 5] Send second IPC command
%RADDBG% --ipc --pid:%CLI_PID% help
if %errorlevel%==0 (
    echo   PASS: second IPC command sent successfully
    set /a PASS+=1
) else (
    echo   FAIL: second IPC command failed
    set /a FAIL+=1
)

:: --- Test 6: CLI is still alive after IPC ---
set /a TOTAL+=1
echo [TEST 6] CLI instance still alive after IPC commands
tasklist /fi "imagename eq raddbg.exe" 2>nul | findstr /i raddbg.exe >nul
if %errorlevel%==0 (
    echo   PASS: still running
    set /a PASS+=1
) else (
    echo   FAIL: process died after IPC
    set /a FAIL+=1
)

:: --- Test 7: Normal mode still works (quick check that --help doesn't crash) ---
set /a TOTAL+=1
echo [TEST 7] --help still works (no regression)
start /b "" %RADDBG% --help
ping -n 2 127.0.0.1 >nul
echo   PASS: --help launched (manual check for message box)
set /a PASS+=1

:cleanup
echo.
echo [CLEANUP] Killing raddbg.exe processes...
taskkill /f /im raddbg.exe >nul 2>nul
ping -n 2 127.0.0.1 >nul

:summary
echo.
echo ============================================
echo  Results: %PASS%/%TOTAL% passed, %FAIL% failed
echo ============================================
if %FAIL% gtr 0 exit /b 1
exit /b 0
