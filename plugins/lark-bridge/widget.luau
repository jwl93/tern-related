--!nonstrict
-- Pure view builder for the Feishu/Lark <-> omp bridge widget.

local M = {}

local MAX_SESSION_ROWS = 5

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

local function fmt_time(ms: any): string
	local n = tonumber(ms)
	if n == nil or n <= 0 then
		return "—"
	end
	return os.date("%m-%d %H:%M", math.floor(n / 1000))
end

local function fmt_ago(ms: any, now: any): string
	local n = tonumber(ms)
	if n == nil or n <= 0 then
		return "—"
	end
	local diff = tonumber(now) - n
	if diff == nil or diff < 0 then
		return fmt_time(n)
	end
	local sec = math.floor(diff / 1000)
	if sec < 60 then
		return tostring(sec) .. " 秒前"
	end
	local min = math.floor(sec / 60)
	if min < 60 then
		return tostring(min) .. " 分钟前"
	end
	local hr = math.floor(min / 60)
	if hr < 24 then
		return tostring(hr) .. " 小时前"
	end
	return fmt_time(n)
end

local function fmt_uptime(ms: any, now: any): string
	local n = tonumber(ms)
	if n == nil or n <= 0 then
		return ""
	end
	local diff = tonumber(now) - n
	if diff == nil or diff < 0 then
		return ""
	end
	local sec = math.floor(diff / 1000)
	if sec < 60 then
		return tostring(sec) .. " 秒"
	end
	local min = math.floor(sec / 60)
	if min < 60 then
		return tostring(min) .. " 分钟"
	end
	local hr = math.floor(min / 60)
	return tostring(hr) .. " 小时 " .. tostring(min % 60) .. " 分"
end

