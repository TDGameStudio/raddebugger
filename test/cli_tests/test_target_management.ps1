# test_target_management.ps1 — test list_targets / remove_target / add_target edge cases
#
# Usage:  powershell -ExecutionPolicy Bypass -File test_target_management.ps1
#
param([switch]$Verbose)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\cli_test_helpers.ps1"

Write-Host "========================================" -ForegroundColor White
Write-Host "  raddbg CLI target management tests" -ForegroundColor White
Write-Host "========================================" -ForegroundColor White

try {
    Start-CliDebugger

    # ----------------------------------------------------------------
    Begin-Test "list_targets on fresh session"
    $r = Send-Ipc "list_targets"
    # May have leftover targets from previous raddbg sessions (persisted in cfg).
    # After remove_target all, it should be empty.
    Send-Ipc "remove_target all" | Out-Null
    $r = Send-Ipc "list_targets"
    Assert-Contains $r "(no targets configured)" "empty after remove_target all"

    # ----------------------------------------------------------------
    Begin-Test "add_target returns cfg ID"
    $id1 = Send-Ipc "add_target $script:HelloDebugExe"
    Assert-Match $id1 '^\$[0-9a-fA-F]+$' "returns hex ID prefixed with dollar"

    # ----------------------------------------------------------------
    Begin-Test "list_targets shows added target"
    $list = Send-Ipc "list_targets"
    Assert-Contains $list "hello_debug" "target exe path visible"
    Assert-Contains $list "enabled" "target is enabled"

    # ----------------------------------------------------------------
    Begin-Test "add second target"
    $id2 = Send-Ipc "add_target $script:DebugVarsExe"
    Assert-Match $id2 '^\$[0-9a-fA-F]+$' "second target ID returned"
    $list2 = Send-Ipc "list_targets"
    Assert-Contains $list2 "hello_debug" "first target still listed"
    Assert-Contains $list2 "debug_vars" "second target listed"

    # ----------------------------------------------------------------
    Begin-Test "remove_target by ID"
    $hexId = $id1.Substring(1)  # strip leading $
    $rmResult = Send-Ipc "remove_target `$$hexId"
    Assert-Contains $rmResult "ok: removed target" "single remove acknowledged"
    $list3 = Send-Ipc "list_targets"
    Assert-NotContains $list3 "hello_debug" "first target gone after remove"
    Assert-Contains $list3 "debug_vars" "second target still present"

    # ----------------------------------------------------------------
    Begin-Test "remove_target all"
    Send-Ipc "add_target $script:HelloDebugExe" | Out-Null
    Send-Ipc "add_target $script:HelloDebugExe" | Out-Null
    $rmAll = Send-Ipc "remove_target all"
    Assert-Match $rmAll 'removed \d+ target' "remove all acknowledged"
    $list4 = Send-Ipc "list_targets"
    Assert-Contains $list4 "(no targets configured)" "all targets removed"

    # ----------------------------------------------------------------
    Begin-Test "remove_target with no argument"
    $errNoArg = Send-Ipc "remove_target"
    Assert-Contains $errNoArg "error:" "error returned for missing arg"

    # ----------------------------------------------------------------
    Begin-Test "remove_target with invalid ID"
    $errBadId = Send-Ipc "remove_target `$ffff"
    Assert-Contains $errBadId "error:" "error returned for invalid ID"
    Assert-Contains $errBadId "not found" "not found message"

    # ----------------------------------------------------------------
    Begin-Test "add_target with nonexistent path"
    $warnResult = Send-Ipc "add_target C:\nonexistent\fake_program.exe"
    # Should still return an ID (target is created) but may warn
    Assert-Match $warnResult '\$[0-9a-fA-F]+' "ID still returned for nonexistent path"

} finally {
    Stop-CliDebugger
}

$exitCode = Write-Summary
exit $exitCode
