# minimax-usage

在 Tern 小组件栏和悬浮卡片里显示 MiniMax Token Plan（订阅套餐）的官方额度。小组件只在当前聚焦的智能体使用 MiniMax provider（如 `minimax-code-cn`，包括套餐里的 DeepSeek，例如 `minimax-code-cn/DeepSeek-Flash`）或 MiniMax 模型时显示；同一个 DeepSeek 模型走其他 provider（如 `deepseek`）或聚焦非智能体面板时自动隐藏。判断时读取 omp 会话文件里最新的 provider，而不是只看模型显示名：

- 小组件栏：`MiniMax 22% · 周 94%`。默认显示通用模型（`general`）的本期与本周剩余百分比；剩余 ≤ 20% 变黄、≤ 5% 或用尽变红。
- 悬浮卡片：每个模型的 5 小时窗口与每周剩余百分比、进度条、重置时间（本地时间 + 倒计时）、窗口时长、请求计数、周额度加成和被套餐排除的模型（如 `video`）。卡片里的「刷新」按钮可立即重读。
- 每 60 秒刷新一次；数据存在插件 `kv`，重启后立即显示上次结果。
- 显示条件每 15 秒或在焦点/智能体状态变化时重读 omp 会话的 provider，切换模型或 provider 后自动出现/隐藏。

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/minimax-usage
```

在 `settings.json` 的 `widgets` 里加入：

```json
{ "id": "minimax-usage/quota", "style": "text" }
```

## 凭据读取顺序

插件不保存 API key，每次刷新按顺序尝试：

1. omp 已注册的 `minimax-code-cn`（`https://api.minimaxi.com`）— 即 omp 里的 *MiniMax Token Plan China*
2. omp 已注册的 `minimax-code`（`https://api.minimax.io`）
3. 环境变量 `MINIMAX_CODE_CN_API_KEY`、`MINIMAX_CN_API_KEY`、`MINIMAX_CODE_API_KEY`、`MINIMAX_API_KEY`
4. `~/.omp/agent/.env`、`~/.omp/.env`、`~/.env`、`~/.zshrc` 里的上述变量

omp 凭据通过 `omp token <provider> --raw` 读取，所以不需要把 key 复制到别处；如果特别指明 omp 路径，可设置 `OMP_BIN`。

## 额度接口

调用 `https://api.minimaxi.com/v1/token_plan/remains`（中国站）或 `https://api.minimax.io/v1/token_plan/remains`（国际站），即 MiniMax Token Plan 控制台使用的官方接口。返回字段：

- `current_interval_remaining_percent` / `current_weekly_remaining_percent`：剩余百分比；
- `current_interval_status` / `current_weekly_status`：2 表示该窗口已用尽，3 且计数为 0 表示套餐未包含该模型；
- `end_time` / `remains_time`、`weekly_end_time` / `weekly_remains_time`：重置时间与倒计时；
- `weekly_boost_permille`：周额度加成（> 1000 时显示）。

## Requirements

- Tern 插件宿主（`tern.fetch`、`tern.process.run`）。
- Python 3（仅用于读取 omp 会话文件里最新的 provider；可用 `PYTHON_BIN` 指定解释器；缺失时退回按模型名判断）。
- 一个 MiniMax Token Plan 订阅：在 omp 里添加 *MiniMax Token Plan China*（或国际版）provider，或提供 `MINIMAX_*_API_KEY`。
- 如果既没有 omp 凭据也没有环境变量，小组件会显示 `MiniMax · 额度—` 并在卡片里给出错误原因。

## Files

| File | Purpose |
| --- | --- |
| `plugin.toml` | 插件清单（宿主半部 + 窗口半部，自带小组件） |
| `host.luau` | 读取凭据、调用额度接口、注册 `quota` 小组件与刷新动作 |
| `window.luau` | 根据当前聚焦智能体的 provider/模型显示或隐藏小组件 |
| `provider.py` | 从 omp 会话 JSONL 末尾读取最新的 provider/model |
| `widget.luau` | 小组件栏文本/色调和悬浮卡片行 |
| `minimax-usage.css` | 小组件数值等宽对齐 |
