# Tern 环境部署包

保存我在 Tern 上使用的插件、主题和可移植设置。在新机器装好 Tern 与 omp 后，用本仓库快速复现环境。

## 一键部署

```sh
git clone git@github.com:jwl93/tern-related.git ~/code/tern-related
cd ~/code/tern-related
./scripts/deploy.sh
./scripts/doctor.sh
```

`deploy.sh` 是幂等的，可反复运行：

1. 通过 `tern plugin install <dir> --force` 安装或更新 `plugins/` 下的全部插件。
2. 复制 `themes/*.css` 到 Tern 配置目录的 `themes/`。
3. 把 `config/settings.patch.json` 合并进 `settings.json`，只覆盖 patch 中的键；修改前备份为 `settings.json.bak.<时间>`。
4. 若找到 omp（`PATH`、Tern 自带目录或 `OMP_BIN`），按 `config/omp.patch` 逐项执行 `omp config set`，并复制 `config/TITLE_SYSTEM.md`、`config/AGENTS.md` 到 omp 配置目录；有变化时备份为 `config.yml.bak.<时间>` / `TITLE_SYSTEM.md.bak.<时间>` / `AGENTS.md.bak.<时间>`。
5. 保留机器相关设置（如 Tern 的 `start_folder`、`carly`、`plugins_disabled`，omp 的 `shellPath`、`modelRoles`、`setupVersion`）。

部署后重启 Tern，或在命令面板执行 **Reload settings**、**Reload plugins** 让设置生效。

## 单独安装某个插件

本仓库的每个插件都可以独立安装（`plugins/<id>/plugin.toml`）：

```sh
tern plugin install github.com/jwl93/tern-related/plugins/<id>
```

| 插件 id | 说明 |
| --- | --- |
| `agent-panel` | 左侧停靠栏多智能体面板 |
| `bailian-usage` | 阿里云百炼 / 千问 AI 平台 Token Plan 订阅额度小组件（仅使用百炼模型时显示：本月/7 天/5 小时剩余、Credits、重置时间、套餐） |
| `deepseek-usage` | DeepSeek 余额、今日用量与计费高峰/低谷小组件 |
| `minimax-usage` | MiniMax Token Plan 订阅额度小组件（仅使用 MiniMax 模型时显示：本期/本周剩余、重置时间） |
| `file-open` | 默认在新标签页打开文件 |
| `github-activity` | GitHub 动态小组件：未读 PR / Issue 通知与最近 PR / Issue 动态 |
| `marketplace` | Awesome Tern 插件市场，支持按类型/分类/来源筛选与搜索 |
| `skill-market` | SkillHub 技能市场，支持远程搜索、安装/更新/卸载 agent 技能 |
| `omp-commands` | 左侧「执行命令」面板（含任务清单与任务标签） |
| `omp-new-session` | 在发送按钮旁「新会话」按钮，fork 当前会话 |
| `omp-sessions` | 标签栏「历史」入口，恢复最近 omp 会话 |
| `omp-thinking` | 左侧「思考」面板，流式展示思考过程 |
| `quote-watch` | A股 / 港股 / 美股自选行情小组件 |
| `remote-servers` | SSH 远端服务器管理与绑定 omp 面板 |
| `lark-bridge` | 飞书（Lark）会话桥接：lark-cli 机器人消息 ↔ omp 会话（默认自动会话模式：每个飞书聊天独立创建/复用 omp 会话；可切固定会话模式）；处理消息时给原消息加「处理中」表情并在回复后移除，最终回复以 Markdown 富文本（飞书 post）、交互卡片或文件消息发回，卡片回调（card.action.trigger）输入值 echo |

安装后在 Tern 的命令面板执行 **Reload plugins**（或重启 Tern）生效；需要 Python 3 的插件见各自 README 的 Requirements。

## 包含内容

