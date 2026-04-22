# CLI 附加 UE4Editor 后 detach 导致崩溃问题

## 问题概述

使用 raddbg CLI 模式附加（attach）到运行中的 UE4Editor 进程进行调试后，
执行 `detach` 命令脱离调试时，UE4Editor 崩溃并弹出 "Fatal error!" 对话框。

## 复现环境

- **目标进程**: UE4Editor.exe, 项目 D:\Project\CA
- **引擎路径**: D:\UnrealEngine\CAUE4\Engine\Binaries\Win64\UE4Editor.exe
- **日期**: 2026-04-22

## 复现步骤

```powershell
# 1. 启动 CLI
.\build\raddbg.exe --cli

# 2. 附加到 UE4Editor
.\build\raddbg.exe --ipc --pid:<cli_pid> attach <ue4_pid>

# 3. 设置断点并继续执行
.\build\raddbg.exe --ipc --pid:<cli_pid> add_function_breakpoint UWorld::Tick
.\build\raddbg.exe --ipc --pid:<cli_pid> run

# 4. 断点命中后，执行调试操作（bt、list_locals 等）

# 5. detach 脱离调试
.\build\raddbg.exe --ipc --pid:<cli_pid> detach
# → UE4Editor 在数秒至数十秒后崩溃: "Fatal error! Unhandled Exception: 0x80000003"
```

## 崩溃证据

### 异常代码

```
Unhandled Exception: 0x80000003
```

`0x80000003` = `STATUS_BREAKPOINT` — 这是 **int3 断点指令**引发的异常。

### 崩溃调用栈

```
[Callstack] 0x00007ff94c3d4bf0 UE4Editor-Engine.dll!UWorld::Tick() [LevelTick.cpp:1389]
[Callstack] 0x00007ff949edec8b UE4Editor-UnrealEd.dll!UEditorEngine::Tick()
[Callstack] 0x00007ff94a8840c6 UE4Editor-UnrealEd.dll!UUnrealEdEngine::Tick()
[Callstack] 0x00007ff6459fc39f UE4Editor.exe!FEngineLoop::Tick()
```

崩溃地址 `0x7ff94c3d4bf0` **正好是**我们设置断点的 `UWorld::Tick` 入口地址。

## 根因分析

### ~~原始假设: TDR (已否定)~~

最初怀疑是 GPU Timeout Detection and Recovery 导致崩溃。
但异常代码 `0x80000003` 明确指向 **int3 断点指令残留**，而非 GPU/D3D 异常。

### 真正的根因: 重复 Trap 导致 int3 残留 (Bug #1)

`dmn_ctrl_run` 在运行进程前，将所有断点地址写入 0xCC (int3)，停止后恢复原始字节。
但当 **同一地址出现在 trap 列表中两次** 时，恢复逻辑会出错：

**重复 trap 的来源：**

在 `ctrl_thread__run` 中，断点表达式会在两个层面被解析：
1. **模块级别**（`ctrl_thread__append_resolved_module_user_bp_traps`）— 遍历每个模块，通过 `e_value_from_string` 或 RDI 名称映射解析
2. **进程级别**（`ctrl_thread__append_resolved_process_user_bp_traps`）— 再次通过 `e_value_from_string` 解析

当两者都成功时，同一个断点地址 (如 `UWorld::Tick` 入口) 被添加到 trap 列表两次。

**int3 残留机制：**

```
patch 阶段（写入 int3）:
  trap A (UWorld::Tick): 读取原始字节 0x48 → 保存 swap[A]=0x48 → 写入 0xCC
  trap B (UWorld::Tick): 读取当前字节 0xCC → 保存 swap[B]=0xCC → 写入 0xCC

unpatch 阶段（恢复原始字节）:
  trap A: 恢复 swap[A]=0x48 ✓ 正确
  trap B: 恢复 swap[B]=0xCC ✗ 将 int3 写回内存！
```

**detach 后的后果：**
- 进程被 detach，调试器不再监听
- 线程恢复执行，到达 `UWorld::Tick` 入口
- 遇到残留的 0xCC (int3)
- 产生 `STATUS_BREAKPOINT (0x80000003)` 异常
- 无调试器处理 → 未处理异常 → UE4 崩溃

