# CLI 模式全局变量求值问题分析与修复方案

## 一、问题背景

CLI 模式下，`eval g_my_global` 经常返回 `"could not evaluate"` 而无法获取全局变量的值。局部变量（如 `eval argc`）和算术表达式（如 `eval 1+2`）均正常工作。

### 实验现象

使用 `test/debug_vars/debug_vars.exe`（含全局变量 `g_counter=100` 等）测试：

| 测试                          | 结果             | 说明                         |
|-------------------------------|------------------|------------------------------|
| `eval 1+2`                    | 成功 (=3)        | 算术表达式正常               |
| `eval argc` (局部)            | 成功             | 局部变量正常                 |
| `eval g_counter` 首次         | 失败             | `g_counter could not be found` |
| `eval g_counter` 等 ~20s 后   | 成功 (=100)      | 异步计算完成后可用           |
| `eval g_counter` 再等 >10s    | 又失败           | artifact cache 被驱逐        |

说明全局变量在架构上被支持，但受缓存时序影响，CLI 模式下不可靠。

---

## 二、表达式求值管线

### 2.1 eval 命令入口

`raddbg_core.c` → `RD_CmdKind_RunExternalDriverTextCommand` → 匹配 `"eval"` 子命令：

```c
// raddbg_core.c:12318
E_Eval eval = e_eval_from_string(expr_str);
if(eval.msgs.max_kind >= E_MsgKind_MalformedInput)
{
    // "error: could not evaluate ..."
}
```

### 2.2 求值管线各阶段

`e_eval_from_string` 展开为：

```
string → e_key_from_string → e_cache_bundle_from_key → e_eval_from_bundle
                                                           ├── e_parse_from_bundle    (AST)
                                                           ├── e_irtree_from_bundle   (IR + 类型, 含标识符解析)
                                                           ├── e_bytecode_from_bundle (字节码)
                                                           └── e_interpretation_from_bundle (解释执行)
```

关键的**标识符解析**发生在 IR 生成阶段。

### 2.3 标识符解析优先级

`eval_ir.h` 定义了固定的解析顺序：

```c
// eval_ir.h:81-94
E_IdentifierResolutionPath e_default_identifier_resolution_paths[] =
{
    E_IdentifierResolutionPath_WildcardInst,
    E_IdentifierResolutionPath_ParentExpr,
    E_IdentifierResolutionPath_ParentExprMember,
    E_IdentifierResolutionPath_ImplicitThisMember,
    E_IdentifierResolutionPath_Local,              // ← 局部变量
    E_IdentifierResolutionPath_BuiltInConstants,
    E_IdentifierResolutionPath_BuiltInTypes,
    E_IdentifierResolutionPath_DebugInfoMatch,     // ← 全局/线程/常量/过程/类型
    E_IdentifierResolutionPath_Registers,
    E_IdentifierResolutionPath_RegisterAliases,
    E_IdentifierResolutionPath_Macros,
};
```

- **局部变量**通过 `e_ir_ctx->locals_map` 直接在 RDI 中查找（同步，快速）
- **全局变量**通过 `di_match_from_string` 在所有已加载的 RDI 名映射中搜索（异步 artifact cache）

### 2.4 全局变量的 RDI 存储

RDI 格式中，全局变量存在 `RDI_SectionKind_GlobalVariables` 表中，并通过 `RDI_NameMapKind_GlobalVariables` 提供按名检索。`di_match_from_string` 按以下顺序搜索所有已加载的 RDI：

```c
// dbg_info.c:1555-1562
RDI_NameMapKind name_map_kinds[] = {
    RDI_NameMapKind_GlobalVariables,   // 全局变量（最高优先）
    RDI_NameMapKind_ThreadVariables,
    RDI_NameMapKind_Constants,
    RDI_NameMapKind_Procedures,
    RDI_NameMapKind_Types,
};
```

---

## 三、根因分析

### 3.1 eval 缓存：每帧重建，不是问题

`e_select_base_ctx` 在每帧开始时**完全清空** eval 缓存：

