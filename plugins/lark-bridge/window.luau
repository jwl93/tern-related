--!nonstrict
-- Window half: publishes the bridge snapshot for the widget, claims queued
-- Feishu messages from the host half, and relays them to omp sessions.
-- In auto mode (default) every Feishu chat gets its own omp session, created
-- on demand with cx.agents:start. In bound mode the fixed bound chat/session
-- pair is used with cx.agents:try_ask. Either way the final assistant reply
-- comes from cx.agents:wait and is sent back through the host half.

local widget = require("./widget")

local TICK_MS = 1000
local HB_STALE_MS = 30000
local MISSING_TICKS = 5
local BUSY_BACKOFF_MS = 3000
local WAIT_TIMEOUT_MS = 300000
local REPLY_MAX_CHARS = 6000
local MAX_SESSION_VIEW = 25

local snapshot: any = nil
local snapshot_key = ""
local processing = false
local processing_id: any = nil
local processing_chat: any = nil
local claiming = false
local missing_key = ""
local missing_ticks = 0
local missing_marked_key = ""
local backoff_until = 0
local last_toast = { key = "", at = 0 }
local last_bound_key = ""

local function now_ms(): number
	return os.time() * 1000
end

local function trim(s: any): string
	local text = tostring(s or "")
	text = string.gsub(text, "^%s+", "")
	text = string.gsub(text, "%s+$", "")
	return text
end

-- 按字节上限截断并回退到 UTF-8 字符边界（Tern 1.0.8 起卡片文本要求合法 UTF-8）。
local function clip(s: any, max: number): string
	local text = tostring(s or "")
	if #text <= max then
		return text
	end
	local cut = max - 3
	while cut > 0 do
		local b = string.byte(text, cut + 1)
		if b == nil or b < 0x80 or b >= 0xC0 then
			break
		end
		cut -= 1
	end
	if cut <= 0 then
		return "…"
	end
	return string.sub(text, 1, cut) .. "…"
end

local function basename(path: any): string
	local p = string.gsub(tostring(path or ""), "[/\\]+$", "")
	local base = string.match(p, "([^/\\]+)$")
	if base == nil then
		return ""
	end
	return base
end

local function state_label(state: any): string
	local s = tostring(state or "")
	if s == "working" then
		return "工作中"
	end
	if s == "idle" then
		return "空闲"
	end
	if s == "waiting_input" then
		return "等待输入"
	end
	if s == "error" or s == "failed" then
		return "出错"
	end
	if s == "" then
		return "未知"
	end
	return s
end

local function kv_get(key: string): any
	local ok, value = pcall(tern.kv.get, key)
	if ok then
		return value
	end
	return nil
end

local function table_copy(value: any): any
	local out: any = {}
	if type(value) == "table" then
		for k, v in pairs(value) do
			out[k] = v
		end
	end
	return out
end

local function toast(cx: any, level: string, text: string, sub: string?)
	pcall(function()
		cx:toast(level, text, sub)
	end)
end

local function notify_once(cx: any, key: string, level: string, text: string, sub: string?)
	local now = now_ms()
	if last_toast.key == key and now - last_toast.at < 10000 then
		return
	end
	last_toast = { key = key, at = now }
	toast(cx, level, text, sub)
end

local function send_host(cx: any, payload: any, cb: any?, timeout_ms: number?)
	local opts = { timeout_ms = timeout_ms or 30000 }
	local ok, err = pcall(function()
		cx.hosts:send(nil, payload, opts):next(function(answer, send_err, fresh_cx)
			if cb ~= nil then
				local okCb, cbErr = pcall(cb, answer, send_err, fresh_cx)
				if not okCb then
					tern.log.warn("lark-bridge: host callback: " .. tostring(cbErr))
				end
			end
		end)
	end)
	if not ok then
		if cb ~= nil then
			pcall(cb, nil, tostring(err), cx)
		end
	end
end

local function is_omp_agent(raw: any): boolean
	if type(raw) ~= "table" then
		return false
	end
	if tostring(raw.omp_session_file or "") ~= "" then
		return true
	end
	local cmd = tostring(raw.command or "")
	if cmd == "" then
		cmd = tostring(raw.agent_command or "")
	end
	if cmd ~= "" then
		local first = string.match(cmd, "^(%S+)") or ""
		if basename(first) == "omp" then
			return true
		end
	end
	if basename(raw.program) == "omp" then
		return true
	end
	return false
end

local function list_agents(cx: any): { any }
	local out: { any } = {}
	local ok, listed = pcall(function()
		return cx.agents:list()
	end)
	if ok and type(listed) == "table" then
		for _, raw in ipairs(listed) do
			if is_omp_agent(raw) then
				table.insert(out, raw)
			end
		end
	end
	return out
end

local function resolve_bound_agent(agents: { any }, bind: any): any
	if type(bind) ~= "table" then
		return nil
	end
	local pane = tonumber(bind.targetPane)
	if pane ~= nil then
		for _, a in ipairs(agents) do
			if tonumber(a.pane) == pane then
				return a
			end
		end
	end
	local file = tostring(bind.ompSessionFile or "")
	if file ~= "" then
		for _, a in ipairs(agents) do
			if tostring(a.omp_session_file or "") == file then
				return a
			end
		end
	end
	return nil
end

local function resolve_current_agent(cx: any, agents: { any }): any
	local focused: any = nil
	pcall(function()
		focused = cx.session:focused()
	end)
	if focused ~= nil then
		for _, a in ipairs(agents) do
			if tonumber(a.pane) == tonumber(focused) then
				return a
			end
		end
	end
	local tab: any = nil
	if focused ~= nil then
		pcall(function()
			tab = cx.session:tab_of(focused)
		end)
	end
	if tab ~= nil then
		for _, a in ipairs(agents) do
			local at: any = nil
			pcall(function()
				at = cx.session:tab_of(a.pane)
			end)
			if tonumber(at) == tonumber(tab) then
				return a
			end
		end
	end
	if #agents == 1 then
		return agents[1]
	end
	return nil
end

local function agent_label(cx: any, agent: any): string
	if type(agent) ~= "table" then
		return "omp"
	end
	local title = ""
	pcall(function()
		local info = cx.session:pane(agent.pane)
		if type(info) == "table" then
			title = tostring(info.title or "")
		end
	end)
	if title ~= "" then
		return title
	end
	title = tostring(agent.title or "")
	if title ~= "" then
		return title
	end
	local base = basename(agent.cwd)
	if base ~= "" then
		return base
	end
	return "pane " .. tostring(agent.pane)
end

