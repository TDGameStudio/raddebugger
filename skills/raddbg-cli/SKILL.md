---
name: raddbg-cli
description: >-
  Operate the raddebugger headless CLI mode via IPC to debug native executables.
  Use when the user asks to attach, launch, set breakpoints, inspect variables,
  read memory, or control execution of a target process through the raddbg CLI.
---

# raddbg CLI Debugger

Headless debugging interface for raddebugger. The CLI instance runs as a
background process; commands are sent via a separate IPC invocation.

## Architecture

```
raddbg.exe --cli              # long-running CLI host (no GUI)
raddbg.exe --ipc --pid:<PID> <command>   # send one command, print response
```

The IPC sender writes the command into a shared-memory ring buffer, signals a
semaphore, and blocks until the CLI host replies (up to 10 s timeout). The CLI
host processes the command during its next frame tick and writes the response
back through a second shared-memory region.

Log files are written to `log/raddbg_cli_<YYYYMMDD>_<HHMMSS>_<PID>.log`.

## Typical Workflow

```powershell
# 1. Start CLI host
$cli = Start-Process .\build\raddbg.exe -ArgumentList "--cli" -PassThru
$PID = $cli.Id           # e.g. 12345

# 2. Helper function (raddbg is /SUBSYSTEM:WINDOWS, needs explicit pipe)
function Send-Ipc {
    param([string]$Cmd)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName  = ".\build\raddbg.exe"
    $psi.Arguments = "--ipc --pid:$PID $Cmd"
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $p.StandardOutput.ReadToEnd().Trim()
    $p.WaitForExit(10000) | Out-Null
}

# 3. Add target and launch
Send-Ipc "add_target C:\path\to\app.exe"   # returns $<hex-id>
Send-Ipc "launch_and_run --cfg:`$<id>"

# 4. After breakpoint hit
Send-Ipc "bt"
Send-Ipc "list_locals"
Send-Ipc "eval some_variable"
Send-Ipc "run"

# 5. Cleanup
Send-Ipc "exit"
```

> **Important**: Because raddbg.exe is a Windows GUI subsystem app, you
> **cannot** capture its stdout with PowerShell's `&` operator. Always use
> `ProcessStartInfo` with `RedirectStandardOutput = $true`.

## Command Reference

### Query Commands (synchronous response)

| Command | Description |
|---------|-------------|
| `status` | Process count, running state, target list |
| `eval <expr>` | Evaluate expression at current thread/frame |
| `list_locals` | Local variables in current frame |
| `bt` / `backtrace` | Call stack of current thread |
| `list_threads` | All threads with TID and name |
| `list_modules` | Loaded modules with address range |
| `regs` / `list_registers` | Register values (rip, rsp, rax, ...) |
| `read_memory <addr> [size]` | Hex dump of `size` bytes at `addr` (default 64) |
| `select_thread <tid>` | Switch active thread |
| `select_frame <idx>` | Switch stack frame index |
| `help` | Print command list |

### Target Management

| Command | Description |
|---------|-------------|
| `add_target <exe>` | Add debug target, returns `$<hex-id>` |
| `list_targets` | Show all targets with ID, exe, enabled state |
| `remove_target <$id\|all>` | Remove one target by hex ID or all |

### Breakpoints

| Command | Description |
|---------|-------------|
| `add_function_breakpoint <name>` | Set breakpoint on function, returns `$<bp-id>` |
| `add_address_breakpoint <expr>` | Set breakpoint on address expression |
| `list_breakpoints` | Show all breakpoints |
| `toggle_breakpoint --cfg:<id>` | Enable/disable a breakpoint |

### Execution Control

| Command | Description |
|---------|-------------|
| `run` | Resume execution |
| `halt` | Break into a running process |
| `step_into` | Step into next call |
| `step_over` | Step over current line |
| `step_out` | Step out of current function |
| `restart` | Kill and relaunch the target |
| `kill_all` | Terminate all debugged processes |
| `launch_and_run --cfg:<id>` | Launch target and run |
| `launch_and_step_into --cfg:<id>` | Launch target and break at entry |
| `attach --pid:<pid>` | Attach to running process |
| `detach` | Detach from process |
| `exit` | Quit the CLI debugger |

### Async Events

The CLI host prints these to its log and IPC response when they occur:

- `[event] stopped cause=<reason> tid=<id> rip=<addr>` — breakpoint hit or exception
- `[event] process_end exit_code=<code>` — debuggee exited

## Attach to a Running Process

```powershell
Send-Ipc "attach --pid:12345"
# wait for modules to load
Start-Sleep -Seconds 2
Send-Ipc "add_function_breakpoint SomeClass::Method"
Send-Ipc "run"
# ... wait for breakpoint hit ...
Send-Ipc "bt"
Send-Ipc "list_locals"
# before detaching, remove breakpoints to avoid int3 residue
Send-Ipc "remove_target all"   # or toggle off breakpoints
Send-Ipc "detach"
```

## Known Limitations

- **Global variable eval**: `eval g_my_global` may fail with `could not evaluate`
  because debug info is loaded asynchronously. Local variables and arithmetic
  expressions work reliably.
- **IPC is single-command**: Each `--ipc` invocation sends one command and waits
  for one response. For multi-step workflows, call Send-Ipc sequentially.
- **Detach with active breakpoints**: Always clear breakpoints before detaching
  from a process to avoid leaving `int3` patches in target memory.

## Test Infrastructure

Tests live in `test/cli_tests/`. Run the full suite:

```powershell
powershell -ExecutionPolicy Bypass -File test/cli_tests/run_all_tests.ps1
```

Test targets:
- `test/hello_debug/` — basic functions, recursion, structs
- `test/debug_vars/` — globals, threads, deep stack, volatile wait loop

Key source files:
- `src/raddbg/raddbg_main.c` — CLI main loop, IPC ring buffer
- `src/raddbg/raddbg_core.c` — command handlers (`RunExternalDriverTextCommand`)
- `src/demon/win32/demon_core_win32.c` — Windows debug API (breakpoints, detach)
- `src/ctrl/ctrl_core.c` — control thread, trap resolution
