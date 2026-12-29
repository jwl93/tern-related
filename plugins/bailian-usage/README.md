# bailian-usage

在 Tern 小组件栏和悬浮卡片里显示阿里云百炼 / 千问 AI 平台 Token Plan 的 Credits 用量。小组件只在当前聚焦的智能体使用百炼 Token Plan provider（如 `alibaba-token-plan`，含经它服务的 Qwen、GLM、DeepSeek）或 Qwen 模型时显示；同一个 GLM 模型走其他 provider（如 `zai`）或聚焦非智能体面板时自动隐藏。判断时读取 omp 会话文件里最新的 provider，而不是只看模型显示名。

- 小组件栏：`百炼 79.3% · Lite 套餐`。显示各限额窗口的剩余百分比（保留 1 位小数；本月 / 7 天 / 5 小时，按套餐实际返回的窗口）；剩余 ≤ 20% 变黄、≤ 5% 变红。
- 悬浮卡片：每个窗口的剩余百分比、Credits 额度（如 `15,845.1 / 20,000 Credits`）、进度条与重置时间（本地时间 + 倒计时）、当前套餐名；未开启额度查询时列出开启步骤；「刷新」按钮可立即重读。
- 每 60 秒刷新一次；数据存在插件 `kv`，重启后立即显示上次结果。
- 显示条件每 15 秒或在焦点/智能体状态变化时重读 omp 会话的 provider，切换模型或 provider 后自动出现/隐藏。

## 为什么不能直接用 API key

Token Plan 的 `sk-sp-` 密钥**只授权模型调用**。实测模型域 `token-plan.cn-beijing.maas.aliyuncs.com` 下所有用量路径均 404，或落到 chat 接口报 `Required parameter "model"`；控制台网关对该密钥回答 `BailianGateway.Login.NotLogined`。`omp usage` 对该账号显示 `API key — no usage data`。

额度只能通过控制台的登录态读取，有两个来源：

- **千问 AI 平台**（`platform.qianwenai.com`）：推荐用 `login.py` 走官方 CLI 设备授权流程，得到管理令牌写入 `~/.omp/agent/.env`（`QWEN_MANAGEMENT_TOKEN`），插件每次刷新用它与 `GenerateCLIAccessToken` 换取短时 CLI 访问令牌再查询；也可以直接提供控制台 Cookie（`QWEN_CONSOLE_COOKIE`）。
- **百炼控制台**（`bailian.console.aliyun.com`）：浏览器登录态 Cookie，与 omp 自己 `/login alibaba-token-plan` 时可选的 "quota reporting" 是同一份（`BAILIAN_CONSOLE_COOKIE`，或 omp 凭据里可选的 `cookie` 字段）。

插件不保存任何凭据，只读取 omp / `.env` 已经存下的内容。

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/bailian-usage
```

在 `settings.json` 的 `widgets` 里加入：

```json
{ "id": "bailian-usage/quota", "style": "text" }
```

## 开启额度查询

### 千问 AI 平台（推荐）

```sh
python3 plugins/bailian-usage/login.py
```

脚本调用官方 CLI 设备授权流程（`t.qianwenai.com/cli/device/*`），打印授权链接并尝试用浏览器打开；在已登录千问平台的浏览器里点确认后，把 `QWEN_MANAGEMENT_TOKEN` 与过期时间写入 `~/.omp/agent/.env`（600 权限）。令牌过期后重新运行即可。

### 百炼控制台 Cookie

1. 浏览器登录 [百炼控制台](https://bailian.console.aliyun.com/cn-beijing?tab=plan#/efm/subscription/token-plan/personal) 的 Token Plan 页面。
2. DevTools › Network，刷新页面，过滤 `api.json`，选中 api 查询以 `/tokenplan/personal/api/v2/usage` 结尾的请求。
3. 复制该请求的**完整** `Cookie` 请求头（"Copy as cURL" 里的 `-b` 参数或 `cookie:` 头，不要复制截断的预览）。
4. 重新运行 `omp login alibaba-token-plan`：API key 不变，在 "Optional quota reporting" 提示处粘贴 Cookie；或写入 `BAILIAN_CONSOLE_COOKIE`（环境变量或 `~/.omp/agent/.env`）。
5. 千问平台页面同理，Cookie 设为 `QWEN_CONSOLE_COOKIE`。

Cookie / 令牌过期后小组件会提示，重新授权或复制一次即可。

## 凭据读取顺序

1. omp 已注册的 `alibaba-token-plan` 凭据里的 `cookie`（`omp token alibaba-token-plan --raw` 返回 `{ token, baseUrl, cookie? }`）
2. `BAILIAN_CONSOLE_COOKIE`、`ALIBABA_TOKEN_PLAN_COOKIE`（百炼控制台 Cookie）
3. `QWEN_CONSOLE_COOKIE`、`QIANWEN_CONSOLE_COOKIE`（千问平台 Cookie）
4. `QWEN_MANAGEMENT_TOKEN`（千问平台 CLI 授权管理令牌，由 `login.py` 写入）

2–4 先查进程环境变量，再查 `~/.omp/agent/.env`、`~/.omp/.env`、`~/.env`、`~/.zshrc`。

## 额度接口

- 百炼：`bailian-cs.console.aliyun.com/data/api.json`（`BroadScopeAspnGateway` → `zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage`），先从控制台页面取 `SEC_TOKEN`，再以表单 POST 查询；响应 `DataV2.data` 可能是 JSON 字符串，需逐层解码到含 `per*` 字段的对象。
- 千问平台 Cookie：`platform-home.qianwenai.com/tool/user/info.json` 取 `data.secToken` → `cs-data.qianwenai.com/data/api.json` 表单查询。
- 千问平台 CLI 令牌：`cli.qianwenai.com/data/v2/api.json` 的 `GenerateCLIAccessToken` → `cs-data.qianwenai.com/cli/api.json`（Bearer）；订阅详情查询 `…/personal/api/v2/subscription` 得套餐名。

响应字段名形如 `per{N}{Hour|Day|Week|Month}{Percentage|ResetTime|UsedCredits|TotalCredits}`：`Percentage` 为已用比例 0~1，`ResetTime` 为 epoch 毫秒，`*Credits` 为绝对额度。套餐只返回它限制的窗口。

## Requirements

- Tern 插件宿主（`tern.fetch`、`tern.process.run`）。
- Python 3（仅用于读取 omp 会话文件里最新的 provider；可用 `PYTHON_BIN` 指定解释器；缺失时退回按模型名判断）。
- 一个百炼 / 千问平台 Token Plan 订阅，并按上文完成授权；没有凭据时小组件显示 `百炼 额度—` 并在卡片里给出开启步骤。

## Files

| File | Purpose |
| --- | --- |
| `plugin.toml` | 插件清单（宿主半部 + 窗口半部，自带小组件） |
| `host.luau` | 读取 omp / `.env` 凭据与千问管理令牌、调用控制台网关、注册 `quota` 小组件与刷新动作 |
| `window.luau` | 根据当前聚焦智能体的 provider/模型显示或隐藏小组件 |
| `provider.py` | 从 omp 会话 JSONL 末尾读取最新的 provider/model |
| `widget.luau` | 小组件栏文本/色调和悬浮卡片行（百分比、Credits、重置时间、套餐） |
| `login.py` | 千问平台 CLI 设备授权：把管理令牌写入 `~/.omp/agent/.env` |
| `bailian-usage.css` | 小组件数值等宽对齐 |