```c
// eval_core.c:776-782
arena_pop_to(e_cache->arena, e_cache->arena_eval_start_pos);
e_cache->key_id_gen = 0;
e_cache->key_slots_count = 4096;
e_cache->key_slots = push_array(e_cache->arena, E_CacheSlot, e_cache->key_slots_count);
```

因此 eval 缓存不会跨帧保留失败结果。每次 `eval` 命令都是全新的求值。

### 3.2 真正的瓶颈：`di_match_from_string` 的 artifact cache

`di_match_from_string` 使用 `ac_artifact_from_key` 进行**异步缓存**计算：

```c
// dbg_info.c:1649
AC_Artifact artifact = ac_artifact_from_key(access, key,
    di_match_artifact_create, 0, endt_us,
    .gen = di_load_gen(),
    .evict_threshold_us = 10000000);  // 10 秒驱逐阈值
```

而调用方传入 `endt_us = 0`（不等待）：

```c
// eval_ir.c:1889
DI_Match match = di_match_from_string(string, ..., e_base_ctx->primary_dbg_info->dbgi_key, 0);
//                                                                                        ^^^
//                                                                              endt_us = 0: 不等待
```

### 3.3 GUI 与 CLI 的行为差异

两种模式的主循环**完全相同**——都是 16ms 一帧，都调用 `update()` / `rd_frame()`。差异在于**谁在触发表达式求值**：

```
GUI 模式:
  每帧: update() → UI 渲染 → Watch/Locals 窗口 → e_eval_from_string(每个表达式)
                                                    → di_match_from_string(...)
                                                    → 持续触碰 artifact cache
                                                    → 缓存永远不被驱逐

CLI 模式:
  空闲帧: update() → 无 UI 渲染 → 无人调用 e_eval_from_string
                                    → artifact cache 无人触碰
                                    → 10 秒后被驱逐
  IPC 帧: update() → 处理 eval 命令 → e_eval_from_string
                                        → di_match_from_string(endt_us=0)
                                        → 首次: 未命中, 启动异步, 返回空
                                        → 结果: "could not be found"
```

**核心差异**：GUI 有 Watch 窗口充当"持续刷新器"，CLI 没有等价机制。CLI 的空闲帧不触发任何名字查找，导致 artifact cache 在两次命令之间被驱逐。

### 3.4 完整时间线

```
帧 N (eval IPC 到达):
  ├─ eval 缓存: 空 (每帧清空) → 从头求值
  ├─ Local 路径: 未找到 g_counter (不是局部变量)
  ├─ DebugInfoMatch 路径:
  │   └─ di_match_from_string("g_counter", endt_us=0)
  │       └─ artifact cache: 未命中 → 启动异步计算 → 立即返回空
  └─ 结果: ResolutionFailure → "g_counter could not be found"

帧 N+1 ~ N+K (空闲帧, 无 IPC):
  ├─ eval 缓存: 每帧清空, 无人调用 e_eval_from_string
  ├─ artifact cache: 后台异步计算完成, 结果存入缓存
  └─ (但无人读取, 10 秒驱逐计时开始)

帧 N+K (下一次 eval IPC, <10s):
  ├─ eval 缓存: 空 → 从头求值
  ├─ di_match_from_string("g_counter", endt_us=0)
  │   └─ artifact cache: 命中! → 返回 GlobalVariables 中的匹配
  └─ 结果: g_counter = 100 ✓

帧 N+K+M (下一次 eval IPC, >10s):
  ├─ artifact cache: 已被驱逐 (超过 evict_threshold_us)
  ├─ di_match_from_string → 未命中 → 又启动异步 → 又返回空
  └─ 结果: "g_counter could not be found" ✗ (循环回到帧 N)
```

---

## 四、修复方案

### 4.1 推荐方案：E_BaseCtx 增加超时字段

**思路**：在 eval 上下文中加一个 `match_endt_us` 字段，CLI 模式设置合理超时，GUI 保持 0（非阻塞）。

**改动范围**：

