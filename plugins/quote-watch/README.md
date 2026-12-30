# 自选行情（Tern 小组件）

Stock watchlist widget for A-share, Hong Kong and US markets, showing prices,
percentage moves and intraday charts in the Tern widget bar.

## Install

```sh
tern plugin install github.com/jwl93/tern-related/plugins/quote-watch
```

## Features

Tern 插件 `quote-watch`：在 Tern 底部的小组件栏里一眼看自选股的价格、涨跌幅和分时走势。默认带一个示例自选 **腾讯（00700.HK）**，可在选股里改成自己的自选。

## 小组件栏显示

`分时缩略线 腾讯 405.800 ▲ +1.20%`

- 红涨绿跌（A 股 / 港股习惯），休市时灰色显示
- 悬停 / 点击小组件展开卡片：
  - 最新价、涨跌额 / 涨跌幅、今开 / 昨收、最高 / 最低、成交量 / 成交额、更新时间
  - 分时走势：价格折线图（SVG 折线 + 浅填充，昨收在当日区间内时画虚线）与成交额柱状图（每分钟成交额，红绿按该分钟涨跌）
  - 自选列表：每行 `置顶`（把该标的放到小组件栏）、`移除`；底部 `添加 → 选股…` 可直接搜索
  - 选股：点 `选股…`（或命令面板 ⌘K 的 **添加自选股…**）→ 输入名称/代码（如 `600519`、`00700`、`NVDA`）→ 从搜索结果中选中加入，自动置顶显示
  - 命令面板另有 **移除自选股…**、**刷新自选行情**
  - `刷新`：立即拉取；自选文件路径
- 自选为空时显示 `行情 · 未配置自选` 和配置文件路径

## 自选列表

平时在小组件里用 `选股…` 增删即可；也可以直接改文件：`~/.config/tern/plugin-data/quote-watch/watchlist.json`（macOS 为 `~/Library/Application Support/Tern/plugin-data/quote-watch/watchlist.json`，Windows 为 `%LOCALAPPDATA%\Tern\plugin-data\quote-watch\watchlist.json`）

```json
["hk00700", "sh600519", "sz000001", "usNVDA"]
```

- 支持 `hk`（港股）、`sh` / `sz`（A 股）、`us`（美股）；也认裸代码（`00700`、`600519`、`000001`）和裸美股代码（`NVDA`）
- 每个刷新周期重新读取文件，改完自动生效；`置顶`、`移除`、`选股…` 都会写回该文件 / 插件 kv（host 为唯一写入方，窗口半通过插件消息请求增删）
- 搜索走 `smartbox.gtimg.cn`（名称/代码联想，仅保留 A股/港股/美股 正股），一次最多展示 8 条
- 默认 `["hk00700"]`（示例自选，仅用于首次创建文件）

## 数据与刷新

- 行情来自腾讯公开行情接口（`ifzq.gtimg.cn`，失败时回退到 `proxy.finance.qq.com/ifzqgtimg`；一次请求同时取报价和当日分时），无需登录；非官方接口，不保证长期稳定
- 开市每 5 秒刷新，休市每 30 秒刷新；港股 09:00–09:30、A 股 09:15–09:30 的集合竞价阶段同样每 5 秒刷新，状态显示「集合竞价」。交易时段按 UTC 近似判断，不含节假日日历
- 集合竞价尚未撮合时腾讯会给今开/最高/最低返回 0，卡片以 `—` 显示；此时「最新」可能仍等于昨收、涨跌幅为 0，等腾讯发布竞价参考价/成交量后自动更新
- A 股成交量按股、成交额按元展示；港股半日市等场景尾部无成交的填充分钟会被裁掉
- 美股分时无成交额字段，分时成交额用「成交量增量 × 价格」估算
- 折线图由窗口半（`window.luau`）把宿主写入 kv 的归一化价格线转成 SVG，经 CSS mask 画在卡片「价格」行；窗口半未加载时回退为文本块状迷你图
- 选股交互在窗口半（`window.luau`）用 Tern 自带的 `cx:prompt` / `cx:pick` 浮层实现，不新开面板；搜索与自选读写共用 `watchlist.luau`
- 成交额/分时柱最多 64 根（卡片图表区 272 pt 宽，柱宽 4 pt），避免溢出卡片

## macOS 菜单栏配套应用

`desktop/QuoteWatchMenuBar/` 是一个轻量 Swift 菜单栏应用，读取同一份 `watchlist.json` 与插件 kv 的 `primary`，把自选列表中的每个标的平铺显示在系统菜单栏（简约格式：`名称 价格 涨跌幅  [最低 开盘 最高]` + 右侧 34×14 分时趋势小图；去掉尾部多余 0，括号内最低绿色、开盘中灰、最高红色，主文字红涨 `#F2495C`、绿跌 `#73BF69`，按自选顺序）；点击任一条展开菜单，显示全部自选、点击复制、刷新，并支持「订阅行情…」（按代码或名称搜索股票与上证指数/创业板指/沪深300/恒生指数/纳斯达克等大盘指数，写入 `watchlist.json`，与插件同步）与「管理订阅…」移除：

```sh
cd desktop/QuoteWatchMenuBar
./build.sh --install   # 构建并安装到 ~/Applications/QuoteWatchMenuBar.app 后启动
```

无 Dock 图标（`LSUIElement`）；需要开机自启时在系统设置 › 通用 › 登录项中添加。

## 文件

| 文件 | 说明 |
| --- | --- |
| `plugin.toml` | 插件清单（id `quote-watch`，host + window 入口，样式表） |
| `host.luau` | 轮询腾讯行情、解析报价与分时、小组件与卡片动作、自选消息处理 |
| `widget.luau` | 纯视图构造（底栏文本 / 缩略线 / 缩略图 / 卡片行 / 成交额柱） |
| `window.luau` | 价格折线 SVG mask、选股浮层（`cx:prompt` / `cx:pick`）与命令 |
| `watchlist.luau` | 自选文件读写与 `smartbox.gtimg.cn` 搜索 |
| `quotes.css` | 数字对齐、固定宽度、红绿着色、卡片「价格」行布局 |
| `tests/` | `tern plugin test` 无头场景：`market.txt`、`picker.txt` |

## 开发与部署

源码位于 `tern-related` 仓库的 `plugins/quote-watch/`。部署到本机 Tern：

```bash
cd ~/code/tern-related
./scripts/deploy.sh     # 安装 plugins/*（含本插件）并合并 settings patch
./scripts/doctor.sh     # 校验插件 ready 且版本与仓库一致
```

本地调试也可用 `tern plugin link "$PWD"` 直接加载（改动自动重载）；`deploy.sh` 会把开发链接替换为安装副本，之后以仓库中的 `plugins/quote-watch/` 为准。

无头测试（亮/暗主题渲染底栏与卡片，并驱动选股流程）：

```bash
tern plugin test .              # tests/market.txt + tests/picker.txt
```

小组件 `quote-watch/market@graph` 已写入 `config/settings.patch.json` 的 `widgets` 列表；部署后在命令面板（⌘K）的 **Edit widgets…** 里可调整顺序、样式（`graph` / `text`）或移除。
