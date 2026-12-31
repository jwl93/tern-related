# GitHub Activity for Tern

在 Tern 小组件栏显示你的 GitHub 动态：未读 PR / Issue 通知，以及最近更新的相关 PR / Issue。数据通过本机 `gh` CLI 的登录态读取，不保存或读取 GitHub token。

## 安装与使用

```sh
tern plugin install github.com/jwl93/tern-related/plugins/github-activity
```

然后在 Tern 的 widget bar 编辑器里启用 **GitHub 动态**（或配置 `github-activity/feed@text`）。首次使用前确认 `gh auth login` 已登录（也可通过 `GH_TOKEN` / `GITHUB_TOKEN` 或 gh 自身的认证提供）。

- 小组件栏显示 `GitHub N`，其中 N 是仍未完结的未读 PR / Issue 数量；已合并或已关闭的 PR 不计入 N。
- 悬停卡片按类型和状态分开：
  - **未读 PR**：仍未合并/未关闭的未读 PR。
  - **未读 Issue**：未读 Issue 通知。
  - **已合并 / 已关闭 PR**：已完成的 PR 通知单独列出并标注「不计未读」，避免把已看完的已合并 PR 当成待处理。
  - **最近 PR 动态** / **最近 Issue 动态**：`involves:<你的 GitHub 用户名>` 中最近更新的 PR 和 Issue 分开显示，包含仓库编号、状态（打开 / 已合并 / 已关闭）、评论数、相对时间和标题。
  - 每条通知和最近动态下方会显示最新一条评论：以 `↳ 用户名` 为标签并摘录评论正文（最多 180 字符），这样别人回复或补充说明时不用点开 GitHub 也能看到；最近 PR / Issue 只查询卡片实际展示的前 2 条各自的最新评论。
  - 每行可点击打开 GitHub；通知行右侧有「标已读」按钮，通过 GitHub API 同步已读状态；点击「刷新」立即更新；每 60 秒自动刷新一次。
- 注意：「未读」是 GitHub 通知（Notifications）自己的未读状态；在浏览器或 Tern 里点开链接不会自动把它标为已读，只有在 GitHub 通知页打开或调用通知 API 标已读后才会变化。卡片中的「标已读」按钮会调用 `PATCH /notifications/threads/{id}`。
- 除点击行内「标已读」时调用 `PATCH /notifications/threads/{id}` 外，数据请求只读 GitHub API 的 `/notifications`、`/search/issues` 和 GraphQL 的 PR 状态 / 最新评论查询；不会自动标记通知已读。

## 可选：新通知自动解读（绑定会话）

卡片顶部新增「新通知自动解读」：

1. 先聚焦一个 agent / omp 会话面板（或停在包含该会话的 tab），打开 GitHub 动态卡片。
2. 点击「绑定当前会话」。按钮会记录当前 agent 的 pane 与 omp 会话文件；之后 focus 可以切走，绑定仍有效。
3. 有新通知或已有通知线程收到新回复时，插件会把通知内容（仓库、编号/链接、标题、最新回复摘要）作为一条消息发给绑定的会话，并要求它用中文解读「发生了什么 / 是否需要处理 / 建议回复」，同时明确禁止自动评论、关闭或修改任何 GitHub 状态。
4. 可以随时「暂停」「开启」「重新绑定」或「解绑」；绑定会话关闭后自动暂停，等重新绑定后继续。
5. 只触发首次安装后新出现或更新的通知；首次拉取只建立基线，不会把已有未读全部发给会话。队列最多保留 20 条，同一线程更新会合并成最新一条；会话正忙时会等待空闲后再发送。
6. 实现上把 host half 负责的通知轮询 / 入队、window half 负责的绑定 UI / 发送解耦；host half 仍是通知队列的唯一写入方，window half 通过 `hosts:send` 领取并投递。
7. 飞书推送（0.3.0）：若绑定的 omp 会话属于飞书桥接的某个聊天（自动模式 `lark-bridge/kv.json` 的 `sessions[chatId].pane/ompSessionFile`，或固定模式绑定的 `bind.targetPane` + `chat.chatId`），通知不再直接 `try_ask`，而是把解读 prompt 写入 `lark-bridge/inbox/<id>.json`；lark-bridge 轮询后作为该聊天的一条消息入队（`kind="github_notification"`），由 omp 会话解读并用 `im +messages-send` 直接回复到飞书聊天。先在 Tern 里聚焦飞书桥接对应的那个 omp 会话，打开 GitHub 动态卡片点「绑定当前会话」即可启用。

## 需要的环境

- `gh` CLI（GitHub 官方 CLI）已安装并已认证：
  ```sh
  gh auth status
  ```
- 如果 `gh` 不在默认 PATH 中，可设置 `GH_BIN=/path/to/gh`。

## 故障排查

- 卡片显示“读取 GitHub 通知失败”：在终端运行 `gh api notifications?all=false` 查看具体错误；常见原因是未登录或缺少 `repo` / 通知权限。
- 找不到用户：运行 `gh auth status` 确认当前账号；插件会缓存 `gh api user --jq .login` 的结果。
- 小组件不显示：确认已在 Tern 的 Edit widgets 中加入 `GitHub 动态`，然后重新加载插件。
