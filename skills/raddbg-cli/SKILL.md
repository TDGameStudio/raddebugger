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

All commands below can be sent via `--ipc`. Commands marked **(custom)** are
CLI-specific handlers with structured output. The rest are built-in commands
from `rd_cmd_kind_info_table` (100 IPC-documented commands total in
`src/raddbg/generated/raddbg.meta.c`).

### Query Commands (custom CLI handlers)

| Command | Description |
|---------|-------------|
| `status` | Process count, running state, target list |
| `eval <expr>` | Evaluate expression at current thread/frame |
| `set <var> <value>` | Write value to variable in target process (e.g. `set g_counter 999`) |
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
| `list_targets` | **(custom)** Show all targets with ID, exe, enabled state |
| `remove_target <$id\|all>` | **(custom)** Remove one target by hex ID or all |
| `select_target --cfg:<id>` | Select an active target |
| `enable_target --cfg:<id>` | Enable a target |
| `disable_target --cfg:<id>` | Disable a target |

### Breakpoints

| Command | Description |
|---------|-------------|
| `add_function_breakpoint <name>` | **(custom)** Set breakpoint on function, returns `$<bp-id>` |
| `add_address_breakpoint <expr>` | **(custom)** Set breakpoint on address expression |
| `add_breakpoint` | Place breakpoint at file:line, address, or symbol |
| `toggle_breakpoint` | Place or remove breakpoint at a location |
| `enable_breakpoint --cfg:<id>` | Enable a breakpoint |
| `disable_breakpoint --cfg:<id>` | Disable a breakpoint |
| `clear_breakpoints` | Remove all breakpoints |
| `list_breakpoints` | List all breakpoints |
| `add_watch_pin` | Place a watch pin at a location |

### Execution Control

| Command | Description |
|---------|-------------|
| `run` | Run all targets (starts if not yet started) |
| `continue` | Continue executing all attached processes |
| `halt` | Halt all attached processes |
| `step_into` | Step into (source line or instruction) |
| `step_over` | Step over (source line or instruction) |
| `step_out` | Step out of current function |
| `step_into_inst` | Step into at instruction level |
| `step_over_inst` | Step over at instruction level |
| `step_into_line` | Step into at source line level |
| `step_over_line` | Step over at source line level |
| `run_to_line` | Run until a particular source line |
| `set_thread_ip <addr>` | Set thread instruction pointer to address |
| `set_next_statement` | Set thread IP to cursor position |
| `restart` | Kill all, then relaunch active targets |
| `kill --process:<id>` | Kill a specific attached process |
| `kill_all` | Kill all attached processes |
| `launch_and_run --cfg:<id>` | Launch target and run |
| `launch_and_step_into --cfg:<id>` | Launch target and break at entry |
| `attach --pid:<pid>` | Attach to running process on local machine |
| `detach --process:<id>` | Detach from attached process |
| `exit` | Quit the CLI debugger |

### Thread / Process Control

| Command | Description |
|---------|-------------|
| `select_thread` | Select a thread |
| `select_unwind <n>` | Select unwind frame number |
| `up_one_frame` | Select call stack frame above current |
| `down_one_frame` | Select call stack frame below current |
| `freeze_thread` | Freeze (suspend) a thread |
| `thaw_thread` | Thaw (resume) a thread |
| `freeze_process` | Freeze a process |
| `thaw_process` | Thaw a process |
| `freeze_machine` | Freeze a machine |
| `thaw_machine` | Thaw a machine |
| `freeze_local_machine` | Freeze the local machine |
| `thaw_local_machine` | Thaw the local machine |

### Navigation & Search

| Command | Description |
|---------|-------------|
| `goto_name <symbol>` | Search for symbol/file in debug info, jump to it |
| `goto_address <addr>` | Jump to address in memory/disassembly view |
| `goto_line <n>` | Jump to line number in current file |
| `find_thread` | Jump to a thread in source/disassembly |
| `find_selected_thread` | Jump to selected thread |
| `find_code_location` | Find source location by file/line/column |
| `go_to_disassembly` | Go to disassembly for a source line |
| `go_to_source` | Go to source for a disassembly line |

### Debug Info & Project

| Command | Description |
|---------|-------------|
| `load_debug_info` | Load a debug info file |
| `unload_debug_info` | Unload a debug info file |
| `open_user` | Open a user settings file |
| `open_project` | Open a project file |
| `save_user` | Save user settings to file |
| `save_project` | Save project data to file |
| `write_user_data` | Write user data to active user file |
| `write_project_data` | Write project data to active project file |
| `set_current_path <path>` | Set debugger's current working path |
| `open <file>` | Open a file |
| `clear_output` | Clear all output |
| `log_marker` | Log a marker in the application log |

### Watch Expressions

| Command | Description |
|---------|-------------|
| `toggle_watch_expr` | Add/remove expression in watch view |
| `toggle_watch_expr_at_cursor` | Add/remove watch for text at cursor |
| `toggle_watch_expr_at_mouse` | Add/remove watch for text at mouse |

### Misc / System

| Command | Description |
|---------|-------------|
| `register_as_jit_debugger` | Register raddbg as OS JIT debugger |
| `open_event_buffer` | Open event buffer for external processing |
| `close_event_buffer` | Close an event buffer |
| `run_command <name>` | Run a named command from the palette |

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
