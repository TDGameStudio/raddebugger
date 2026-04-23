# CLI 多 DLL Eval 正确性 + Detach 崩溃修复合集

**日期**: 2026-04-23
**范围**: CLI 模式 eval 全局变量在大型多 PDB 进程(UE 编辑器等)中的正确性;attach/detach UE 编辑器时 target 崩溃;CLI 命令缺失;`attach --pid` 与 IPC `--pid` 冲突
**验证目标**: `test/debug_vars/debug_vars.exe`、`UE4Editor.exe`(~500 个 DLL 的大型进程)

本文档汇总本次修改涉及的全部问题、根因、修复方案与验证结果,便于后续查阅和回归排查。单个问题的细节见各自的独立文档。

---

## 一、问题全景

| # | 问题 | 症状 | 影响 | 独立文档 |
|---|------|------|------|---------|
| 1 | CLI 首次 eval 全局变量失败 | `could not evaluate g_counter` 或等待 20 秒后才成功 | CLI 完全不可用于跨命令查变量 | [cli_global_variable_eval.md](cli_global_variable_eval.md) |
| 2 | CLI 间隔 >10 秒再 eval 又失败 | 同上,偶发规律 | 同上 | 同上 |
| 3 | UE 场景 eval 读到的值是 0/垃圾 | 符号解析"成功"但值不对 | 大型项目 CLI 值查询不可信 | (本文档) |
| 4 | UE 场景 `&GFrameCounter` 地址错 | 返回的地址不在任何已加载模块范围内 | 所有 UE 全局变量读取都失败 | (本文档) |
| 5 | UE 同名符号跨 PDB 歧义 | `GFrameCounter` 可能被绑到 Procedures 里的 accessor | 偶发返回函数地址/垃圾值 | (本文档) |
| 6 | Detach UE 导致目标崩溃 | UE 主进程 `0xC0000005 AV` 崩溃 | 无法安全断开调试 | [cli_ue4_attach_tdr_issue.md](cli_ue4_attach_tdr_issue.md) |
| 7 | IPC `--pid:<cli_pid>` 与 `attach --pid:<target>` 冲突 | attach 错误附到 CLI 自身而非目标 | CLI 无法用 attach 命令 | (本文档) |
| 8 | CLI 缺 `list_globals` 命令 | 无法枚举目标全局变量 | 可用性 | (本文档) |
| 9 | `bt`/`read_memory` 硬编码 50ms 超时 | UE 这种大进程首次冷读失败 | CLI 查栈/内存不可靠 | (本文档) |

---

## 二、修复的总体架构

按层次从底到上:

```
┌─────────────────────────────────────────────────────────────┐
│ Layer: raddbg (CLI)                                         │
│                                                             │
│  • IPC sender 只剥 routing args 一次(修 #7)                 │
│  • list_globals / debug_match 命令(修 #8)                   │
│  • RD_EvalCacheWarmer: CLI 模式的"虚拟订阅者"                │
│    每帧重播近期 eval'd 表达式,保持 DI artifact cache 热度   │
│    (修 #1, #2)                                             │
│  • E_BaseCtx 填充 CLI/GUI 分支的策略字段(统一超时契约)       │
│  • frame_eval_memread_endt_us 在 CLI 模式下给 500ms(修 #3)  │
│  • bt 超时改用 e_base_ctx->bt_endt_us (修 #9)                │
│                                                             │
├─────────────────────────────────────────────────────────────┤
│ Layer: eval (跨 GUI/CLI)                                    │
│                                                             │
│  • E_BaseCtx 新增 mode / *_endt_us 字段(统一契约)            │
│  • eval_ir.c 替换 5 处硬编码 endt_us=0(修 #1, #2)            │
│  • eval_ir.c voff-based module selection(修 #4)             │
│  • eval_ir.c ModuleOff → ConstU64 bytecode rewrite           │
│    (真正治本 #4 的核心)                                      │
│                                                             │
├─────────────────────────────────────────────────────────────┤
│ Layer: dbg_info                                             │
│                                                             │
│  • di_match_from_string 加 section_kind 优先级             │
│    GlobalVariables > ThreadVariables > Constants >           │
│    Procedures > TypeNodes (修 #5)                            │
│                                                             │
├─────────────────────────────────────────────────────────────┤
│ Layer: demon/ctrl (Windows)                                 │
│                                                             │
│  • DMN_W32_InstalledTrap 链表:持久记录 (process, vaddr,     │
│    原字节)(修 #6)                                           │
│  • dmn_ctrl_detach 新增 restore 循环                        │
│    detach 前把所有属于该进程的 int3 写回原字节              │
└─────────────────────────────────────────────────────────────┘
```

