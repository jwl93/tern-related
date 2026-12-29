# GitHub Activity for Tern

在 Tern 小组件栏显示你的 GitHub 动态：未读 PR / Issue 通知，以及最近更新的相关 PR / Issue。数据通过本机 `gh` CLI 的登录态读取，不保存或读取 GitHub token。

## 安装与使用

```sh
tern plugin install github.com/jwl93/tern-related/plugins/github-activity
```

然后在 Tern 的 widget bar 编辑器里启用 **GitHub 动态**（或配置 `github-activity/feed@text`）。首次使用前确认 `gh auth login` 已登录（当前账号 `jwl93` 也可通过 `GH_TOKEN` / `GITHUB_TOKEN` 或 gh 自身的认证提供）。

- 小组件栏显示 `GitHub N`，其中 N 是未读的 Pull Request / Issue 通知数量。
- 悬停卡片：
  - **未读 PR / Issue**：仓库、编号、类型、原因（请求 Review / 提到我 / 评论等）、相对时间和标题；点击在 Tern 的链接打开方式下打开。
  - **最近动态**：`involves:<你的 GitHub 用户名>` 中最近更新的 PR / Issue，显示仓库编号、类型、状态（打开 / 已合并 / 已关闭）、评论数、相对时间和标题。
  - 点击「刷新」立即更新；每 60 秒自动刷新一次。
- 数据请求只读 GitHub API 的 `/notifications` 和 `/search/issues`，不会将通知标为已读。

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
