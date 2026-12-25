# Agent Panel

Docked left sidebar panel that lists the coding agents of the current tab with
their live state and latest reply, and starts, switches, interrupts or closes
them; it hides itself on tabs without agents when the focused block is not a
terminal (files, plugin blocks such as the marketplace, browser and so on).

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/agent-panel
```

## Features

当前标签页的多智能体维护面板。一个标签对应一个项目；项目里可以同时开 1–3 个（或更多）智能体，各自工作，面板负责汇总、启动、跟进和收尾。

## 显示什么

面板挂在窗口左侧的停靠列上（`overlay.panel`，`left: 12px`，宽度 400px），omp 命令面板紧贴在它下方；主区域左侧让出这一列。焦点在非终端视图且该标签没有智能体时（文件、插件市场等插件块、浏览器等），面板与左侧停靠列自动隐藏，内容区占满（仅右侧保留 Files）；切回智能体或终端标签后自动恢复。Files 文件窗格固定在窗口最右侧（默认宽 240px，可拖动调整），会话分屏排在左侧停靠栏和右侧 Files 之间，不会跑到面板或 Files 下面。
- 点击面板头部可收起成一行，状态记在插件 `kv`。
- 拖拽面板底部握柄调整高度；拖拽左侧停靠列与聊天区的纵向边界握柄调整停靠列和聊天区宽度（三个面板同步）；高度/宽度变化记在插件 `kv`，双击握柄恢复默认。
- 拖拽右侧 Files 文件列表左缘的竖向握柄调整文件列表宽度（160–640px），双击握柄恢复默认 240px；宽度记在插件 `kv`。
- 智能体标题可改：点击行内 `✎` 或双击智能体标题进入编辑，回车或失焦保存，`Esc` 取消，清空后恢复自动标题（优先 omp 会话标题/任务描述）；自定义标题按 pane 记在插件 `kv`。

- **标签项目**：标题是当前标签聚焦窗格的目录名，下方显示目录路径。
- **本标签的智能体**：`cx.agents:list()` 里属于当前标签的 agent（omp 聊天块和终端里运行的 omp），按 pane id 稳定排序。
- **每行状态**：
  - 工作中：蓝色圆点，显示「中断」按钮
  - 等待处理：黄色圆点，需要你去对应窗格确认/输入
  - 空闲：灰色圆点
  - 已完成 / 失败：你在别的窗格时该智能体结束了一轮，会标成绿色「已完成」或红色「失败」；点开它的窗格后恢复「空闲」
  - 已结束：程序已退出
- **预览**：最近一条助手回复；结束一轮后会显示该轮摘要。
- **操作**：
  - 点标题/预览：切到对应智能体窗格（并清除「已完成」标记），跟进直接在它自己的交互界面里进行
  - 「中断」：仅工作中显示，停止当前回合（`cx.agents:interrupt`）
  - `×`：确认后关闭智能体（`cx.agents:stop`）
  - 底部输入框 + 「启动」/ 回车：在当前标签里以当前项目目录分屏启动一个新智能体（`cx.agents:start`，`how = "split"`）

## 命令

命令面板：**显示/收起智能体面板**（`plugin.agent-panel.toggle`）。
