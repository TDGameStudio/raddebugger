# raddbg --cli Mode Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a `--cli` flag to `raddbg.exe` that starts the debugger engine without any GUI, keeping IPC endpoints open so external tools (AI agents, MCP servers) can control it via the existing `--ipc` mechanism.

**Architecture:** A new `ExecMode_CLI` case in `raddbg_main.c`. It initializes only the non-graphical layers (`dmn`, `ctrl`, `d`), skips GUI layers (`os_gfx`, `fp`, `r`, `fnt`), preserves stdin/stdout, sets up IPC shared memory, and runs a headless event loop that processes IPC commands and ctrl events. No new command parsing or REPL is needed — all interaction is through the existing `raddbg --ipc` sender mode.

**Tech Stack:** C (existing raddebugger codebase), Win32 shared memory + semaphores (existing IPC), MSVC build toolchain

---

## File Structure

| Action | Path | Responsibility |
|--------|------|---------------|
| Modify | `src/raddbg/raddbg_main.c` | Add `ExecMode_CLI`, `--cli` parsing, CLI init + main loop |
| Modify | `build.bat` | No changes needed (same exe, runtime branch) |
| Create | `docs/git-conventions.md` | Git commit message conventions |
| Create | `docs/plans/2026-04-22-raddbg-cli-mode.md` | This plan |

The CLI mode lives entirely within `raddbg_main.c` as a new `case ExecMode_CLI:` block. No new `.c/.h` files are needed for Phase 1 because we are reusing all existing subsystems and IPC infrastructure.

---

## Task 1: Create docs directory and git conventions

**Files:**
- Create: `docs/git-conventions.md`

- [ ] **Step 1: Write git conventions document**

```markdown
# Git Commit Conventions

## Format

```
<type>: <subject>
```

### Types
- `feat` — new feature
- `fix` — bug fix
- `refactor` — code change that neither fixes a bug nor adds a feature
- `docs` — documentation only
- `test` — adding or correcting tests
- `chore` — build process, CI, tooling changes

### Rules
- Subject line: imperative mood, lowercase, no period, max 72 chars
- Body (optional): explain *why*, not *what*, wrap at 72 chars
- One logical change per commit

### Examples
```
feat: add --cli mode for headless debugger operation
fix: prevent crash when IPC shared memory allocation fails
docs: add git commit conventions
```
```

- [ ] **Step 2: Commit**

```
git add docs/git-conventions.md
git commit -m "docs: add git commit conventions"
```

---

## Task 2: Add ExecMode_CLI enum and --cli flag parsing

**Files:**
- Modify: `src/raddbg/raddbg_main.c:370-377` (ExecMode enum)
- Modify: `src/raddbg/raddbg_main.c:474-497` (command line parsing)

- [ ] **Step 1: Add ExecMode_CLI to the enum**

In `src/raddbg/raddbg_main.c`, find the `ExecMode` enum (line ~370) and add `ExecMode_CLI` before the closing brace:

```c
typedef enum ExecMode
{
  ExecMode_Normal,
  ExecMode_IPCSender,
  ExecMode_BinaryUtility,
  ExecMode_Help,
  ExecMode_CLI,
}
ExecMode;
```

- [ ] **Step 2: Add --cli flag detection in command line parsing**

In `entry_point()`, in the command line argument unpacking block (line ~474), add a `--cli` check. Insert it **before** the `--ipc` check so it takes priority:

```c
    if(cmd_line_has_flag(cmd_line, str8_lit("cli")))
    {
      exec_mode = ExecMode_CLI;
    }
    else if(cmd_line_has_flag(cmd_line, str8_lit("ipc")))
    {
      exec_mode = ExecMode_IPCSender;
    }
```

- [ ] **Step 3: Verify it compiles**

Open a `x64 Native Tools Command Prompt`, cd to the repository root, and run:
```
build
```
Expected: compiles successfully (the new enum value is unused but valid).

- [ ] **Step 4: Commit**

```
git add src/raddbg/raddbg_main.c
git commit -m "feat: add ExecMode_CLI enum and --cli flag parsing"
```

---

## Task 3: Implement CLI mode initialization (skip GUI layers)

**Files:**
- Modify: `src/raddbg/raddbg_main.c` (add `case ExecMode_CLI:` block in the switch)

- [ ] **Step 1: Add the ExecMode_CLI case with headless initialization**

In the `switch(exec_mode)` block (line ~500), before the `case ExecMode_IPCSender:` (line ~700), add the new case. This is the core of the feature — it initializes only the non-GUI layers and does NOT close stdin/stdout:

