# 国内开发环境与 AI 技能准备

记录本机（Windows + Git Bash / PowerShell）使用的国内镜像、开发工具、语言服务和常用 AI 技能。配置主要写入用户目录，不随 `deploy.sh` 复制；换机器时按本文重建。

## 国内镜像

| 工具 | 配置位置 | 镜像 |
| --- | --- | --- |
| npm | `~/.npmrc` | `https://registry.npmmirror.com` |
| pip | `%APPDATA%\pip\pip.ini` | `https://pypi.tuna.tsinghua.edu.cn/simple` |
| uv（包索引） | `%APPDATA%\uv\uv.toml` + 用户环境变量 `UV_DEFAULT_INDEX` | `https://pypi.tuna.tsinghua.edu.cn/simple` |
| uv（Python 下载） | 用户环境变量 `UV_PYTHON_INSTALL_MIRROR` | `https://mirror.nju.edu.cn/github-release/astral-sh/python-build-standalone` |
| pixi / conda-forge | `%USERPROFILE%\.pixi\config.toml` 的 `default-channels` | `https://mirrors.ustc.edu.cn/anaconda/cloud/conda-forge` |
| cargo / rustup | `%USERPROFILE%\.cargo\config.toml` + 用户环境变量 | `https://rsproxy.cn` |
| Playwright 浏览器下载 | 用户环境变量 `PLAYWRIGHT_DOWNLOAD_HOST` | `https://cdn.npmmirror.com/binaries/playwright` |

常用设置命令：

```sh
npm config set registry https://registry.npmmirror.com
python3 -m pip config set global.index-url https://pypi.tuna.tsinghua.edu.cn/simple
python3 -m pip config set global.trusted-host pypi.tuna.tsinghua.edu.cn

# uv 配置文件：%APPDATA%\uv\uv.toml（键名是 index-url，不是 default-index）
# index-url = "https://pypi.tuna.tsinghua.edu.cn/simple"
powershell.exe -NoProfile -Command '[Environment]::SetEnvironmentVariable("UV_DEFAULT_INDEX","https://pypi.tuna.tsinghua.edu.cn/simple","User")'
powershell.exe -NoProfile -Command '[Environment]::SetEnvironmentVariable("UV_PYTHON_INSTALL_MIRROR","https://mirror.nju.edu.cn/github-release/astral-sh/python-build-standalone","User")'

pixi config set -g default-channels '["https://mirrors.ustc.edu.cn/anaconda/cloud/conda-forge"]'
```

`~/.cargo/config.toml` 使用 rsproxy sparse 索引；用户环境变量：

```text
RUSTUP_DIST_SERVER=https://rsproxy.cn
RUSTUP_UPDATE_ROOT=https://rsproxy.cn/rustup
```

GitHub 如需代理，按当前网络设置 Git 代理即可，例如：

```sh
git config --global http.proxy socks5h://127.0.0.1:1080
```

## 开发工具与语言服务

### pixi 全局环境

已通过 USTC conda-forge 镜像安装到 `devtools` 环境（二进制经 `~/.pixi/bin` 暴露，已在用户 PATH）：

```sh
pixi global install --environment devtools --no-shortcuts \
  -c https://mirrors.ustc.edu.cn/anaconda/cloud/conda-forge \
  ruff fzf bat just git-delta zoxide gh
```

| 工具 | 用途 |
| --- | --- |
| `fzf` | 模糊查找 |
| `bat` | 带语法高亮的 `cat` |
| `just` | 任务运行器 |
| `delta` | Git diff 高亮分页器 |
| `zoxide` | 智能目录跳转 |
| `gh` | GitHub CLI |
| `ruff` | Python lint / format |

### Python / Rust 语言服务

- Python：`basedpyright` + `basedpyright-langserver`，通过 npm 镜像安装（提供 `pyright` / `pyright-langserver` 兼容入口）：

  ```sh
  npm install -g basedpyright --registry=https://registry.npmmirror.com
  basedpyright --version
  ```

  Windows 上不要用 conda-forge 的 `basedpyright` 包：其 `nodejs_wheel` 查找 `node.exe` 的路径与环境布局不一致，会启动失败。
- Rust：rustup 已带 `rust-analyzer` 组件：

  ```sh
  rustup component add rust-analyzer
  rust-analyzer --version
  ```

- Tern 中使用（`config/settings.patch.json` 已包含同样的 `lsp` 配置）：

  ```json
  "lsp": {
    "enabled": true,
    "idle_timeout_secs": 300,
    "custom_commands": "rust=rust-analyzer; python=basedpyright-langserver --stdio"
  }
  ```

  在 Tern 中打开 `.py` / `.rs` 文件后，底部 LSP 小组件应显示 `custom:python · Ready` 或 `custom:rust · Ready`。

## 常用 AI 技能

技能安装在用户目录 `~/.agents/skills/`，新开的 omp 会话自动加载。

当前新增的 15 个技能：

- Anthropic 官方技能：`pdf`、`docx`、`xlsx`、`pptx`、`frontend-design`、`skill-creator`、`webapp-testing`、`mcp-builder`、`doc-coauthoring`
- Superpowers 工程流程技能：`writing-plans`、`executing-plans`、`verification-before-completion`、`using-git-worktrees`、`finishing-a-development-branch`、`receiving-code-review`

来源：

- <https://github.com/anthropics/skills>（`skills/` 目录）
- <https://github.com/obra/superpowers>（`skills/` 目录）

更新方式：浅克隆仓库后，将需要的技能目录复制到 `~/.agents/skills/<name>/`，然后运行 `omp skill list` 确认已被发现。Skillshare 在线注册表（`omp skill search`）当前搜索返回空；如后续可用，也可以用 `omp skill install -g <package>` 安装。

### 技能依赖

通过清华 pip 源安装到当前 Python 用户目录：

```sh
python3 -m pip install --user \
  pypdf pdfplumber pypdfium2 reportlab \
  python-docx openpyxl python-pptx pandas markitdown pillow playwright
```

Playwright Chromium（供 `webapp-testing` 使用，走 npmmirror 下载）：

```sh
PLAYWRIGHT_DOWNLOAD_HOST=https://cdn.npmmirror.com/binaries/playwright \
  python3 -m playwright install chromium
```

## 验证清单

```sh
npm config get registry
python3 -m pip config debug
uv pip install --dry-run --system requests   # 应访问 pypi.tuna.tsinghua.edu.cn
pixi config list
basedpyright --version
rust-analyzer --version
omp skill list | wc -l                      # 应为 55（原有 40 + 新增 15）
bash scripts/doctor.sh
```

验证 LSP 与 Playwright 时，可在 Tern 中临时打开一个 `.py` / `.rs` 文件观察 LSP 小组件，或运行 `python3 -c "from playwright.sync_api import sync_playwright; ..."` 启动无头 Chromium。
