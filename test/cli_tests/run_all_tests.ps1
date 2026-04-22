# run_all_tests.ps1 — run all raddbg CLI tests and report aggregate results
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File run_all_tests.ps1
#   powershell -ExecutionPolicy Bypass -File run_all_tests.ps1 -Filter "breakpoint"
#   powershell -ExecutionPolicy Bypass -File run_all_tests.ps1 -List
#
param(
    [string]$Filter = "",
    [switch]$List
)

$ErrorActionPreference = "Stop"
$testDir = $PSScriptRoot
$testFiles = Get-ChildItem -Path $testDir -Filter "test_*.ps1" | Sort-Object Name

if ($List) {
    Write-Host "`nAvailable test suites:" -ForegroundColor White
    foreach ($f in $testFiles) {
        $desc = (Select-String -Path $f.FullName -Pattern "^#\s*test_\w+\.ps1\s*[—–-]\s*(.+)" | Select-Object -First 1)
        $label = if ($desc) { $desc.Matches.Groups[1].Value } else { $f.BaseName }
        Write-Host "  $($f.Name)  — $label" -ForegroundColor Cyan
    }
    Write-Host ""
    exit 0
}

if ($Filter) {
    $testFiles = $testFiles | Where-Object { $_.Name -match $Filter }
}

Write-Host ""
Write-Host ("=" * 60) -ForegroundColor White
Write-Host "  raddbg CLI Test Runner" -ForegroundColor White
Write-Host "  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -ForegroundColor DarkGray
Write-Host ("=" * 60) -ForegroundColor White
Write-Host "  Test suites: $($testFiles.Count)" -ForegroundColor White
Write-Host ""

$totalPassed = 0
$totalFailed = 0
$suiteResults = @()
$overallStopwatch = [System.Diagnostics.Stopwatch]::StartNew()

foreach ($testFile in $testFiles) {
    $suiteName = $testFile.BaseName
    Write-Host ("`n" + ("-" * 50)) -ForegroundColor DarkGray
    Write-Host "  Running: $suiteName" -ForegroundColor White
    Write-Host ("-" * 50) -ForegroundColor DarkGray

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $output = & powershell -ExecutionPolicy Bypass -File $testFile.FullName 2>&1
    $ec = $LASTEXITCODE
    $sw.Stop()

    $output | ForEach-Object { Write-Host $_ }

    $passMatches = [regex]::Matches(($output | Out-String), "PASS:")
    $failMatches = [regex]::Matches(($output | Out-String), "FAIL:")
    $passed = $passMatches.Count
    $failed = $failMatches.Count

    $status = if ($ec -eq 0) { "PASSED" } else { "FAILED" }
    $color = if ($ec -eq 0) { "Green" } else { "Red" }

    $suiteResults += [PSCustomObject]@{
        Suite    = $suiteName
        Status   = $status
        Passed   = $passed
        Failed   = $failed
        Duration = "$([Math]::Round($sw.Elapsed.TotalSeconds, 1))s"
    }
    $totalPassed += $passed
    $totalFailed += $failed
}

$overallStopwatch.Stop()

Write-Host "`n"
Write-Host ("=" * 60) -ForegroundColor White
Write-Host "  AGGREGATE RESULTS" -ForegroundColor White
Write-Host ("=" * 60) -ForegroundColor White
Write-Host ""

foreach ($r in $suiteResults) {
    $color = if ($r.Status -eq "PASSED") { "Green" } else { "Red" }
    Write-Host ("  {0,-30} {1,-8} {2} passed, {3} failed  ({4})" -f $r.Suite, $r.Status, $r.Passed, $r.Failed, $r.Duration) -ForegroundColor $color
}

Write-Host ""
$total = $totalPassed + $totalFailed
if ($totalFailed -eq 0) {
    Write-Host "  ALL PASSED: $totalPassed/$total assertions in $($suiteResults.Count) suites ($([Math]::Round($overallStopwatch.Elapsed.TotalSeconds, 1))s)" -ForegroundColor Green
} else {
    Write-Host "  RESULT: $totalPassed passed, $totalFailed failed ($total total) in $($suiteResults.Count) suites ($([Math]::Round($overallStopwatch.Elapsed.TotalSeconds, 1))s)" -ForegroundColor Red
}
Write-Host ("=" * 60) -ForegroundColor White
Write-Host ""

exit $totalFailed
