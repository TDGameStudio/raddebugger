# Raddebugger CLI 模式：实现、修复与 IPC 通信

## 概述

本文档记录了 raddebugger CLI 无头调试模式的完整实现过程，包括架构设计、遇到的 Bug 及修复方案、以及底层 IPC 通信机制的详细说明。

CLI 模式的核心目标：**同一个 `raddbg.exe`，通过 `--cli` 参数启动无 GUI 的调试实例，外部工具通过 `--ipc` 发送命令并获取结果**，为 AI 工具和 MCP 集成提供自动化调试能力。

---

## 一、架构设计

### 执行模式

```
raddbg.exe --cli                → ExecMode_CLI       （无头调试服务端）
raddbg.exe --ipc <command>      → ExecMode_IPCSender  （命令发送客户端）
raddbg.exe                      → ExecMode_Normal     （GUI 模式）
```

三种模式编译在同一个可执行文件中，运行时根据命令行参数选择分支。

### CLI 模式工作流

```
┌─────────────────────────────────────────────────────────────────┐
│                    ExecMode_CLI 主循环                           │
│                                                                 │
│  1. g_cli_mode = 1                                              │
│  2. 初始化输出（控制台 + 日志文件）                                │
│  3. 全层初始化（dmn → ctrl → gfx → fp → r → fnt → d → rd）     │
│  4. 创建 IPC 共享内存端点（按 PID 命名）                          │
│  5. 启动 signaler 线程                                          │
│  6. 进入无头主循环：                                              │
│     ┌──────────────────────────────────────────┐                │
│     │ a) 从 ring buffer 读取 IPC 命令           │                │
│     │ b) 派发为 RunExternalDriverTextCommand    │                │
│     │ c) 调用 update() 运行一帧引擎逻辑         │                │
│     │ d) 收集 cmd_outputs → 写回 IPC + 日志     │                │
│     │ e) sleep 16ms                            │                │
│     └──────────────────────────────────────────┘                │
└─────────────────────────────────────────────────────────────────┘
```

---

## 二、实现细节

### 2.1 入口点与参数解析

**文件**: `src/raddbg/raddbg_main.c`

```c
// entry_point() 中
if(cmd_line_has_flag(cmd_line, str8_lit("cli")))
{
    exec_mode = ExecMode_CLI;
}
else if(cmd_line_has_flag(cmd_line, str8_lit("ipc")))
{
    exec_mode = ExecMode_IPCSender;
}
```

### 2.2 Windows GUI 子系统的 stdout 问题

raddebugger 是 Windows GUI 子系统应用（`/SUBSYSTEM:WINDOWS`），默认没有 stdout。CLI 模式需要输出文本，解决方案是**双通道输出**：

```c
// 策略：尝试获取控制台句柄，始终写入日志文件
HANDLE cli_stdout = INVALID_HANDLE_VALUE;
HANDLE cli_log_file = INVALID_HANDLE_VALUE;

// 1. 先尝试获取已有的 stdout（如被管道重定向时有效）
cli_stdout = GetStdHandle(STD_OUTPUT_HANDLE);

// 2. 如果无效，尝试附加到父进程控制台
if(cli_stdout == NULL || cli_stdout == INVALID_HANDLE_VALUE)
{
    if(AttachConsole(ATTACH_PARENT_PROCESS))
    {
        cli_stdout = GetStdHandle(STD_OUTPUT_HANDLE);
    }
}

// 3. 始终打开日志文件，确保输出不丢失
cli_log_file = CreateFileA("raddbg_cli.log", GENERIC_WRITE, FILE_SHARE_READ,
                           NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
```

`cli_printf` 宏同时写入两个目标：
- **控制台句柄**（如果可用）—— 实时输出
- **日志文件** `raddbg_cli.log`（始终可用）—— 持久化记录，支持 `FILE_SHARE_READ` 允许外部工具实时读取

### 2.3 全层初始化

CLI 模式需要完整的调试器层初始化，因为 eval 表达式求值依赖渲染/字体上下文中的部分基础设施：

```c
dmn_init();         // 调试守护进程（OS 调试 API）
ctrl_init();        // 控制层（进程/线程管理）
os_gfx_init();      // 图形抽象层（CLI 模式下为空操作）
fp_init();          // 字体提供者
r_init(cmd_line);   // 渲染器
fnt_init();         // 字体系统
d_init();           // 调试引擎核心
rd_init(cmd_line);  // RAD Debugger 上层（命令系统、配置管理）
```

