# hello_debug — Test Program for raddbg CLI Mode

A simple C program designed to test raddbg's CLI mode debugging capabilities.

## Build

From `x64 Native Tools Command Prompt`:

```
cd test\hello_debug
build.bat
```

Or manually:
```
cl /Zi /Od /nologo /Fe:hello_debug.exe hello_debug.c
```

## Debug Scenarios

The program provides these debugging targets:

| Line | Scenario |
|------|----------|
| `add()` function | Step-into, local variable inspection (`result = a + b`) |
| `for` loop | Loop breakpoint, watch `i` and `sum` change |
| `factorial()` | Recursive call stack depth testing |
| `Student` struct array | Struct/pointer/array memory inspection |
| `--wait` flag | Keeps program alive for attach testing |

## Usage with raddbg --cli

```bash
# Terminal 1: Start CLI debugger
build\raddbg.exe --cli

# Terminal 2: Send commands via IPC (use the PID from terminal 1)
build\raddbg.exe --ipc --pid:<pid> target_add test\hello_debug\hello_debug.exe
build\raddbg.exe --ipc --pid:<pid> run
```

## Automated Test

```
cd test\hello_debug
test_cli.bat
```

Runs a suite of integration tests verifying CLI startup, IPC communication, and stability.
