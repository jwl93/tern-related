# 飞书会话桥接

把飞书（Lark）机器人的消息桥接到一个绑定的 omp 会话：在飞书里给机器人发消息，消息会作为提示发送给该 omp 会话；omp 处理完成后的最终回复会被发回原飞书消息（作为回复）。类似 `wechat-bridge`，但由插件自身通过本机 `lark-cli` 事件订阅与消息回复 API 完成，可直接在组件和配置页中管理绑定。

## 前置条件

1. 安装**飞书官方 `lark-cli`**（如 `npm/Homebrew` 等渠道；`lark-cli` 本身是命令行工具，不是技能，技能市场安装的是使用说明、不安装二进制）。技能市场收录了 25 个官方 `lark-*` 技能，按钮所需的说明在 `lark-shared`、`lark-im`、`lark-event` 中，可一并从技能市场安装。
2. 配置 `lark-cli` 的应用凭据并完成机器人授权，至少需要：
   - 以 bot 身份接收 `im.message.receive_v1` 事件（长连接/事件订阅）；
   - 以 bot 身份调用 `im +messages-reply` 回复消息。
   可用 `lark-cli doctor`、`lark-cli event status` 检查。
3. 飞书机器人已在目标会话（单聊或群聊）中，并能收到消息。

## 使用

- 底栏小组件显示 `飞书 ↔ omp · 在线`（或未绑定 / 监听离线 / 排队 N 等状态）。
- **绑定当前会话**：聚焦目标 omp 会话，点击卡片里的「绑定当前会话」。
- **绑定飞书聊天**：先在飞书给机器人发一条消息（消息会出现在「最近入站」），再点击「绑定最近聊天」；或当 `lastChat` 存在且尚未绑定时，绑定按钮会出现在 `omp-bindings` 配置页里。
- 插件在后台启动 `lark-cli event consume im.message.receive_v1 --as bot`（无超时；插件重载时关闭 stdin 让 `lark-cli` 优雅退出，避免残留孤儿消费者），收到消息后放入本插件 `kv.json` 的 `pending` 队列；window half 每秒检查队列，调用 `cx.agents:try_ask` 把消息作为提示发给绑定的 omp 会话，用 `cx.agents:wait` 等待回复，再调用 host half `reply` 通过 `lark-cli im +messages-reply` 发回飞书。
- 忙时（agent `working` / `waiting_input`）不会打断，等空闲再处理；绑定会话关闭超过数个检查周期会自动标记 `missing` 并暂停。
- 命令面板：`飞书桥接状态…`、`绑定当前 omp 会话到飞书桥接`、`重启飞书事件监听`、`暂停或开启飞书桥接`。
- `omp-bindings` 配置页也会显示飞书桥接状态，并支持绑定 / 改绑 / 暂停 / 开启 / 解绑会话与聊天。

## 数据

本插件 `kv.json` 保存：

- `bind`：`{ enabled, targetPane, label, cwd, ompSessionFile, boundAt, missing? }`
- `chat`：`{ chatId, chatType, boundAt }`
- `lastChat`：最近收到的飞书消息摘要（含 `chatId`、发送者与文本截断）
- `pending` / `inflight`：待处理及正在处理的消息（最多 30 条）
- `status`：`lark-cli event consume` 子进程状态（`running`、`ready`、`pid`、`lastError`）
- `stats`：收到 / 转发 / 忽略 / 丢弃计数与最近错误

不读取或保存 `lark-cli` token；凭据由 `lark-cli` 自己管理。仅调用 `lark-cli` 命令行。

## 已知限制

- 目前处理 `text` / `post` 类型消息；图片、文件、卡片等会被忽略并计入 `ignoredCount`。
- 飞书事件订阅需要 `lark-cli` 具备长连接事件能力且 bot 已在会话中。
- `lark-cli` 不可用或未授权时，组件显示「监听离线：…」，请按错误提示运行 `lark-cli doctor`。
