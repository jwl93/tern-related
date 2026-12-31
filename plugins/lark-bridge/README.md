# 飞书会话桥接

把飞书（Lark）机器人的消息桥接到 omp 会话：在飞书里给机器人发消息，消息会作为提示发送给对应的 omp 会话；omp 处理完成后的最终回复会以 Markdown 富文本（飞书 post 消息）发回原飞书消息（作为回复）。类似 `wechat-bridge`，但由插件自身通过本机 `lark-cli` 事件订阅与消息回复 API 完成，可直接在组件和配置页中管理绑定。

默认是**自动会话模式**：机器人收到的每个飞书聊天（单聊或群聊）都会自动创建 / 复用专属的 omp 会话，不局限在某个固定会话或聊天，任何位置给机器人发消息都会被处理。需要单个固定会话时，可随时切到**固定会话模式**。

## 前置条件

1. 安装**飞书官方 `lark-cli`**（如 `npm/Homebrew` 等渠道；`lark-cli` 本身是命令行工具，不是技能，技能市场安装的是使用说明、不安装二进制）。技能市场收录了 25 个官方 `lark-*` 技能，按钮所需的说明在 `lark-shared`、`lark-im`、`lark-event` 中，可一并从技能市场安装。
2. 配置 `lark-cli` 的应用凭据并完成机器人授权，至少需要：
   - 以 bot 身份接收 `im.message.receive_v1` 事件（长连接/事件订阅）；
   - 以 bot 身份调用 `im +messages-reply` 回复消息。
   可用 `lark-cli doctor`、`lark-cli event status` 检查。
   - 也可以直接用插件内置的机器人配置流程（底栏卡片「配置机器人」/「更换机器人」或命令「配置飞书机器人…」）：选择飞书 / Lark 品牌，填入 App ID 与 App Secret。插件调用 `lark-cli whoami` 只读检测状态，并通过 `lark-cli config init --app-id … --app-secret-stdin --brand … --force-init` 配置；App Secret **只通过 stdin 传给子进程**，不进入 argv、日志、`kv.json` 或界面回显。
3. 飞书机器人已在目标会话（单聊或群聊）中，并能收到消息。

## 使用

- 底栏小组件显示 `飞书 · 自动 · 在线`（自动模式）或 `飞书 ↔ omp · 在线`（固定模式），以及未配置机器人 / 机器人异常 / 监听离线 / 排队 N / N 会话等状态。
- **自动会话模式（默认）**：
  - 任意飞书聊天给机器人发消息 → 该聊天的第一条消息会用 `cx.agents:start` 在自动工作目录（默认 `$HOME`，卡片「修改」或命令「设置自动会话的新 omp 工作目录…」可改）新建 omp 会话并已提交提示；后续消息复用该聊天对应的会话（`sessions[chatId] = { pane, ompSessionFile, cwd, ... }`）。
  - 会话被关闭 / 重启后，下一条消息自动重建并更新映射；回复前若原会话仍在，会补充最新 `pane / ompSessionFile`。
  - 底栏卡片列出「聊天会话 N 个」（聊天 ID 摘要、pane、在线/会话已关闭、状态）；点在线会话可聚焦，点「解除关联」或「清空映射」删除聊天到 omp 会话的对应关系（下一条消息重新创建会话）。
  - 卡片提供「自动会话 / 固定会话」切换、暂停/开启、重启监听；`omp-bindings` 配置页总览行也提供同样切换。