local function build_snapshot(cx: any): any
	local now = now_ms()
	local bind = kv_get("bind")
	if type(bind) ~= "table" then
		bind = nil
	end
	local chat = kv_get("chat")
	if type(chat) ~= "table" or tostring(chat.chatId or "") == "" then
		chat = nil
	end
	local last_chat = kv_get("lastChat")
	if type(last_chat) ~= "table" then
		last_chat = nil
	end
	local bot = kv_get("bot")
	if type(bot) ~= "table" then
		bot = nil
	end
	local bot_view = nil
	if bot ~= nil then
		bot_view = {
			configured = bot.configured == true,
			appId = tostring(bot.appId or ""),
			profile = tostring(bot.profile or ""),
			brand = tostring(bot.brand or ""),
			identity = tostring(bot.identity or ""),
			defaultAs = tostring(bot.defaultAs or ""),
			tokenStatus = tostring(bot.tokenStatus or ""),
			available = bot.available == true,
			message = tostring(bot.message or ""),
			error = tostring(bot.error or ""),
			checkedAt = tonumber(bot.checkedAt),
		}
	end
	local st = kv_get("status")
	local status_view = nil
	if type(st) == "table" then
		local updated = tonumber(st.updatedAt) or 0
		local fresh = now - updated <= HB_STALE_MS
		status_view = {
			running = st.running == true,
			ready = st.ready == true,
			starting = st.starting == true,
			online = st.running == true and st.ready == true and fresh,
			pid = tonumber(st.pid),
			startedAt = tonumber(st.startedAt),
			lastReadyAt = tonumber(st.lastReadyAt),
			lastError = tostring(st.lastError or ""),
			updatedAt = updated,
		}
	end
	local stats = kv_get("stats")
	if type(stats) ~= "table" then
		stats = nil
	end
	local pending = kv_get("pending")
	if type(pending) ~= "table" then
		pending = {}
	end
	local inflight = kv_get("inflight")
	local inflight_active = type(inflight) == "table" and inflight.messageId ~= nil
	local preview: { any } = {}
	for i, item in ipairs(pending) do
		if i > 3 then
			break
		end
		if type(item) == "table" then
			table.insert(preview, {
				text = clip(item.text or "", 120),
				receivedAt = tonumber(item.receivedAt),
				senderId = tostring(item.senderId or ""),
			})
		end
	end

	local mode = "auto"
	if kv_get("mode") == "bound" then
		mode = "bound"
	end
	local paused = kv_get("paused") == true
	local default_cwd = trim(kv_get("defaultCwd") or "")
	if default_cwd == "" then
		pcall(function()
			default_cwd = tostring(tern.getenv("HOME") or "")
		end)
	end
	local raw_sessions = kv_get("sessions")
	local sessions_view: { any } = {}
	if type(raw_sessions) == "table" then
		for chat_id, rec in pairs(raw_sessions) do
			if type(rec) == "table" and tostring(chat_id) ~= "" then
				table.insert(sessions_view, {
					chatId = tostring(chat_id),
					chatType = tostring(rec.chatType or ""),
					pane = tonumber(rec.pane),
					ompSessionFile = tostring(rec.ompSessionFile or ""),
					cwd = tostring(rec.cwd or ""),
					label = tostring(rec.label or ""),
					lastUsedAt = tonumber(rec.lastUsedAt) or 0,
				})
			end
		end
	end
	local agents = list_agents(cx)
	for _, rec in ipairs(sessions_view) do
		local matched = resolve_bound_agent(agents, {
			targetPane = rec.pane,
			ompSessionFile = rec.ompSessionFile,
		})
		if matched ~= nil then
			rec.online = true
			rec.pane = tonumber(matched.pane) or rec.pane
			rec.title = agent_label(cx, matched)
			rec.state = state_label(matched.state)
			rec.stateRaw = tostring(matched.state or "")
			rec.cwd = tostring(matched.cwd or rec.cwd or "")
		else
			rec.online = false
			rec.title = rec.label
			rec.state = "会话已关闭"
			rec.stateRaw = "exited"
		end
	end
	table.sort(sessions_view, function(a, b)
		if (a.lastUsedAt or 0) ~= (b.lastUsedAt or 0) then
			return (a.lastUsedAt or 0) > (b.lastUsedAt or 0)
		end
		return tostring(a.chatId) < tostring(b.chatId)
	end)
	local session_total = #sessions_view
	if #sessions_view > MAX_SESSION_VIEW then
		local trimmed = {}
		for i = 1, MAX_SESSION_VIEW do
			trimmed[i] = sessions_view[i]
		end
		sessions_view = trimmed
	end

	local bound_agent = nil
	if bind ~= nil then
		bound_agent = resolve_bound_agent(agents, bind)
	end
	local agent_view = nil
	if bound_agent ~= nil then
		agent_view = {
			pane = tonumber(bound_agent.pane),
			title = agent_label(cx, bound_agent),
			state = state_label(bound_agent.state),
			state_raw = tostring(bound_agent.state or ""),
			cwd = tostring(bound_agent.cwd or ""),
		}
	end

	return {
		now = now,
		bot = bot_view,
		mode = mode,
		paused = paused,
		defaultCwd = default_cwd,
		sessions = sessions_view,
		sessionCount = session_total,
		bind = bind,
		chat = chat,
		lastChat = last_chat,
		status = status_view,
		stats = stats,
		pendingCount = #pending,
		pendingPreview = preview,
		agent = agent_view,
		processing = processing or inflight_active,
		processingId = processing_id,
		processingChat = processing_chat,
		has_status = type(st) == "table",
	}
end

local function snapshot_key_of(snap: any): string
	local copy: any = {}
	for k, v in pairs(snap) do
		if k ~= "now" and k ~= "has_status" then
			copy[k] = v
		end
	end
	if type(copy.status) == "table" then
		local st = {}
		for k, v in pairs(copy.status) do
			if k ~= "updatedAt" then
				st[k] = v
			end
		end
		copy.status = st
	end
	if type(copy.bot) == "table" then
		local b = {}
		for k, v in pairs(copy.bot) do
			if k ~= "checkedAt" then
				b[k] = v
			end
		end
		copy.bot = b
	end
	local ok, encoded = pcall(tern.json.encode, copy)
	if ok and type(encoded) == "string" then
		return encoded
	end
	return tostring(os.time())
end

local function update_snapshot(cx: any, force: boolean?)
	local snap = build_snapshot(cx)
	local key = snapshot_key_of(snap)
	if force or key ~= snapshot_key then
		snapshot = snap
		snapshot_key = key
		pcall(function()
			tern.chrome.refresh()
		end)
	end
	return snap
end

local function build_prompt(item: any, chat: any): string
	local chat_id = tostring(chat.chatId or item.chatId or "")
	local chat_type = tostring(chat.chatType or item.chatType or "")
	local sender = tostring(item.senderId or "")
	local lines = {
		item.kind == "card_action"
			and "你正在通过 Tern 的飞书桥接收到一条来自飞书交互卡片回调的消息（用户在卡片上做了选择/提交）。"
			or item.kind == "github_notification"
				and "你正在通过 Tern 的飞书桥接收到一条 GitHub 活动通知（github-activity 插件自动推送，不是用户手打的）。请按通知要求直接解读，回复会发到飞书聊天。"
				or "你正在通过 Tern 的飞书桥接接收一条飞书消息。",
		"聊天：" .. chat_id .. "（" .. chat_type .. "）",
		"发送者：" .. sender,
		"消息内容：",
		clip(item.text or "", 6000),
		"",
		"请直接完成用户请求。你最终的助手回复会被 Tern 自动发送回这条飞书消息，作为对该消息的回复。",
		"如需向用户确认（是/否、选项、数字、简短输入），不用等用户打字：可在回复中附一张确认卡片（form + select_static/input/button，用户提交后表单值会回传）；用户提交后你的会话会收到一条以「[卡片交互]」开头的消息，按它继续即可，不要在终端用交互式提问等用户输入。",
		"回复默认以 Markdown 发送（飞书 post 富文本）。如用户想体验卡片/交互消息（推荐方式，卡片较大时必须用）：先用 write 工具把卡片 JSON 写入本地文件（如 /tmp/lark-card.json，单行/格式化 JSON 均可，文件内只有该 JSON），**回复的第一行**写 @@lark-card-file@@/tmp/lark-card.json@@/lark-card-file@@（放第一行，避免回复文本被截断），之后再写正文；小的卡片也可以直接在正文后另起一行写 @@lark-card@@<单行卡片 JSON>@@/lark-card@@（**不要**放进反引号代码块/围栏，标记外不要加反引号；回复文本可能丢失代码块内容或截断）。卡片 2.0：\"schema\":\"2.0\" + body.elements；header 支持 icon/text_tag_list；可用组件：column_set、chart（VChart chart_spec）、table（只能放根节点）、form（select_static/multi_select_static/date_picker/input + form_action_type=submit 按钮）、collapsible_panel（内不能放 form）、overflow、interactive_container、img（img_key）、img_combination、button（behaviors：callback/open_url，表单内按钮用 form_action_type）；不支持 note 标签，底部说明用 markdown；按钮主操作用 primary_filled），桥接会把 @@lark-card@@ 标记内容作为卡片消息发送，其余文本仍作为 Markdown 发送；卡片回调（表单/下拉/日期/勾选/按钮）会把值以「收到：<值>」回复到原消息。",
		"发送文件：在正文后另起一行写 @@lark-file@@<本地文件路径（如 /tmp/demo.txt）或已上传的 file_xxx>@@/lark-file@@（单行纯文本，**不要**放进反引号代码块），桥接会上传并作为文件消息发送，标记外文本仍以 Markdown 发送。不要在正文其他位置复述标记字符串本身。",
		"发送图片（飞书内直接显示，可一次多张）：在正文后每张图另起一行、该行只写 @@lark-image@@<本地图片路径（PNG/JPG）>@@/lark-image@@（整行只有标记，不要放进代码围栏或与文字同行）。桥接会先发正文，再把每张图作为图片消息发出；不要在正文其他位置复述标记字符串本身。",
		"不要在回复里调用 lark-cli，不要自行发送飞书消息，也不要评论或修改与请求无关的内容。",
	}
	return table.concat(lines, "\n")
