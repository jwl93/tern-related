# GitHub Activity for Tern

在 Tern 小组件栏显示你的 GitHub 动态：未读 PR / Issue 通知，以及最近更新的相关 PR / Issue。数据通过本机 `gh` CLI 的登录态读取，不保存或读取 GitHub token。

## 安装与使用

```sh
tern plugin install github.com/jwl93/tern-related/plugins/github-activity
```

然后在 Tern 的 widget bar 编辑器里启用 **GitHub 动态**（或配置 `github-activity/feed@text`）。首次使用前确认 `gh auth login` 已登录（当前账号 `jwl93` 也可通过 `GH_TOKEN` / `GITHUB_TOKEN` 或 gh 自身的认证提供）。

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
