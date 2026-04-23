# test_set_variable.ps1 — CLI tests for the `set` command (writing values to target memory)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\cli_test_helpers.ps1"

Write-Host "========================================"
Write-Host "  raddbg CLI set variable tests"
Write-Host "========================================"

$exitCode = 0
try {
    # ================================================================
    # Session 1: set global integer, verify read-back
    # ================================================================
    Start-CliDebugger
    Send-Ipc "add_target $script:DebugVarsExe" | Out-Null
    Send-Ipc "add_function_breakpoint main" | Out-Null
    Send-IpcAndWait "launch_and_run" 3000
    Wait-Stopped | Out-Null

    # Step well past local declarations (main starts at line 106,
    # local_x=123 is at line 114, printf at line 118). 8 steps should
    # land us past all initializers.
    for ($s = 0; $s -lt 8; $s++) {
        Send-IpcAndWait "step_over" 800
        Wait-Stopped | Out-Null
    }

    Begin-Test "set global integer g_counter"
    $before = Send-Ipc "eval g_counter"
    Assert-Contains $before "100" "g_counter starts at 100"

    $setResult = Send-Ipc "set g_counter 999"
    Assert-Contains $setResult "set ok" "set command succeeded"
    Assert-Contains $setResult "999" "set returned new value 999"

    $after = Send-Ipc "eval g_counter"
    Assert-Contains $after "999" "eval confirms g_counter = 999 after set"

    # ================================================================
    # set local integer variable
    # ================================================================
    Begin-Test "set local integer local_x"
    $beforeLx = Send-Ipc "eval local_x"
    Assert-Contains $beforeLx "123" "local_x starts at 123"

    $setLx = Send-Ipc "set local_x 456"
    Assert-Contains $setLx "set ok" "set local_x succeeded"
    Assert-Contains $setLx "456" "set returned new value 456"

    $afterLx = Send-Ipc "eval local_x"
    Assert-Contains $afterLx "456" "eval confirms local_x = 456 after set"

    # ================================================================
    # set with '=' separator syntax
    # ================================================================
    Begin-Test "set with = separator"
    $setEq = Send-Ipc "set g_counter = 777"
    Assert-Contains $setEq "set ok" "set g_counter = 777 succeeded"
    Assert-Contains $setEq "777" "set returned 777"

    # ================================================================
    # error: set with no arguments
    # ================================================================
    Begin-Test "set with no arguments"
    $setNoArgs = Send-Ipc "set"
    Assert-Contains $setNoArgs "error" "set with no args returns error"

    # ================================================================
    # error: set with only variable name (no value)
    # ================================================================
    Begin-Test "set with missing value"
    $setNoVal = Send-Ipc "set g_counter"
    Assert-Contains $setNoVal "error" "set with no value returns error"

    # ================================================================
    # error: set on a non-assignable expression
    # ================================================================
    Begin-Test "set on non-l-value"
    $setExpr = Send-Ipc "set 1+2 999"
    Assert-Contains $setExpr "error" "set on literal expression returns error"

    # ================================================================
    # set global, then run and verify the target sees the new value
    # ================================================================
    Begin-Test "set g_wait to break wait loop"

    # g_wait controls the while(g_wait) loop in debug_vars.c:133
    # Setting it to 0 should make the program exit the loop and terminate
    Send-Ipc "set g_wait 0" | Out-Null
    Send-Ipc "run" | Out-Null
    $exitStatus = Wait-ProcessExit 15000
    Assert-Contains $exitStatus "processes: 0" "process exited after setting g_wait=0"

    Stop-CliDebugger

    # ================================================================
    # Session 2: set float and verify
    # ================================================================
    Start-CliDebugger
    Send-Ipc "add_target $script:DebugVarsExe" | Out-Null
    Send-Ipc "add_function_breakpoint main" | Out-Null
    Send-IpcAndWait "launch_and_run" 3000
    Wait-Stopped | Out-Null

    for ($s = 0; $s -lt 8; $s++) {
        Send-IpcAndWait "step_over" 800
        Wait-Stopped | Out-Null
    }

    Begin-Test "set float local_f"
    $setFloat = Send-Ipc "set local_f 9.5"
    Assert-Contains $setFloat "set ok" "set local_f succeeded"

    $afterFloat = Send-Ipc "eval local_f"
    Assert-Match $afterFloat "9\.5" "eval confirms local_f ~ 9.5"

    # ================================================================
    # help lists set command
    # ================================================================
    Begin-Test "help mentions set command"
    $help = Send-Ipc "help"
    Assert-Contains $help "set" "help output includes set"

    Stop-CliDebugger

} catch {
    Write-Host "  ERROR: $_" -ForegroundColor Red
    $exitCode = 1
} finally {
    Stop-CliDebugger
}

$failCount = Write-Summary
if ($failCount -gt 0 -or $exitCode -ne 0) { exit 1 }
exit 0
