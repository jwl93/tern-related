# OMP New Session

Adds a New Session button beside omp's send button that forks the current
conversation into a new tab and sends the current draft there, leaving the
original chat untouched.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/omp-new-session
```

## Features

在聚焦的 omp 输入框里，把「新会话」按钮放在发送按钮右侧（发送按钮自动左移让出位置）。

- 点击按钮（或命令面板执行 **在新会话发送当前输入**）会用 `omp --fork` 把当前会话分叉到一个新的 omp 会话标签页，再发送当前草稿：新会话继承原会话的完整上下文（历史消息），原会话的历史和状态不受影响。
- 当前工作目录沿用原会话；聊天没有可 fork 的会话文件时退回普通的新 omp 会话。
- 新标签页创建成功后清空原输入框草稿（包括多行和光标停在草稿中间的情况），避免重复发送。
- 草稿为空时按钮变灰禁用。
- 仅在聚焦窗格是带输入框的 omp 会话时显示；文件或非 omp 窗格不显示。

按钮位置通过 `tern ctl dump` 读取聚焦窗格发送按钮的实际坐标（macOS 使用 `~/Library/Application Support/Tern/daemon.sock`，Linux 使用配置目录下的 `daemon.sock`），因此分屏、Files 窗格和窗口缩放后仍能对齐。

## Requirements

- Tern with omp (managed by Tern) and a saved omp session file for `omp --fork`.
- The Tern daemon socket (used by the `tern ctl dump` geometry lookup); on Windows the plugin derives the named pipe `\\.\pipe\tern-<USERNAME>-admin`.