local function short_chat(chat: any): string
	local id = tostring(chat or "")
	if id == "" then
		return ""
	end
	if #id <= 16 then
		return id
	end
	return string.sub(id, 1, 10) .. "…" .. string.sub(id, #id - 3)
end

local function target_label(bind: any): string
	if type(bind) ~= "table" then
		return ""
	end
	local label = tostring(bind.label or "")
	if label ~= "" then
		return label
	end
	local cwd = tostring(bind.cwd or "")
	if cwd ~= "" then
		return cwd
	end
	if bind.targetPane ~= nil then
		return "pane " .. tostring(bind.targetPane)
	end
	return ""
end

local function status_text(st: any): (string, string)
	if type(st) ~= "table" then
		return "未检测到监听状态", "warn"
	end
	if st.online == true then
		return "监听在线", "ok"
	end
	if st.running == true and st.ready == true then
		return "监听状态过期（守护未运行）", "warn"
	end
	if st.starting == true then
		return "监听启动中…", "accent"
	end
	local err = tostring(st.lastError or "")
	if err ~= "" then
		return "监听离线：" .. clip(err, 100), "err"
	end
	return "监听离线", "warn"
end

local function bot_rows(rows: { any }, bot: any)
	table.insert(rows, { heading = true, text = "飞书机器人" })
	if type(bot) ~= "table" then
		table.insert(rows, {
			id = "bot",
			label = "机器人",
			text = "正在检测 lark-cli 配置…",
			tone = "muted",
			actions = { { id = "configure_bot", label = "配置机器人" } },
		})
	elseif bot.configured == true and bot.available == true then
		local parts = { "已配置" }
		if tostring(bot.appId or "") ~= "" then
			table.insert(parts, short_chat(bot.appId))
		end
		if tostring(bot.brand or "") ~= "" then
			table.insert(parts, tostring(bot.brand))
		end
		table.insert(parts, "bot 就绪")
		table.insert(rows, {
			id = "bot",
			label = "机器人",
			text = table.concat(parts, " · "),
			tone = "ok",
			actions = {
				{ id = "configure_bot", label = "更换机器人" },
				{ id = "remove_bot", label = "解除配置" },
			},
		})
	elseif bot.configured == true then
		local parts = { "已保存配置" }
		if tostring(bot.appId or "") ~= "" then
			table.insert(parts, short_chat(bot.appId))
		end
		if tostring(bot.brand or "") ~= "" then
			table.insert(parts, tostring(bot.brand))
		end
		local detail = tostring(bot.error or "")
		if detail == "" then
			detail = tostring(bot.message or "")
		end
		if detail ~= "" then
			table.insert(parts, clip(detail, 60))
		else
			table.insert(parts, "身份未就绪")
		end
		table.insert(rows, {
			id = "bot",
			label = "机器人",
			text = table.concat(parts, " · "),
			tone = "warn",
			actions = {
				{ id = "configure_bot", label = "更换机器人" },
				{ id = "remove_bot", label = "解除配置" },
			},
		})
	else
		local detail = tostring(bot.error or "")
		local text = "未配置 · 点击「配置机器人」填写 App ID / App Secret"
		if detail ~= "" then
			text = "未配置 · " .. clip(detail, 70)
		end
		table.insert(rows, {
			id = "bot",
			label = "机器人",
			text = text,
			tone = "warn",
			actions = { { id = "configure_bot", label = "配置机器人" } },
		})
	end
end

local function bound_rows(rows: { any }, snap: any)
	local bind = snap.bind
	local chat = snap.chat
	local last_chat = snap.lastChat
	local now = tonumber(snap.now) or (os.time() * 1000)

	table.insert(rows, { heading = true, text = "绑定关系" })
	if type(bind) == "table" then
		local label = target_label(bind)
		local parts = { clip(label, 44) }
		if bind.targetPane ~= nil then
			table.insert(parts, "pane " .. tostring(bind.targetPane))
		end
		if bind.missing == true then
			table.insert(parts, "会话已关闭")
		elseif bind.enabled == true then
			table.insert(parts, "已启用")
		else
			table.insert(parts, "已暂停")
		end
		if snap.agent ~= nil and snap.agent.pane ~= nil then
			table.insert(parts, "在线")
		elseif bind.missing ~= true then
			table.insert(parts, "离线")
		end
		local actions: { any } = {}
		if bind.missing == true then
			actions = {
				{ id = "unbind_session", label = "解绑" },
				{ id = "bind_current", label = "绑定当前会话" },
			}
		else
			local toggle_label = "暂停"
			if bind.enabled ~= true then
				toggle_label = "开启"
			end
			actions = {
				{ id = "toggle_session", label = toggle_label },
				{ id = "unbind_session", label = "解绑" },
			}
		end
		local tone = "accent"
		if bind.missing == true then
			tone = "warn"
		elseif bind.enabled ~= true then
			tone = "muted"
		end
		table.insert(rows, {
			id = "session",
			label = "omp 会话",
			text = table.concat(parts, " · "),
			tone = tone,
			actions = actions,
		})
	else
		table.insert(rows, {
			id = "session",
			label = "omp 会话",
			text = "未绑定",
			tone = "muted",
			actions = { { id = "bind_current", label = "绑定当前会话" } },
		})
	end

	if type(chat) == "table" and tostring(chat.chatId or "") ~= "" then
		local cparts = { short_chat(chat.chatId) }
		local ctype = tostring(chat.chatType or "")
		if ctype ~= "" then
			table.insert(cparts, ctype)
		end
		local actions: { any } = { { id = "unbind_chat", label = "解绑聊天" } }
		if type(last_chat) == "table" and tostring(last_chat.chatId or "") ~= ""
			and tostring(last_chat.chatId) ~= tostring(chat.chatId) then
			table.insert(actions, 1, { id = "bind_last_chat", label = "改绑最近聊天" })
		end
		table.insert(rows, {
			id = "chat",
			label = "飞书聊天",
			text = table.concat(cparts, " · "),
			tone = "ok",
			actions = actions,
		})
	else
		local text = "等待飞书消息（给机器人发一条消息）"
		local tone = "muted"
		local actions: { any } = {}
		if type(last_chat) == "table" and tostring(last_chat.chatId or "") ~= "" then
			text = "未绑定 · 最近 " .. short_chat(last_chat.chatId) .. " · 「" .. clip(last_chat.text or "", 40) .. "」 · " .. fmt_ago(last_chat.at, now)
			tone = "accent"
			actions = { { id = "bind_last_chat", label = "绑定最近聊天" } }
		end
		table.insert(rows, {
			id = "chat",
			label = "飞书聊天",
			text = text,
			tone = tone,
			actions = actions,
		})
	end
end

local function auto_rows(rows: { any }, snap: any)
	local paused = snap.paused == true
	local sessions = snap.sessions
	if type(sessions) ~= "table" then
		sessions = {}
	end
	local session_count = tonumber(snap.sessionCount) or #sessions
	local now = tonumber(snap.now) or (os.time() * 1000)

	table.insert(rows, { heading = true, text = "自动会话" })
	local auto_text = "运行中 · 任意飞书聊天自动创建/复用 omp 会话"
	local auto_tone = "ok"
	local toggle_label = "暂停"
	if paused then
		auto_text = "已暂停 · 不处理新消息"
		auto_tone = "muted"
		toggle_label = "开启"
	end
	table.insert(rows, {
		id = "auto",
		label = "自动桥接",
		text = auto_text,
		tone = auto_tone,
		actions = { { id = "toggle_session", label = toggle_label } },
	})

	local cwd = tostring(snap.defaultCwd or "")
	if cwd == "" then
		cwd = "未设置（使用主目录）"
	end
	table.insert(rows, {
		id = "cwd",
		label = "新会话目录",
		text = clip(cwd, 64),
		tone = "muted",
		actions = { { id = "set_cwd", label = "修改" } },
	})

	table.insert(rows, {
		id = "sessions",
		label = "聊天会话",
		text = tostring(session_count) .. " 个",
		tone = "muted",
	})
	if #sessions == 0 then
		table.insert(rows, {
			id = "sessions_empty",
			label = "尚无会话",
			text = "在飞书给机器人发消息，会自动为这个聊天创建 omp 会话",
			tone = "muted",
		})
	else
		local shown = 0
		for _, s in ipairs(sessions) do
			if shown >= MAX_SESSION_ROWS then
				break
			end
			shown = shown + 1
			local parts = { short_chat(s.chatId) }
			if tostring(s.chatType or "") ~= "" then
				table.insert(parts, tostring(s.chatType))
			end
			local online = s.online == true
			if online then
				if s.pane ~= nil then
					table.insert(parts, "pane " .. tostring(s.pane))
				end
				table.insert(parts, tostring(s.state or "未知"))
			else
				table.insert(parts, "会话已关闭")
			end
			if tonumber(s.lastUsedAt) ~= nil then
				table.insert(parts, fmt_ago(s.lastUsedAt, now))
			end
			local actions: { any } = {}
			if online and s.pane ~= nil then
				table.insert(actions, { id = "focus_session", label = "聚焦" })
			end
			table.insert(actions, { id = "reset_session", label = "重置" })
			local tone = "muted"
			if online then
				tone = "ok"
			end
			table.insert(rows, {
				id = "chat:" .. tostring(s.chatId),
				label = "omp 会话",
				text = table.concat(parts, " · "),
				tone = tone,
				actions = actions,
			})
		end
		if session_count > MAX_SESSION_ROWS then
			table.insert(rows, {
				id = "sessions_more",
				label = "其余会话",
				text = "还有 " .. tostring(session_count - MAX_SESSION_ROWS) .. " 个，按最近使用排序",
				tone = "muted",
			})
		end
		table.insert(rows, {
			id = "sessions_clear",
			label = "重置映射",
			text = "清空全部聊天会话映射",
			tone = "muted",
			actions = { { id = "clear_sessions", label = "清空" } },
		})
	end
end

local function build_rows(snap: any): { any }
	local rows: { any } = {}
	local bot = snap.bot
	local bind = snap.bind
	local status = snap.status
	local stats = snap.stats
	local last_chat = snap.lastChat
	local now = tonumber(snap.now) or (os.time() * 1000)
	local mode = "auto"
	if snap.mode == "bound" then
		mode = "bound"
	end

	bot_rows(rows, bot)

	local auto_selected = mode == "auto"
	table.insert(rows, {
		id = "mode",
		tabs = true,
		actions = {
			{ id = "mode_auto", label = "自动会话", selected = auto_selected },
			{ id = "mode_bound", label = "固定会话", selected = not auto_selected },
		},
	})

	if mode == "bound" then
		bound_rows(rows, snap)
	else
		auto_rows(rows, snap)
	end

	table.insert(rows, { heading = true, text = "桥接状态" })

	local st_text, st_tone = status_text(status)
	if type(status) == "table" and status.pid ~= nil then
		local up = fmt_uptime(status.startedAt, now)
		st_text = st_text .. " · PID " .. tostring(status.pid)
		if up ~= "" then
			st_text = st_text .. " · 已运行 " .. up
		end
	end
	table.insert(rows, {
		id = "bridge",
		label = "监听",
		text = st_text,
		tone = st_tone,
		actions = { { id = "restart", label = "重启监听" } },
	})

	if mode == "bound" then
		local agent_parts = { "—" }
		local agent_tone = "muted"
		if type(bind) == "table" then
			if snap.agent ~= nil and snap.agent.pane ~= nil then
				agent_parts = { tostring(snap.agent.state or "未知") }
				if snap.processing == true then
					table.insert(agent_parts, "处理中…")
					agent_tone = "accent"
				else
					agent_tone = "ok"
				end
			elseif bind.missing == true then
				agent_parts = { "会话已关闭" }
				agent_tone = "warn"
			else
				agent_parts = { "等待会话" }
				agent_tone = "muted"
			end
		end
		table.insert(rows, {
			id = "agent",
			label = "omp 状态",
			text = table.concat(agent_parts, " · "),
			tone = agent_tone,
		})
	else
		local proc_text = "空闲"
		local proc_tone = "muted"
		if snap.processing == true then
			local chat_id = tostring(snap.processingChat or "")
			proc_text = "处理中…"
			if chat_id ~= "" then
				proc_text = "处理中 · " .. short_chat(chat_id)
			end
			proc_tone = "accent"
		end
		table.insert(rows, {
			id = "agent",
			label = "omp 状态",
			text = proc_text,
			tone = proc_tone,
		})
	end

	local stats_text = "尚未收到消息"
	if type(stats) == "table" then
		local parts = {
			"收到 " .. tostring(tonumber(stats.inboundCount) or 0),
			"转发 " .. tostring(tonumber(stats.replyCount) or 0),
			"忽略 " .. tostring(tonumber(stats.ignoredCount) or 0),
		}
		local pending = tonumber(snap.pendingCount) or 0
		if pending > 0 then
			table.insert(parts, "排队 " .. tostring(pending))
		end
		if (tonumber(stats.droppedCount) or 0) > 0 then
			table.insert(parts, "丢弃 " .. tostring(stats.droppedCount))
		end
		stats_text = table.concat(parts, " · ")
	end
	table.insert(rows, {
		id = "stats",
		label = "消息",
		text = stats_text,
		tone = "muted",
	})

	if type(last_chat) == "table" and tostring(last_chat.text or "") ~= "" then
		local from = short_chat(last_chat.senderId)
		local prefix = fmt_time(last_chat.at)
		if from ~= "" then
			prefix = prefix .. " · " .. from
		end
		local text = prefix .. " · 「" .. clip(last_chat.text, 80) .. "」"
		if tostring(last_chat.chatId or "") ~= "" then
			text = short_chat(last_chat.chatId) .. " · " .. text
		end
		table.insert(rows, {
			id = "last_in",
			label = "最近入站",
			text = text,
			tone = "muted",
		})
	end

	local pending = tonumber(snap.pendingCount) or 0
	if pending > 0 and type(snap.pendingPreview) == "table" and #snap.pendingPreview > 0 then
		table.insert(rows, { heading = true, text = "待处理消息（" .. tostring(pending) .. "）" })
		local shown = 0
		for i, item in ipairs(snap.pendingPreview) do
			if shown >= 2 then
				break
			end
			shown = shown + 1
			table.insert(rows, {
				id = "pending:" .. tostring(i),
				label = "消息",
				text = fmt_time(item.receivedAt) .. " · 「" .. clip(item.text or "", 60) .. "」",
				tone = "accent",
			})
		end
		table.insert(rows, {
			id = "queue",
			label = "队列",
			text = "清空待处理消息",
			tone = "muted",
			actions = { { id = "clear_queue", label = "清空队列" } },
		})
	end

	local last_error = ""
	if type(status) == "table" then
		last_error = tostring(status.lastError or "")
	end
	if type(stats) == "table" and tostring(stats.lastError or "") ~= "" then
		last_error = tostring(stats.lastError)
	end
	if last_error ~= "" then
		table.insert(rows, {
			id = "error",
			label = "最近错误",
			text = clip(last_error, 120),
			tone = "err",
			actions = { { id = "clear_error", label = "清除" } },
		})
	end

	table.insert(rows, {
		id = "refresh",
		label = "刷新",
		text = "每 1 秒自动刷新",
		tone = "muted",
		actions = { { id = "refresh", label = "刷新" } },
	})
	return rows
end

function M.build(snap: any): any
	if type(snap) ~= "table" then
		return { text = "飞书 —", tone = "muted", value = 0, card = {} }
	end
	local bot = snap.bot
	local bind = snap.bind
	local chat = snap.chat
	local status = snap.status
	local stats = snap.stats
	local pending = tonumber(snap.pendingCount) or 0
	local mode = "auto"
	if snap.mode == "bound" then
		mode = "bound"
	end

	local online = type(status) == "table" and status.online == true
	local text = "飞书"
	local tone = "muted"
	local value = 0
	if type(bot) == "table" and bot.configured ~= true then
		text = "飞书 · 未配置机器人"
		tone = "warn"
		value = 0.1
	elseif type(bot) == "table" and bot.configured == true and bot.available ~= true then
		text = "飞书 · 机器人异常"
		tone = "warn"
		value = 0.15
	elseif mode == "auto" then
		local paused = snap.paused == true
		local session_count = tonumber(snap.sessionCount) or 0
		if paused then
			text = "飞书 · 已暂停"
			tone = "muted"
			value = 0.2
		elseif not online then
			text = "飞书 · 监听离线"
			tone = "warn"
			value = 0.3
		elseif snap.processing == true then
			text = "飞书 · 处理中"
			tone = "accent"
			value = 1
		elseif pending > 0 then
			text = "飞书 · 排队 " .. tostring(pending)
			tone = "accent"
			value = 0.9
		elseif session_count > 0 then
			text = "飞书 · 自动 · " .. tostring(session_count) .. " 会话"
			tone = "ok"
			value = 1
		else
			text = "飞书 · 自动 · 在线"
			tone = "ok"
			value = 1
		end
	else
		local has_session = type(bind) == "table"
		local enabled = has_session and bind.enabled == true and bind.missing ~= true
		local has_chat = type(chat) == "table" and tostring(chat.chatId or "") ~= ""
		local agent_ok = has_session and snap.agent ~= nil and snap.agent.pane ~= nil
		if not has_session and not has_chat then
			text = "飞书未绑定"
			tone = "muted"
		elseif not has_session then
			text = "飞书 · 待绑定会话"
			tone = "warn"
			value = 0.25
		elseif bind.missing == true then
			text = "飞书 ↔ omp · 会话离线"
			tone = "warn"
			value = 0.25
		elseif not enabled then
			text = "飞书 ↔ omp · 已暂停"
			tone = "muted"
			value = 0.2
		elseif not has_chat then
			text = "飞书 ↔ omp · 待绑定聊天"
			tone = "warn"
			value = 0.35
		elseif not online then
			text = "飞书 ↔ omp · 监听离线"
			tone = "warn"
			value = 0.3
		elseif snap.processing == true then
			text = "飞书 ↔ omp · 处理中"
			tone = "accent"
			value = 1
		elseif pending > 0 then
			text = "飞书 ↔ omp · 排队 " .. tostring(pending)
			tone = "accent"
			value = 0.9
		elseif not agent_ok then
			text = "飞书 ↔ omp · 等待会话"
			tone = "warn"
			value = 0.3
		else
			text = "飞书 ↔ omp · 在线"
			tone = "ok"
			value = 1
			if type(stats) == "table" and (tonumber(stats.replyCount) or 0) > 0 then
				local last_reply = stats.lastReply
				if type(last_reply) == "table" and last_reply.ok == true and tonumber(last_reply.at) ~= nil then
					text = text .. " · " .. fmt_ago(last_reply.at, snap.now)
				end
			end
		end
	end

	return { text = text, tone = tone, value = value, card = build_rows(snap) }
end

return M
