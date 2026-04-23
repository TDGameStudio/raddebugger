# cli_test_helpers.ps1 — shared helpers for raddbg CLI IPC tests

$script:RaddbgExe = "$PSScriptRoot\..\..\build\raddbg.exe"
$script:HelloDebugExe = "$PSScriptRoot\..\hello_debug\hello_debug.exe"
$script:DebugVarsExe = "$PSScriptRoot\..\debug_vars\debug_vars.exe"
$script:CliPid = $null
$script:CliProcess = $null
$script:PassCount = 0
$script:FailCount = 0
$script:TestName = ""

function Start-CliDebugger {
    param([int]$WaitSeconds = 5)

    $script:CliProcess = Start-Process -FilePath $script:RaddbgExe -ArgumentList "--cli" -PassThru
    $script:CliPid = $script:CliProcess.Id
    Start-Sleep -Seconds $WaitSeconds

    $running = Get-Process -Id $script:CliPid -ErrorAction SilentlyContinue
    if (-not $running) {
        throw "CLI debugger (PID $($script:CliPid)) failed to start or died within ${WaitSeconds}s"
    }
    Write-Host "  [setup] CLI debugger started (PID $($script:CliPid))" -ForegroundColor DarkGray
}

function Stop-CliDebugger {
    if ($script:CliPid) {
        Stop-Process -Id $script:CliPid -Force -ErrorAction SilentlyContinue 2>$null
        Start-Sleep -Milliseconds 500
        $script:CliPid = $null
        $script:CliProcess = $null
    }
}

function Send-Ipc {
    param([string]$Command, [int]$TimeoutMs = 10000)

    # raddbg.exe is a /SUBSYSTEM:WINDOWS app — PowerShell's & operator cannot
    # capture its stdout. We must use ProcessStartInfo with explicit pipe
    # redirection so the C runtime's fwrite(stdout) has a real handle.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:RaddbgExe
    $psi.Arguments = "--ipc --pid:$($script:CliPid) $Command"
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEnd()
    if (-not $proc.WaitForExit($TimeoutMs)) {
        try { $proc.Kill() } catch {}
    }
    return $stdout.Trim()
}

function Send-IpcAndWait {
    param([string]$Command, [int]$SleepMs = 1500)

    $result = Send-Ipc $Command
    Start-Sleep -Milliseconds $SleepMs
    return $result
}

function Assert-Contains {
    param([string]$Actual, [string]$Expected, [string]$Message = "")

    $label = if ($Message) { $Message } else { "should contain '$Expected'" }
    if ($Actual -match [regex]::Escape($Expected)) {
        Write-Host "    PASS: $label" -ForegroundColor Green
        $script:PassCount++
    } else {
        Write-Host "    FAIL: $label" -ForegroundColor Red
        Write-Host "      expected to contain: $Expected" -ForegroundColor Yellow
        Write-Host "      actual: $($Actual.Substring(0, [Math]::Min(200, $Actual.Length)))" -ForegroundColor Yellow
        $script:FailCount++
    }
}

function Assert-Match {
    param([string]$Actual, [string]$Pattern, [string]$Message = "")

    $label = if ($Message) { $Message } else { "should match /$Pattern/" }
    if ($Actual -match $Pattern) {
        Write-Host "    PASS: $label" -ForegroundColor Green
        $script:PassCount++
    } else {
        Write-Host "    FAIL: $label" -ForegroundColor Red
        Write-Host "      pattern: $Pattern" -ForegroundColor Yellow
        Write-Host "      actual: $($Actual.Substring(0, [Math]::Min(200, $Actual.Length)))" -ForegroundColor Yellow
        $script:FailCount++
    }
}

function Wait-Stopped {
    param([int]$MaxWaitMs = 8000, [int]$IntervalMs = 400)

    $elapsed = 0
    while ($elapsed -lt $MaxWaitMs) {
        $status = Send-Ipc "status"
        if ($status -match "running: no" -and $status -match "processes: 1") { return $status }
        if ($status -match "processes: 0") { return $status }
        Start-Sleep -Milliseconds $IntervalMs
        $elapsed += $IntervalMs
    }
    return (Send-Ipc "status")
}

function Wait-ProcessExit {
    param([int]$MaxWaitMs = 10000, [int]$IntervalMs = 400)

    $elapsed = 0
    while ($elapsed -lt $MaxWaitMs) {
        $status = Send-Ipc "status"
        if ($status -match "processes: 0") { return $status }
        if ($status -match "running: no") {
            Send-Ipc "run" | Out-Null
            Start-Sleep -Milliseconds $IntervalMs
            $elapsed += $IntervalMs
            continue
        }
        Start-Sleep -Milliseconds $IntervalMs
        $elapsed += $IntervalMs
    }
    return (Send-Ipc "status")
}

function Run-ToFunction {
    param([string]$FunctionName, [int]$MaxRetries = 12)

    for ($i = 0; $i -lt $MaxRetries; $i++) {
        $status = Send-Ipc "status"
        if ($status -match "processes: 0") { return $null }
        if ($status -match "running: no") {
            $bt = Send-Ipc "bt"
            if ($bt -match "!$FunctionName") { return $bt }
            Send-IpcAndWait "run" 800
        } else {
            Start-Sleep -Milliseconds 600
        }
    }
    return $null
}

function Assert-NotContains {
    param([string]$Actual, [string]$Unexpected, [string]$Message = "")

    $label = if ($Message) { $Message } else { "should NOT contain '$Unexpected'" }
    if ($Actual -match [regex]::Escape($Unexpected)) {
        Write-Host "    FAIL: $label" -ForegroundColor Red
        $script:FailCount++
    } else {
        Write-Host "    PASS: $label" -ForegroundColor Green
        $script:PassCount++
    }
}

function Begin-Test {
    param([string]$Name)
    $script:TestName = $Name
    Write-Host "`n  [$Name]" -ForegroundColor Cyan
}

function Assert-GreaterThan {
    param([int]$Actual, [int]$Threshold, [string]$Message = "")

    $label = if ($Message) { $Message } else { "$Actual should be > $Threshold" }
    if ($Actual -gt $Threshold) {
        Write-Host "    PASS: $label ($Actual > $Threshold)" -ForegroundColor Green
        $script:PassCount++
    } else {
        Write-Host "    FAIL: $label (got $Actual, expected > $Threshold)" -ForegroundColor Red
        $script:FailCount++
    }
}

function Wait-Running {
    param([int]$MaxWaitMs = 8000, [int]$IntervalMs = 400)

    $elapsed = 0
    while ($elapsed -lt $MaxWaitMs) {
        $status = Send-Ipc "status"
        if ($status -match "running: yes") { return $status }
        if ($status -match "processes: 0") { return $status }
        Start-Sleep -Milliseconds $IntervalMs
        $elapsed += $IntervalMs
    }
    return (Send-Ipc "status")
}

function Kill-Debuggee {
    Send-Ipc "kill_all" | Out-Null
    Start-Sleep -Milliseconds 1000
}

function Write-Summary {
    $total = $script:PassCount + $script:FailCount
    Write-Host "`n" + ("=" * 50)
    if ($script:FailCount -eq 0) {
        Write-Host "  ALL PASSED: $($script:PassCount)/$total tests" -ForegroundColor Green
    } else {
        Write-Host "  RESULT: $($script:PassCount) passed, $($script:FailCount) failed (total $total)" -ForegroundColor Red
    }
    Write-Host ("=" * 50)
    return $script:FailCount
}