通过 `g_cli_mode = 1` 全局标志，在 `rd_frame()` 等关键路径中跳过 GUI 特有的逻辑。

### 2.4 新增 CLI 查询命令

在 `src/raddbg/raddbg_core.c` 的 `RD_CmdKind_RunExternalDriverTextCommand` 处理器中，新增了 5 个 CLI 专用查询命令：

| 命令 | 用途 | 实现方式 |
|------|------|---------|
| `eval <expr>` | 在当前线程/帧上下文求值表达式 | `e_eval_from_string()` + `ev_string_iter` |
| `list_locals` | 列出当前帧所有局部变量及其值 | `e_ir_ctx->locals_map` 遍历 |
| `bt` / `backtrace` | 显示当前线程调用栈 | `ctrl_call_stack_from_thread()` + RDI 符号查询 |
| `list_threads` | 列出所有线程 | `ctrl_entity_array_from_kind(CTRL_EntityKind_Thread)` |
| `status` | 调试器整体状态 | 进程数 + 运行状态 + 目标列表 + 停止位置 |
| `list_modules` | 列出已加载模块 | `ctrl_entity_array_from_kind(CTRL_EntityKind_Module)` |
| `regs` / `list_registers` | 显示当前帧寄存器值 | `CTRL_CallStack` + `regs_reg_code_string_table` |
| `read_memory <addr> [n]` | 读取目标进程内存 | `ctrl_process_memory_read()` |
| `select_thread <tid>` | 切换活跃线程 | `RD_CmdKind_SelectThread` |
| `select_frame <idx>` | 切换栈帧 | `rd_base_regs()->unwind_count` |
| `help` | 显示可用命令列表 | 静态文本输出 |

所有命令的结果都推入 `rd_state->cmd_outputs` 链表，由主循环收集并通过 IPC 返回。

### 2.5 内置命令的复用

CLI 查询命令之外的所有命令（如 `add_target`、`run`、`launch_and_step_into` 等）直接走现有的命令派发系统：

```c
if(!handled_cli_query)
{
    RD_CmdKindInfo *cmd_kind_info = rd_cmd_kind_info_from_string(cmd_kind_name);
    if(cmd_kind_info != &rd_nil_cmd_kind_info) RD_RegsScope()
    {
        // 解析 --key:value 命名参数
        for EachNonZeroEnumVal(RD_RegSlot, s)
        {
            String8 value = cmd_line_string(&msg_cmd_line, reg_slot_name);
            if(value.size != 0)
                rd_regs_fill_slot_from_string(s, cmd_kind_info->query.expr, value);
        }
        // 解析位置参数
        if(primary_args_string.size != 0)
            rd_regs_fill_slot_from_string(cmd_kind_info->query.slot, ...);
        // 派发命令
        rd_push_cmd(cmd_kind_name, rd_regs());
    }
}
```

这意味着 raddebugger 已有的全部 `RD_CmdKind`（数百个命令）都可以通过 IPC 在 CLI 模式下使用。

---

## 三、Bug 修复记录

### 3.1 致命崩溃：UI eval 路径在 CLI 模式被触发（0xc0000005）

**现象**: 发送 `launch_and_step_into --cfg:0x263` 时，进程崩溃。

**调用栈**:
```
ui_top_tags_key
  → ui_color_from_name
  → rd_title_fstrs_from_cfg
  → ev_block_tree_from_eval
  → rd_regs_fill_slot_from_string
```

**根因 A — 空位置参数覆盖命名参数**:

命令 `launch_and_step_into --cfg:0x263` 解析流程：
1. 先解析 `--cfg:0x263`，正确设置 `rd_regs()->cfg = 0x263`
2. 然后处理位置参数，但 `--cfg` 后面没有位置参数
3. **原代码无条件调用** `rd_regs_fill_slot_from_string(slot, expr, "")`
4. 空字符串把 `rd_regs()->cfg` 重置为 `0`
5. `cfg_node_from_id(0)` 返回 nil 节点，后续代码解引用导致崩溃

**修复**: 增加非空守卫：
```c
// 修复前：无条件调用
rd_regs_fill_slot_from_string(slot, expr, primary_args_string);

// 修复后：仅在有位置参数时才调用
if(primary_args_string.size != 0)
{
    rd_regs_fill_slot_from_string(slot, expr, primary_args_string);
}
```

