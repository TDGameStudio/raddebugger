# raddebugger CLI 异步事件处理方案

## 1. 问题背景

### 1.1 现状

当前 IPC 采用**一次性请求-响应**模型：

```
Sender 进程 (raddbg --ipc)          CLI 进程 (raddbg --cli)
─────────────────────────           ─────────────────────────
① 写命令到 sender2main 共享内存
② signal sender2main_semaphore
③ 等待 main2sender_semaphore        ④ signaler 线程收到信号
                                    ⑤ 转发到 ring buffer
                                    ⑥ 主循环读取，执行命令
                                    ⑦ 结果写入 cmd_outputs
                                    ⑧ cmd_outputs → main2sender 共享内存
                                    ⑨ signal main2sender_semaphore
⑩ 读取结果，打印到 stdout
⑪ 退出进程                          (继续运行)
```

### 1.2 问题

对于 `run`、`step_over` 等异步命令，Sender 在步骤 ⑪ 退出后就无法再接收后续事件：

```
t=0ms    Sender 发送 "run"
t=16ms   CLI 回复 "ok: running"，Sender 收到后退出 ← 进程已死
t=500ms  断点触发，CLI 生成 "[event] stopped ..."
         → 无 Sender 监听，事件仅写入日志文件
```

断点触发、进程退出等异步事件只能通过以下方式获取：
- 读取 `raddbg_cli_{pid}.log` 日志文件（被动）
- 手动发起新的 `raddbg --ipc --pid:XXX status` 轮询（主动但笨重）

---

## 2. 方案对比

| 维度 | 方案 1: 轮询 | 方案 2: `--wait` 阻塞 | 方案 3: 事件队列 | 方案 4: Named Pipe |
|------|-------------|----------------------|-----------------|-------------------|
| 改动量 | 无 | 中等 | 小 | 大 |
| 实时性 | 差（取决于轮询间隔） | 好（信号量驱动） | 差（仍需轮询） | 好（流式推送） |
| 事件丢失 | 可能 | 不会 | 不会 | 不会 |
| 资源开销 | 高（频繁启动进程） | 低（一个进程） | 低 | 低 |
| 多客户端 | 天然支持 | 同时仅一个 wait | 天然支持 | 天然支持 |
| 复杂度 | 最低 | 适中 | 适中 | 最高 |
| 向后兼容 | 完全兼容 | 完全兼容 | 完全兼容 | 需要新协议 |

---

## 3. 方案 1: 外部轮询（零改动）

### 3.1 原理

不修改 raddebugger 代码，由外部脚本自行轮询 `status`：

```bash
raddbg --ipc --pid:53080 run
while true; do
  result=$(raddbg --ipc --pid:53080 status)
  if echo "$result" | grep -q "stopped at:"; then
    echo "Breakpoint hit!"
    raddbg --ipc --pid:53080 bt
    break
  fi
  sleep 0.5
done
```

### 3.2 评估

- **优点**：零改动，现在就能用
- **缺点**：
  - 每次轮询启动一个新 `raddbg.exe` 进程，开销大
  - 轮询间隔决定响应延迟，500ms 已是可接受下限
  - 短暂事件（如进程闪退）可能在两次轮询间丢失

### 3.3 适用场景

简单脚本、一次性自动化任务。

---

## 4. 方案 2: `--wait` 阻塞模式（推荐）

### 4.1 原理

给 IPC Sender 新增 `--wait` 参数。当带此参数时，Sender 不在收到第一个响应后退出，而是持续监听 `main2sender` 共享内存，直到收到终止事件（`[event] stopped` 或 `[event] process_end`）。

### 4.2 用户接口

```bash
# 不带 --wait：行为不变（立即返回）
raddbg --ipc --pid:53080 run
# 输出: ok: running
# (立即退出)

# 带 --wait：阻塞直到目标停下
raddbg --ipc --pid:53080 --wait run
# 输出: ok: running
# (阻塞中...)
# 输出: [event] stopped cause=breakpoint tid=1064 rip=0x7ff7... module=hello_debug.exe
# (自动退出)
```

### 4.3 实现设计

#### 4.3.1 共享内存协议扩展

扩展 `IPCInfo` 结构体，新增 wait 模式标志：

```c
// 当前
struct IPCInfo
{
  U64 msg_size;
};

// 扩展后
struct IPCInfo
{
  U64 msg_size;
  U64 flags;      // bit 0: wait_mode_active
};

#define IPCFlag_WaitMode (1ULL << 0)
```

#### 4.3.2 Sender 端改动 (`ExecMode_IPCSender`)