- **固定会话模式**：只处理绑定的那个聊天与 omp 会话（下方「绑定当前会话」「绑定飞书聊天」流程）。
- **配置飞书机器人**：底栏卡片顶部「飞书机器人」区域显示 `lark-cli whoami` 检测出的 App ID、品牌与 bot 就绪状态；点「配置机器人」/「更换机器人」会依次询问品牌（飞书 / Lark）、App ID、App Secret，保存后自动重启事件监听并刷新状态；「解除配置」会先确认，再调用 `lark-cli config remove` 并清空聊天绑定。更换 App ID 时旧聊天绑定也会被清空。`refresh_bot` 每 60 秒检测一次，卡片「刷新」可立即重新检测。
- **绑定当前会话**：聚焦目标 omp 会话，点击卡片里的「绑定当前会话」。
- **绑定飞书聊天**：先在飞书给机器人发一条消息（消息会出现在「最近入站」），再点击「绑定最近聊天」；或当 `lastChat` 存在且尚未绑定时，绑定按钮会出现在 `omp-bindings` 配置页里。
- 插件在后台启动 `lark-cli event consume im.message.receive_v1 --as bot`（无超时；插件重载时关闭 stdin 让 `lark-cli` 优雅退出，避免残留孤儿消费者），收到消息后放入本插件 `kv.json` 的 `pending` 队列；window half 每秒检查队列：自动模式走 `cx.agents:start`（新会话）或 `cx.agents:try_ask`（复用会话）；固定模式只处理绑定的聊天与会话。两种模式都用 `cx.agents:wait` 等待最终回复，再调用 host half `reply` 通过 `lark-cli im +messages-reply` 发回原飞书消息。
- **富文本回复**：最终回复通过 `lark-cli im +messages-reply --markdown -`（内容经 stdin 传入）以飞书 `post` 富文本发送，Markdown 的标题、列表、加粗、链接、代码块等会自动渲染；若富文本发送失败（API 拒绝等），自动退回 `--text` 纯文本重试一次。`stats.lastReply.format` 记录实际使用的格式（`markdown`、`text`、`card` 或 `file`）。
- **文件消息**：回复中可用 ` ```file ` 围栏写一个本地文件路径（如 `/tmp/demo.txt`）或已上传的 `file_xxx`；window half 拆出文件块，先发送其余 Markdown 文本，host half 对本地路径调用 `lark-cli im files create --data '{"file_type":"stream","file_name":"..."}' --file <path>` 上传拿 `file_key`，再用 `lark-cli im +messages-reply --file <file_key>` 发送文件消息；文件发送失败时按 `file → markdown → text` 顺序回退。**v0.10.0**：文件/图片上传失败且正文已单独发出（`noTextFallback`）时只补发一条短提示，不再把正文整段重发一遍（之前的重复消息 bug）。
- **图片消息（v0.10.0，v0.10.3 所有媒体合并为单次 op）**：回复中用 `@@lark-image@@<本地图片路径>@@/lark-image@@`（**独占一行**，可多行多张，PNG/JPG/WebP）声明图片；仅整行只有标记时才识别，正文/行内代码里引用标记不会误当图片。上传时以文件所在目录为 cwd、传文件名（lark-cli 只接受 cwd 内的本地路径，传绝对路径会报 `cannot open file`——v0.10.1 修复）。v0.10.2 起 window half 把「正文 + 所有图片路径」放进**同一个** `reply` op（`images` 数组、`combined=true`），host half 在这一次 `ev:reply` 之前依次发出：正文 Markdown → 每张图（本地路径先 `lark-cli im images create --data '{"image_type":"message"}' --file <file>` 拿 `image_key`，再 `lark-cli im +messages-reply --image <image_key>`；`img_xxx` 或 http(s) URL 直接发送）。之前版本从上一个 op 的回调里链式发起第二个 `hosts:send`，失败时静默丢图（正文正常、图片不到）；另外各 stage/attempt 的 idempotency key 加了唯一后缀（`-sN`/`-sNf`），避免失败回退文本被同 key 去重吞掉。图片上传/发送失败只补一条「（图片…失败）」提示，不会重复正文。适合对比图/截图直接内联显示，无需自己拼卡片。
- **处理中表情**：host half 在把消息从队列取出交给 omp（`claim`）时，用 `lark-cli im reactions create --params '{"message_id":...}' --data '{"reaction_type":{"emoji_type":"OnIt"}}' --as bot` 给原消息加一个「处理中」表情（`OnIt`），并在回复发送完成（`ack`）、处理被放弃（`release`）或超时回收时用 `im reactions delete --params '{"message_id":...,"reaction_id":...}'` 移除。可通过 kv `reactionEnabled`（默认 `true`，设为 `false` 关闭）与 `reactionEmoji`（默认 `OnIt`，可换其他 `emoji_type`）调整；`reactions` 保存消息到 `reaction_id` 的映射，失败仅记日志，不阻塞回复。
- **卡片 / 交互消息（标记优先）**：Tern 的 `cx.agents:wait` 返回的 assistant 文本会把 fenced code block 的内容清空（会话记录里仍完整，但桥接收到的是空围栏），所以卡片/文件改用**不带围栏的单行标记**：正文后另起一行写 `@@lark-card@@<卡片 JSON>@@/lark-card@@`，文件写 `@@lark-file@@/tmp/demo.txt@@/lark-file@@`；window half 先按标记提取（`extract_card_block` / `extract_file_block`），旧的 ` ```card ` / ` ```file ` 围栏仍保留兼容。回复里不要再把卡片 JSON 放进反引号围栏。JSON 必须是单行纯文本。**v0.9.2 修复**：正文里提到标记名本身（如“用 `@@lark-card@@` 标记”）时，旧逻辑拿第一个 `@@lark-card@@` 起、到第一个 `@@/lark-card@@` 止的文本当 body，解析失败后整段（包括 JSON）被当纯文本发出去；现在扫描所有候选标记对，只采用 body 形如 `{…}` 的候选（file 还要求无换行、不含 `@@`），解析失败仅记 warn 日志并照发（由飞书侧兜底）。prompt 也提醒不要在正文复述标记字符串。
- **v0.9.3（`@@lark-card-file@@`）**：实测 Tern `wait` 交给 window half 的 assistant 文本会把长回复截断/丢内容（`tern.log.warn` 记录 `card marker unusable len=… body=… head=[…] tail=[…]` 可诊断），inline 长 JSON 不可靠。改为：omp 先把卡片 JSON 写入本地文件（`write /tmp/lark-card.json`），回复正文只写短标记 `@@lark-card-file@@/tmp/lark-card.json@@/lark-card-file@@`；window half 的 `extract_card_file_block` 用 `tern.fs.read` 读文件、校验 `{…}` 后交给 host 作为卡片发送（inline 标记保留兼容小卡片）。prompt 已改为优先文件方式。
- **v0.9.8（`agent_wait 超时不丢回复`）**：`cx.agents:wait` 默认 5 分钟（`WAIT_TIMEOUT_MS = 300000`）超时会返回 `agent_wait 超时`，以前直接回一条「⚠️ omp 会话未能完成处理：agent_wait 超时」并放弃等待（长任务如磁盘清理就会看到这句）。现在 window 新增 `wait_agent_patient`：遇到超时（错误里含「超时/timeout/timed out」）继续下一轮 wait（无限轮，直到完成或出现非超时错误）；第一轮超时时通过 host 新增的 `notice` op（`run_reply` 带 `interim=true`，只发消息不动统计/ack）给用户发一条「⏳ 还在处理中（已超过 5 分钟）…」；完成后照常 `send_reply_and_ack` 把最终结果发回。`process_bound` 与 `wait_and_reply` 两条 wait 路径都改用这个循环。
- **v0.9.7（外部插件投递 inbox）**：host 新增 `inbox` 轮询（`<plugin data>/inbox/<id>.json`，每 3 秒一次，`{chatId, text, kind?, senderId?, id?}`）：读取后删除文件，按 auto/bound 与 paused 规则入 `pending`（`messageId="inbox:<id>"`，`kind` 取文件里的值，例如 `github_notification`）。回复时 `run_reply` 对 `inbox:` 前缀的项改用 `lark-cli im +messages-send --chat-id <chatId> --markdown -`（无源消息可回复）；window 的 reply payload 带上 `chatId`；`add_processing_reaction` 只对 `om_` 开头的真实消息加表情。`github-activity` 0.3.0 在绑定会话属于某个飞书聊天（`sessions[chatId].pane` 或固定绑定 `bind.targetPane`）时，把新通知的解读 prompt 写入该 inbox，而不是直接 `try_ask`，于是通知到达飞书聊天、解读回复也发到飞书。
- **v0.9.6（卡片回调接入 omp 会话）**：以前 `card.action.trigger` 只 echo「收到：<值>」回原消息，不经过 omp。现在 `host.luau` 新增 `enqueue_card_action(ev, "[卡片交互] "..值)`：按 auto/bound 模式和 paused 规则判断后，往 `pending` 队列插入一条普通 item（`messageId`=卡片消息 id 以便复用处理中表情/ack 清理，`chatId`/`senderId=operator_id`/`kind="card_action"`），window 的下一次 `claim` 会把它当用户消息 ask 给 omp 会话，omp 回复仍走正常回复通道。`cardStatus.lastEnqueue` 记录 `queued`/`ignored`/原因。window prompt 增加说明：需要向用户确认时可在回复中附确认卡片（form+select_static/input/button），用户提交后会话会收到一条 `[卡片交互] …` 消息，不要用终端交互式提问。echo 回执保留（即时反馈），随后 omp 的正式回复作为新消息发出。
- **v0.9.5 修复乱码**：`rest = trim(sub(text,1,m_start-1) .. "\n" .. sub(text, c_end + #token))` 里 `c_end + #token` 多跳了一个标记长度（`string.find` 的 end 已是标记最后一个字符，应 `c_end + 1`）。标记放在正文之前时，后续 ~17 字节（5–6 个汉字）被切掉一半 → 正文开头出现 ``。三处（inline card / card-file / file）都已改为 `c_end + 1`。
- **v0.9.4（`full_reply_text` 取 transcript 全文）**：`wait` 的 text 不仅会截断长回复，**短回复（~340 字符）也可能在 marker 中间截断**（10:26/10:29 两轮：wait 文本只到 `@@lark-card-file@@`，close 找不到 → 无 warn → marker 原样留在正文），而 `cx.agents:transcript(pane, {last=12})` 的最后一条 assistant 文本是完整的（含 `\n·\n… tok this turn` 尾部 footer，需剥离）。window half 新增 `full_reply_text(cx, pane, wait_text)`：从 transcript 取最后一条非空 assistant text、剥 footer，若比 wait text 长就用它；两条 wait 回调（auto/fixed）都已改用。prompt 还要求把文件标记放回复第一行双保险。
- **卡片 / 交互消息**：回复中可用 ` ```card ` 围栏包含一个飞书交互卡片 JSON（卡片 2.0：`schema`/`header`/`body.elements`；支持 `column_set`、`chart`（VChart `chart_spec`）、`table`（仅根节点）、`form`（`select_static`/`multi_select_static`/`date_picker`/`input` + `form_action_type=submit` 按钮）、`collapsible_panel`（内不能放 `form`）、`overflow`、`interactive_container`、`img`/`img_combination`、`button`（`behaviors`：`callback`/`open_url`）等；不支持 `note` 标签，底部说明用 `markdown`）；window half 会拆出卡片块，先发送其余 Markdown 文本，再通过 `lark-cli im +messages-reply --msg-type interactive --content -` 发送卡片。正文已单独发送过时，卡片失败只补一条 `（卡片消息发送失败）` 提示，不再重发正文（避免重复回复）；仅卡片、无正文时按 `card → markdown → text` 回退。`build_prompt` 会提示 omp 会话卡片 2.0 的组件与限制；发送前可用 `lark-cli api POST /open-apis/cardkit/v1/cards --data '{"type":"card_json","data":"<卡片 JSON 字符串>"}' --as bot` 预校验卡片 JSON。
- **卡片回调（真交互）**：host half 额外启动第二个监听 `lark-cli event consume card.action.trigger --as bot`（长连接，状态写入 kv `cardStatus`）。收到表单提交 / 输入 / 下拉 / 日期 / 勾选 / 按钮 / overflow 回调时，`card_input_value` 按 `form_value`（单字段直接回显值，多字段回显 `字段=值 · ...`）→ `input_value` → `option` → `options` → `checked`（`已勾选`/`取消勾选`）→ `action_value`（JSON 内取 `number`/`num`/`value`/`input`/`text`/`option`/`action` 或首个非空值）顺序提取值，并以 `收到：<值>` 作为对原卡片消息的回复发出（不经过 omp 会话）；没有值则回执 `已收到卡片交互（<action_tag>）`。`cardSeen` 按 `event_id` 去重。需在飞书开发者后台「应用 → 事件与回调 → 回调配置」启用并订阅 `card.action.trigger`（长连接投递，无需额外 URL）。
- 同一时间只处理一条消息；若对应会话忙（`working` / `waiting_input`），自动模式会短暂退避后再试，不会打断；固定模式绑定会话关闭超过数个检查周期会自动标记 `missing` 并暂停。
- 命令面板：`配置飞书机器人…`、`飞书桥接状态…`、`切换飞书桥接模式（自动会话 / 固定会话）`、`设置自动会话的新 omp 工作目录…`、`清空自动会话的聊天会话映射…`、`绑定当前 omp 会话到飞书桥接`、`重启飞书事件监听`、`暂停或开启飞书桥接`。
- `omp-bindings` 配置页也会显示飞书桥接状态与模式：自动模式下可暂停/开启、切到固定模式，并在每个已关联的会话卡片显示对应聊天与「解除关联」；固定模式下可绑定 / 改绑 / 暂停 / 开启 / 解绑会话与聊天。

## 数据

本插件 `kv.json` 保存：

- `mode`：`"auto"`（默认）或 `"bound"`；`paused`：自动模式下暂停桥接
- `defaultCwd`：自动模式新建 omp 会话的工作目录（空 = `$HOME`）
- `sessions`：自动模式的聊天 → omp 会话映射，`{ [chatId] = { chatId, chatType, pane, ompSessionFile, cwd, online, state, createdAt, lastUsedAt } }`
- `bind` / `chat`：固定会话模式的 omp 会话与飞书聊天绑定（`{ enabled, targetPane, label, cwd, ompSessionFile, boundAt, missing? }` / `{ chatId, chatType, boundAt }`）
- `lastChat`：最近收到的飞书消息摘要（含 `chatId`、发送者与文本截断）
- `pending` / `inflight`：待处理及正在处理的消息（最多 30 条）
- `status`：`lark-cli event consume` 子进程状态（`running`、`ready`、`pid`、`lastError`）
- `bot`：`lark-cli whoami` 检测结果（`configured`、`appId`、`brand`、`identity`、`tokenStatus`、`available`、`error`、`checkedAt`），不含任何密钥
- `cardStatus`：卡片回调监听状态（`running`/`ready`/`pid`/`lastError`/`lastEventAt`/`lastValue`/`lastReplyOk`/`lastReplyError` 等）
- `reactions`：正在处理的消息 → 对应「处理中」表情的 `reaction_id`（结束后清除）
- `reactionEnabled` / `reactionEmoji`：可选的「处理中」表情开关（默认 `true`）与表情类型（默认 `OnIt`）
- `cardSeen`：已处理的卡片回调 `event_id`（最多 50 条，用于去重）
- `stats`：收到 / 转发 / 忽略 / 丢弃计数与最近错误

不读取或保存 `lark-cli` token；凭据由 `lark-cli` 自己管理。仅调用 `lark-cli` 命令行。

## 已知限制

- 目前处理 `text` / `post` 类型消息；图片、文件、卡片等会被忽略并计入 `ignoredCount`。
- 回复使用 `--markdown` 转飞书 `post` 富文本，不是完整 CommonMark/GFM：标题层级会被归一化、空行与换行可能被整理、Markdown 图片本地路径不会自动上传（要发图用 `@@lark-image@@路径@@/lark-image@@` 标记，见上）。卡片（interactive）消息需在回复里用 ` ```card ` 围栏显式给出卡片 JSON；`url` 按钮直接可用，`form` 输入框/`callback` 按钮依赖飞书后台启用 `card.action.trigger` 长连接回调，且当前回调处理只做 echo（不更新原卡片，不经过 omp 会话；需要更新卡片时可再用 `token` 调 `POST /open-apis/interactive/v1/card/update`）。
- 卡片 2.0 不再支持 `note` 标签（发送会被拒：`unsupported tag note`），底部说明请改用 `markdown` 组件；卡片含 `chart`（VChart）组件时请确认 `chart_spec` 为纯 JSON，图表在飞书客户端 7.1+ 渲染。发送前可用 `lark-cli api POST /open-apis/cardkit/v1/cards --data '{"type":"card_json","data":"<卡片 JSON 字符串>"}' --as bot` 预校验卡片 JSON（只创建卡片实体，不发消息）；回复卡片的尝试失败会写入日志（`reply attempt ... failed`）。
- 「处理中」表情只会在 window half 领取消息后添加；处理完成/放弃后由 host half 删除。添加或删除失败只记日志、不影响回复；只能删除机器人自己添加的表情，机器人需要 `im:message.reactions:write_only` 权限。若回复发送非常快，表情可能只闪现一下。
- 文件消息通过 ` ```file ` 围栏触发，一次回复发一个文件；文件大小/类型受飞书上传接口限制（`file_type` 固定 `stream`），本地路径由 daemon 进程读取，回复卡片与文件不会同时发送。
- 飞书事件订阅需要 `lark-cli` 具备长连接事件能力且 bot 已在会话中。机器人被拉进或私聊的每个会话都能自动接管；但飞书侧仍需应用具备对应权限（读取/回复单聊与群聊消息）。
- 自动模式每个聊天会话彼此独立；会话之间不共享上下文。首次创建会话依赖 `cx.agents:start`（Tern 的 omp 启动接口）。
- 自动模式下若同一个聊天在上一条消息仍处理中又发来新消息，新消息会在队列里等待该聊天会话空闲后处理（不会并发打断）。
- `lark-cli` 不可用、未配置或未授权时，组件显示「未配置机器人 / 监听离线：…」，可先用卡片里的配置流程填写 App ID / App Secret，或按错误提示运行 `lark-cli doctor`。
- 机器人必须已启用长连接事件订阅（`im.message.receive_v1`）并加入目标会话；插件配置只解决 `lark-cli` 本地凭据，不会替你在飞书开发者后台开启事件订阅或发布应用版本。
- **长回复截断 + 丢图（v0.10.5）**：Tern 的 `agents:wait` 返回文本在 ~1.4 KB 处截断（且剥离代码块），而 `agents:transcript` 对 omp 的 assistant 行 `text` 恒为空字符串 → 之前所有回复 >1.4 KB 时正文被截、尾部 `@@lark-image@@` 行被截掉（图片静默丢失，飞书把半截 `@@` 当 @提及吞掉）。现在 window half 在发送前用 `tail -c 1MB` 读 omp 会话 jsonl（`agents:list()` 的 `omp_session_file`），取最后一条有 text 块的 assistant 消息作为完整回复，读不到才退回 wait 文本；日志 `reply text wait_bytes= session_bytes=` 可核对。
- **v0.10.6**：把会话文件读取放到 host half（op `reply_text`，`tail -c 1MB` + 解析最后一条 assistant text）。window half 的 `tern.process.run` 回调用不到（回调永不触发，回复直接卡死）——17:49 那轮就是这么没发出的。host 日志 `reply_text bytes= path=` 记录读到的字节数。
- **v0.10.7**：`session_reply_text` 把 host 回调给的 fresh window cx 传给 `send_reply_and_ack`（此前用的是 wait 回调里捕获的 done_cx——该 cx 在异步回调时已失效，`cx.hosts:send` 抛错被 send_host 的 pcall 吞掉，于是 `reply built images=2` 之后 host 从未收到 `reply` op：17:49 与 17:51 两轮就是这么「静默丢图/丢回复」的）。
