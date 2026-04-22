

# 目标


目标是希望 实现一个cli 版本的raddebgger

cli 版本需要具备除了 ui 之外的所有功能

cli 主要是可以 为甚给ai 工具使用,以及后续的mcp 工具进行调用方便进行调试

目前rad 如果启动一定要 启动 相关的ui , 

D:\Workspace\raddebugger2 这个其实我之前已经实现过一些了, 你可以进行参考, 但是不要参考全部, 这个已经被废弃了

现在是需要你编译出一个 raddebugger 的版本, 然后支持 -cli 的参数 , 就可以避免ui 的启动

doc 目录中新建以一些规范, 规定下git 的提交规范

然后 可以通过进程间通信 查找 raddebugger 的各种信息

---

# 实施方案

## 核心思路

**极简方案**：在 `raddbg_main.c` 中新增 `ExecMode_CLI`。传入 `--cli` 时，跳过 GUI/渲染层，启动调试引擎核心 + IPC 端点，保持进程运行。

**不需要重新实现命令系统**。原版已有完整的 IPC 机制（`--ipc`），支持发送任意 `RD_CmdKind` 命令。CLI 模式只需要做到：
1. **无 UI 启动**（不初始化窗口/渲染/字体）
2. **保留 stdin/stdout**（不关闭标准句柄）
3. **开放 IPC 端点**（共享内存 + 信号量）
4. **引擎持续运行**（事件循环不退出）

外部交互全部通过已有的 IPC：
```bash
# 终端 1：启动无 UI 的调试实例
raddbg --cli target.exe

# 终端 2：通过 IPC 发送命令
raddbg --ipc open_file "foo.c"
raddbg --ipc --pid:12345 run
```

## 与废弃版 raddebugger2 的区别

- raddebugger2 拆成了 3 个独立进程（CLI REPL + driver IPC 层 + daemon 后端），还自造了一套文本命令解析和 JSON 序列化，过于复杂
- 本方案：**同一个 exe，一个 `--cli` 参数搞定**，所有调试命令走现有 IPC 通道

## 工作拆解

### Phase 1: `--cli` 无 UI 启动
- [ ] 创建 `doc/` 目录和 git 提交规范文档
- [ ] 在 `raddbg_main.c` 中新增 `ExecMode_CLI`
- [ ] `--cli` 参数解析
- [ ] CLI 模式精简初始化（`dmn` + `ctrl` + `d` + `rd` 简化版，跳过 `os_gfx` / `fp` / `r` / `fnt`）
- [ ] CLI 模式不关闭 stdin/stdout/stderr
- [ ] 初始化 IPC 共享内存端点（复用现有逻辑）
- [ ] CLI 主循环：等待 IPC 消息 + 处理 ctrl 事件 + stdout 输出事件日志
- [ ] 验证编译和 `raddbg --cli` 基本运行
- [ ] 验证 `raddbg --ipc` 可以向 CLI 实例发送命令

### Phase 2: MCP 集成
- [ ] Python MCP 服务器，启动并管理 `raddbg --cli` 进程
- [ ] 通过 `--ipc` 转发 MCP 工具调用
- [ ] 会话管理

## 关键设计决策

1. **不自造命令系统**：所有调试能力（断点、步进、查线程、查栈等）走现有 IPC + `RD_CmdKind`
2. **单一可执行文件**：`raddbg.exe --cli` 就是无 UI 版本，不拆进程
3. **运行时分支**：GUI 和 CLI 代码都编译进去，`--cli` 参数运行时选择模式
4. **CLI stdout 输出事件日志**：进程启动/退出、断点命中、异常等事件打印到 stdout，方便外部工具监控

---







# Raddebugger 知识库使用指南

## 获取方式

### 1. 内置 RAG 搜索（推荐）

CodeBuddy IDE 内置了 RAG 搜索能力，可直接访问 raddebugger 知识库。无需额外配置，直接用自然语言提问即可。

**可用的知识库名称**: `raddebuger`

**示例提问**:
- "查一下 raddebugger 的项目架构"
- "raddebugger 的 PDB 解析流程是怎样的？"
- "搜索 raddebugger 中 UI 系统的实现"

### 2. MCP 工具（knot）

通过 `~/.codebuddy/mcp.json` 配置 knot MCP 服务，可使用 `knowledgebase_search` 工具进行检索。

**配置文件**: `c:\Users\scottmei\.codebuddy\mcp.json`

```json
{
  "mcpServers": {
    "knot": {
      "url": "http://mcp.knot.woa.com/open/mcp",
      "headers": {
        "x-knot-knowledge-uuids": "e60442e72cef4bc18b5f235bd20eb320",
        "x-knot-api-token": "<your-api-token>"
      }
    }
  }
}
```

**知识库 UUID**: `e60442e72cef4bc18b5f235bd20eb320`

## 知识库内容

raddebugger 知识库包含以下数据类型：

| 数据类型 | 说明 | 用途 |
|---------|------|------|
| `git` | 源代码检索 | 按函数名或语义搜索代码片段 |
| `git_iwiki` | 代码库总结 | 检索架构、模块交互、关键实现 |
| `git_commit` | 变更历史 | 查看提交列表、比较差异 |
| `git_merge_request` | 合并请求 | 查看代码合入记录 |

## 知识库覆盖的模块

1. **MSF 文件解析** — PDB 格式解析（v2.0/v7.0），`src/msf`
2. **调试器核心** — RAD Debugger，PDB/CodeView/DWARF → RDI 转换，`linker`、`pdb`、`dwarf`、`rdi_from_*`、`regs`
3. **操作系统抽象** — 跨平台系统服务封装（Linux/Windows），`metagen_os`、`os/core`、`base`
4. **图形渲染与 UI** — D3D11/OpenGL 后端 + UI 系统，`render`、`d3d11`、`opengl`、`ui`、`font_provider`
5. **二进制文件处理** — PE/COFF/ELF 格式解析，`pe`、`coff`、`elf`、`radbin`、`tester`