```c
// 解析 --wait 参数
B32 wait_mode = cmd_line_has_flag(cmd_line, str8_lit("wait"));

// 写入命令时，在消息中嵌入 --wait 标志
// （或在 IPCInfo.flags 中设置 IPCFlag_WaitMode）

// 读取第一次响应（和现在一样）
// ...打印到 stdout...

// 如果 wait_mode，继续循环等待
if(wait_mode)
{
  for(;;)
  {
    // 等待 CLI 端再次 signal（超时 60s）
    if(!os_semaphore_take(ipc_main2sender_signal_semaphore,
                          os_now_microseconds() + 60000000))
    {
      fprintf(stderr, "[timeout] no events received in 60s\n");
      break;
    }

    // 获取锁，读取新数据
    if(os_semaphore_take(ipc_main2sender_lock_semaphore, max_U64))
    {
      IPCInfo *ipc_info = (IPCInfo *)ipc_main2sender_shared_memory_base;
      String8 msg = str8((U8 *)(ipc_info+1), ipc_info->msg_size);
      // ... 打印到 stdout ...
      os_semaphore_drop(ipc_main2sender_lock_semaphore);

      // 检查是否为终止事件
      if(str8_contains(msg, "[event] stopped") ||
         str8_contains(msg, "[event] process_end"))
      {
        break;  // 退出 wait 循环
      }
    }
  }
}
```

#### 4.3.3 CLI 端改动（主循环）

```c
// 新增全局状态
global B32 ipc_wait_active = 0;

// 在读取 IPC 命令时，检查 wait 标志
if(consumed && (ipc_info->flags & IPCFlag_WaitMode))
{
  ipc_wait_active = 1;
}

// 修改 cmd_outputs 写出逻辑：
// 原来: if(ipc_command_frame && has_outputs)
// 改为: if((ipc_command_frame || ipc_wait_active) && has_outputs)
//
// 这样，即使不是「收到命令的那一帧」，异步事件也会写入共享内存

// 在写出 stop/process_end 事件后，清除 wait 状态
if(ipc_wait_active && event_is_terminal)
{
  ipc_wait_active = 0;
}
```

#### 4.3.4 时序图

```
Sender (--wait)              CLI 主进程                  被调试进程
─────────────               ──────────                  ──────────
发送 "run" + WaitMode
等待 signal...               收到命令
                             dispatch Run
                             push "ok: running"
                             写共享内存, signal
收到 "ok: running"           设置 ipc_wait_active=1
打印, 继续等待...
                                                         运行中...
                                                         命中断点
                             收到 D_EventKind_Stop
                             push "[event] stopped ..."
                             ipc_wait_active → 写共享内存
                             signal, 清除 ipc_wait_active
收到 "[event] stopped ..."
打印, 检测到终止事件
退出
```

### 4.4 边界情况处理

| 场景 | 处理方式 |
|------|---------|
| Sender 在 wait 中被 kill | CLI 端下一次写共享内存时 signal 无人接收，不影响 CLI 运行；下次新 Sender 连接时覆盖共享内存 |
| CLI 在 wait 中崩溃 | Sender 的 `os_semaphore_take` 超时（60s）后退出 |
| 多个 Sender 同时 --wait | 共享内存只有一块，后来者覆盖前者的命令；只有一个能收到响应。需文档说明"同一时间只允许一个 --wait 客户端" |
| 进程正常退出而非断点 | `[event] process_end` 同样作为终止事件触发 Sender 退出 |
| 无限运行不停止 | 60s 超时后 Sender 报 timeout 退出，可配置超时时间 `--wait-timeout:120` |

### 4.5 评估

- **优点**：
  - 用户体验好：一条命令完成"运行到断点"的完整流程
  - 实时推送，信号量驱动零轮询
  - 完全向后兼容，不加 `--wait` 时行为不变
  - 复用现有共享内存基础设施，改动量可控
- **缺点**：
  - 同一时间只支持一个 wait 客户端
  - 需要双端（Sender + CLI）都做修改

---

## 5. 方案 3: 事件队列 + `poll_events`

### 5.1 原理

CLI 端维护一个事件队列，异步事件不丢弃而是累积。新增 `poll_events` 查询命令，让 Sender 一次性取走所有未消费的事件。

### 5.2 用户接口

```bash
raddbg --ipc --pid:53080 run           # → "ok: running"
sleep 2
raddbg --ipc --pid:53080 poll_events   # → "[event] stopped cause=breakpoint ..."
raddbg --ipc --pid:53080 poll_events   # → "(no pending events)"
```

### 5.3 实现设计

```c
// CLI 端 - 全局事件队列
global Arena *event_queue_arena;
global String8List event_queue;

// 异步事件到来时（在 rd_frame 中的事件处理部分）
if(g_cli_mode)
{
  str8_list_push(event_queue_arena, &event_queue, event_string);
}

// poll_events 命令处理
if(str8_match(cmd, str8_lit("poll_events")))
{
  if(event_queue.node_count == 0)
  {
    str8_list_push(scratch.arena, &cmd_outputs, str8_lit("(no pending events)"));
  }
  else
  {
    // 把队列中所有事件转移到 cmd_outputs
    for(String8Node *n = event_queue.first; n; n = n->next)
    {
      str8_list_push(scratch.arena, &cmd_outputs, n->string);
    }
    // 清空队列（重置 arena）
    arena_clear(event_queue_arena);
    MemoryZeroStruct(&event_queue);
  }
}
```

### 5.4 评估

- **优点**：
  - 事件不丢失，按序保存
  - 只需修改 CLI 端，Sender 端无需改动
  - 多个 Sender 可以调用（但事件只能被消费一次）
