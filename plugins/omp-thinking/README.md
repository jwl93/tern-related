# OMP Thinking

Docked thinking panel that streams the focused omp session's reasoning steps for
the current turn newest first with start times and durations, while hiding
thought blocks in the chat stream.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/omp-thinking
```

## Features

左侧停靠栏「思考」面板：实时显示当前聚焦 omp 会话在本轮对话里的思考过程（流式），位于多智能体面板下方、omp 命令面板上方；聊天流里不再显示思考块。

- 数据来自 omp 的 TSP surface（`omp.thinking` / `omp.thinking.live` 节点）：周期性完整读取定位本轮最后一条用户消息之后的思考节点，再用 `surface(root = …)` 低成本轮询最后一条思考节点以跟随流式输出。
- 面板按最新在前倒序显示本轮最近 4 段思考（与 omp 命令面板一致）：每段标题行有开始时间（`HH:MM:SS`，跨天为 `MM-DD HH:MM`）、「思考 N」和耗时（进行中为「思考中…」），正文保留换行并自动换行。
- 开始时间优先取插件实时观察到该段出现的时间；已有段落由 `thinking_times.py` 读取当前 omp 会话 JSONL 里本轮 thinking 消息的时间戳减去耗时得到。
- 头部显示「N 段 · 耗时 / 思考中」，点击标题栏折叠/展开，折叠状态记在插件 `kv`。
- 拖拽面板底部握柄调整高度，双击握柄恢复默认；高度变化记在插件 `kv`，下方执行命令面板会跟随移动并自动调整高度。
- 需要 omp 的 `hideThinkingBlock=false`（见仓库 `config/omp.patch`）才会把思考块发送给 Tern；面板可见时执行命令面板自动下移并缩短，隐藏或折叠时恢复，与多智能体面板的折叠/隐藏状态联动。
- 插件样式隐藏聊天流里的思考块（`.sf-main [data-chat-part="thought"]`），思考只在左侧面板展示。

## Requirements

- omp with `hideThinkingBlock=false` so thinking blocks reach Tern (see `config/omp.patch`).
- Python 3 on `PATH` for `thinking_times.py` (`/usr/bin/python3` on macOS, `python` on Windows; override with `PYTHON_BIN`).
- Optional: `omp-commands` shares the same dock column and moves below this panel while it is visible.