| 路径 | 内容 |
| --- | --- |
| `plugins/bailian-usage/` | 阿里云百炼 / 千问 AI 平台 Token Plan 订阅额度小组件：支持 omp 凭据里的百炼控制台 Cookie、环境变量 Cookie，以及千问平台 CLI 设备授权令牌（`login.py`）；仅在使用百炼模型时显示本月/7 天/5 小时剩余百分比、Credits、进度条、重置时间与套餐 |
| `plugins/deepseek-usage/` | DeepSeek 余额与今日 omp 用量小组件；显示官方计费时段（高峰/低谷）、切换时间与规则；仅在聚焦 DeepSeek 模型时显示 |
| `plugins/github-activity/` | GitHub 动态小组件：通过本机 `gh` CLI 登录态读取未读 PR / Issue 通知与最近相关 PR / Issue 动态；展示仓库编号、标题、状态、评论数、相对时间，点击打开链接，每 60 秒自动刷新 |
| `plugins/minimax-usage/` | MiniMax Token Plan 订阅额度小组件：读取 omp 已注册的 MiniMax 凭据，仅在使用 MiniMax 模型时显示本期/本周剩余百分比、进度条、重置时间与请求计数 |
| `plugins/marketplace/` | Awesome Tern 插件市场 |
| `plugins/skill-market/` | SkillHub（腾讯国内技能镜像）技能市场：远程搜索、分类/来源/认证筛选、查看下载/收藏/作者/版本、zip 安装/更新/卸载到 `~/.agents/skills`，安装前提示脚本风险 |
| `plugins/file-open/` | 默认打开文件时在新标签页打开，不覆盖当前标签页 |
| `plugins/omp-commands/` | 左侧停靠栏「执行命令」面板（可点击标题栏收起，位于思考面板下方）：显示当前 omp 会话最近 10 条执行命令（最新在上，带开始时间、耗时与所属任务标签）；若会话有 todo 任务清单，顶部显示各阶段/任务进度（完成、进行中、待办）；停靠栏占独立列，不遮挡分屏内容，文件标签页自动隐藏；占满剩余高度，底部握柄可拖拽调整高度（双击恢复默认） |
| `plugins/omp-bindings/` | OMP 会话订阅管理小组件（底栏 `绑定 N`）与可展开的「OMP 会话绑定配置」页面：按会话汇总并管理 GitHub 自动解读、SSH 终端配对、飞书桥接（自动/固定模式，自动模式下显示聊天会话并可解除关联）、微信 ClawBot 桥接等全部绑定能力；配置页面支持绑定/改绑/暂停/开启/解绑 GitHub 与飞书、模式切换、选择 SSH 终端配对/更换/聚焦/解除、绑定飞书聊天、失效绑定清理与操作结果提示 |
| `plugins/lark-bridge/` | 飞书（Lark）会话桥接：通过本机 `lark-cli` 订阅机器人消息，默认自动会话模式为每个飞书聊天创建/复用独立 omp 会话（任意位置给机器人发消息都会处理，可切固定会话模式），处理开始给原消息加「处理中」表情（`OnIt`）、回复后移除；并把 omp 最终回复以 Markdown 富文本（飞书 post）、交互卡片（interactive）或文件消息发回（失败按格式回退），另订阅 card.action.trigger 回调把卡片输入值 echo 回原消息；内置机器人 App ID / Secret 配置流程，底栏小组件显示模式/监听/聊天会话/队列状态并支持管理 |
| `plugins/omp-new-session/` | 聚焦 omp 输入框时在发送按钮旁显示「新会话」按钮；点击后用 `omp --fork` 分叉当前会话到新的 omp 标签页并发送当前草稿（新会话继承原上下文），清空原草稿，不影响当前会话 |
| `plugins/omp-sessions/` | 标签栏左侧「↺ 历史」入口：弹窗列出最近的 omp 会话（标题、项目、时间），点击已关闭的会话在新标签页用 `omp --resume` 恢复，已打开的会话直接切换；Esc 或点击外部关闭 |
| `plugins/omp-thinking/` | 左侧停靠栏「思考」面板（位于多智能体面板下方、执行命令面板上方，可点击标题栏折叠）：按最新在前倒序显示聚焦 omp 会话本轮最近 4 段思考过程（流式，带开始时间与耗时）；聊天流里隐藏思考块；底部握柄可拖拽调整高度（双击恢复默认） |
| `plugins/omp-preview/` | omp 聊天内容靠左对齐（Reader / Spine 皮肤不再居中）；用 Tern 内置浏览器在右侧打开网页预览时，自动把分屏比例调整为 60/40（左聊天、右网页） |
| `plugins/remote-servers/` | 远端服务器管理：SSH 连接、健康检查、诊断、搜索、绑定终端的 omp AI 面板 |
| `plugins/quote-watch/` | A股 / 港股 / 美股自选行情小组件：一眼看价格、涨跌幅、分时折线与成交额，支持在小组件里搜索选股 |
| `desktop/QuoteWatchMenuBar/` | `quote-watch` 的 macOS 菜单栏 Swift 配套应用：把自选列表全部标的平铺在菜单栏（`名称 价格 涨跌幅 [最低 开盘 最高]`，最低绿/开盘灰/最高红，红涨 `#F2495C`、绿跌 `#73BF69`，右侧分时趋势小图），下拉可看全部自选并复制，支持按代码或名称搜索订阅股票与大盘指数（上证指数、创业板指、沪深300、恒生指数、纳斯达克等）、管理/移除订阅；交易/竞价每 5 秒刷新、休市每 30 秒刷新 |
| `plugins/wechat-bridge/` | 微信 ClawBot 桥接小组件：显示绑定关系、桥接进程状态、当前 Tern 面板与 omp 会话 |
| `plugins/agent-panel/` | 左侧停靠栏顶部面板：按当前标签列出项目里的智能体，点击切换到对应窗格，启动新智能体、中断或关闭，双击标题或点 `✎` 可重命名智能体；底部握柄拖拽调整高度、左侧栏与聊天区的纵向边界握柄拖拽调整停靠列和聊天区宽度（双击恢复默认）；仅打开文件且标签无智能体时自动隐藏，Files 文件窗格移到窗口最右侧并可拖左缘握柄调整宽度（默认 240px，双击恢复），会话分屏夹在停靠栏与 Files 之间，互不遮挡 |
| `themes/` | `tern-hud` 明暗主题，底部左侧紧凑小组件栏 |
| `config/settings.patch.json` | 主题、小组件列表（macOS/Linux 的 `load` 在 Windows 上替换为 `gpu`）、折叠、LSP 与 composer 偏好 |
| `config/omp.patch` | omp 便携设置（见下方“omp 便携设置”），由 `deploy.sh` 用 `omp config set` 应用 |
| `config/TITLE_SYSTEM.md` | omp 会话自动标题的中文规则（全局），项目可用 `<项目>/.omp/TITLE_SYSTEM.md` 覆盖 |
| `config/AGENTS.md` | 安装为 `~/.omp/agent/AGENTS.md`（omp 用户级上下文指令）：最高优先级要求内部思考统一用简体中文（技术词/命令/代码保留原文），并默认自动检索、整理本机 Obsidian 知识库 |
| `scripts/deploy.sh` | 一键部署 |
| `scripts/doctor.sh` | 检查插件/主题/设置/omp 设置/标题规则/依赖是否就绪 |
| `scripts/merge_settings.py` | 设置合并（也供 `--check` 校验） |
| `docs/domestic-dev-env.md` | 国内镜像加速、pixi 工具、Python/Rust LSP 与常用 AI 技能准备记录 |