**根因 B — UI 依赖的 eval 路径**:

`rd_regs_fill_slot_from_string` 处理 `RD_RegSlot_Cfg` 时，如果输入不是 `$` 开头的 ID 格式，会走 `ev_block_tree_from_eval()` 路径来解析。这条路径需要完整的 UI 上下文（`ui_top_tags_key`），在无头 CLI 模式下 UI 未初始化，导致空指针崩溃。

**修复**:
1. 增加 `0x` 前缀的直接解析，让十六进制 ID 不走 eval 路径：
```c
// 支持 0x 开头的十六进制 ID，直接解析为数字
if(str8_match(str8_prefix(value, 2), str8_lit("0x"), StringMatchFlag_CaseInsensitive))
{
    try_u64_from_str8_c_rules(value, &id);
}
```
2. 用 `!g_cli_mode` 守卫 eval 路径，防止在 CLI 模式下触发

### 3.2 os_get_events() 无头模式阻塞

**现象**: CLI 模式启动后主循环卡住，不响应 IPC 命令。

**根因**: `rd_frame()` 中调用 `os_get_events()` 获取窗口消息，无窗口时无限阻塞。

**修复**: 条件化调用：
```c
if(!g_cli_mode)
{
    os_get_events(scratch.arena, &events);
}
```

### 3.3 编译/链接错误

| 错误 | 修复 |
|------|------|
| `E_MsgKind_Error` 未声明 | 改为 `E_MsgKind_MalformedInput` |
| `di_rdi_from_key` 参数不匹配 | 更新为 4 参数版本 `di_rdi_from_key(access, key, 0, 0)` |
| `di_rdi_parsed_nil` 未声明 | 改为 `rdi_parsed_nil` |
| `ctrl_query_cached_rip_from_thread` 未解析 | 改为 `d_query_cached_rip_from_thread_unwind(thread, 0)` |
| UTF-8 em dash 导致 C4819 警告 | 替换为 ASCII 连字符 |

---

## 四、IPC 通信机制详解

### 4.1 架构概览

```
 外部工具 (ExecMode_IPCSender)          CLI 实例 (ExecMode_CLI)
 ┌─────────────────────────┐           ┌────────────────────────────────┐
 │                         │           │                                │
 │  1. 查找目标 PID        │           │  启动时创建 4 个命名内核对象：    │
 │     (扫描进程列表       │           │  - sender2main 共享内存          │
 │      或 --pid 指定)     │           │  - sender2main 信号量 x2        │
 │                         │           │  - main2sender 共享内存          │
 │  2. 打开同名共享内存     │           │  - main2sender 信号量 x2        │
 │                         │           │                                │
 │  3. 写入命令 ──────────────────────→│  signaler 线程 → ring buffer   │
 │     sender2main         │           │  主循环消费 → 执行命令           │
 │                         │           │                                │
 │  4. 等待响应 ←──────────────────────│  结果写入 main2sender           │
 │     main2sender         │           │  + cli_printf 输出到日志         │
 │                         │           │                                │
 │  5. 打印到 stdout       │           │                                │
 └─────────────────────────┘           └────────────────────────────────┘
```

### 4.2 命名内核对象

每个 raddbg 实例按 PID 创建**两组**共享资源，每组 3 个内核对象：

```
方向: sender → main（发送命令）
  _raddbg_ipc_sender2main_shared_memory_{pid}_    ← 共享内存
  _raddbg_ipc_sender2main_signal_semaphore_{pid}_ ← 信号量：通知"有新消息"
  _raddbg_ipc_sender2main_lock_semaphore_{pid}_   ← 信号量：互斥访问

方向: main → sender（返回结果）
  _raddbg_ipc_main2sender_shared_memory_{pid}_    ← 共享内存
  _raddbg_ipc_main2sender_signal_semaphore_{pid}_ ← 信号量：通知"结果已就绪"
  _raddbg_ipc_main2sender_lock_semaphore_{pid}_   ← 信号量：互斥访问
```

按 PID 命名保证了多实例不冲突，客户端只需知道目标 PID 就能连接。

### 4.3 共享内存布局

```
┌──────────────────────────────────────────────────┐
│ IPCInfo (结构体头部)                               │
│   └── msg_size: U64  (消息长度)                    │
├──────────────────────────────────────────────────┤
│ buffer[0..IPC_SHARED_MEMORY_BUFFER_SIZE - sizeof] │
│   └── 消息内容 (UTF-8 文本)                        │
└──────────────────────────────────────────────────┘
```