### 次要问题: 缺少 ContinueDebugEvent (Bug #2)

`dmn_ctrl_detach` 在调用 `DebugActiveProcessStop` 之前未调用 `ContinueDebugEvent`。
MSDN 文档要求：在调用 `DebugActiveProcessStop` 之前，必须先 `ContinueDebugEvent` 继续最后一个调试事件。
否则行为未定义，可能导致挂起的异常被重新投递到目标进程。

## 修复

### Bug #1 修复：trap 去重 (`demon_core_win32.c`)

在 `dmn_ctrl_run` 的 trap 补丁逻辑中，检测重复的 (process, vaddr) 对。
对于重复的 trap，将 `swap_bytes` 设为 0xCC 使恢复阶段跳过它（因为 `og_byte != 0xCC` 检查）。

### Bug #2 修复：detach 前 ContinueDebugEvent (`demon_core_win32.c`)

在 `dmn_ctrl_detach` 中，在 `ResumeThread` 和 `DebugActiveProcessStop` 之前，
检查 `resume_needed` 标志并调用 `ContinueDebugEvent(pid, tid, DBG_CONTINUE)`。

## 调试日志（第二次复现的完整过程）

```
===== STEP 1: ATTACH =====
[22:48:29] Attaching to UE4Editor PID 81216...
[22:48:32] status: processes: 1, running: no
           stopped at: tid=19172 rip=0x7ffa30fc2114

===== STEP 2: INITIAL BACKTRACE =====
[22:48:32] #0 ntdll.dll+0x162114
           #3 UE4Editor-Engine.dll!UEngine::UpdateTimeAndHandleMaxTickRate
           #6 UE4Editor.exe!FEngineLoop::Tick

===== STEP 3: SET BREAKPOINTS =====
[22:48:43] UWorld::Tick bp: $1660
[22:48:43] AActor::Tick bp: $1663

===== STEP 4: RUN -> UWorld::Tick hit =====
[22:48:43] run: ok: running
[22:48:46] stopped at: tid=19172 rip=0x7ff94c3d4bf0

===== STEP 5: INSPECT AT FIRST HIT =====
[22:48:56] bt: #0 UWorld::Tick [leveltick.cpp:1389]
               #1 UEditorEngine::Tick [editorengine.cpp:1562]
[22:48:56] list_locals: this = 0x7f0000000014
                        DeltaSeconds = -0.0
                        (大量 UE4 内部变量, 多数 <unavailable> - 优化构建)

===== STEP 6: RUN -> UWorld::Tick hit again =====
[22:49:06] (toggle_breakpoint 未生效，断点仍活跃)
[22:49:08] stopped at: tid=19172 rip=0x7ff94c3d4bf0

===== STEP 7: ATTEMPTED BREAKPOINT REMOVAL (FAILED) =====
[22:49:37] toggle_breakpoint $1660 → empty result
[22:49:38] toggle_breakpoint $1663 → empty result
           (断点 CFG 节点仍存在)

===== STEP 8: RUN → still hitting UWorld::Tick =====
[22:49:38] run → hit UWorld::Tick again

===== STEP 9: DETACH =====
[22:50:26] detach → processes: 0

===== STEP 10: VERIFY UE4 STATUS =====
[22:50:29] UE4Editor ALIVE (11717 MB)
[22:50:34] UE4Editor ALIVE
[22:50:51] UE4Editor CRASHED → Unhandled Exception: 0x80000003
           at UWorld::Tick (0x7ff94c3d4bf0)
```

## 时间线分析

| 时间 | 事件 |
|------|------|
| 22:48:29 | attach 成功 |
| 22:48:43 | 设断点 UWorld::Tick + AActor::Tick |
| 22:48:46 | UWorld::Tick 断点首次命中 |
| 22:49:08 | UWorld::Tick 断点再次命中 |
| 22:50:26 | detach 发送 |
| 22:50:29 | UE4 存活 (3s post-detach) |
| 22:50:34 | UE4 存活 (8s post-detach) |
| 22:50:51 | UE4 崩溃 (25s post-detach) |
| 22:50:56 | 进程终止 |

崩溃延迟 25 秒的原因：进程恢复后需要执行到 `UWorld::Tick` 入口时才会触发
残留的 int3，具体取决于线程调度和恢复顺序。