## omp 便携设置

`deploy.sh` 只设置 `config/omp.patch` 中列出的键，不改动 `shellPath`、`modelRoles`、`setupVersion` 等本机配置：

| 键 | 值 | 作用 |
| --- | --- | --- |
| `hideThinkingBlock` | `false` | 思考块发送给 Tern，由 `plugins/omp-thinking/` 在左侧「思考」面板展示，聊天流里由插件样式隐藏 |
| `defaultThinkingLevel` | `max` | 新 omp 会话默认使用最高思考强度（配合 `thinkingBudgets.max`） |
| `display.toolActivity` | `hidden` | 聊天流不渲染工具/命令卡片，改由 `plugins/omp-commands/` 左侧停靠栏面板展示最近 10 条命令 |
| `composer.predictions` | `false` | 每轮结束不再额外发一次全上下文预测请求 |
| `composer.tokenRate` | `true` | 在输入栏显示实时生成速度（tok/s，按流式增量估算、回复完成后按计费 output 校正），对所有 provider/模型通用 |
| `recap.enabled` | `false` | 空闲后不生成 LLM 摘要卡片 |
| `computer.enabled` | `true` | 启用 Eval `computer` 桌面控制 prelude（截图、键鼠、无障碍）；当前 `tools.approvalMode` 为 yolo 时键鼠操作不会弹确认，注意只在可信任务中使用 |

`config/TITLE_SYSTEM.md` 要求自动会话标题用简体中文、3–10 字概括主题。它只覆盖自动标题提示词，不影响 `SYSTEM.md` / `APPEND_SYSTEM.md`；新会话生效。`config/AGENTS.md` 由 `deploy.sh` 安装为 `~/.omp/agent/AGENTS.md`（用户级上下文指令），要求内部思考统一使用简体中文（技术词、路径、命令和代码保留原文），最终回复语言不变；同时把 Obsidian 知识库检索与回写设为默认习惯，无需用户每次提醒。Vault 的实际位置由本机 `obsidian` 技能或 `OBSIDIAN_VAULT` 指定，不写进仓库。Tern 启动 omp 时会自带 `--append-system-prompt`，会跳过 `APPEND_SYSTEM.md`，所以全局思考规则放在用户级 `AGENTS.md` 里。

## 前置条件