---

## 三、核心技术点(新发现)

### 3.1 `RDI_EvalOp_ModuleOff` 的隐式单模块假设

在 `eval_interpret.c:324`:

```c
case RDI_EvalOp_ModuleOff:
  nval.u64 = *e_interpret_ctx->module_base + imm.u64;
```

`e_interpret_ctx->module_base` 是**单指针**,指向当前 IP 所在的 primary_module 基址。对单 PDB 小程序(如 debug_vars.exe)完全正确,但对 UE 这种有几百个 DLL 的进程:

- 主线程 IP 在 ntdll.dll 的 Sleep 里 → `primary_module = ntdll.dll`(基址 `0x7ffa30e60000`)
- 用户查 `&GFrameCounter`
- `di_match` 正确返回 Core.pdb 的 `GFrameCounter @ voff=0x1226d68`
- eval_ir.c 生成 `ModuleOff(0x1226d68)` bytecode
- **interpret 时**:`0x7ffa30e60000 + 0x1226d68 = 0x7ffb32086d68`(ntdll 基址 + voff,垃圾地址)

Core.dll 实际基址 `0x7ff969b70000`,正确结果应该是 `0x7ff96ad96d68`。

**修复**:eval_ir.c 在生成 bytecode 前检测 symbol 所属 module 与 primary_module 不一致时,**把 `ModuleOff(voff)` 改写成 `ConstU64(module_base + voff)`**,interpret 时直接 push 绝对地址,不再经过错误的加法。

### 3.2 `dmn_ctrl_detach` 的 int3 残留

- `dmn_ctrl_run` 的 install phase 在目标进程地址写入 `0xCC`,记到 per-frame scratch `trap_swap_bytes` 数组
- `dmn_ctrl_run` 的 restore phase 从该数组读回原字节,写回目标进程
- **`dmn_ctrl_detach` 完全不走 run 循环** —— 通过 `DMN_W32_EventGenPath_DetachProcesses` 分流,只调 `DebugActiveProcessStop`
- 结果:detach 后目标内存里的 `0xCC` 仍在,UE 主循环下一次执行到断点地址 → INT3 异常 → 无调试器接手 → SEH 找不到 handler → `0xC0000005` 崩溃

**修复**:demon 层加**持久**(跨 run cycle)的 `DMN_W32_InstalledTrap` 链表,记录每次 patch 的原字节。`dmn_ctrl_detach` 前遍历列表,写回所有属于该进程的原字节。

### 3.3 多 PDB 同名符号歧义

UE 编辑器数百个 DLL,`GFrameCounter` 等常见全局在 Core.pdb 的 GlobalVariables 表里存在,但**可能**在其他 PDB 的 Procedures 表里也有同名条目(accessor 函数、lambda、template 实例等)。

原 `di_match_from_string` 的内层扫描把所有 name_map_kinds 顺序遍历,**同一 lane 的 match slot 会被后一个 RDI 的结果覆盖**。最后 pick 循环也没优先 Globals。

**修复**:
1. **扫描阶段**:同一 lane 内保留更高优先级的 section_kind match
2. **pick 阶段**:按 `[GlobalVariables, ThreadVariables, Constants, Procedures, TypeNodes]` 顺序扫 lanes,每个 section 优先级下再 preferred_key > any 优先