### 4.4 发送命令的完整流程

**客户端（`ExecMode_IPCSender`）**:

```
1. 确定目标 PID
   - 如果指定了 --pid:12345，直接使用
   - 否则扫描系统进程列表，找到同名 raddbg 进程

2. 打开目标实例的 sender2main 共享内存（按 PID 命名）

3. 获取 lock 信号量（互斥）
   os_semaphore_take(sender2main_lock)

4. 将命令行参数拼接为文本，写入共享内存
   ipc_info->msg_size = msg.size
   MemoryCopy(buffer, msg.str, msg.size)

5. 释放 signal 信号量（通知服务端）
   os_semaphore_drop(sender2main_signal)

6. 释放 lock 信号量
   os_semaphore_drop(sender2main_lock)

7. 等待 main2sender 的 signal 信号量（阻塞等待结果）
   os_semaphore_take(main2sender_signal)

8. 读取 main2sender 共享内存中的响应，打印到 stdout
```

**服务端（`ExecMode_CLI`）**:

```
signaler 线程:
  1. 阻塞等待 sender2main signal 信号量
  2. 获取 sender2main lock 信号量
  3. 从共享内存读取消息
  4. 写入进程内的 ring buffer（ipc_s2m_ring_buffer）
  5. 释放 lock 信号量

主循环:
  1. 从 ring buffer 读取消息
  2. 派发为 RD_CmdKind_RunExternalDriverTextCommand
  3. 调用 update() 执行一帧引擎逻辑
  4. 收集 rd_state->cmd_outputs
  5. 获取 main2sender lock
  6. 将输出写入 main2sender 共享内存
  7. 释放 main2sender signal（通知客户端"结果准备好了"）
  8. 释放 main2sender lock
  9. 同时通过 cli_printf 写入日志文件
```

### 4.5 为什么需要 signaler 线程 + ring buffer？

共享内存上的信号量等待是**阻塞**操作。如果主循环直接等待 IPC，会阻塞引擎帧处理。因此引入了一个专门的 signaler 线程：

- **signaler 线程**: 负责阻塞等待 IPC 信号量，将消息搬运到进程内的 ring buffer
- **主循环**: 非阻塞地轮询 ring buffer，每帧检查是否有新消息

ring buffer 使用 mutex + condition variable 在两个线程间同步。

---

## 五、使用示例

### 启动 CLI 模式

```bash
# 终端 1：启动无头调试实例
build\raddbg.exe --cli
# 输出：[raddbg-cli] pid: 38084
#       [raddbg-cli] send commands via: raddbg --ipc --pid:38084 <command>
#       [raddbg-cli] ready.
```

### 发送命令

```bash
# 终端 2：查看状态
build\raddbg.exe --ipc --pid:38084 status

# 查看帮助
build\raddbg.exe --ipc --pid:38084 help

# 添加调试目标
build\raddbg.exe --ipc --pid:38084 add_target "test\hello_debug\hello_debug.exe"

# 启动目标并停在入口点
build\raddbg.exe --ipc --pid:38084 launch_and_step_into --cfg:0x263

# 查看线程列表
build\raddbg.exe --ipc --pid:38084 list_threads

# 查看调用栈
build\raddbg.exe --ipc --pid:38084 bt

# 查看局部变量
build\raddbg.exe --ipc --pid:38084 list_locals

# 求值表达式
build\raddbg.exe --ipc --pid:38084 eval argc

# 查看加载的模块
build\raddbg.exe --ipc --pid:38084 list_modules

# 查看寄存器
build\raddbg.exe --ipc --pid:38084 regs

# 读取内存（地址 0x7ff6521a7420，64字节）
build\raddbg.exe --ipc --pid:38084 read_memory 0x7ff6521a7420 64

# 切换线程
build\raddbg.exe --ipc --pid:38084 select_thread 22464

# 切换栈帧
build\raddbg.exe --ipc --pid:38084 select_frame 1

# 退出调试器
build\raddbg.exe --ipc --pid:38084 exit
```

### 实际输出日志

以下是一次完整调试会话的 `raddbg_cli.log` 输出：

