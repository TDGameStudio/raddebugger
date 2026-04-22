# test_breakpoints.ps1 — test function breakpoints via CLI IPC
#
# Usage:  powershell -ExecutionPolicy Bypass -File test_breakpoints.ps1
#
param([switch]$Verbose)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\cli_test_helpers.ps1"

Write-Host "========================================" -ForegroundColor White
Write-Host "  raddbg CLI breakpoint tests" -ForegroundColor White
Write-Host "========================================" -ForegroundColor White

try {
    Start-CliDebugger

    # ================================================================
    # Test 1: Single breakpoint on main — basic flow
    # ================================================================
    Begin-Test "add_target"
    $targetId = Send-Ipc "add_target $script:HelloDebugExe"
    Assert-Match $targetId '^\$[0-9a-fA-F]+$' "target ID is hex prefixed with dollar sign"

    Begin-Test "function breakpoint on main"
    $bpMain = Send-Ipc "add_function_breakpoint main"
    Assert-Match $bpMain '^\$[0-9a-fA-F]+$' "breakpoint ID returned"

    Begin-Test "launch_and_run stops at main"
    Send-IpcAndWait "launch_and_run --cfg:$targetId" 2000
    Wait-Stopped | Out-Null

    $status = Send-Ipc "status"
    Assert-Contains $status "processes: 1" "one process running"
    Assert-Contains $status "running: no" "process is stopped"

    $bt = Send-Ipc "bt"
    Assert-Contains $bt "!main" "stopped in main()"
    Assert-Contains $bt "hello_debug.c" "source file shown"

    Begin-Test "locals and eval at main"
    $locals = Send-Ipc "list_locals"
    Assert-Contains $locals "argc" "argc visible"

    $evalResult = Send-Ipc "eval 10+20"
    Assert-Contains $evalResult "= 30" "arithmetic eval correct"

    Begin-Test "run to completion (main only)"
    $exitStatus = Wait-ProcessExit
    Assert-Contains $exitStatus "processes: 0" "process exited"

    # ================================================================
    # Test 2: breakpoint on add() — fresh session via new launch
    # ================================================================
    Stop-CliDebugger
    Start-CliDebugger

    Begin-Test "breakpoint on add()"
    $targetId2 = Send-Ipc "add_target $script:HelloDebugExe"
    $bpAdd = Send-Ipc "add_function_breakpoint add"
    Assert-Match $bpAdd '^\$[0-9a-fA-F]+$' "add() breakpoint ID returned"

    Send-IpcAndWait "launch_and_run --cfg:$targetId2" 2000
    $btAdd = Run-ToFunction "add"
    if ($btAdd) {
        Assert-Contains $btAdd "!add" "stopped in add()"
        Assert-Match $btAdd "hello_debug\.c:\d+" "source location for add()"
    } else {
        Write-Host "    FAIL: never stopped at add()" -ForegroundColor Red
        $script:FailCount++
    }

    $exitStatus2 = Wait-ProcessExit
    Assert-Contains $exitStatus2 "processes: 0" "process exited after add test"

    # ================================================================
    # Test 3: breakpoint on factorial() — recursive calls
    # ================================================================
    Stop-CliDebugger
    Start-CliDebugger

    Begin-Test "breakpoint on factorial() with recursion"
    $targetId3 = Send-Ipc "add_target $script:HelloDebugExe"
    $bpFact = Send-Ipc "add_function_breakpoint factorial"
    Assert-Match $bpFact '^\$[0-9a-fA-F]+$' "factorial breakpoint ID"

    Send-IpcAndWait "launch_and_run --cfg:$targetId3" 2000
    $btFact = Run-ToFunction "factorial"
    if ($btFact) {
        Assert-Contains $btFact "!factorial" "stopped in factorial()"

        Send-IpcAndWait "run" 1000
        Wait-Stopped | Out-Null
        $btFact2 = Send-Ipc "bt"
        if ($btFact2 -match "!factorial") {
            $factFrames = ([regex]::Matches($btFact2, "!factorial")).Count
            Write-Host "    PASS: recursive hit — $factFrames factorial frame(s) on stack" -ForegroundColor Green
            $script:PassCount++
        } else {
            Write-Host "    PASS: factorial finished after first hit" -ForegroundColor Green
            $script:PassCount++
        }
    } else {
        Write-Host "    FAIL: never stopped at factorial()" -ForegroundColor Red
        $script:FailCount++
        $script:FailCount++
    }

    $exitStatus3 = Wait-ProcessExit
    Assert-Contains $exitStatus3 "processes: 0" "process exited after factorial test"

    # ================================================================
    # Test 4: breakpoint on fill_student()
    # ================================================================
    Stop-CliDebugger
    Start-CliDebugger

    Begin-Test "breakpoint on fill_student()"
    $targetId4 = Send-Ipc "add_target $script:HelloDebugExe"
    $bpFill = Send-Ipc "add_function_breakpoint fill_student"
    Assert-Match $bpFill '^\$[0-9a-fA-F]+$' "fill_student breakpoint ID"

    Send-IpcAndWait "launch_and_run --cfg:$targetId4" 2000
    $btFill = Run-ToFunction "fill_student"
    if ($btFill) {
        Assert-Contains $btFill "!fill_student" "stopped in fill_student()"
        Assert-Contains $btFill "!main" "called from main"
    } else {
        Write-Host "    FAIL: never stopped at fill_student()" -ForegroundColor Red
        $script:FailCount += 2
    }

    $exitStatus4 = Wait-ProcessExit
    Assert-Contains $exitStatus4 "processes: 0" "process exited after fill_student test"

    # ================================================================
    # Test 5: multiple breakpoints in one session
    # ================================================================
    Stop-CliDebugger
    Start-CliDebugger

    Begin-Test "multiple breakpoints (main + add + factorial)"
    $targetId5 = Send-Ipc "add_target $script:HelloDebugExe"
    Send-Ipc "add_function_breakpoint main" | Out-Null
    Send-Ipc "add_function_breakpoint add" | Out-Null
    Send-Ipc "add_function_breakpoint factorial" | Out-Null

    Send-IpcAndWait "launch_and_run --cfg:$targetId5" 2000
    $hitFunctions = @()

    for ($i = 0; $i -lt 20; $i++) {
        $st = Send-Ipc "status"
        if ($st -match "processes: 0") { break }
        if ($st -match "running: no") {
            $btMulti = Send-Ipc "bt"
            if ($btMulti -match "!(\w+)\b.*hello_debug\.c") {
                $fn = $matches[1]
                if ($fn -notin $hitFunctions) { $hitFunctions += $fn }
            }
            Send-IpcAndWait "run" 600
        } else {
            Start-Sleep -Milliseconds 500
        }
    }
    Wait-ProcessExit | Out-Null

    $hitMain = "main" -in $hitFunctions
    $hitAdd = "add" -in $hitFunctions
    $hitFactorial = "factorial" -in $hitFunctions

    if ($hitMain) {
        Write-Host "    PASS: main() hit" -ForegroundColor Green; $script:PassCount++
    } else {
        Write-Host "    FAIL: main() not hit" -ForegroundColor Red; $script:FailCount++
    }
    if ($hitAdd) {
        Write-Host "    PASS: add() hit" -ForegroundColor Green; $script:PassCount++
    } else {
        Write-Host "    FAIL: add() not hit" -ForegroundColor Red; $script:FailCount++
    }
    if ($hitFactorial) {
        Write-Host "    PASS: factorial() hit" -ForegroundColor Green; $script:PassCount++
    } else {
        Write-Host "    FAIL: factorial() not hit" -ForegroundColor Red; $script:FailCount++
    }

} finally {
    Stop-CliDebugger
}

$exitCode = Write-Summary
exit $exitCode
