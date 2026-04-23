# test_error_cases.ps1 — test error handling, help output, and IPC robustness
#
# Usage:  powershell -ExecutionPolicy Bypass -File test_error_cases.ps1
#
param([switch]$Verbose)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\cli_test_helpers.ps1"

Write-Host "========================================" -ForegroundColor White
Write-Host "  raddbg CLI error/edge case tests" -ForegroundColor White
Write-Host "========================================" -ForegroundColor White

try {
    Start-CliDebugger

    # Clean slate
    Send-Ipc "remove_target all" | Out-Null

    # ================================================================
    # help command
    # ================================================================
    Begin-Test "help command"
    $help = Send-Ipc "help"
    Assert-Contains $help "eval" "help mentions eval"
    Assert-Contains $help "list_targets" "help mentions list_targets"
    Assert-Contains $help "remove_target" "help mentions remove_target"
    Assert-Contains $help "add_target" "help mentions add_target"
    Assert-Contains $help "run" "help mentions run"
    Assert-Contains $help "step_into" "help mentions step_into"
    Assert-Contains $help "exit" "help mentions exit"

    # ================================================================
    # run with no target
    # ================================================================
    Begin-Test "run with no targets loaded"
    $runNoTarget = Send-Ipc "run"
    Assert-Contains $runNoTarget "error" "error when running without targets"

    # ================================================================
    # eval with no arguments
    # ================================================================
    Begin-Test "eval with no arguments"
    $evalEmpty = Send-Ipc "eval"
    Assert-Contains $evalEmpty "error" "eval with no args returns error"

    # ================================================================
    # add_function_breakpoint with no arguments
    # ================================================================
    Begin-Test "add_function_breakpoint with no arguments"
    $bpEmpty = Send-Ipc "add_function_breakpoint"
    Assert-Contains $bpEmpty "error" "breakpoint with no args returns error"

    # ================================================================
    # add_address_breakpoint with no arguments
    # ================================================================
    Begin-Test "add_address_breakpoint with no arguments"
    $abpEmpty = Send-Ipc "add_address_breakpoint"
    Assert-Contains $abpEmpty "error" "address breakpoint with no args returns error"

    # ================================================================
    # remove_target with no arguments
    # ================================================================
    Begin-Test "remove_target with no arguments"
    $rmEmpty = Send-Ipc "remove_target"
    Assert-Contains $rmEmpty "error" "remove_target with no args returns error"

    # ================================================================
    # rapid sequential IPC commands
    # ================================================================
    Begin-Test "rapid sequential IPC (10 commands)"
    $allOk = $true
    for ($i = 0; $i -lt 10; $i++) {
        $r = Send-Ipc "status"
        if (-not ($r -match "processes:")) {
            $allOk = $false
            break
        }
    }
    if ($allOk) {
        Write-Host "    PASS: 10 sequential IPC commands all returned valid responses" -ForegroundColor Green
        $script:PassCount++
    } else {
        Write-Host "    FAIL: some IPC commands returned invalid responses" -ForegroundColor Red
        $script:FailCount++
    }

    # ================================================================
    # unknown command
    # ================================================================
    Begin-Test "unknown command"
    $unknown = Send-Ipc "this_command_does_not_exist"
    # Should not crash; may return empty or error
    Assert-Match $unknown "error:|^$|UserError" "unknown command handled gracefully"

    # ================================================================
    # status is consistent after all error cases
    # ================================================================
    Begin-Test "status still works after error cases"
    $finalStatus = Send-Ipc "status"
    Assert-Contains $finalStatus "processes: 0" "status reports no processes"

} finally {
    Stop-CliDebugger
}

$exitCode = Write-Summary
exit $exitCode
