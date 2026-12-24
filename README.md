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
4. 保留机器相关设置（如 `start_folder`、`carly`、`plugins_disabled`）。

部署后重启 Tern，或在命令面板执行 **Reload settings**、**Reload plugins** 让设置生效。

## 包含内容

| 路径 | 内容 |
| --- | --- |
| `plugins/deepseek-usage/` | DeepSeek 余额与今日 omp 用量小组件；仅在聚焦 DeepSeek 模型时显示 |
| `plugins/marketplace/` | Awesome Tern 插件市场 |
| `plugins/remote-servers/` | 远端服务器管理：SSH 连接、健康检查、诊断、搜索、绑定终端的 omp AI 面板 |
| `themes/` | `tern-hud` 明暗主题，底部左侧紧凑小组件栏 |
| `config/settings.patch.json` | 主题、小组件列表（macOS/Linux 的 `load` 在 Windows 上替换为 `gpu`）、折叠、LSP 与 composer 偏好 |
| `scripts/deploy.sh` | 一键部署 |
| `scripts/doctor.sh` | 检查插件/主题/设置/依赖是否就绪 |
| `scripts/merge_settings.py` | 设置合并（也供 `--check` 校验） |
| `docs/domestic-dev-env.md` | 国内镜像加速、pixi 工具、Python/Rust LSP 与常用 AI 技能准备记录 |

## 前置条件

- macOS、Linux 或 Windows（Windows 上用 Git Bash 运行脚本），已安装 Tern（本仓库在 Tern 1.0.3 验证），并至少启动过一次以生成配置目录。
- 已在 Tern 中配置好 omp（模型与凭据），Remote Servers 的 AI 面板依赖它。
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
- `start_folder`、`carly.model` 等机器相关设置
- 插件运行时 KV：远端服务器列表、诊断缓存、DeepSeek 用量快照
- 插件 `plugin-data/` 与日志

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

`doctor.sh` 对必需项失败返回非零；DeepSeek API key、omp 配置缺失只作为 warning 提示。

Windows 上 Tern 没有 load average，`config/settings.patch.json` 的小组件栏用 `gpu` 代替 `load`；插件内部已适配 `USERPROFILE`/`APPDATA` 路径与 PowerShell/cmd 的 SSH 参数引用。插件市场目录优先从 jsDelivr 拉取，失败时回退 `raw.githubusercontent.com`，适配 GitHub raw 直连不稳定的网络。

## 国内开发环境

本机 Windows 的国内镜像、pixi 工具、Python/Rust 语言服务与常用 AI 技能准备记录见 [`docs/domestic-dev-env.md`](docs/domestic-dev-env.md)。

## 更新插件

仓库中的 `plugins/` 是部署源。修改插件后：

1. 按 Tern 约定更新对应 `plugin.toml` 的 `version`。
2. 运行 `./scripts/deploy.sh` 覆盖安装副本。
3. 运行 `./scripts/doctor.sh` 确认状态为 `ready` 且版本与仓库一致。

插件行为与快捷键细节见各插件的 `README.md`（`plugins/remote-servers/README.md`、`plugins/marketplace/README.md`）。