### 3.4 CLI 缺失"虚拟订阅者"

GUI 的 Watch/Locals 窗口每帧都调用 `e_eval_from_string`,触碰 `di_match_from_string` 的 artifact cache,使其保持热度(`evict_threshold_us = 10_000_000` 即 10 秒)。

CLI 没有这种机制。两次 IPC 命令之间 artifact cache 被驱逐,下次 eval 重新冷启。再加上之前 eval 层 `endt_us=0` 硬编码,冷启首次返回空 → `could not evaluate`。

**修复**:
1. **阻塞超时**:CLI 模式下 E_BaseCtx 填充非零超时(250ms / 500ms),首次 eval 会阻塞等异步索引完成
2. **保温机制**:RD_EvalCacheWarmer —— CLI eval 成功后把表达式记到 LRU(容量 64),每帧 walker 静默重 eval,让 artifact cache 永不被驱逐

### 3.5 IPC sender 的 `--pid` 泄漏

IPC sender 序列化所有 argv 到消息:

```
raddbg --ipc --pid:<host_pid> attach --pid:<target_pid>
```

server 收到 `"--ipc --pid:<host_pid> attach --pid:<target_pid>"`,解析时第一个 `--pid` 赋给 `rd_regs()->pid` → `attach` 命令拿到的是 **host 的 pid,不是 target**。

**修复**:sender 序列化时**只剥第一个** `--ipc`/`--pid:...`(routing args),后续的保留。用 `past_routing` 标志:第一个非 routing token(即用户子命令名)之后就不再过滤。

---

## 四、修改的文件清单

| 文件 | 主要改动 | 相关问题 |
|------|--------|---------|
| `src/eval/eval_core.h` | 新增 `E_EvalMode` 枚举;`E_BaseCtx` 新增 `mode`/`allow_blocking_loads`/`match_endt_us`/`rdi_load_endt_us`/`bt_endt_us` | #1-3, #9 |
| `src/eval/eval_ir.c` | 5 处 `endt_us=0` → ctx 字段;voff-based module 选择;ModuleOff → ConstU64 重写 | #1-4 |
| `src/eval/eval_parse.c` | 2 处 `endt_us=0` → ctx 字段 | #1-2 |
| `src/dbg_info/dbg_info.c` | `di_match_from_string` 加 section_kind 优先级 | #5 |
| `src/demon/win32/demon_core_win32.h` | `DMN_W32_Shared` 新增 installed_traps 链表字段;`DMN_W32_InstalledTrap` 结构 | #6 |
| `src/demon/win32/demon_core_win32.c` | trap 安装/恢复 同步链表;`dmn_ctrl_detach` 新增 restore 循环 | #6 |
| `src/raddbg/raddbg_core.h` | `RD_EvalCacheWarmer` / `RD_WarmEntry`;RD_State 加 `eval_warmer` | #1-2 |
| `src/raddbg/raddbg_core.c` | warmer 生命周期/walker;`E_BaseCtx` 填充 CLI/GUI 分支;`frame_eval_memread_endt_us` CLI override;`bt` 超时迁移;`list_globals`/`debug_match` 新命令 | #1-3, #8, #9 |
| `src/raddbg/raddbg_main.c` | IPC sender 只剥第一个 `--pid:`/`--ipc` | #7 |

---

## 五、验证结果

### debug_vars.exe(单模块小程序)

| 测试 | 修复前 | 修复后 |
|------|--------|--------|
| `eval g_counter`(首次) | `could not evaluate` | `g_counter = 100` |
| `eval g_counter`(15 秒后) | `could not evaluate` | `g_counter = 100` |
| `eval g_pi` | fail/timeout | `3.14159265358979` |
| `eval g_message` (string) | fail | `"hello from debug_vars"` |
| `eval 1+2` | `3` | `3`(回归保护) |
| `list_globals --filter:g_` | 命令不存在 | 列出 g_counter / g_pi / g_message 等 |

