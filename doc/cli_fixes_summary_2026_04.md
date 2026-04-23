# RAD Debugger CLI 修复总结 — 2026 年 4 月

本文档汇总 2026 年 4 月在 `develop` 分支上针对 CLI 模式所做的一系列修复，
涵盖全局变量求值、多 DLL 符号解析、detach 崩溃、IPC 参数冲突等问题。
每个条目说明症状、根因、修复方式及涉及的源文件，便于后续回归排查和新人入门。

---

## 问题索引

| # | 简述 | 严重度 | Commit |
|---|------|--------|--------|
| 1 | [CLI eval 全局变量首次失败](#1-cli-eval-全局变量首次失败) | 高 | `fix(eval): add CLI blocking deadlines...` |
| 2 | [CLI eval 间隔 >10s 后再次失败](#2-cli-eval-间隔-10s-后再次失败) | 高 | 同上 + `feat(cli): add eval cache warmer...` |
| 3 | [UE 多 DLL 场景 eval 返回 0/垃圾值](#3-ue-多-dll-场景-eval-返回-0垃圾值) | 高 | `fix(eval): ...multi-DLL module resolution` |
| 4 | [di_match 跨 PDB 同名符号歧义](#4-di_match-跨-pdb-同名符号歧义) | 中 | `fix(dbg_info): add section_kind priority...` |
| 5 | [Detach 后 UE 目标崩溃](#5-detach-后-ue-目标崩溃) | 严重 | `fix(demon): restore all int3 breakpoints on detach...` |
| 6 | [IPC `--pid` 参数冲突](#6-ipc---pid-参数冲突) | 高 | `feat(cli): ...fix IPC --pid collision` |
| 7 | [CLI 缺少 list_globals 命令](#7-cli-缺少-list_globals-命令) | 低 | `feat(cli): add eval cache warmer, new commands...` |
| 8 | [bt / read_memory 硬编码 50ms 超时](#8-bt--read_memory-硬编码-50ms-超时) | 中 | 同上 |

---

## 1. CLI eval 全局变量首次失败

**症状**：`eval g_counter` 返回 `"could not evaluate"`，局部变量和算术表达式正常。

**根因**：全局变量名查找通过 `di_match_from_string` → artifact cache 异步计算。
所有调用点硬编码 `endt_us=0`（非阻塞），CLI 没有 Watch/Locals 窗口持续触碰缓存，
首次命令发起时异步任务尚未完成，立即返回空匹配。

**修复**：
- `E_BaseCtx` 新增 `match_endt_us`、`rdi_load_endt_us` 等字段
- CLI 模式填入 250-500ms 阻塞超时，GUI 保持 0（不变）
- `eval_ir.c` / `eval_parse.c` 中 5+2 处硬编码替换为上下文字段

**涉及文件**：`src/eval/eval_core.h`、`src/eval/eval_ir.c`、`src/eval/eval_parse.c`、`src/raddbg/raddbg_core.c`

---

## 2. CLI eval 间隔 >10s 后再次失败

**症状**：首次成功后，间隔 10 秒以上再 eval 同一变量又失败。

**根因**：artifact cache 的 `evict_threshold_us = 10_000_000`（10 秒）。
CLI 空闲帧没有任何代码触碰缓存，10 秒后缓存被驱逐，下次 eval 又是冷启动。

**修复**：
- `RD_EvalCacheWarmer`：LRU 集合（容量 64），记录近期成功的 eval 表达式
- 每帧 walker 静默重执行这些表达式（预算 50ms），保持 artifact cache 热度
- TTL 8 秒（< 10 秒驱逐阈值），模块加载/卸载时自动 reset

**涉及文件**：`src/raddbg/raddbg_core.h`、`src/raddbg/raddbg_core.c`

---

## 3. UE 多 DLL 场景 eval 返回 0/垃圾值

**症状**：`eval GFrameCounter` 在 UE 编辑器（~500 DLL）中返回 0 或随机值，
`&GFrameCounter` 返回的地址不在任何已加载模块范围内。

**根因（两层）**：

**(a) 模块选择错误**：原代码简单取第一个 `dbgi_key` 匹配的 module（通常是 exe），
即使符号的 `voff` 超出该 module 的 `vaddr_range`。

**(b) ModuleOff 字节码单模块假设**：`RDI_EvalOp_ModuleOff` 解释时用的是
`e_interpret_ctx->module_base`（单指针，指向 primary_module），符号若在其他 DLL
则计算出 `wrong_base + voff`，落在错误地址。

**修复**：
- 模块选择：提取符号 voff，优先选 `vaddr_range` 能容纳该 voff 的 module
- 字节码重写：当 symbol 的 module ≠ primary_module 时，将 `ModuleOff(voff)`
  改写为 `ConstU64(correct_base + voff)`，绕过解释器的单模块限制

**涉及文件**：`src/eval/eval_ir.c`

---

## 4. di_match 跨 PDB 同名符号歧义

**症状**：`GFrameCounter` 偶尔被绑定到另一个 PDB 的 Procedures 表条目
（accessor 函数），导致返回函数地址而非变量地址。

**根因**：`di_match_artifact_create` 的扫描阶段，同一 lane 的 match slot
会被后续 RDI 的低优先级匹配覆盖；pick 阶段也没有 section_kind 偏好。

**修复**：
- 扫描：同 lane 内只允许更高优先级的 section_kind 覆盖
- Pick：按 `[GlobalVariables, ThreadVariables, Constants, Procedures, TypeNodes]`
  优先级顺序扫描 lanes

**涉及文件**：`src/dbg_info/dbg_info.c`

---

## 5. Detach 后 UE 目标崩溃

**症状**：从 UE 编辑器 detach 后，UE 主进程触发 `0xC0000005` 崩溃。

**根因**：`dmn_ctrl_run` 在每个 run cycle 中安装 int3（0xCC）到目标内存并在
恢复阶段写回原字节。但 `dmn_ctrl_detach` 完全绕过 run 循环——它通过
`DMN_W32_EventGenPath_DetachProcesses` 路径直接调用 `DebugActiveProcessStop`，
不会恢复残留的 int3。UE 主循环下次执行到断点地址时触发 INT3 异常，
无调试器接手，SEH 无 handler → 崩溃。

**修复**：
- 新增 `DMN_W32_InstalledTrap` 持久链表，记录每次 patch 的 `(process, vaddr, original_byte)`
- `dmn_ctrl_detach` 在调用 `DebugActiveProcessStop` 前遍历链表，写回所有原字节
- 正常 run restore 阶段同步移除已恢复的条目

**涉及文件**：`src/demon/win32/demon_core_win32.h`、`src/demon/win32/demon_core_win32.c`

---

## 6. IPC `--pid` 参数冲突

**症状**：`raddbg --ipc --pid:<host> attach --pid:<target>` 实际附加到 CLI
host 进程自身，而非指定的目标进程。

**根因**：IPC sender 把所有 argv 原样序列化到共享内存消息中。server 侧
`cmd_line_from_string_list` 解析时取第一个 `--pid:` 作为命令参数，
得到的是 host PID 而非用户指定的 target PID。

**修复**：sender 序列化时用 `past_routing` 标志只剥除子命令之前的
routing 参数（`--ipc`、`--pid:<host>`），保留后续用户参数。

**涉及文件**：`src/raddbg/raddbg_main.c`

---

## 7. CLI 缺少 list_globals 命令

**症状**：CLI 有 `list_locals` 但无法枚举全局变量。

**修复**：新增 `list_globals [--filter:<substr>]` 命令，遍历所有模块的
`RDI_SectionKind_GlobalVariables` 表，支持大小写不敏感子串过滤。
同时新增 `debug_match <name>` 诊断命令用于排查符号解析问题。

**涉及文件**：`src/raddbg/raddbg_core.c`

---

## 8. bt / read_memory 硬编码 50ms 超时

**症状**：UE 等大型进程首次 `bt` 或 `read_memory` 返回截断/空结果。

**根因**：backtrace 和 memory read 使用硬编码 `os_now_microseconds()+50000`（50ms），
对 UE 这种需要加载大量调试信息的进程完全不够。

**修复**：改用 `e_base_ctx->bt_endt_us`（CLI 500ms / GUI 50ms）和
`rd_state->frame_eval_memread_endt_us`（CLI 500ms），按模式自适应。

**涉及文件**：`src/raddbg/raddbg_core.c`

---

## 架构概览

```
┌─────────────────────────────────────────────────────────────┐
│ Layer: raddbg (CLI 应用层)                                   │
│  • IPC sender routing arg 过滤 (#6)                         │
│  • list_globals / debug_match 新命令 (#7)                    │
│  • RD_EvalCacheWarmer 保温机制 (#2)                          │
│  • E_BaseCtx CLI/GUI 超时策略填充 (#1, #8)                   │
├─────────────────────────────────────────────────────────────┤
│ Layer: eval (跨 GUI/CLI 的表达式求值层)                       │
│  • E_BaseCtx 超时字段替换硬编码 0 (#1)                       │
│  • voff-based module 选择 + ModuleOff 重写 (#3)              │
├─────────────────────────────────────────────────────────────┤
│ Layer: dbg_info (调试信息索引层)                              │
│  • di_match section_kind 优先级 (#4)                         │
├─────────────────────────────────────────────────────────────┤
│ Layer: demon (OS 调试引擎层, Windows)                        │
│  • DMN_W32_InstalledTrap 持久追踪 + detach 恢复 (#5)         │
└─────────────────────────────────────────────────────────────┘
```

---

## 已知遗留问题

| 问题 | 原因 | 建议方案 |
|------|------|---------|
| raddbg 被 `taskkill /f` 时 UE 仍崩溃 | 进程直接终止，detach restore 代码不执行 | 加 `SetConsoleCtrlHandler` + JobObject 做紧急清理 |
| GUI 断点被持久化到 CLI 会话 | 共用 `.raddbg_project` 文件 | 加 `--no_persist_breakpoints` 开关 |
| `list_globals` 在 UE 规模下耗时 ~1.4s | 全表扫描 | 改用 name_map 前缀查找 |
| 跨帧 module 绑定不稳定 | 依赖当前 IP 所在的 primary_module | 实现 `{,,Module}::Symbol` 显式限定语法 |

---

## 相关文档

- [cli_global_variable_eval.md](cli_global_variable_eval.md) — 全局变量 eval 失败根因详细分析
- [cli_multi_dll_eval_and_detach_fixes.md](cli_multi_dll_eval_and_detach_fixes.md) — 多 DLL + detach 修复技术细节