| 文件 | 改动 | 影响 |
|------|------|------|
| `src/eval/eval_core.h` | `E_BaseCtx` 新增 `U64 match_endt_us` 字段 | 仅结构体定义 |
| `src/raddbg/raddbg_core.c` | CLI 帧构建 eval 上下文时填入超时值 | 仅 CLI 路径 |
| `src/eval/eval_ir.c:1889` | `di_match_from_string(..., e_base_ctx->match_endt_us)` | 替换硬编码 `0` |

**示意代码**：

```c
// eval_core.h — E_BaseCtx 新增字段
typedef struct E_BaseCtx E_BaseCtx;
struct E_BaseCtx
{
    // ... 现有字段 ...
    U64 match_endt_us; // 0 = non-blocking (GUI), >0 = blocking timeout (CLI)
};

// raddbg_core.c — CLI 帧构建 eval 上下文
E_BaseCtx *ctx = eval_base_ctx;
// ... 现有初始化 ...
if(rd_regs()->non_graphical)
{
    ctx->match_endt_us = os_now_microseconds() + 5000000; // 5 秒超时
}

// eval_ir.c:1889 — 使用上下文中的超时
DI_Match match = di_match_from_string(string, match_disambiguating_idx,
    e_base_ctx->primary_dbg_info->dbgi_key,
    e_base_ctx->match_endt_us); // 替换硬编码的 0
```

**特点**：

- GUI 完全不受影响（`match_endt_us` 默认为 0）
- CLI 首次 eval 即可阻塞等到结果，无需重试
- 改动集中，不触碰 artifact cache 内部逻辑

### 4.2 备选方案对比

| 方案 | 原理 | 改动范围 | 对 GUI 影响 | 风险 |
|------|------|---------|------------|------|
| **A. BaseCtx 超时字段**（推荐） | 给 `di_match_from_string` 传非零超时 | 3 个文件, ~10 行 | 无 | 低 |
| B. eval 命令内部重试 | CLI eval 失败后 sleep + 重试 | 1 个文件 | 无 | 低, 但延迟不确定 |
| C. `wait_dbg_info` 命令 | 用户在 eval 前手动等待 | 新增命令 | 无 | 低, 但需用户配合 |
| D. `list_globals` 命令 | 遍历 RDI GlobalVariables 表 | 新增命令 | 无 | 低, 补齐 CLI 能力 |

### 4.3 补充建议

1. **`list_globals` 命令**：当前 CLI 只有 `list_locals`，缺少全局变量列表功能。建议新增 `list_globals` 命令，遍历所有模块的 `RDI_NameMapKind_GlobalVariables`。

2. **`attach --pid:` 参数冲突 bug**：IPC 消息 `"--ipc --pid:<cli_pid> attach --pid:<target_pid>"` 中两个 `--pid` 冲突，命令行解析器取第一个（CLI host PID），导致附加到错误进程。临时方案：用位置参数 `attach <pid>` 代替 `attach --pid:<pid>`。

---

## 五、关键源码索引

| 组件 | 文件 | 说明 |
|------|------|------|
| eval 命令入口 | `raddbg_core.c` `RunExternalDriverTextCommand` | IPC `eval` 命令处理 |
| 表达式求值 API | `eval_core.c` `e_eval_from_string` / `e_eval_from_bundle` | 完整求值管线 |
| 标识符解析 | `eval_ir.c` `e_push_irtree_and_type_from_expr` | Local + DebugInfoMatch 路径 |
| 全局名匹配 | `dbg_info.c` `di_match_from_string` → `di_match_artifact_create` | artifact cache 异步查找 |
| artifact cache | `artifact_cache.c` `ac_artifact_from_key_` | 通用异步计算缓存 |
| eval 缓存 | `eval_core.c` `e_select_base_ctx` (776 行) | 每帧清空 |
| RDI 全局变量 | `lib_rdi/rdi.h` `RDI_SectionKind_GlobalVariables` | 格式定义 |
| CLI 主循环 | `raddbg_main.c` (859-979 行) | 16ms 帧循环 |
