--!nonstrict
-- Pure view builder for the OMP session subscription manager: a compact bar
-- label plus a hover card listing every omp session and its bindings.

local M = {}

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
	return s
end

local function agent_title(agent: any): string
	local title = tostring(agent.title or "")
	if title ~= "" then
		return clip(title, 36)
	end
	local base = basename(agent.cwd)
	if base ~= "" then
		return clip(base, 36)
	end
	return "pane " .. tostring(agent.pane or "?")
end

local function add_binding_rows(rows: { any }, agent: any)
	for _, b in ipairs(agent.bindings or {}) do
		if b.kind == "github" then
			local enabled = b.enabled == true
			local missing = b.missing == true
			local text = "已暂停"
			local tone = "muted"
			local actions: { any } = {}
			if missing then
				text = "绑定会话已关闭 · 已暂停"
				tone = "warn"
				actions = {
					{ id = "gh_bind", label = "重新绑定" },
					{ id = "gh_unbind", label = "解绑" },
				}
			elseif enabled then
				text = "已启用 · 新通知自动触发本会话"
				tone = "ok"
				actions = {
					{ id = "gh_toggle", label = "暂停" },
					{ id = "gh_unbind", label = "解绑" },
				}
			else
				actions = {
					{ id = "gh_toggle", label = "开启" },
					{ id = "gh_unbind", label = "解绑" },
				}
			end
			table.insert(rows, {
				id = "gh:" .. tostring(agent.pane),
				label = "GitHub 自动解读",
				text = text,
				tone = tone,
				actions = actions,
			})
		elseif b.kind == "ssh" then
			local server = tostring(b.server or "SSH")
			table.insert(rows, {
				id = "ssh:" .. tostring(agent.pane),
				label = "SSH 终端配对",
				text = clip(server .. " · 终端 pane " .. tostring(b.terminal or "?"), 90),
				tone = "accent",
				actions = {
					{ id = "ssh_focus", label = "聚焦终端" },
					{ id = "ssh_unpair", label = "解除配对" },
				},
			})
		elseif b.kind == "lark" then
			local text = "已暂停"
			local tone = "muted"
			local actions: { any } = {}
			if b.missing == true then
				text = "绑定会话已关闭 · 已暂停"
				tone = "warn"
				actions = {
					{ id = "lark_bind", label = "重新绑定" },
					{ id = "lark_unbind", label = "解绑" },
				}
			elseif b.enabled == true then
				local parts = { "已启用" }
				if b.online == true then
					table.insert(parts, "监听在线")
				else
					table.insert(parts, "监听离线")
				end
				if b.chatBound == true then
					table.insert(parts, "飞书聊天已绑定")
				else
					table.insert(parts, "待绑定飞书聊天")
				end
				local pending = tonumber(b.pending) or 0
				if pending > 0 then
					table.insert(parts, "排队 " .. tostring(pending))
				end
				text = table.concat(parts, " · ")
				tone = "ok"
				if b.chatBound ~= true or b.online ~= true then
					tone = "warn"
				end
				actions = {
					{ id = "lark_toggle", label = "暂停" },
					{ id = "lark_unbind", label = "解绑" },
				}
			else
				text = "已暂停"
				tone = "muted"
				actions = {
					{ id = "lark_toggle", label = "开启" },
					{ id = "lark_bind", label = "重新绑定" },
					{ id = "lark_unbind", label = "解绑" },
				}
			end
			table.insert(rows, {
				id = "lark:" .. tostring(agent.pane),
				label = "飞书桥接",
				text = text,
				tone = tone,
				actions = actions,
			})
		elseif b.kind == "wechat" then
			local online = b.online == true
			local wx_text = "离线"
			local wx_tone = "warn"
			if online then
				wx_text = "在线 · 双向桥接"
				wx_tone = "ok"
			end
			table.insert(rows, {
				id = "wx:" .. tostring(agent.pane),
				label = "微信 ClawBot",
				text = wx_text,
				tone = wx_tone,
			})
		end
	end
end