end

-- Split an optional ```card fenced JSON block (Feishu interactive card)
-- from the reply text. Returns the remaining Markdown text and the card JSON.
local function extract_card_block(text: string): (string, string?)
	-- 首选无围栏标记：Tern 的 assistant 文本会把 fenced code 内容清空（见 README）；
	-- 正文里可能会提到标记名本身，所以扫描所有候选，取 body 为 {...} 结构的那个
	local search_from = 1
	local saw_marker = false
	while true do
		local m_start, m_end = string.find(text, "@@lark-card@@", search_from, true)
		if m_start == nil then
			break
		end
		saw_marker = true
		local c_start, c_end = string.find(text, "@@/lark-card@@", m_end + 1, true)
		if c_start == nil then
			break
		end
		local body = trim(string.sub(text, m_end + 1, c_start - 1))
		if #body > 1 and string.sub(body, 1, 1) == "{" and string.sub(body, #body) == "}" then
			local ok = pcall(tern.json.decode, body)
			if not ok then
				pcall(tern.log.warn, "lark-bridge: card marker body is not valid JSON (" .. tostring(#body) .. " bytes) but will be sent as-is")
			end
			local rest = trim(string.sub(text, 1, m_start - 1) .. "\n" .. string.sub(text, c_end + 1))
			return rest, body
		end
		search_from = m_end + 1
	end
	if saw_marker then
		local m_start, m_end = string.find(text, "@@lark-card@@", 1, true)
		local c_start = m_end ~= nil and string.find(text, "@@/lark-card@@", m_end + 1, true) or nil
		local head = m_end ~= nil and string.sub(text, m_end + 1, m_end + 24) or ""
		local tail = c_start ~= nil and string.sub(text, math.max(1, c_start - 24), c_start - 1) or ""
		local blen = (m_end ~= nil and c_start ~= nil) and #trim(string.sub(text, m_end + 1, c_start - 1)) or -1
		pcall(tern.log.warn, "lark-bridge: card marker unusable len=" .. tostring(#text) .. " body=" .. tostring(blen) .. " head=[" .. head .. "] tail=[" .. tail .. "]; leaving text as-is")
	end
	local start_pos, body_start = string.find(text, "```card[^\n]*\n")
	if start_pos == nil then
		return text, nil
	end
	local close_pos = string.find(text, "\n```", body_start, true)
	if close_pos == nil then
		return text, nil
	end
	local body = trim(string.sub(text, body_start, close_pos - 1))
	local ok, decoded = pcall(tern.json.decode, body)
	if not ok or type(decoded) ~= "table" then
		return text, nil
	end
	local rest = trim(string.sub(text, 1, start_pos - 1) .. "\n" .. string.sub(text, close_pos + 4))
	return rest, body
end

