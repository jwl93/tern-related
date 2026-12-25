# OMP Sessions

Adds a history entry beside the tab bar that lists recent omp sessions with
project and time, resumes closed ones in a new tab and focuses sessions already
open.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/omp-sessions
```

## Features

在标签栏左侧（红框位置，头像和第一个标签页之间）添加一个「↺ 历史」入口，列出最近的 omp 会话。

- 点击入口弹出最近会话列表（按最近活动时间倒序）：标题、项目目录、时间；已打开的标「已打开」。
- 点击已关闭的会话：在当前窗口新标签页里用 `omp --resume <会话文件>` 恢复，并把标签页重命名为会话标题；原会话文件按 omp 正常方式续写。
- 点击已打开的会话：关闭列表并切换到对应标签页/窗格，不会重复打开。
- 按 Esc、点击列表外任意位置或再次点击入口关闭列表。
- 列表数据来自 `~/.omp/agent/sessions/<目项目录>/*.jsonl`（读取文件开头解析标题、cwd、首条提问和 mtime），由插件内的 `sessions.py` 生成；标题为空时用首条提问或会话 id 兜底。
- 命令面板提供 **最近 omp 会话…**（`plugin.omp-sessions.recent_sessions`）。
- 仅在横向顶部标签栏时显示入口；侧边/竖向标签栏或窗口过窄时自动隐藏。

按钮位置通过 `tern ctl dump 'nav#tabbar > div.tb-in > div.tb-tabs'` 实时测量，跟随窗口缩放、分屏和左侧栏变化。

## Requirements

- omp sessions saved under `~/.omp/agent/sessions/` (or `OMP_SESSIONS_DIR`).
- Python 3 on `PATH` for `sessions.py` (`/usr/bin/python3` on macOS, `python` on Windows; override with `PYTHON_BIN`).
- Windows: the window plugin derives the Tern control endpoint `\\.\pipe\tern-<USERNAME>-admin` for the tab-bar geometry lookup, and `sessions.py` writes UTF-8 bytes so Chinese titles load regardless of the console code page.
- The horizontal top tab bar layout; the entry hides itself on vertical or side tab bars.