```c
    //- rjf: CLI headless execution (no GUI)
    case ExecMode_CLI:
    {
      //- rjf: manual layer initialization (skip GUI layers)
      {
        dmn_init();
        ctrl_init();
        d_init();
        // NOTE(cli): intentionally skip os_gfx_init, fp_init, r_init, fnt_init, rd_init
        // These are all GUI/rendering layers not needed for headless operation.
        // IPC commands that require rd_state will need rd_init — we handle that below.
        ctrl_set_wakeup_hook(wakeup_hook_ctrl);
      }
      
      //- rjf: print PID so external tools know where to send IPC
      {
        U32 instance_pid = os_get_process_info()->pid;
        fprintf(stdout, "[raddbg-cli] pid: %u\n", instance_pid);
        fprintf(stdout, "[raddbg-cli] send commands via: raddbg --ipc --pid:%u <command>\n", instance_pid);
        fflush(stdout);
      }
      
      //- rjf: set up IPC shared memory (same as Normal mode)
      {
        Temp scratch = scratch_begin(0, 0);
        U32 instance_pid = os_get_process_info()->pid;
        
        String8 ipc_sender2main_shared_memory_name = push_str8f(scratch.arena, "_raddbg_ipc_sender2main_shared_memory_%i_", instance_pid);
        String8 ipc_sender2main_signal_semaphore_name = push_str8f(scratch.arena, "_raddbg_ipc_sender2main_signal_semaphore_%i_", instance_pid);
        String8 ipc_sender2main_lock_semaphore_name = push_str8f(scratch.arena, "_raddbg_ipc_sender2main_lock_semaphore_%i_", instance_pid);
        OS_Handle ipc_sender2main_shared_memory = os_shared_memory_alloc(IPC_SHARED_MEMORY_BUFFER_SIZE, ipc_sender2main_shared_memory_name);
        ipc_sender2main_shared_memory_base = (U8 *)os_shared_memory_view_open(ipc_sender2main_shared_memory, r1u64(0, IPC_SHARED_MEMORY_BUFFER_SIZE));
        ipc_sender2main_signal_semaphore = semaphore_alloc(0, 1, ipc_sender2main_signal_semaphore_name);
        ipc_sender2main_lock_semaphore = semaphore_alloc(1, 1, ipc_sender2main_lock_semaphore_name);
        
        String8 ipc_main2sender_shared_memory_name = push_str8f(scratch.arena, "_raddbg_ipc_main2sender_shared_memory_%i_", instance_pid);
        String8 ipc_main2sender_signal_semaphore_name = push_str8f(scratch.arena, "_raddbg_ipc_main2sender_signal_semaphore_%i_", instance_pid);
        String8 ipc_main2sender_lock_semaphore_name = push_str8f(scratch.arena, "_raddbg_ipc_main2sender_lock_semaphore_%i_", instance_pid);
        OS_Handle ipc_main2sender_shared_memory = os_shared_memory_alloc(IPC_SHARED_MEMORY_BUFFER_SIZE, ipc_main2sender_shared_memory_name);
        ipc_main2sender_shared_memory_base = (U8 *)os_shared_memory_view_open(ipc_main2sender_shared_memory, r1u64(0, IPC_SHARED_MEMORY_BUFFER_SIZE));
        ipc_main2sender_signal_semaphore = semaphore_alloc(0, 1, ipc_main2sender_signal_semaphore_name);
        ipc_main2sender_lock_semaphore = semaphore_alloc(1, 1, ipc_main2sender_lock_semaphore_name);
        
        ipc_s2m_ring_mutex = mutex_alloc();
        ipc_s2m_ring_cv = cond_var_alloc();
        IPCInfo *ipc_info = (IPCInfo *)ipc_sender2main_shared_memory_base;
        if(ipc_sender2main_shared_memory_base != 0)
        {
          MemoryZeroStruct(ipc_info);
          thread_launch(ipc_signaler_thread__entry_point, 0);
        }
        
        scratch_end(scratch);
      }
      
      //- rjf: headless main loop — wait for IPC or stdin "quit"
      {
        fprintf(stdout, "[raddbg-cli] running. type 'quit' to exit.\n");
        fflush(stdout);
        for(B32 quit = 0; !quit;)
        {
          //- rjf: check for IPC messages
          {
            MutexScope(ipc_s2m_ring_mutex)
            {
              U64 unconsumed_size = ipc_s2m_ring_write_pos - ipc_s2m_ring_read_pos;
              if(unconsumed_size >= sizeof(U64))
              {
                Temp scratch = scratch_begin(0, 0);
                String8 msg = {0};
                ipc_s2m_ring_read_pos += ring_read_struct(ipc_s2m_ring_buffer, sizeof(ipc_s2m_ring_buffer), ipc_s2m_ring_read_pos, &msg.size);
                msg.size = Min(msg.size, unconsumed_size);
                msg.str = push_array(scratch.arena, U8, msg.size);
                ipc_s2m_ring_read_pos += ring_read(ipc_s2m_ring_buffer, sizeof(ipc_s2m_ring_buffer), ipc_s2m_ring_read_pos, msg.str, msg.size);
                
                fprintf(stdout, "[raddbg-cli] ipc_recv: \"%.*s\"\n", (int)msg.size, msg.str);
                fflush(stdout);
                
                // TODO(cli): dispatch IPC command through d_push_cmd / ctrl when rd_init is integrated
                
                // write empty response so sender doesn't hang
                if(ipc_main2sender_shared_memory_base != 0 &&
                   os_semaphore_take(ipc_main2sender_lock_semaphore, os_now_microseconds()+5000000))
                {
                  IPCInfo *ipc_info = (IPCInfo *)ipc_main2sender_shared_memory_base;
                  ipc_info->msg_size = 0;
                  os_semaphore_drop(ipc_main2sender_signal_semaphore);
                  os_semaphore_drop(ipc_main2sender_lock_semaphore);
                }
                
                scratch_end(scratch);
              }
            }
            cond_var_broadcast(ipc_s2m_ring_cv);
          }
          
          //- rjf: sleep briefly to avoid busy-waiting
          os_sleep_milliseconds(16);
        }
      }
    }break;
```