-- Card JSON stored in a local file: keeps the reply text short (Tern's
-- assistant text may drop or truncate long/inline blocks).
local function extract_card_file_block(text: string): (string, string?)
	local search_from = 1
	while true do
		local m_start, m_end = string.find(text, "@@lark-card-file@@", search_from, true)
		if m_start == nil then
			break
		end
		local c_start, c_end = string.find(text, "@@/lark-card-file@@", m_end + 1, true)
		if c_start == nil then
			break
		end
		local path = trim(string.sub(text, m_end + 1, c_start - 1))
		if path ~= "" and string.find(path, "\n", 1, true) == nil then
			local ok, content = pcall(tern.fs.read, path)
			if ok and type(content) == "string" then
				local body = trim(content)
				if #body > 1 and string.sub(body, 1, 1) == "{" and string.sub(body, #body) == "}" then
					local rest = trim(string.sub(text, 1, m_start - 1) .. "\n" .. string.sub(text, c_end + 1))
					return rest, body
				end
				pcall(tern.log.warn, "lark-bridge: card file " .. path .. " is not a {..} JSON (" .. tostring(#body) .. " bytes)")
			else
				pcall(tern.log.warn, "lark-bridge: cannot read card file " .. path)
			end
		end
		search_from = m_end + 1
	end
	return text, nil
end

local function extract_file_block(text: string): (string, string?)
	-- 首选无围栏标记：Tern 的 assistant 文本会把 fenced code 内容清空（见 README）；
	-- 正文里可能会提到标记名本身，所以扫描所有候选
	local search_from = 1
	while true do
		local m_start, m_end = string.find(text, "@@lark-file@@", search_from, true)
		if m_start == nil then
			break
		end
		local c_start, c_end = string.find(text, "@@/lark-file@@", m_end + 1, true)
		if c_start == nil then
			break
		end
		local body = trim(string.sub(text, m_end + 1, c_start - 1))
		if body ~= "" and string.find(body, "\n", 1, true) == nil and not string.find(body, "@@", 1, true) then
			local rest = trim(string.sub(text, 1, m_start - 1) .. "\n" .. string.sub(text, c_end + 1))
			return rest, body
		end
		search_from = m_end + 1
	end
	local start_pos, body_start = string.find(text, "```file[^\n]*\n")
	if start_pos == nil then
		return text, nil
	end
	local close_pos = string.find(text, "\n```", body_start, true)
	if close_pos == nil then
		return text, nil
	end
	local body = trim(string.sub(text, body_start, close_pos - 1))
	if body == "" or string.find(body, "\n", 1, true) ~= nil then
		return text, nil
	end
	local rest = trim(string.sub(text, 1, start_pos - 1) .. "\n" .. string.sub(text, close_pos + 4))
	return rest, body
end

-- Inline images: `@@lark-image@@<local path>@@/lark-image@@`, repeatable. Returns the text
-- with every valid marker line removed and the list of paths (sent as image messages).
-- Only a line holding nothing but the marker counts, so markers quoted inside prose
-- or inline code (e.g. when explaining the syntax) are never treated as images.
local function extract_image_blocks(text: string): (string, { string })
	local images: { string } = {}
	local kept: { string } = {}
	local start = 1
	while start <= #text + 1 do
		local nl = string.find(text, "\n", start, true)
		local line = string.sub(text, start, (nl or (#text + 1)) - 1)
		local t = trim(line)
		local body = nil
		if string.sub(t, 1, 14) == "@@lark-image@@" and string.sub(t, -15) == "@@/lark-image@@" and #t > 30 then
			local inner = trim(string.sub(t, 15, #t - 15))
			if inner ~= "" and not string.find(inner, "@@", 1, true) then
				body = inner
			end
		end
		if body ~= nil then
			table.insert(images, body)
		else
			table.insert(kept, line)
		end
		if nl == nil then
			break
		end
		start = nl + 1
	end
	return trim(table.concat(kept, "\n")), images
end

-- Tern's wait text is truncated (~1.4 KB) and fenced code blocks may be emptied.
-- The structured transcript returns `text = ""` for omp assistant rows, so the only
-- complete copy is the omp session jsonl on disk: read its tail and take the last
-- assistant message with text blocks. Falls back to the wait text on any failure.
local function strip_turn_footer(t: string): string
	local cut = t:find("\n·\n", 1, true)
	while cut ~= nil do
		local tail = string.sub(t, cut + 1)
		if string.find(tail, "tok this turn", 1, true) ~= nil then
			return string.sub(t, 1, cut - 1)
		end
		cut = t:find("\n·\n", cut + 1, true)
	end
	return t
end

local function parse_session_tail(tail: string): string
	local lines: { string } = {}
	for ln in string.gmatch(tail, "[^\n]+") do
		table.insert(lines, ln)
	end
	for i = #lines, 1, -1 do
		local ok, rec = pcall(tern.json.decode, lines[i])
		if ok and type(rec) == "table" then
			local msg = rec.message
			if type(msg) == "table" and tostring(msg.role or "") == "assistant" and type(msg.content) == "table" then
				local parts: { string } = {}
				for _, b in ipairs(msg.content) do
					if type(b) == "table" and tostring(b.type or "") == "text" then
						local s = tostring(b.text or "")
						if s ~= "" then
							table.insert(parts, s)
						end
					end
				end
				if #parts > 0 then
					return strip_turn_footer(table.concat(parts, "\n\n"))
				end
			end
		end
	end
	return ""
end

local function session_reply_text(cx: any, pane: number, wait_text: string, cb: (string) -> ())
	local path = ""
	for _, a in ipairs(list_agents(cx)) do
		if tonumber(a.pane) == pane then
			path = tostring(a.omp_session_file or "")
			break
		end
	end
	if path == "" then
		cb(wait_text)
		return
	end
	local function attempt(n: number)
		local ok = pcall(function()
			return tern.process.run({ "tail", "-c", "1048576", path }, { timeout_ms = 2000 }, function(res)
				local text = ""
				if type(res) == "table" and tostring(res.status) == "0" then
					text = parse_session_tail(tostring(res.stdout or ""))
				end
				if text == "" and n < 4 then
					tern.timer(150, function()
						attempt(n + 1)
					end)
					return
				end
				if #text < #wait_text then
					text = wait_text
				end
				tern.log.warn("lark-bridge: reply text wait_bytes=" .. tostring(#wait_text)
					.. " session_bytes=" .. tostring(#text) .. " attempts=" .. tostring(n))
				cb(text)
			end)
		end)
		if not ok then
			cb(wait_text)
		end
	end
	attempt(1)
end

-- "agent_wait 超时" is not a failure: the omp session is still working.
-- Keep waiting in rounds (and tell the user once) so a long task always gets a reply.
local function is_timeout_error(err: any): boolean
	local s = string.lower(tostring(err or ""))
	return string.find(s, "超时", 1, true) ~= nil
		or string.find(s, "timeout", 1, true) ~= nil
		or string.find(s, "timed out", 1, true) ~= nil
end

local function wait_agent_patient(cx: any, pane: number, on_timeout: any, on_done: any, on_err: any)
	local function step(round: number, cur_cx: any)
		local okWait, wait_or_err = pcall(function()
			return cur_cx.agents:wait(pane, { timeout = WAIT_TIMEOUT_MS })
		end)
		if not okWait then
			on_err(cur_cx, tostring(wait_or_err))
			return
		end
		wait_or_err:next(function(text, wait_err, cx3)
			local done_cx = cx3 or cur_cx
			if wait_err ~= nil then
				if is_timeout_error(wait_err) then
					if round == 1 and on_timeout ~= nil then
						pcall(on_timeout, done_cx, tostring(wait_err))
					end
					step(round + 1, done_cx)
					return
				end
				on_err(done_cx, tostring(wait_err))
				return
			end
			on_done(done_cx, tostring(text or ""))
		end)
	end
	step(1, cx)
end

local function send_reply_and_ack(cx: any, item: any, reply_text: string)
	local message_id = tostring(item.messageId or "")
	local raw = trim(reply_text)
	local body, card = extract_card_block(raw)
	if card == nil then
		local rest, card_from_file = extract_card_file_block(body)
		if card_from_file ~= nil then
			body = rest
			card = card_from_file
		end
	end
	local file = nil
	if card == nil then
		local rest, file_value = extract_file_block(body)
		if file_value ~= nil then
			body = rest
			file = file_value
		end
	end
	local images: { string } = {}
	if card == nil and file == nil then
		local rest, imgs = extract_image_blocks(body)
		if #imgs > 0 then
			body = rest
			images = imgs
		end
	end
	local steps: { any } = {}
	tern.log.warn("lark-bridge: reply built body_len=" .. tostring(#body) .. " raw_len=" .. tostring(#raw) .. " card=" .. tostring(card ~= nil) .. " file=" .. tostring(file ~= nil) .. " images=" .. tostring(#images))
	-- Every media reply goes out as ONE op: the host sends the text, uploads and
	-- sends the media inside a single window->host call. Chained ops (second
	-- `hosts:send` from the previous op's callback) were silently dropped.
	if file ~= nil then
		table.insert(steps, { file = file, text = body, combined = true, noTextFallback = true })
	elseif card ~= nil then
		table.insert(steps, { card = card, text = body, combined = true, noTextFallback = true })
	elseif #images > 0 then
		-- One combined op: the host half sends the text, uploads and sends every
		-- image, all inside a single window->host call. Sequential ops chained
		-- from a previous op's callback were dropped silently (image never sent).
		table.insert(steps, { images = images, text = body, combined = true, noTextFallback = true })
	else
		if body == "" then
			body = "（omp 会话已处理，但没有返回文本内容。）"
		end
		table.insert(steps, { text = clip(body, REPLY_MAX_CHARS) })
	end
	local last_error = ""
	local index = 0
	local function finish_all(final_cx: any)
		if last_error ~= "" then
			notify_once(final_cx, "reply:" .. message_id, "error", "飞书回复发送失败", clip(last_error, 160))
		else
			notify_once(final_cx, "replyok:" .. message_id, "success", "已把回复发回飞书", clip(body ~= "" and body or "卡片消息", 120))
		end
		send_host(final_cx, { op = "ack", messageId = message_id }, function(_ack, _acker, cx3)
			if processing_id == message_id then
				processing = false
				processing_id = nil
				processing_chat = nil
			end
			update_snapshot(cx3 or final_cx, true)
		end)
	end
	local function send_next(use_cx: any)
		index = index + 1
		local step = steps[index]
		if step == nil then
			finish_all(use_cx)
			return
		end
		local payload: any = { op = "reply", messageId = message_id, chatId = tostring(item.chatId or ""), text = tostring(step.text or ""), stepKey = message_id .. "#" .. tostring(index) }
		if step.card ~= nil then
			payload.card = step.card
		end
		if step.file ~= nil then
			payload.file = step.file
		end
		if step.image ~= nil then
			payload.image = step.image
		end
		if step.images ~= nil then
			payload.images = step.images
			-- Carry the list as a JSON string too: some bridges drop table-typed
			-- fields on the way to the host half, and then images_n was 0 there
			-- (text-only reply, no error). The host prefers this when present.
			local enc_ok, enc = pcall(tern.json.encode, step.images)
			if enc_ok and type(enc) == "string" then
				payload.imagesJson = enc
			end
		end
		if step.combined == true then
			payload.combined = true
		end
		if step.noTextFallback == true then
			payload.noTextFallback = true
		end
		send_host(use_cx, payload, function(answer, err, cx2)
			local next_cx = cx2 or use_cx
			if err ~= nil then
				last_error = tostring(err)
			elseif type(answer) == "table" and answer.ok == false then
				last_error = tostring(answer.error or "回复失败")
			end
			send_next(next_cx)
		end, 40000)
	end
	send_next(cx)
end

local function release_inflight(cx: any)
	send_host(cx, { op = "release", worker = "w" .. tostring(cx:window_key()) }, nil)
	if processing_id == nil then
		processing = false
	end
end

local function mark_missing(cx: any, bind: any)
	local pane = bind.targetPane
	local file = tostring(bind.ompSessionFile or "")
	local key = tostring(pane or "") .. "|" .. file
	if missing_marked_key == key then
		return
	end
	missing_marked_key = key
	send_host(cx, {
		op = "mark_missing",
		pane = pane,
		ompSessionFile = file,
	}, nil)
	notify_once(cx, "missing:" .. key, "warning", "飞书绑定的 omp 会话已关闭", "桥接已暂停；重新绑定当前会话后继续")
end

local function process_queue(cx: any, snap: any, agent: any, chat: any)
	if claiming or processing then
		return
	end
	if snap.bind == nil or snap.bind.enabled ~= true or snap.bind.missing == true then
		return
	end
	if agent == nil or chat == nil then
		return
	end
	if (tonumber(snap.pendingCount) or 0) == 0 then
		return
	end
	local now = now_ms()
	if now < backoff_until then
		return
	end
	local state = tostring(agent.state or "")
	if state == "working" or state == "waiting_input" then
		return
	end
	claiming = true
	local worker = "w" .. tostring(cx:window_key())
	local sent_ok = true
	send_host(cx, { op = "claim", worker = worker }, function(answer, err, cx2)
		claiming = false
		if err ~= nil or type(answer) ~= "table" or type(answer.item) ~= "table" then
			return
		end
		local item = answer.item
		local target_cx = cx2 or cx
		local ok, result = pcall(function()
			return target_cx.agents:try_ask(agent.pane, build_prompt(item, chat))
		end)
		if not ok then
			mark_missing(target_cx, snap.bind)
			send_host(target_cx, { op = "release", worker = worker }, nil)
			notify_once(target_cx, "ask:" .. tostring(item.messageId), "error", "向 omp 会话发送飞书消息失败", clip(result, 160))
			update_snapshot(target_cx, true)
			return
		end
		local status = type(result) == "table" and tostring(result.status or "") or ""
		if status == "accepted" or status == "queued" then
			processing = true
			processing_id = item.messageId
			update_snapshot(target_cx, true)
			wait_agent_patient(
				target_cx,
				agent.pane,
				function(cx_now)
					send_host(cx_now, {
						op = "notice",
						messageId = item.messageId,
						chatId = tostring(item.chatId or ""),
						text = "⏳ 还在处理中（已超过 5 分钟），还在继续等待，完成后会把结果发给你。",
					}, nil)
				end,
				function(done_cx, text)
					session_reply_text(done_cx, agent.pane, text, function(full)
						send_reply_and_ack(done_cx, item, full)
					end)
				end,
				function(done_cx, err)
					send_reply_and_ack(done_cx, item, "⚠️ omp 会话未能完成处理：" .. clip(err, 240))
				end
			)
		elseif status == "busy" then
			backoff_until = now_ms() + BUSY_BACKOFF_MS
			send_host(target_cx, { op = "release", worker = worker }, nil)
			update_snapshot(target_cx, true)
		elseif status == "exited" then
			mark_missing(target_cx, snap.bind)
			send_host(target_cx, { op = "release", worker = worker }, nil)
			update_snapshot(target_cx, true)
		else
			backoff_until = now_ms() + BUSY_BACKOFF_MS
			send_host(target_cx, { op = "release", worker = worker }, nil)
			update_snapshot(target_cx, true)
		end
	end)
	if not sent_ok then
		claiming = false
	end
end

local function map_session_now(done_cx: any, pane: number, chat_id: string)
	local agents = list_agents(done_cx)
	for _, a in ipairs(agents) do
		if tonumber(a.pane) == pane then
			local file = tostring(a.omp_session_file or "")
			send_host(done_cx, {
				op = "map_session",
				chatId = chat_id,
				pane = pane,
				ompSessionFile = file,
				cwd = tostring(a.cwd or ""),
				online = true,
				state = state_label(a.state),
			}, nil)
			break
		end
	end
end

local function wait_and_reply(cx: any, item: any, pane: number, chat_id: string)
	processing = true
	processing_id = item.messageId
	processing_chat = chat_id
	update_snapshot(cx, true)
	wait_agent_patient(
		cx,
		pane,
		function(cx_now)
			send_host(cx_now, {
				op = "notice",
				messageId = item.messageId,
				chatId = chat_id,
				text = "⏳ 还在处理中（已超过 5 分钟），还在继续等待，完成后会把结果发给你。",
			}, nil)
		end,
		function(done_cx, text)
			map_session_now(done_cx, pane, chat_id)
			session_reply_text(done_cx, pane, text, function(full)
				send_reply_and_ack(done_cx, item, full)
			end)
		end,
		function(done_cx, err)
			map_session_now(done_cx, pane, chat_id)
			send_reply_and_ack(done_cx, item, "⚠️ omp 会话未能完成处理：" .. clip(err, 240))
		end
	)
end

local function process_auto(cx: any, snap: any)
	if claiming or processing then
		return
	end
	if snap.paused == true then
		return
	end
	if (tonumber(snap.pendingCount) or 0) == 0 then
		return
	end
	local now = now_ms()
	if now < backoff_until then
		return
	end
	claiming = true
	local worker = "w" .. tostring(cx:window_key())
	send_host(cx, { op = "claim", worker = worker }, function(answer, err, cx2)
		claiming = false
		if err ~= nil or type(answer) ~= "table" or type(answer.item) ~= "table" then
			return
		end
		local item = answer.item
		local target_cx = cx2 or cx
		local chat_id = tostring(item.chatId or "")
		if chat_id == "" then
			send_host(target_cx, { op = "ack", messageId = item.messageId }, nil)
			return
		end
		local sessions = kv_get("sessions")
		local rec = nil
		if type(sessions) == "table" then
			rec = sessions[chat_id]
		end
		local agents = list_agents(target_cx)
		local agent = nil
		if type(rec) == "table" then
			agent = resolve_bound_agent(agents, {
				targetPane = rec.pane,
				ompSessionFile = rec.ompSessionFile,
			})
			if agent == nil then
				-- The mapped session is gone (pane closed / restarted): drop the
				-- mapping and create a fresh session for this chat below.
				send_host(target_cx, { op = "unmap_session", chatId = chat_id }, nil)
			end
		end
		local chat = { chatId = chat_id, chatType = tostring(item.chatType or "") }
		if agent ~= nil then
			local state = tostring(agent.state or "")
			if state == "working" or state == "waiting_input" then
				backoff_until = now_ms() + BUSY_BACKOFF_MS
				send_host(target_cx, { op = "release", worker = worker }, nil)
				return
			end
			local ok, result = pcall(function()
				return target_cx.agents:try_ask(agent.pane, build_prompt(item, chat))
			end)
			if not ok then
				send_host(target_cx, { op = "unmap_session", chatId = chat_id }, nil)
				send_host(target_cx, { op = "release", worker = worker }, nil)
				notify_once(target_cx, "ask:" .. tostring(item.messageId), "error", "向 omp 会话发送飞书消息失败", clip(result, 160))
				update_snapshot(target_cx, true)
				return
			end
			local status = type(result) == "table" and tostring(result.status or "") or ""
			if status == "accepted" or status == "queued" then
				wait_and_reply(target_cx, item, tonumber(agent.pane), chat_id)
			elseif status == "exited" then
				send_host(target_cx, { op = "unmap_session", chatId = chat_id }, nil)
				send_host(target_cx, { op = "release", worker = worker }, nil)
				update_snapshot(target_cx, true)
			else
				backoff_until = now_ms() + BUSY_BACKOFF_MS
				send_host(target_cx, { op = "release", worker = worker }, nil)
				update_snapshot(target_cx, true)
			end
			return
		end
		-- First message for this chat (or its session is gone): start a new omp
		-- session with the prompt already submitted. cx.agents:start submits the
		-- prompt itself, so no separate try_ask is needed.
		local cwd = trim(snap.defaultCwd or "")
		if cwd == "" then
			local home = ""
			pcall(function()
				home = tostring(tern.getenv("HOME") or "")
			end)
			cwd = home
		end
		if cwd == "" then
			cwd = "/"
		end
		local okStart, started = pcall(function()
			return target_cx.agents:start({
				prompt = build_prompt(item, chat),
				cwd = cwd,
				how = "tab",
			})
		end)
		local pane = nil
		if okStart then
			pane = tonumber(started)
			if pane == nil and type(started) == "table" then
				pane = tonumber(started.pane)
			end
		end
		if pane == nil then
			backoff_until = now_ms() + BUSY_BACKOFF_MS
			send_host(target_cx, { op = "release", worker = worker }, nil)
			local reason = "start() 未返回 pane"
			if not okStart then
				reason = tostring(started)
			end
			notify_once(target_cx, "start:" .. chat_id, "error", "无法为飞书聊天创建 omp 会话", clip(reason, 160))
			update_snapshot(target_cx, true)
			return
		end
		send_host(target_cx, {
			op = "map_session",
			chatId = chat_id,
			chatType = chat.chatType,
			pane = pane,
			cwd = cwd,
		}, nil)
		wait_and_reply(target_cx, item, pane, chat_id)
	end)
end

local function step(cx: any)
	local snap = update_snapshot(cx)
	if snap.mode ~= "bound" then
		last_bound_key = ""
		missing_ticks = 0
		missing_marked_key = ""
		process_auto(cx, snap)
		return
	end
	local bind = snap.bind
	local agent = snap.agent
	local agents = nil

	if bind ~= nil and bind.enabled == true and bind.missing ~= true then
		local key = tostring(bind.targetPane or "") .. "|" .. tostring(bind.ompSessionFile or "")
		if key ~= last_bound_key then
			last_bound_key = key
			missing_ticks = 0
			missing_marked_key = ""
		end
		agents = list_agents(cx)
		local resolved = resolve_bound_agent(agents, bind)
		if resolved == nil then
			missing_ticks = missing_ticks + 1
			if missing_ticks >= MISSING_TICKS then
				mark_missing(cx, bind)
				missing_ticks = 0
				update_snapshot(cx, true)
			end
			return
		end
		missing_ticks = 0
		missing_marked_key = ""
		if snap.agent == nil then
			snap = update_snapshot(cx, true)
		end
		process_queue(cx, snap, resolved, snap.chat)
	else
		last_bound_key = ""
		missing_ticks = 0
		missing_marked_key = ""
	end
end

local function bind_current(cx: any)
	local agents = list_agents(cx)
	local agent = resolve_current_agent(cx, agents)
	if agent == nil then
		toast(cx, "warning", "没有可绑定的 omp 会话", "先聚焦一个 omp 会话，再执行绑定")
		return
	end
	local pane = tonumber(agent.pane)
	if pane == nil then
		toast(cx, "warning", "无法识别当前 omp 会话")
		return
	end
	local label = agent_label(cx, agent)
	send_host(cx, {
		op = "bind_session",
		pane = pane,
		label = label,
		cwd = tostring(agent.cwd or ""),
		ompSessionFile = tostring(agent.omp_session_file or ""),
	}, function(answer, err, cx2)
		local use_cx = cx2 or cx
		if err ~= nil then
			toast(use_cx, "error", "绑定飞书桥接失败", clip(err, 160))
			return
		end
		if type(answer) == "table" and answer.ok == true then
			toast(use_cx, "success", "已绑定 omp 会话「" .. label .. "」到飞书桥接")
		else
			local msg = "绑定失败"
			if type(answer) == "table" then
				msg = tostring(answer.error or msg)
			end
			toast(use_cx, "error", "绑定飞书桥接失败", clip(msg, 160))
		end
		missing_marked_key = ""
		update_snapshot(use_cx, true)
	end)
end

local function bind_last_chat(cx: any)
	local last = kv_get("lastChat")
	if type(last) ~= "table" or tostring(last.chatId or "") == "" then
		toast(cx, "warning", "还没有收到飞书消息", "在飞书给机器人发一条消息后，再点击绑定最近聊天")
		return
	end
	local chat_id = tostring(last.chatId)
	send_host(cx, {
		op = "bind_chat",
		chatId = chat_id,
		chatType = tostring(last.chatType or ""),
	}, function(answer, err, cx2)
		local use_cx = cx2 or cx
		if err ~= nil then
			toast(use_cx, "error", "绑定飞书聊天失败", clip(err, 160))
			return
		end
		if type(answer) == "table" and answer.ok == true then
			toast(use_cx, "success", "已绑定飞书聊天", clip(chat_id, 80))
		else
			local msg = "绑定失败"
			if type(answer) == "table" then
				msg = tostring(answer.error or msg)
			end
			toast(use_cx, "error", "绑定飞书聊天失败", clip(msg, 160))
		end
		update_snapshot(use_cx, true)
	end)
end

local function configure_bot_flow(cx: any)
	cx:pick({
		placeholder = "选择飞书品牌",
		icon = "message",
		action = "下一步",
		items = {
			{ label = "飞书（feishu）", detail = "国内飞书 open.feishu.cn", value = "feishu", current = true },
			{ label = "Lark（lark）", detail = "海外 Lark open.larksuite.com", value = "lark" },
		},
	}):next(function(item, _err, cx2)
		if item == nil or cx2 == nil then
			return
		end
		local brand = tostring(item.value or "feishu")
		cx2:prompt({
			placeholder = "飞书 App ID（cli_ 开头）",
			icon = "key",
			action = "下一步",
		}):next(function(app_id, _err2, cx3)
			if cx3 == nil then
				return
			end
			app_id = trim(app_id)
			if app_id == "" then
				toast(cx3, "warning", "未填写 App ID，已取消配置")
				return
			end
			cx3:prompt({
				placeholder = "App Secret（仅通过 stdin 传给 lark-cli，不保存）",
				icon = "key",
				action = "配置机器人",
			}):next(function(secret, _err3, cx4)
				if cx4 == nil then
					return
				end
				if secret == nil or secret == "" then
					toast(cx4, "warning", "未填写 App Secret，已取消配置")
					return
				end
				send_host(
					cx4,
					{ op = "configure_bot", appId = app_id, appSecret = secret, brand = brand },
					function(answer, err, cx5)
						local use_cx = cx5 or cx4
						if err ~= nil then
							toast(use_cx, "error", "配置飞书机器人失败", clip(err, 160))
						elseif type(answer) == "table" and answer.ok == true then
							local bot = answer.bot
							if type(bot) == "table" and bot.configured == true and bot.available == true then
								toast(use_cx, "success", "飞书机器人已配置并就绪", clip(answer.appId or app_id, 80))
							elseif type(bot) == "table" and tostring(bot.error or "") ~= "" then
								toast(use_cx, "warning", "已保存机器人配置，但状态未就绪", clip(bot.error, 160))
							else
								toast(use_cx, "success", "已保存飞书机器人配置", clip(answer.appId or app_id, 80))
							end
							if type(answer) == "table" and answer.appChanged == true then
								toast(use_cx, "info", "已更换机器人，旧聊天绑定已清空")
							end
						else
							local msg = "配置失败"
							if type(answer) == "table" then
								msg = tostring(answer.error or msg)
							end
							toast(use_cx, "error", "配置飞书机器人失败", clip(msg, 160))
						end
						update_snapshot(use_cx, true)
					end,
					60000
				)
			end)
		end)
	end)
end

local function remove_bot_flow(cx: any)
	cx:pick({
		placeholder = "解除飞书机器人配置",
		icon = "warning",
		action = "确认",
		items = {
			{ label = "取消", detail = "保留当前 lark-cli 机器人配置", value = false, current = true },
			{ label = "确认移除", detail = "调用 lark-cli config remove，并清空聊天绑定", value = true },
		},
	}):next(function(item, _err, cx2)
		if item == nil or cx2 == nil or item.value ~= true then
			return
		end
		send_host(cx2, { op = "remove_bot" }, function(answer, err, cx3)
			local use_cx = cx3 or cx2
			if err ~= nil then
				toast(use_cx, "error", "解除机器人配置失败", clip(err, 160))
			elseif type(answer) == "table" and answer.ok == true then
				toast(use_cx, "success", "已移除 lark-cli 机器人配置")
			else
				local msg = "解除失败"
				if type(answer) == "table" then
					msg = tostring(answer.error or msg)
				end
				toast(use_cx, "error", "解除机器人配置失败", clip(msg, 160))
			end
			update_snapshot(use_cx, true)
		end, 40000)
	end)
end

local function refresh_bot_now(cx: any)
	send_host(cx, { op = "refresh_bot" }, function(_answer, err, cx2)
		local use_cx = cx2 or cx
		if err ~= nil then
			toast(use_cx, "error", "检测飞书机器人失败", clip(err, 160))
		else
			toast(use_cx, "info", "已重新检测飞书机器人状态")
		end
		update_snapshot(use_cx, true)
	end, 20000)
end

local function set_cwd_flow(cx: any)
	local current = trim(kv_get("defaultCwd") or "")
	if current == "" then
		pcall(function()
			current = tostring(tern.getenv("HOME") or "")
		end)
	end
	cx:prompt({
		placeholder = "自动会话的新 omp 工作目录",
		icon = "folder",
		action = "保存目录",
		value = current,
	}):next(function(cwd, _err, cx2)
		if cx2 == nil or cwd == nil then
			return
		end
		local value = trim(cwd)
		send_host(cx2, { op = "set_cwd", cwd = value }, function(answer, err, cx3)
			local use_cx = cx3 or cx2
			if err ~= nil then
				toast(use_cx, "error", "保存新会话目录失败", clip(err, 160))
			elseif type(answer) == "table" and answer.ok == true then
				if value == "" then
					toast(use_cx, "info", "已清空新会话目录", "将使用当前用户主目录")
				else
					toast(use_cx, "success", "已保存新会话目录", clip(value, 120))
				end
			end
			update_snapshot(use_cx, true)
		end)
	end)
end

local function clear_sessions_flow(cx: any)
	cx:pick({
		placeholder = "清空聊天会话映射",
		icon = "warning",
		action = "确认",
		items = {
			{ label = "取消", detail = "保留聊天与会话的对应关系", value = false, current = true },
			{ label = "确认清空", detail = "只删除映射；已打开的 omp 会话不受影响", value = true },
		},
	}):next(function(item, _err, cx2)
		if item == nil or cx2 == nil or item.value ~= true then
			return
		end
		send_host(cx2, { op = "clear_sessions" }, function(answer, err, cx3)
			local use_cx = cx3 or cx2
			if err ~= nil then
				toast(use_cx, "error", "清空会话映射失败", clip(err, 160))
			elseif type(answer) == "table" and answer.ok == true then
				toast(use_cx, "success", "已清空 " .. tostring(tonumber(answer.cleared) or 0) .. " 个聊天会话映射")
			end
			update_snapshot(use_cx, true)
		end)
	end)
end

local function focus_chat_session(cx: any, row: string)
	local chat_id = string.match(row, "^chat:(.+)$")
	if chat_id == nil then
		return
	end
	local snap = update_snapshot(cx, true)
	for _, s in ipairs(snap.sessions or {}) do
		if tostring(s.chatId) == chat_id and s.online == true and s.pane ~= nil then
			local ok = pcall(function()
				cx.layout:focus(s.pane)
			end)
			if ok then
				return
			end
			toast(cx, "warning", "无法聚焦该 omp 会话", "对应的会话可能已关闭")
			return
		end
	end
	toast(cx, "warning", "该聊天没有可聚焦的 omp 会话", "发送新消息后会重新创建")
end

local function reset_chat_session(cx: any, row: string)
	local chat_id = string.match(row, "^chat:(.+)$")
	if chat_id == nil then
		return
	end
	send_host(cx, { op = "unmap_session", chatId = chat_id }, function(_answer, err, cx2)
		local use_cx = cx2 or cx
		if err ~= nil then
			toast(use_cx, "error", "重置聊天会话失败", clip(err, 160))
		else
			toast(use_cx, "success", "已重置该聊天的会话映射", "下一条消息会创建新会话")
		end
		update_snapshot(use_cx, true)
	end)
end

local function handle_action(cx: any, act: string, row: string?)
	row = row or ""
	if act == "mode_auto" or act == "mode_bound" then
		local mode = "auto"
		if act == "mode_bound" then
			mode = "bound"
		end
		send_host(cx, { op = "set_mode", mode = mode }, function(answer, err, cx2)
			local use_cx = cx2 or cx
			if err ~= nil then
				toast(use_cx, "error", "切换飞书桥接模式失败", clip(err, 160))
			elseif type(answer) == "table" and answer.ok == true then
				if mode == "auto" then
					toast(use_cx, "success", "已切换到自动会话模式", "每个飞书聊天会自动创建/复用 omp 会话")
				else
					toast(use_cx, "info", "已切换到固定会话模式", "在卡片里绑定 omp 会话与飞书聊天")
				end
			end
			update_snapshot(use_cx, true)
		end)
		return
	end
	if act == "set_cwd" then
		set_cwd_flow(cx)
		return
	end
	if act == "clear_sessions" then
		clear_sessions_flow(cx)
		return
	end
	if act == "focus_session" then
		focus_chat_session(cx, row)
		return
	end
	if act == "reset_session" then
		reset_chat_session(cx, row)
		return
	end
	if act == "bind_current" then
		bind_current(cx)
		return
	end
	if act == "configure_bot" then
		configure_bot_flow(cx)
		return
	end
	if act == "remove_bot" then
		remove_bot_flow(cx)
		return
	end
	if act == "refresh_bot" then
		refresh_bot_now(cx)
		return
	end
	if act == "bind_last_chat" then
		bind_last_chat(cx)
		return
	end
	if act == "toggle_session" then
		send_host(cx, { op = "toggle_session" }, function(answer, err, cx2)
			local use_cx = cx2 or cx
			if err ~= nil then
				toast(use_cx, "error", "切换飞书桥接失败", clip(err, 160))
			elseif type(answer) == "table" and answer.ok == true then
				local enabled = answer.enabled == true
				if enabled then
					toast(use_cx, "success", "已开启飞书桥接")
				else
					toast(use_cx, "info", "已暂停飞书桥接")
				end
			end
			update_snapshot(use_cx, true)
		end)
		return
	end
	if act == "unbind_session" then
		send_host(cx, { op = "unbind_session" }, function(answer, err, cx2)
			local use_cx = cx2 or cx
			if err ~= nil then
				toast(use_cx, "error", "解除飞书桥接失败", clip(err, 160))
			elseif type(answer) == "table" and answer.had == true then
				toast(use_cx, "success", "已解除 omp 会话绑定")
			else
				toast(use_cx, "info", "尚未绑定 omp 会话")
			end
			update_snapshot(use_cx, true)
		end)
		return
	end
	if act == "unbind_chat" then
		send_host(cx, { op = "unbind_chat" }, function(answer, err, cx2)
			local use_cx = cx2 or cx
			if err ~= nil then
				toast(use_cx, "error", "解除飞书聊天失败", clip(err, 160))
			elseif type(answer) == "table" and answer.had == true then
				toast(use_cx, "success", "已解除飞书聊天绑定")
			else
				toast(use_cx, "info", "尚未绑定飞书聊天")
			end
			update_snapshot(use_cx, true)
		end)
		return
	end
	if act == "restart" then
		send_host(cx, { op = "restart" }, function(_answer, err, cx2)
			local use_cx = cx2 or cx
			if err ~= nil then
				toast(use_cx, "error", "重启监听失败", clip(err, 160))
			else
				toast(use_cx, "info", "正在重启飞书事件监听")
			end
			update_snapshot(use_cx, true)
		end)
		return
	end
	if act == "clear_queue" then
		send_host(cx, { op = "clear_queue" }, function(answer, err, cx2)
			local use_cx = cx2 or cx
			if err ~= nil then
				toast(use_cx, "error", "清空队列失败", clip(err, 160))
			elseif type(answer) == "table" then
				toast(use_cx, "info", "已清空 " .. tostring(tonumber(answer.cleared) or 0) .. " 条待处理消息")
			end
			update_snapshot(use_cx, true)
		end)
		return
	end
	if act == "clear_error" then
		send_host(cx, { op = "clear_error" }, function(_answer, err, cx2)
			local use_cx = cx2 or cx
			if err ~= nil then
				toast(use_cx, "error", "清除错误失败", clip(err, 160))
			end
			update_snapshot(use_cx, true)
		end)
		return
	end
	if act == "refresh" then
		refresh_bot_now(cx)
		return
	end
end

local function tick(cx: any)
	local ok, err = pcall(step, cx)
	if not ok then
		tern.log.warn("lark-bridge: tick: " .. tostring(err))
	end
	tern.timer(TICK_MS, tick)
end

tern.chrome.widget("bridge", {
	name = "飞书会话桥接",
	description = "飞书（Lark）机器人消息桥接到 omp：自动模式下每个聊天对应一个 omp 会话，也可切换固定会话；查看监听状态、队列与最近消息",
	icon = "message",
	styles = { "text" },
	render = function(_pane)
		return widget.build(snapshot)
	end,
})

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "bridge" then
		return nil
	end
	local act = tostring(ev.act or "")
	if act == "" then
		act = tostring(ev.row or "")
	end
	handle_action(cx, act, tostring(ev.row or ""))
	return true
end)

tern.command({
	id = "status",
	title = "飞书桥接状态…",
	description = "查看飞书会话桥接的绑定、监听和队列状态",
	group = "飞书桥接",
	icon = "message",
	run = function(cx)
		local snap = update_snapshot(cx, true)
		local parts = {}
		if snap.mode == "bound" then
			table.insert(parts, "模式：固定会话")
			if snap.bind == nil then
				table.insert(parts, "会话：未绑定")
			else
				local label = tostring(snap.bind.label or ("pane " .. tostring(snap.bind.targetPane or "?")))
				table.insert(parts, "会话：" .. label)
			end
			if snap.chat ~= nil then
				table.insert(parts, "聊天：" .. clip(snap.chat.chatId or "", 20))
			else
				table.insert(parts, "聊天：未绑定")
			end
		else
			table.insert(parts, "模式：自动会话")
			if snap.paused == true then
				table.insert(parts, "已暂停")
			end
			table.insert(parts, "聊天会话 " .. tostring(tonumber(snap.sessionCount) or 0) .. " 个")
		end
		if type(snap.status) == "table" and snap.status.online == true then
			table.insert(parts, "监听在线")
		else
			table.insert(parts, "监听离线")
		end
		table.insert(parts, "排队 " .. tostring(snap.pendingCount or 0))
		toast(cx, "info", "飞书桥接", table.concat(parts, " · "))
	end,
})

tern.command({
	id = "configure_bot",
	title = "配置飞书机器人…",
	description = "填写飞书 App ID / App Secret，配置 lark-cli 机器人并重启事件监听",
	group = "飞书桥接",
	icon = "message",
	run = function(cx)
		configure_bot_flow(cx)
	end,
})

tern.command({
	id = "toggle_mode",
	title = "切换飞书桥接模式（自动会话 / 固定会话）",
	description = "自动会话：每个飞书聊天自动创建/复用 omp 会话；固定会话：只处理绑定的聊天与会话",
	group = "飞书桥接",
	icon = "repeat",
	run = function(cx)
		local mode = "auto"
		if kv_get("mode") == "bound" then
			mode = "bound"
		end
		if mode == "bound" then
			handle_action(cx, "mode_auto")
		else
			handle_action(cx, "mode_bound")
		end
	end,
})

tern.command({
	id = "set_cwd",
	title = "设置自动会话的新 omp 工作目录…",
	description = "飞书聊天首次创建 omp 会话时使用的工作目录",
	group = "飞书桥接",
	icon = "folder",
	run = function(cx)
		set_cwd_flow(cx)
	end,
})

tern.command({
	id = "clear_sessions",
	title = "清空自动会话的聊天会话映射…",
	description = "删除聊天与 omp 会话的对应关系；下一条消息重新创建会话",
	group = "飞书桥接",
	icon = "trash",
	run = function(cx)
		clear_sessions_flow(cx)
	end,
})

tern.command({
	id = "bind_current",
	title = "绑定当前 omp 会话到飞书桥接",
	description = "固定会话模式：把当前聚焦的 omp 会话绑定为飞书消息的处理会话",
	group = "飞书桥接",
	icon = "message",
	run = bind_current,
})

tern.command({
	id = "restart",
	title = "重启飞书事件监听",
	description = "重启 lark-cli event consume 子进程",
	group = "飞书桥接",
	icon = "repeat",
	run = function(cx)
		handle_action(cx, "restart")
	end,
})

tern.command({
	id = "toggle",
	title = "暂停或开启飞书桥接",
	description = "切换飞书桥接的启用状态",
	group = "飞书桥接",
	icon = "repeat",
	run = function(cx)
		handle_action(cx, "toggle_session")
	end,
})

tern.on("focus", function(_ev, cx)
	pcall(update_snapshot, cx)
end)
tern.on("pane_created", function(_ev, cx)
	pcall(update_snapshot, cx)
end)
tern.on("pane_closed", function(_ev, cx)
	pcall(update_snapshot, cx)
end)
tern.on("tab_closed", function(_ev, cx)
	pcall(update_snapshot, cx)
end)
tern.on("agent_state", function(_ev, cx)
	pcall(update_snapshot, cx)
end)
tern.on("agent_finished", function(_ev, cx)
	pcall(update_snapshot, cx)
end)

tern.timer(0, tick)
