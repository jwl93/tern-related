# 技能市场（skill-market）

从自维护的 GitHub 技能库 [`jwl93/skills`](https://github.com/jwl93/skills) 浏览、搜索、安装、更新和卸载 agent 技能。目录目前收录飞书官方 [`larksuite/cli`](https://github.com/larksuite/cli) 的 25 个技能、Obsidian 官方的 7 个技能、23 个 Godot 4.8 社区技能，以及 5 个 Blender 3D 建模技能，共 60 个，不再依赖第三方 SkillHub。

## 功能

- **命令与小组件**：命令面板「打开技能市场」或小组件条 `skill-market/skill-market@text`（显示 `技能 60`）打开技能库块；卡片显示技能总数、已安装数、来源仓库并可跳转。
- **筛选**：搜索框（名称 / 摘要 / 标签 / 分类）、类型分段（全部 / 已安装 / 官方 / 精选，带数量）、分类胶囊（基础 / 消息沟通 / 文档与数据 / 办公协作 / 开发扩展 / 游戏开发 / 3D 与创意 / 笔记与知识，带数量）。
- **技能列表**：每行显示图标、名称、官方 / 精选 / 已安装徽标、一句话摘要和版本号；已安装技能带绿色色调。
- **详情卡片**：显示徽标、摘要、介绍、标签、来源 / 作者 / 版本 / 许可 / 需要命令 / 依赖状态 / 主页，以及安装 / 更新 / 卸载 / 打开 / 复制链接 / 日志按钮。
- **依赖解析**：安装时自动补装 `dependsOn` 中尚未安装的技能，并把每个已安装技能的来源写入 `.skill-origin.json`；飞书技能会同时补装 `lark-shared`，Godot 技能会补装 `godot-core` 等被引用的同组技能。
- **Godot 技能**：来自 [`EL4CTEO/godot-skills`](https://github.com/EL4CTEO/godot-skills) v2.1.0（MIT，社区来源，`official: false`），以 `godot-core` 为起点，覆盖 GDScript/C#、2D/3D、物理、UI、输入、动画、着色器、音频、联机、性能、导出、测试、寻路 AI、程序化、迁移、叙事、Mod/DLC、手感与插件开发。
- **Blender 技能**：来自 `calebrisc/blender-modeler` 与 `ra100/blender-claude-plugin`（MIT，社区来源）；Blender 官方目前只有 MCP Server，没有 `SKILL.md`。
- **安装位置**：`~/.agents/skills/<id>/`；`已安装` 筛选里也会列出手工放进去的本地技能（可卸载，但不能从目录更新）。
- **刷新**：目录缓存 10 分钟，`R` 或刷新按钮立即拉取；小组件摘要随安装状态更新。

## 目录与安装源

- `catalog.json`：`https://jwl93.github.io/skills/catalog.json`，失败时依次回退到 `https://cdn.jsdelivr.net/gh/jwl93/skills@main/catalog.json` 和 `https://raw.githubusercontent.com/jwl93/skills/main/catalog.json`。GitHub Pages 能及时反映新提交，jsDelivr 的 `@main` 缓存可能滞后。
- 技能安装包：`dist/<id>.zip`，安装时依次尝试 GitHub Pages、`cdn.jsdelivr.net` 和 `raw.githubusercontent.com` 镜像，校验压缩包路径后解压到 `~/.agents/skills/<id>/`。
- 目录 schema 2 说明见 [`jwl93/skills` README](https://github.com/jwl93/skills#readme)。插件读取的关键字段：`schema`、`name`、`repo`、`categories`、`sources`、`distribution.urls`，以及每个技能的 `id`、`name`、`summary`、`category`、`tags`、`icon`、`source`、`official`、`featured`、`version`、`dependsOn`、`requires.bins`。

## 操作

- 点击行或 `↑/↓/j/k/PgUp/PgDn/Home/End` 选择；`Enter` 或 `O` 打开 GitHub 主页。
- `/` 或 `Cmd/Ctrl+F` 聚焦搜索，`Esc` 清空并退出搜索。
- `I` 安装或更新当前技能（连同尚未安装的依赖），`D`/`X` 请求卸载后按 `Y` 确认或 `N`/`Esc` 取消。
- `Tab`/`Shift+Tab` 在类型之间循环，`Esc` 清除全部筛选，`R` 刷新目录和已安装列表，`L` 展开安装日志。
- 安装 / 卸载通过脚本完成：`scripts/install-skill.sh`（macOS/Linux，`curl` + `unzip`/`python3`）和 `scripts/install-skill.ps1`（Windows，`curl.exe` 或 `Invoke-WebRequest` + `System.IO.Compression`）。

## 安全

- 插件不保存任何 GitHub token、账号或用户数据；只读取公开的 `catalog.json` 与 `dist/*.zip`。
- 安装前会校验压缩包内路径，禁止绝对路径与 `..` 逃逸；解压后必须存在 `SKILL.md`。
- 第三方技能可能包含可执行脚本，安装后请先查看 `~/.agents/skills/<id>/` 下的文件再运行。

## 开发与测试

- 数据仓库：`jwl93/skills`，改动技能或 `catalog.json` 后运行 `python3 scripts/build.py` 生成 `dist/*.zip`。
- 插件本地预览：`tern plugin install plugins/skill-market --force`，再执行 `tern plugin test plugins/skill-market` 或打开技能库块检查界面。