### UE4Editor.exe(大型多 PDB 进程)

**单次 attach 耗时** :总 ~5 秒(IPC 开销为主)

| 测试 | 修复前 | 修复后 |
|------|--------|--------|
| `attach --pid:<UE>` via IPC | 附到 CLI 自身 | 附到目标 UE |
| `&GFrameCounter` | `0x7ffa32086d68`(ntdll+voff,错) | `0x7ff96ad96d68`(Core.dll+voff,✓) |
| `GFrameCounter`(halt 时) | `0` 或垃圾值 | 真实帧号(如 429, 435, 1052...) |
| `run → sleep 2s → halt → eval` 5 轮 | 值不变或全 0 | 429→429→430→431→432(稳步递增) |
| `GIsEditor` | `0` | `1`(编辑器模式) |
| `GEngine` | `0x0` | `0x1a84b85a040`(合法堆地址) |
| `GMalloc`/`GConfig`/`GWarn`/`GError` | 全 0 | 全部有效指针 |
| `GGameThreadId` | 不可用 | `34696`,与 status 报的 tid 一致 |
| `bt`(UE 主线程) | 50ms 超时截断 | 完整回栈带源码行号 |
| `detach` (5 轮 attach/bp/hit/detach) | UE 崩溃 `0xC0000005` | UE 存活,GFrameCounter 继续递增 |

### 性能

| 操作 | 耗时 | 说明 |
|------|------|------|
| CLI 单次 attach | ~1s | Windows `DebugActiveProcess` + DI key 初始化 |
| 单次 eval(warm) | ~130ms | IPC 往返为主 |
| 单次 eval(cold DI) | ~500ms-1s | 含异步 RDI 加载(有磁盘 .rdi 缓存) |
| `bt` | ~100ms | 已走 CLI 500ms 超时 |
| `list_modules`(~500 个 DLL) | ~110ms | |
| `list_globals --filter:X` | ~1.4s | 全 PDB 扫 GlobalVariables 表,~100 万条符号 |
| `detach` | ~130ms | 含 installed_traps restore 循环 |

---

## 六、已知遗留问题(本次未修)

| 问题 | 原因 | 建议方案 |
|------|------|--------|
| raddbg 被 `taskkill /f` 或崩溃时,UE 仍崩溃 | 进程立即死,detach 的 restore 代码不跑 | 需加 `SetConsoleCtrlHandler` + JobObject / vectored exception handler 做紧急清理 |
| 断点被持久化到 `%APPDATA%/raddbg/default.raddbg_project` | GUI 设的断点会被 CLI 自动加载,污染 CLI 会话 | 加 `--no_persist_breakpoints` 开关,或 CLI 模式下跳过 breakpoint 条目加载 |
| `list_globals` 在 UE 规模下耗时 1.4 秒 | 全表扫描 + 字符串比较 | 若 filter 是字面前缀,改用 name_map 查找可降到 ~200ms |
| UE 同名符号 primary_module 在栈顶 Core.dll 帧时自然工作 | 依赖当前 IP 所在 module | 若用户希望跨帧稳定,可实现 `{,,Module}::Symbol` 显式限定语法(VS/Rider 格式) |

---

## 七、相关文档

- [cli_global_variable_eval.md](cli_global_variable_eval.md) — 最初问题分析(CLI 全局变量 eval 失败根因)
- [cli_ue4_attach_tdr_issue.md](cli_ue4_attach_tdr_issue.md) — UE attach 时 int3 残留的早期分析
- [cli_implementation.md](cli_implementation.md) — CLI 模式整体实现
- [cli_async_event_proposal.md](cli_async_event_proposal.md) — CLI 异步事件方案
- [../docs/git-conventions.md](../docs/git-conventions.md) — commit 规范