- macOS、Linux 或 Windows（Windows 上用 Git Bash 运行脚本），已安装 Tern（本仓库在 Tern 1.0.3 验证），并至少启动过一次以生成配置目录。
- 已在 Tern 中配置好 omp（模型与凭据），Remote Servers 的 AI 面板和 `config/omp.patch` 依赖它；`deploy.sh` 和 `doctor.sh` 会依次从 `PATH`、Tern 自带目录查找，也可用 `OMP_BIN=/path/to/omp` 指定。
- `python3`：DeepSeek 用量脚本与设置合并使用，仅标准库。
- 语言服务：Python 用 `basedpyright-langserver`（随 `basedpyright` 安装），Rust 用 `rust-analyzer`；`config/settings.patch.json` 已配置 `lsp.custom_commands`。
- 访问远端服务器所需的 SSH 密钥或 ssh-agent。
- DeepSeek 小组件需要 API key：在 Tern 启动环境里设置 `DEEPSEEK_API_KEY`（或 `ANTHROPIC_AUTH_TOKEN`），或写进 `~/.zshrc`：

```sh
export DEEPSEEK_API_KEY='sk-...'
```

  Windows 上直接在启动 Tern 的环境里（系统/用户环境变量）设置这两个变量之一即可。

## 不随仓库携带的内容

这些属于机器或私密数据，部署脚本不复制：

- API key、`~/.ssh` 密钥
- `start_folder`、`carly.model` 等机器相关设置，omp 的 `shellPath`、`modelRoles`、`setupVersion`
- 插件运行时 KV：远端服务器列表、诊断缓存、DeepSeek 用量快照
- 插件 `plugin-data/` 与日志
- 个人 Obsidian Vault 路径与笔记内容（知识库位置由本机 `obsidian` 技能或 `OBSIDIAN_VAULT` 指定）

新机器部署后：

1. 打开 **远程服务器** 面板，从 `~/.ssh/config` 导入或添加服务器；首次会带示例 `root@203.0.113.10`。
2. 在设置里调整 `start_folder` 和 Carly 模型。
3. 如使用 `tern-hud` 深色主题，把 `theme_dark` 设为 `"tern-hud"`；当前 patch 保留本机的 `"celestial"` 深色主题与 `"tern-hud"` 浅色主题。

## 配置目录与手动步骤

配置目录检测顺序：

- 已设置 `TERN_CONFIG_DIR` → 使用该目录
- macOS → `~/Library/Application Support/Tern`
- Linux → `${XDG_CONFIG_HOME:-~/.config}/tern`
- Windows → `%APPDATA%\Tern`

可用环境变量覆盖自动检测：`TERN_CONFIG_DIR`、`TERN_BIN`、`PYTHON_BIN`、`OMP_BIN`。

手动部署时的等价命令：

```sh
tern plugin install plugins/remote-servers --force
mkdir -p "$CONFIG_DIR/themes"
cp themes/*.css "$CONFIG_DIR/themes/"
python3 scripts/merge_settings.py config/settings.patch.json "$CONFIG_DIR/settings.json"
```

`doctor.sh` 对必需项失败返回非零；DeepSeek API key、omp 或 omp 配置缺失只作为 warning 提示，找到 omp 后会校验 `config/omp.patch` 的每个键与 `TITLE_SYSTEM.md`。

Windows 适配：Tern 配置目录为 `%APPDATA%\Tern`（插件数据在 `%LOCALAPPDATA%\Tern\plugin-data`）；插件路径读取兼容 `USERPROFILE`/`APPDATA`；Python 插件脚本以 UTF-8 字节写 stdout，避免中文标题/任务在 Windows 控制台代码页下失败；`omp-new-session`/`omp-sessions` 从 `\\.\pipe\tern-<USERNAME>-admin` 获取窗口几何，Windows 壳层命令使用 PowerShell 单引号引用；`deploy.sh` 跳过未变化插件并在更新已加载插件前先卸载移除；插件市场更新插件时也先移除再安装。Windows 上 Tern 没有 load average，`config/settings.patch.json` 的小组件栏用 `gpu` 代替 `load`。插件市场目录优先从 GitHub contents API（raw）拉取以避免 jsDelivr 分支缓存滞后，失败时依次回退 `raw.githubusercontent.com` 和 jsDelivr。

## 国内开发环境

本机 Windows 的国内镜像、pixi 工具、Python/Rust 语言服务与常用 AI 技能准备记录见 [`docs/domestic-dev-env.md`](docs/domestic-dev-env.md)。

## 更新插件

仓库中的 `plugins/` 是部署源。修改插件后：

1. 按 Tern 约定更新对应 `plugin.toml` 的 `version`。
2. 运行 `./scripts/deploy.sh` 覆盖安装副本。
3. 运行 `./scripts/doctor.sh` 确认状态为 `ready` 且版本与仓库一致。

插件行为与快捷键细节见各插件的 `README.md`。

## License

MIT，见 [`LICENSE`](LICENSE)。
