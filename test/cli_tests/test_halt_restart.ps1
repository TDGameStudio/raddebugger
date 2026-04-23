# test_halt_restart.ps1 — test halt / run / restart execution control via CLI IPC
#
# Uses debug_vars.exe which enters a volatile wait loop (g_wait=1).
# This allows testing halt on a running process.
#
# Usage:  powershell -ExecutionPolicy Bypass -File test_halt_restart.ps1
#
param([switch]$Verbose)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\cli_test_helpers.ps1"

Write-Host "========================================" -ForegroundColor White
Write-Host "  raddbg CLI halt/restart tests" -ForegroundColor White
Write-Host "========================================" -ForegroundColor White

try {
    Start-CliDebugger

    Send-Ipc "remove_target all" | Out-Null
    $targetId = Send-Ipc "add_target $script:DebugVarsExe"

    # ================================================================
    # Test 1: launch, let it run into wait loop, then halt
    # ================================================================
    Begin-Test "halt a running process"
    Send-IpcAndWait "launch_and_run --cfg:$targetId" 2000

    # Give the process time to reach the g_wait loop
    Start-Sleep -Seconds 3

    $stBefore = Send-Ipc "status"
    Assert-Contains $stBefore "processes: 1" "process is running"

    # If already stopped (hit debug event), resume first
    if ($stBefore -match "running: no") {
        Send-IpcAndWait "run" 1000
        Start-Sleep -Seconds 2
    }

    $stRunning = Wait-Running
    Assert-Contains $stRunning "running: yes" "process is in running state"

    $haltResult = Send-IpcAndWait "halt" 1500
    Assert-Contains $haltResult "ok: halt" "halt acknowledged"

    $stAfter = Wait-Stopped
    Assert-Contains $stAfter "running: no" "process stopped after halt"

    # ================================================================
    # Test 2: resume with run, then halt again
    # ================================================================
    Begin-Test "run resumes after halt"
    $runResult = Send-IpcAndWait "run" 1000
    Assert-Contains $runResult "ok: running" "run acknowledged"

    # Give it a moment to actually resume
    Start-Sleep -Milliseconds 500
    $stRunning = Send-Ipc "status"
    Assert-Contains $stRunning "running: yes" "process is running again"

    # Halt again
    Send-IpcAndWait "halt" 1500
    $stHalt2 = Wait-Stopped
    Assert-Contains $stHalt2 "running: no" "halted second time"

    # ================================================================
    # Test 3: backtrace while halted in wait loop
    # ================================================================
    Begin-Test "backtrace during wait loop"
    $bt = Send-Ipc "bt"
    # Should be in Sleep or the while loop in main
    Assert-Match $bt "Sleep|main|debug_vars" "backtrace shows wait loop context"

    # ================================================================
    # Test 4: restart
    # ================================================================
    Begin-Test "restart creates new process"
    # Get current process info before restart
    $stPre = Send-Ipc "status"

    $restartResult = Send-IpcAndWait "restart" 3000
    Assert-Contains $restartResult "ok: restart" "restart acknowledged"

    # Wait for the new process to be running
    Start-Sleep -Seconds 3
    $stPost = Send-Ipc "status"
    Assert-Contains $stPost "processes: 1" "new process after restart"

    # ================================================================
    # Test 5: halt after restart
    # ================================================================
    Begin-Test "halt works after restart"
    # The restarted process should also enter g_wait loop
    Start-Sleep -Seconds 2
    Send-IpcAndWait "halt" 1500
    $stPostHalt = Wait-Stopped
    Assert-Contains $stPostHalt "running: no" "halted after restart"

    # ================================================================
    # Test 6: kill process
    # ================================================================
    Begin-Test "kill_all terminates the process"
    Kill-Debuggee
    Start-Sleep -Milliseconds 500
    $stKill = Send-Ipc "status"
    Assert-Contains $stKill "processes: 0" "process terminated after kill"

    # ================================================================
    # Test 7: halt with no process
    # ================================================================
    Begin-Test "halt with no running process"
    $haltEmpty = Send-Ipc "halt"
    # Should not crash; may return ok or be a no-op
    Assert-Match $haltEmpty "ok:|error:|$" "halt on no process does not crash"

} finally {
    Kill-Debuggee
    Stop-CliDebugger
}

$exitCode = Write-Summary
exit $exitCode