- **缺点**：
  - 仍然需要轮询，实时性差
  - 内存管理需注意：如果长时间不消费，队列可能增长
  - 需要设置队列上限和淘汰策略

---

## 6. 方案 4: Named Pipe 持久连接

### 6.1 原理

用 Windows Named Pipe（或 Unix Domain Socket）替代共享内存，建立持久双向字节流连接。客户端保持连接，CLI 端可以随时推送事件。

### 6.2 用户接口

```bash
raddbg --ipc --pid:53080 --stream
# 进入交互式流模式
> run
ok: running
< [event] stopped cause=breakpoint tid=1064 rip=0x7ff7... module=hello_debug.exe
> bt
< #0 0x7ff773897420 hello_debug.exe!main [hello_debug.c:55]
> exit
```

### 6.3 实现设计（概要）

```c
// CLI 端 - 创建 Named Pipe 服务端
HANDLE pipe = CreateNamedPipeA(
  "\\\\.\\pipe\\raddbg_53080",
  PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED,
  PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE,
  1,          // 最大实例数
  MB(1),      // 输出缓冲区
  MB(1),      // 输入缓冲区
  0, NULL);

// 在专用线程中等待客户端连接
ConnectNamedPipe(pipe, &overlapped);

// 客户端连接后，持续读写：
// - 读取客户端命令 → 转发到主循环
// - 主循环产生输出 → 写入 pipe 推送给客户端
```

### 6.4 消息协议

需要定义帧边界协议，例如长度前缀：

```
[4 字节: payload 长度][payload 字节流]
```

或者用换行分隔的 JSON：

```json
{"type":"command","data":"run"}
{"type":"response","data":"ok: running"}
{"type":"event","data":"stopped","tid":1064,"rip":"0x7ff7..."}
```

### 6.5 评估

- **优点**：
  - 功能最强大，天然支持异步推送和交互式会话
  - 支持多客户端（多个 pipe 实例）
  - 未来可适配 DAP (Debug Adapter Protocol) 标准
- **缺点**：
  - 改动最大，需要重写 IPC 层
  - 需要设计新的消息协议
  - 需要处理连接管理、断线重连等
  - 与现有共享内存架构完全不同

---

## 7. 推荐实施路径

```
阶段          方案                     目标
──────────    ──────────────────       ──────────────────────
短期(1-2天)   方案 2: --wait 阻塞模式   解决最核心的"等断点"需求
中期(1周)     方案 2 + 方案 3 组合      --wait 用于实时等待，
                                       poll_events 用于事后查询
长期(数周)    方案 4: Named Pipe        完整 IDE 集成 / DAP 适配
```

### 7.1 短期优先级

**方案 2** 是投入产出比最高的选择：
- 改动集中在 `raddbg_main.c` 的两个 case（`ExecMode_IPCSender` 和 `ExecMode_CLI`）
- 完全复用现有共享内存和信号量基础设施
- 向后兼容，不影响现有用法
- 满足自动化调试最核心的需求场景

### 7.2 典型使用场景覆盖

| 场景 | 方案 2 实现后的用法 |
|------|-------------------|
| 运行到断点 | `raddbg --ipc --wait run` |
| 单步到下一行 | `raddbg --ipc --wait step_over` |
| 等进程结束 | `raddbg --ipc --wait run` (收到 process_end 退出) |
| 查询当前状态 | `raddbg --ipc status` (无需 --wait，同步返回) |
| 批量自动化 | 脚本中串联多个 --wait 调用 |

---

## 附录 A: 当前 IPC 共享资源清单

| 资源名 | 类型 | 用途 |
|--------|------|------|
| `_raddbg_ipc_sender2main_shared_memory_{pid}_` | 共享内存 (4MB) | Sender → CLI 命令传输 |
| `_raddbg_ipc_sender2main_signal_semaphore_{pid}_` | 信号量 (0,1) | 通知 CLI 有新命令 |
| `_raddbg_ipc_sender2main_lock_semaphore_{pid}_` | 信号量 (1,1) | 互斥写保护 |
| `_raddbg_ipc_main2sender_shared_memory_{pid}_` | 共享内存 (4MB) | CLI → Sender 结果传输 |
| `_raddbg_ipc_main2sender_signal_semaphore_{pid}_` | 信号量 (0,1) | 通知 Sender 有新结果 |
| `_raddbg_ipc_main2sender_lock_semaphore_{pid}_` | 信号量 (1,1) | 互斥读保护 |
| `ipc_s2m_ring_buffer` | 进程内环形缓冲区 (4MB) | signaler 线程 → 主线程桥接 |

## 附录 B: 相关源文件

| 文件 | 相关内容 |
|------|---------|
| `src/raddbg/raddbg_main.c` | IPC 共享内存创建、signaler 线程、Sender 逻辑、CLI 主循环 |
| `src/raddbg/raddbg_core.c` | `rd_frame()` 命令处理、`cmd_outputs` 生成、异步事件通知 |
| `src/raddbg/raddbg_core.h` | `RD_State` 结构体定义（含 `cmd_outputs`） |