function M.build(snap: any): any
	if type(snap) ~= "table" then
		return { text = "绑定 —", tone = "muted", value = 0, card = {} }
	end
	local agents: { any } = {}
	if type(snap.agents) == "table" then
		agents = snap.agents
	end
	local stale: { any } = {}
	if type(snap.stale) == "table" then
		stale = snap.stale
	end
	local active = tonumber(snap.active_count) or 0
	local bound_sessions = tonumber(snap.bound_sessions) or 0
	local total_sessions = #agents

	local rows: { any } = {}
	table.insert(rows, {
		heading = true,
		text = string.format("会话订阅 · %d/%d 个会话已绑定", bound_sessions, total_sessions),
	})
	table.insert(rows, {
		id = "open",
		label = "配置页面",
		text = "打开所有 omp 绑定能力的配置页（GitHub / SSH / 飞书 / 微信）",
		tone = "accent",
		actions = { { id = "open", label = "打开配置" } },
	})

	if total_sessions == 0 then
		table.insert(rows, { label = "omp 会话", text = "当前没有打开的 omp 会话", tone = "muted" })
	end

	for _, agent in ipairs(agents) do
		local pane = tonumber(agent.pane)
		if pane ~= nil then
			local focused = agent.focused == true
			local title = agent_title(agent)
			local parts = { "pane " .. tostring(pane), state_label(agent.state) }
			if focused then
				table.insert(parts, "当前")
			end
			local actions: { any } = { { id = "focus", label = "聚焦" } }
			local has_github = false
			for _, b in ipairs(agent.bindings or {}) do
				if b.kind == "github" then
					has_github = true
					break
				end
			end
			if not has_github then
				table.insert(actions, { id = "gh_bind", label = "绑定 GitHub" })
			end
			local agent_tone = "muted"
			if focused then
				agent_tone = "accent"
			end
			table.insert(rows, {
				id = "agent:" .. tostring(pane),
				label = title,
				text = table.concat(parts, " · "),
				tone = agent_tone,
				actions = actions,
			})
			local bindings = agent.bindings or {}
			if #bindings == 0 then
				table.insert(rows, {
					label = "订阅",
					text = "未绑定任何订阅",
					tone = "muted",
				})
			else
				add_binding_rows(rows, agent)
			end
		end
	end

	if #stale > 0 then
		table.insert(rows, { heading = true, text = "失效 / 未匹配的绑定" })
		for _, item in ipairs(stale) do
			if item.kind == "github" then
				local label = tostring(item.label or ("pane " .. tostring(item.pane or "?")))
				table.insert(rows, {
					id = "stale_gh",
					label = "GitHub 自动解读",
					text = "目标会话不在线 · " .. clip(label, 70),
					tone = "warn",
					actions = { { id = "gh_unbind", label = "解绑" } },
				})
			elseif item.kind == "ssh" then
				table.insert(rows, {
					id = "stale_ssh:" .. tostring(item.ompPane or "?"),
					label = "SSH 终端配对",
					text = "目标 omp pane 不在线 · 终端 " .. tostring(item.terminal or "?"),
					tone = "warn",
					actions = { { id = "ssh_unpair", label = "解除配对" } },
				})
			elseif item.kind == "lark" then
				local label = tostring(item.label or ("pane " .. tostring(item.pane or "?")))
				table.insert(rows, {
					id = "stale_lark",
					label = "飞书桥接",
					text = "目标会话不在线 · " .. clip(label, 70),
					tone = "warn",
					actions = { { id = "lark_unbind", label = "解绑" } },
				})
			elseif item.kind == "wechat" then
				table.insert(rows, {
					label = "微信 ClawBot",
					text = "当前没有匹配的 omp 会话",
					tone = "warn",
				})
			end
		end
	end

	table.insert(rows, {
		id = "refresh",
		label = "刷新",
		text = os.date("%H:%M:%S") .. " · 每 1.5 秒自动刷新",
		actions = { { id = "refresh", label = "刷新" } },
	})

	local bar_text = "绑定 " .. tostring(active)
	local tone = "muted"
	if active > 0 then
		tone = "accent"
	end
	return {
		text = bar_text,
		tone = tone,
		value = active,
		command = "plugin.omp-bindings.open",
		card = rows,
	}
end

return M