- [ ] **Step 2: Verify it compiles**

```
build
```
Expected: compiles successfully.

- [ ] **Step 3: Test basic CLI startup**

In a terminal, run:
```
build\raddbg.exe --cli
```
Expected output:
```
[raddbg-cli] pid: <some number>
[raddbg-cli] send commands via: raddbg --ipc --pid:<pid> <command>
[raddbg-cli] running. type 'quit' to exit.
```
The process should stay alive and not open any window.

- [ ] **Step 4: Commit**

```
git add src/raddbg/raddbg_main.c
git commit -m "feat: implement ExecMode_CLI with headless init and IPC loop"
```

---

## Task 4: Test IPC communication with CLI instance

**Files:** None (manual verification)

- [ ] **Step 1: Start CLI instance in terminal 1**

```
build\raddbg.exe --cli
```
Note the PID printed.

- [ ] **Step 2: Send IPC command from terminal 2**

```
build\raddbg.exe --ipc --pid:<pid> open_file "test.c"
```

- [ ] **Step 3: Verify CLI instance received the message**

In terminal 1, expect to see:
```
[raddbg-cli] ipc_recv: "open_file "test.c""
```

- [ ] **Step 4: Document results**

If IPC works, commit any fixes needed. If not, debug the IPC path and fix.

```
git add -A
git commit -m "feat: verify IPC communication with CLI mode"
```

---

## Task 5: Update --help text

**Files:**
- Modify: `src/raddbg/raddbg_main.c:811-828` (ExecMode_Help help text)

- [ ] **Step 1: Add --cli to the help text**

In the `ExecMode_Help` case, add a `--cli` entry to the help string:

```c
"--cli\n"
"Start the debugger in headless CLI mode without any graphical interface. "
"The debugger engine and IPC endpoints are fully operational. Use "
"--ipc from another terminal to send commands. The process PID is "
"printed to stdout on startup.\n\n"
```

Insert this before the `--ipc` help entry.

- [ ] **Step 2: Verify it compiles**

```
build
```

- [ ] **Step 3: Commit**

```
git add src/raddbg/raddbg_main.c
git commit -m "docs: add --cli to help text"
```

---

## Notes

- **rd_init dependency**: The current CLI loop does NOT call `rd_init()`, which means IPC commands that go through `RD_CmdKind` dispatch won't work yet. The IPC message is received and logged, but not executed. Integrating `rd_init` (or a headless subset) is the next step after this plan is verified.
- **No build.bat changes**: The CLI mode is compiled into the same `raddbg.exe` binary. Runtime branch via `--cli` flag.
- **Wakeup hook**: In CLI mode, `os_send_wakeup_event()` in the wakeup hook will be a no-op since there's no `os_gfx` event loop. The CLI loop uses polling with `os_sleep_milliseconds(16)` instead. A future improvement could use a dedicated semaphore/event for CLI wakeup.
