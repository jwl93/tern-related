# OMP 会话订阅

集中查看与管理**每个 omp 会话**的订阅 / 绑定关系。数据来自各插件自己的状态，本插件只做汇总视图和 GitHub 绑定的管理入口。

## 显示内容

底栏小组件显示 `绑定 N`（当前活跃订阅数），点击卡片按会话列出：

- **GitHub 自动解读**（来自 `github-activity`）：已启用 / 已暂停 / 目标会话关闭；可「暂停」「开启」「解绑」「绑定 GitHub」。
- **SSH 终端配对**（来自 `remote-servers` 的 `ai_omp_rev` 配对）：显示服务器名与终端 pane；可「聚焦终端」「解除配对」。
- **微信 ClawBot**（来自 `~/.wechat-clawbot-bridge/.state/heartbeat.json`）：显示在线 / 离线；只读展示。
- 每个会话行可「聚焦」；未绑定会话可直接点击「绑定 GitHub」把 GitHub 新通知自动解读绑定到该会话。

目标会话或终端已经关闭的绑定会列在「失效 / 未匹配的绑定」里，仍可解绑或解除配对。

## 实现

- 纯 window half，不需要 host half；订阅状态每次读取其他插件的 `kv.json` / 桥接状态文件，不能判断状态时显示为空。
- GitHub 绑定写入 `github-activity/kv.json` 的 `bind` 字段，清空时同时清空 `pendingTriggers`；`github-activity` 的下一次 1.5 秒轮询会自动读取。
- 刷新间隔 1.5 秒；聚焦、面板增删、tab 增删、agent 状态变化时立即刷新。
- 不读取任何密钥、token、Cookie 或微信登录凭据。

## 命令

命令面板「OMP 会话订阅…」：弹出当前会话数、已绑定会话数和活跃订阅数摘要；详细管理请点击底栏的「绑定 N」小组件。