```
[raddbg-cli] pid: 38084
[raddbg-cli] send commands via: raddbg --ipc --pid:38084 <command>
[raddbg-cli] ready. commands: eval, list_locals, bt, list_threads, status, + all built-in commands
[raddbg-cli] recv: "--ipc --pid:38084 status"
[raddbg-cli] processes: 0, running: no, targets: 2
[raddbg-cli]   target $263: exe="...\hello_debug.exe" (enabled)
[raddbg-cli] recv: "--ipc --pid:38084 launch_and_step_into --cfg:0x263"
[raddbg-cli] recv: "--ipc --pid:38084 status"
[raddbg-cli] processes: 1, running: no, targets: 2
[raddbg-cli] stopped at: tid=22464 rip=0x7ff6521a7420
[raddbg-cli] recv: "--ipc --pid:38084 list_threads"
[raddbg-cli] * [0] tid=22464 "main_thread"
[raddbg-cli]   [1] tid=83908
[raddbg-cli] recv: "--ipc --pid:38084 bt"
[raddbg-cli] #0 0x7ff6521a7420 hello_debug.exe!main [hello_debug.c:50]
[raddbg-cli] #1 0x7ff6521a7ae8 hello_debug.exe!__scrt_common_main_seh [exe_common.inl:288]
[raddbg-cli] #3 0x7ffa2fede8d7 kernel32.dll+0x2e8d7
[raddbg-cli] #4 0x7ffa30eec48c ntdll.dll+0x8c48c
[raddbg-cli] recv: "--ipc --pid:38084 list_locals"
[raddbg-cli] argc = 0
[raddbg-cli] argv = 0x0
[raddbg-cli] x = 0
[raddbg-cli] y = 0
[raddbg-cli] z = 0
[raddbg-cli] sum = 0
[raddbg-cli] recv: "--ipc --pid:38084 eval argc"
[raddbg-cli] argc = 0
```

---

## 六、修改文件清单

| 文件 | 修改内容 |
|------|---------|
| `src/raddbg/raddbg_main.c` | 新增 `ExecMode_CLI` 完整实现：参数解析、输出设置、IPC 初始化、无头主循环 |
| `src/raddbg/raddbg_core.c` | 新增 5 个 CLI 查询命令；修复 `os_get_events` 阻塞；修复 `rd_regs_fill_slot_from_string` 中的 hex ID 解析和空参数覆盖问题；增加 `g_cli_mode` 守卫 |

---

## 七、v2 改进（已完成）

### 异步事件通知
- `D_EventKind_Stop` 和 `D_EventKind_ProcessEnd` 事件会自动写入 `cmd_outputs`
- CLI 日志会显示 `[event] stopped cause=breakpoint tid=xxx rip=0xxx module=xxx` 格式的通知
- 即使没有 IPC 命令，异步事件也会输出到 `cli_printf`

### 错误可见性
- `log_user_error` 的错误信息在 CLI 模式下会输出到 `cmd_outputs`（不再静默丢失）

### 安全退出
- `exit` 命令在 CLI 模式下跳过 GUI 确认弹窗，直接退出
- Ctrl+C 注册了 `SetConsoleCtrlHandler`，可优雅关闭

### IPC 修复
- 修复了 ring buffer 消息边界读取 bug（`unconsumed_size` 未减去 `sizeof(U64)`）
- IPC 发送端写锁改为 10 秒超时（避免目标崩溃后永久挂起）
- 输出超过 4MB 缓冲时附加 `[truncated]` 标记

### 命令反馈
- `run`/`step_into`/`step_over`/`halt` 等命令执行后返回 `ok: xxx` 确认
- `run` 无目标时返回明确错误而不是静默触发文件对话框
- `add_target` 在 CLI 模式下校验路径存在性（不存在则返回 warning）

### 新增命令
- `list_modules`、`regs`、`read_memory`、`select_thread`、`select_frame`、`help`

### 其他
- 日志文件按 PID 命名（`raddbg_cli_{pid}.log`）或支持 `--log:path` 参数
- 退出时关闭日志文件句柄
- 非 Windows 平台提供 `cli_printf` 的 `fprintf` 回退
- `auto_run`/`auto_step` 设置 `non_graphical` 标志

---

## 八、后续工作（Phase 2）

- [ ] Python MCP 服务器封装，启动并管理 `raddbg --cli` 进程
- [ ] 通过 `--ipc` 转发 MCP 工具调用
- [ ] 会话管理（多个调试实例）
