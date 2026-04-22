# test_basic_commands.ps1 — test basic CLI IPC commands (status, eval, list_threads, etc.)
#
# Usage:  powershell -ExecutionPolicy Bypass -File test_basic_commands.ps1
#
param([switch]$Verbose)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\cli_test_helpers.ps1"

Write-Host "========================================" -ForegroundColor White
Write-Host "  raddbg CLI basic commands tests" -ForegroundColor White
Write-Host "========================================" -ForegroundColor White

try {
    Start-CliDebugger

    # ----------------------------------------------------------------
    Begin-Test "status with no target"
    $status = Send-Ipc "status"
    Assert-Contains $status "processes: 0" "no processes running initially"

    # ----------------------------------------------------------------
    Begin-Test "add_target"
    $targetId = Send-Ipc "add_target $script:HelloDebugExe"
    Assert-Match $targetId '^\$[0-9a-fA-F]+$' "returns valid cfg ID"

    # ----------------------------------------------------------------
    Begin-Test "launch_and_run without breakpoints"
    $launch = Send-IpcAndWait "launch_and_run --cfg:$targetId" 2000
    Assert-Contains $launch "ok:" "launch acknowledged"

    $status2 = Wait-ProcessExit
    Assert-Contains $status2 "processes: 0" "program ran to completion (no breakpoints)"

    # ----------------------------------------------------------------
    Begin-Test "launch_and_step_into"
    $step = Send-IpcAndWait "launch_and_step_into --cfg:$targetId" 2000
    Assert-Contains $step "ok:" "step-into acknowledged"

    $status3 = Send-Ipc "status"
    Assert-Contains $status3 "processes: 1" "process is running"
    Assert-Contains $status3 "running: no" "process is stopped (stepped in)"

    # ----------------------------------------------------------------
    Begin-Test "list_threads after step-into"
    $threads = Send-Ipc "list_threads"
    Assert-Match $threads "tid=\d+" "at least one thread visible"

    # ----------------------------------------------------------------
    Begin-Test "bt after step-into"
    $bt = Send-Ipc "bt"
    Assert-Match $bt "hello_debug" "backtrace references debuggee"

    # ----------------------------------------------------------------
    Begin-Test "eval arithmetic"
    $e1 = Send-Ipc "eval 1+2+3"
    Assert-Contains $e1 "= 6" "1+2+3 = 6"

    $e2 = Send-Ipc "eval 100*3"
    Assert-Contains $e2 "= 300" "100*3 = 300"

    # ----------------------------------------------------------------
    Begin-Test "run after step-into completes process"
    Send-IpcAndWait "run" 1000
    $status4 = Wait-ProcessExit
    Assert-Contains $status4 "processes: 0" "process exited after run"

} finally {
    Stop-CliDebugger
}

$exitCode = Write-Summary
exit $exitCode
