--!nonstrict
-- Host half: the binding configuration block opened by the widget/command.
-- It reads the window half's published omp session snapshot plus sibling
-- plugin data, renders every binding capability (GitHub auto-interpret, SSH
-- terminal pairing, Lark/Feishu bridge, WeChat ClawBot), and writes the sibling
-- plugin kv.json files only when the user clicks an action.

local data = require("./data")
local ui = tern.ui

local REFRESH_MS = 1000
local BLOCK_TITLE = "OMP 会话绑定配置"
local blocks: { [number]: any } = {}

-- 按字节上限截断并回退到 UTF-8 字符边界（Tern 1.0.8 起卡片文本要求合法 UTF-8）。
local function clip(text: any, max: number): string
	local s = tostring(text or "")
	if #s <= max then
		return s
	end
	local cut = max - 3
	while cut > 0 do
		local b = string.byte(s, cut + 1)
		if b == nil or b < 0x80 or b >= 0xC0 then
			break
		end
		cut -= 1
	end
	if cut <= 0 then
		return "…"
	end
	return string.sub(s, 1, cut) .. "…"
end

local function toast(cx: any, level: string, text: string, sub: string?)
	pcall(function()
		cx:toast(level, text, sub)
	end)
end

local function short_id(value: any): string
	local s = tostring(value or "")
	if #s <= 18 then
		return s
	end
	return string.sub(s, 1, 12) .. "…" .. string.sub(s, #s - 3)
end

local function lark_bot_text(lark: any): string
	if type(lark) ~= "table" then
		return ""
	end
	local bot = lark.bot
	if type(bot) ~= "table" then
		return "机器人未检测"
	end
	if bot.configured == true then
		if bot.available == true then
			local app = short_id(bot.appId or "")
			if app ~= "" then
				return "机器人 " .. app .. " 就绪"
			end
			return "机器人就绪"
		end
		local err = tostring(bot.error or "")
		if err ~= "" then
			return "机器人异常：" .. clip(err, 36)
		end
		return "机器人未就绪"
	end
	return "机器人未配置"
end

local function lark_bridge_text(lark: any): string
	if type(lark) ~= "table" or type(lark.status) ~= "table" then
		return "未检测到 lark-bridge 状态"
	end
	local st = lark.status
	if st.online == true then
		return "监听在线"
	end
	if st.starting == true then
		return "监听连接中"
	end
	local err = tostring(st.lastError or "")
	if err ~= "" then
		return "监听离线：" .. clip(err, 40)
	end
	if st.running == true then
		return "监听启动中"
	end
	return "监听离线"
end

local function lark_status_text(lark: any): string
	local bot_text = lark_bot_text(lark)
	local bridge_text = lark_bridge_text(lark)
	if bot_text ~= "" then
		return bot_text .. " · " .. bridge_text
	end
	return bridge_text
end

local function lark_mode_of(lark: any): string
	if type(lark) == "table" and lark.mode == "bound" then
		return "bound"
	end
	return "auto"
end

local function lark_auto_text(lark: any): string
	if type(lark) ~= "table" then
		return "自动会话 · 未检测到 lark-bridge"
	end
	local parts: { string } = { "自动会话" }
	if lark.paused == true then
		table.insert(parts, "已暂停")
	else
		table.insert(parts, "运行中")
	end
	local n = tonumber(lark.sessionCount) or 0
	table.insert(parts, tostring(n) .. " 个聊天会话")
	table.insert(parts, lark_status_text(lark))
	local pending = tonumber(lark.pendingCount) or 0
	if pending > 0 then
		table.insert(parts, "排队 " .. tostring(pending))
	end
	return table.concat(parts, " · ")
end

local function state_label(value: any): string
	local s = tostring(value or "")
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

local function span_tone(value: any): string
	local s = tostring(value or "")
	if s == "ok" or s == "success" then
		return "success"
	end
	if s == "warn" or s == "warning" then
		return "warning"
	end
	if s == "error" then
		return "error"
	end
	if s == "accent" or s == "info" then
		return "accent"
	end
	return "muted"
end

local function button(text: string, act: string, props: any?): any
	local p: any = {
		size = "sm",
		actions = { click = act },
	}
	if type(props) == "table" then
		for k, v in pairs(props) do
			p[k] = v
		end
	end
	return ui.button(text, p)
end

local function lark_chat_button(lark: any): any
	if type(lark) ~= "table" or type(lark.lastChat) ~= "table" then
		return nil
	end
	local last_id = tostring(lark.lastChat.chatId or "")
	if last_id == "" then
		return nil
	end
	local chat = lark.chat
	if type(chat) == "table" and tostring(chat.chatId or "") == last_id then
		return nil
	end
	local label = "绑定飞书聊天"
	if type(chat) == "table" then
		label = "改绑最近聊天"
	end
	return button(label, "lark_bind_chat", { variant = "quiet", icon = "message" })
end

local function capability_row(key: string, label: string, text: string, tone: string, buttons: any): any
	local children: { any } = {
		ui.text({
			ui.span(label, "strong"),
			ui.span("  ·  " .. tostring(text or ""), span_tone(tone)),
		}),
		ui.node("row", { grow = 1 }),
	}
	for _, b in ipairs(buttons or {}) do
		table.insert(children, b)
	end
	return ui.node("row", { key = key, gap = "sm", align = "center", wrap = true }, children)
end

local function live_panes(): ({ any }, any)
	local panes: { any } = {}
	local ok, listed = pcall(tern.pane.list)
	if ok and type(listed) == "table" then
		panes = listed
	end
	local live: any = {}
	for _, pane in ipairs(panes) do
		if type(pane) == "table" then
			local id = tonumber(pane.pane)
			if id ~= nil then
				live[id] = pane
			end
		end
	end
	return panes, live
end

local function load_view_data(): any
	local raw_snap: any = nil
	local ok, value = pcall(tern.kv.get, "snapshot")
	if ok and type(value) == "table" then
		raw_snap = value
	end
	if raw_snap == nil then
		raw_snap = {}
	end
	local raw_agents = raw_snap.rawAgents
	if type(raw_agents) ~= "table" then
		raw_agents = {}
		if type(raw_snap.agents) == "table" then
			for _, agent in ipairs(raw_snap.agents) do
				if type(agent) == "table" then
					table.insert(raw_agents, {
						pane = agent.pane,
						title = agent.title,
						cwd = agent.cwd,
						state = agent.state,
						tab = agent.tab,
						omp_session_file = agent.omp_session_file,
					})
				end
			end
		end
	end
	local focused = raw_snap.focused
	local snap = data.compute_snapshot(raw_agents, focused)
	local panes, live = live_panes()
	local remote_kv = data.read_sibling_kv("remote-servers")
	local terminals = data.available_terminals(remote_kv, panes, snap.agents)
	return {
		snap = snap,
		terminals = terminals,
		live = live,
		panes = panes,
		remote_kv = remote_kv,
	}
end

local function find_agent(snap: any, pane: any): any
	local target = tonumber(pane)
	if target == nil or type(snap) ~= "table" then
		return nil
	end
	for _, agent in ipairs(snap.agents or {}) do
		if tonumber(agent.pane) == target then
			return agent
		end
	end
	return nil
end

local function ssh_picker(omp_pane: number, loaded: any): any
	local children: { any } = {
		ui.text({
			ui.span("选择要配对的 SSH 终端", "strong"),
			ui.span(" · 配对后 omp 会话可直接读取并操作该终端", "muted"),
		}),
	}
	local terminals = loaded.terminals or {}
	if #terminals == 0 then
		table.insert(children, ui.text({
			ui.span("当前没有可用的 SSH 终端。先在远程服务器中连接一台服务器，再回来配对。", "muted"),
		}))
		table.insert(children, ui.node("row", { key = "empty-actions", gap = "sm", align = "center", wrap = true }, {
			button("打开远程服务器", "open_remote", { variant = "primary", icon = "server" }),
			button("取消", "ssh_menu:" .. tostring(omp_pane), { variant = "quiet", icon = "x" }),
		}))
		return ui.node("col", { key = "ssh-picker", gap = "xs", role = "omp-bindings-ssh-picker" }, children)
	end

	for _, terminal in ipairs(terminals) do
		local detail_parts = { "pane " .. tostring(terminal.pane) }
		if tostring(terminal.server or "") ~= "" then
			table.insert(detail_parts, 1, tostring(terminal.server))
		end
		if tostring(terminal.detail or "") ~= "" then
			table.insert(detail_parts, clip(terminal.detail, 40))
		end
		if terminal.boundOmp ~= nil then
			if tonumber(terminal.boundOmp) == omp_pane then
				table.insert(detail_parts, "当前已配对")
			else
				table.insert(detail_parts, "已配对「" .. tostring(terminal.boundLabel or ("pane " .. tostring(terminal.boundOmp))) .. "」")
			end
		end
		local row_children: { any } = {
			ui.text({
				ui.span(tostring(terminal.label or "SSH 终端"), "strong"),
				ui.span("  " .. table.concat(detail_parts, " · "), "muted"),
			}),
			ui.node("row", { grow = 1 }),
		}
		if tonumber(terminal.boundOmp) == omp_pane then
			table.insert(row_children, ui.badge("当前", "success"))
		else
			table.insert(row_children, button("配对", "ssh_pair:" .. tostring(omp_pane) .. ":" .. tostring(terminal.pane), {
				variant = "primary",
				icon = "check",
			}))
		end
		table.insert(children, ui.node("row", {
			key = "t:" .. tostring(terminal.pane),
			gap = "sm",
			align = "center",
			wrap = true,
		}, row_children))
	end
	table.insert(children, ui.node("row", { key = "picker-actions", gap = "sm", align = "center", wrap = true }, {
		button("取消", "ssh_menu:" .. tostring(omp_pane), { variant = "quiet", icon = "x" }),
	}))
	return ui.node("col", { key = "ssh-picker", gap = "xs", role = "omp-bindings-ssh-picker" }, children)
end

local function session_card(agent: any, loaded: any, state: any): any
	local snap = loaded.snap
	local pane = tonumber(agent.pane)
	local title = data.agent_title(agent)
	local meta_parts = { "pane " .. tostring(pane) }
	local st = state_label(agent.state)
	if st ~= "" then
		table.insert(meta_parts, st)
	end
	if agent.focused == true then
		table.insert(meta_parts, "当前")
	end

	local body: { any } = {}
	local cwd = tostring(agent.cwd or "")
	if cwd ~= "" then
		table.insert(body, ui.text({
			ui.span("目录  ", "muted"),
			ui.span(clip(cwd, 100), "muted"),
		}))
	end
	table.insert(body, ui.node("row", { key = "top-actions", gap = "xs", align = "center", wrap = true }, {
		button("聚焦会话", "focus:" .. tostring(pane), { variant = "quiet", icon = "terminal" }),
	}))

	local gh_binding = nil
	local ssh_binding = nil
	local lark_binding = nil
	local wx_binding = nil
	for _, b in ipairs(agent.bindings or {}) do
		if b.kind == "github" then
			gh_binding = b
		elseif b.kind == "ssh" then
			ssh_binding = b
		elseif b.kind == "lark" then
			lark_binding = b
		elseif b.kind == "wechat" then
			wx_binding = b
		end
	end

	-- GitHub auto-interpret
	local gh_text = "未绑定"
	local gh_tone = "muted"
	local gh_buttons: { any } = {}
	if gh_binding ~= nil then
		if gh_binding.missing == true then
			gh_text = "绑定会话已关闭 · 自动解读已暂停"
			gh_tone = "warning"
			gh_buttons = {
				button("重新绑定", "gh_bind:" .. tostring(pane), { variant = "primary", icon = "pull" }),
				button("解绑", "gh_unbind", { variant = "danger", icon = "x" }),
			}
		elseif gh_binding.enabled == true then
			gh_text = "已启用 · 新通知自动发送到本会话"
			gh_tone = "success"
			gh_buttons = {
				button("暂停", "gh_toggle", { variant = "quiet", icon = "repeat" }),
				button("解绑", "gh_unbind", { variant = "danger", icon = "x" }),
			}
		else
			gh_text = "已暂停 · 新通知不会触发本会话"
			gh_tone = "warning"
			gh_buttons = {
				button("开启", "gh_toggle", { variant = "primary", icon = "check" }),
				button("重新绑定", "gh_bind:" .. tostring(pane), { variant = "quiet", icon = "pull" }),
				button("解绑", "gh_unbind", { variant = "danger", icon = "x" }),
			}
		end
	else
		local bind = snap.gh_bind
		if type(bind) == "table" and bind.targetPane ~= nil then
			local other = tostring(bind.label or ("pane " .. tostring(bind.targetPane)))
			gh_text = "未绑定本会话 · 当前绑定「" .. clip(other, 40) .. "」"
			gh_buttons = {
				button("改绑到本会话", "gh_bind:" .. tostring(pane), { variant = "primary", icon = "pull" }),
			}
		else
			gh_text = "未绑定"
			gh_buttons = {
				button("绑定 GitHub", "gh_bind:" .. tostring(pane), { variant = "primary", icon = "pull" }),
			}
		end
	end
	table.insert(body, capability_row("gh", "GitHub 自动解读", gh_text, gh_tone, gh_buttons))

	-- SSH terminal pairing
	local ssh_text = "未配对"
	local ssh_tone = "muted"
	local ssh_buttons: { any } = {}
	if ssh_binding ~= nil then
		local term = tonumber(ssh_binding.terminal)
		local alive = term ~= nil and loaded.live[term] ~= nil
		ssh_text = tostring(ssh_binding.server or "SSH") .. " · 终端 pane " .. tostring(term or "?")
		if alive then
			ssh_tone = "success"
			ssh_buttons = {
				button("聚焦终端", "focus:" .. tostring(term), { variant = "quiet", icon = "terminal" }),
				button("更换终端", "ssh_menu:" .. tostring(pane), { variant = "quiet", icon = "repeat" }),
				button("解除配对", "ssh_unpair:" .. tostring(pane), { variant = "danger", icon = "x" }),
			}
		else
			ssh_text = ssh_text .. " · 终端已关闭"
			ssh_tone = "warning"
			ssh_buttons = {
				button("更换终端", "ssh_menu:" .. tostring(pane), { variant = "primary", icon = "repeat" }),
				button("解除配对", "ssh_unpair:" .. tostring(pane), { variant = "danger", icon = "x" }),
			}
		end
	else
		ssh_buttons = {
			button("绑定 SSH 终端", "ssh_menu:" .. tostring(pane), { variant = "primary", icon = "server" }),
		}
	end
	table.insert(body, capability_row("ssh", "SSH 终端配对", ssh_text, ssh_tone, ssh_buttons))
	if state.pairing == pane then
		table.insert(body, ssh_picker(pane, loaded))
	end

	-- Feishu / Lark bridge (owned by lark-bridge)
	local lark = snap.lark or {}
	local lark_text = "未绑定"
	local lark_tone = "muted"
	local lark_buttons: { any } = {}
	local lark_chat_btn = lark_chat_button(lark)
	local lark_mode = lark_mode_of(lark)
	if lark_mode == "auto" then
		if lark_binding ~= nil and lark_binding.auto == true then
			local cid = tostring(lark_binding.chatId or "")
			lark_text = "自动会话 · 聊天 " .. short_id(cid) .. " · " .. lark_status_text(lark)
			lark_tone = "warning"
			if lark.paused ~= true and type(lark.status) == "table" and lark.status.online == true then
				lark_tone = "success"
			end
			lark_buttons = {
				button("解除关联", "lark_unmap:" .. cid, { variant = "quiet", icon = "x" }),
			}
		else
			lark_text = ""
			lark_tone = "muted"
		end
	end
	if lark_mode == "bound" and lark_binding ~= nil then
		if lark_binding.missing == true then
			lark_text = "绑定会话已关闭 · 桥接已暂停"
			lark_tone = "warning"
			lark_buttons = {
				button("重新绑定", "lark_bind:" .. tostring(pane), { variant = "primary", icon = "pull" }),
				button("解绑", "lark_unbind", { variant = "danger", icon = "x" }),
			}
		else
			local parts: { string } = {}
			if lark_binding.enabled == true then
				table.insert(parts, "已启用")
			else
				table.insert(parts, "已暂停")
			end
			table.insert(parts, lark_status_text(lark))
			if lark_binding.chatBound == true then
				local chat_id = ""
				if type(lark.chat) == "table" then
					chat_id = tostring(lark.chat.chatId or "")
				end
				if chat_id ~= "" then
					table.insert(parts, "聊天 " .. short_id(chat_id))
				else
					table.insert(parts, "飞书聊天已绑定")
				end
			else
				table.insert(parts, "待绑定飞书聊天")
			end
			local pending = tonumber(lark_binding.pending) or 0
			if pending > 0 then
				table.insert(parts, "排队 " .. tostring(pending))
			end
			lark_text = table.concat(parts, " · ")
			lark_tone = "warning"
			if lark_binding.enabled == true and lark_binding.chatBound == true
				and type(lark.status) == "table" and lark.status.online == true then
				lark_tone = "success"
			end
			if lark_binding.enabled == true then
				lark_buttons = {
					button("暂停", "lark_toggle", { variant = "quiet", icon = "repeat" }),
					button("解绑", "lark_unbind", { variant = "danger", icon = "x" }),
				}
			else
				lark_buttons = {
					button("开启", "lark_toggle", { variant = "primary", icon = "check" }),
					button("重新绑定", "lark_bind:" .. tostring(pane), { variant = "quiet", icon = "pull" }),
					button("解绑", "lark_unbind", { variant = "danger", icon = "x" }),
				}
			end
			if lark_chat_btn ~= nil then
				table.insert(lark_buttons, 1, lark_chat_btn)
			end
		end
	elseif lark_mode == "bound" then
		if type(lark.bind) == "table" and lark.bind.targetPane ~= nil then
			local other = tostring(lark.bind.label or ("pane " .. tostring(lark.bind.targetPane)))
			lark_text = "未绑定本会话 · 当前绑定「" .. clip(other, 40) .. "」（" .. lark_status_text(lark) .. "）"
			lark_buttons = {
				button("改绑到本会话", "lark_bind:" .. tostring(pane), { variant = "primary", icon = "pull" }),
				button("自动模式", "lark_mode_auto", { variant = "quiet", icon = "repeat" }),
			}
		else
			lark_text = "未绑定 · " .. lark_status_text(lark)
			if type(lark.lastChat) == "table" then
				lark_text = lark_text .. " · 最近聊天 " .. short_id(lark.lastChat.chatId)
			end
			lark_buttons = {
				button("绑定飞书", "lark_bind:" .. tostring(pane), { variant = "primary", icon = "message" }),
				button("自动模式", "lark_mode_auto", { variant = "quiet", icon = "repeat" }),
			}
		end
		if lark_chat_btn ~= nil then
			table.insert(lark_buttons, 1, lark_chat_btn)
		end
	end
	if lark_text ~= "" then
		table.insert(body, capability_row("lark", "飞书桥接", lark_text, lark_tone, lark_buttons))
	end

	-- WeChat ClawBot (read-only, managed by the external bridge)
	local wx_text = "未绑定"
	local wx_tone = "muted"
	if wx_binding ~= nil then
		if wx_binding.online == true then
			wx_text = "在线 · 双向桥接"
			wx_tone = "success"
		else
			wx_text = "离线 · 桥接未运行"
			wx_tone = "warning"
		end
		wx_text = wx_text .. " · 只读（外部桥接管理）"
	else
		local wx = snap.wx
		if type(wx) ~= "table" then
			wx_text = "未检测到桥接状态 · 只读（外部桥接管理）"
		elseif wx.pane ~= nil or (wx.sessionId ~= nil and tostring(wx.sessionId) ~= "") then
			wx_text = "已绑定其他会话 · 只读（外部桥接管理）"
		else
			wx_text = "未绑定 · 只读（外部桥接管理）"
		end
	end
	table.insert(body, capability_row("wechat", "微信 ClawBot", wx_text, wx_tone, {}))

	return ui.card({ ui.span(title, "strong") }, body, {
		key = "s" .. tostring(pane),
		icon = "link",
		meta = table.concat(meta_parts, " · "),
	})
end

local function overview_card(loaded: any): any
	local snap = loaded.snap
	local children: { any } = {}

	-- GitHub
	local gh = snap.gh_bind
	local gh_text = "未绑定 · 在下方任一 omp 会话卡片中点击「绑定 GitHub」"
	local gh_tone = "muted"
	local gh_buttons: { any } = {}
	if type(gh) == "table" then
		local label = tostring(gh.label or gh.cwd or ("pane " .. tostring(gh.targetPane or "?")))
		if gh.missing == true then
			gh_text = "绑定会话已关闭（" .. clip(label, 40) .. "）· 自动解读已暂停"
			gh_tone = "warning"
			gh_buttons = {
				button("解绑", "gh_unbind", { variant = "danger", icon = "x" }),
			}
		elseif gh.enabled == true then
			gh_text = "已启用 · " .. clip(label, 40) .. " · 新通知自动发送到该会话"
			gh_tone = "success"
			gh_buttons = {
				button("暂停", "gh_toggle", { variant = "quiet", icon = "repeat" }),
				button("解绑", "gh_unbind", { variant = "danger", icon = "x" }),
			}
		else
			gh_text = "已暂停 · " .. clip(label, 40) .. " · 新通知不会触发会话"
			gh_tone = "warning"
			gh_buttons = {
				button("开启", "gh_toggle", { variant = "primary", icon = "check" }),
				button("解绑", "gh_unbind", { variant = "danger", icon = "x" }),
			}
		end
		local pending = tonumber(snap.gh_pending) or 0
		if pending > 0 then
			gh_text = gh_text .. " · 待处理 " .. tostring(pending) .. " 条"
		end
		local last = snap.gh_last
		if type(last) == "table" and tonumber(last.at) ~= nil then
			local ref = tostring(last.repo or "")
			if last.number ~= nil then
				ref = ref .. " #" .. tostring(last.number)
			end
			gh_text = gh_text .. " · 上次解读 " .. os.date("%m-%d %H:%M", tonumber(last.at))
			if ref ~= "" then
				gh_text = gh_text .. " " .. clip(ref, 40)
			end
		end
	end
	table.insert(children, capability_row("gh", "GitHub 自动解读", gh_text, gh_tone, gh_buttons))

	-- SSH
	local ssh_paired = 0
	for _, agent in ipairs(snap.agents or {}) do
		for _, b in ipairs(agent.bindings or {}) do
			if b.kind == "ssh" then
				ssh_paired = ssh_paired + 1
			end
		end
	end
	local ssh_text = string.format("已配对 %d 个会话 · 可用 SSH 终端 %d 个", ssh_paired, #(loaded.terminals or {}))
	if #(loaded.terminals or {}) == 0 then
		ssh_text = ssh_text .. " · 先在远程服务器中打开 SSH 终端"
	end
	local ssh_tone = "muted"
	if ssh_paired > 0 or #(loaded.terminals or {}) > 0 then
		ssh_tone = "accent"
	end
	table.insert(children, capability_row("ssh", "SSH 终端配对", ssh_text, ssh_tone, {
		button("打开远程服务器", "open_remote", { variant = "quiet", icon = "server" }),
	}))

	-- Feishu / Lark bridge
	local lark = snap.lark or {}
	local lark_text = "未绑定 omp 会话 · " .. lark_status_text(lark)
	local lark_tone = "muted"
	local lark_buttons: { any } = {}
	if lark_mode_of(lark) == "auto" then
		lark_text = lark_auto_text(lark)
		lark_tone = "warning"
		if lark.paused ~= true and type(lark.status) == "table" and lark.status.online == true then
			lark_tone = "success"
		end
		if lark.paused == true then
			lark_buttons = {
				button("开启", "lark_toggle", { variant = "primary", icon = "check" }),
				button("固定模式", "lark_mode_bound", { variant = "quiet", icon = "link" }),
			}
		else
			lark_buttons = {
				button("暂停", "lark_toggle", { variant = "quiet", icon = "repeat" }),
				button("固定模式", "lark_mode_bound", { variant = "quiet", icon = "link" }),
			}
		end
	elseif type(lark.bind) == "table" then
		local label = tostring(lark.bind.label or lark.bind.cwd or ("pane " .. tostring(lark.bind.targetPane or "?")))
		local parts: { string } = {}
		if lark.bind.missing == true then
			table.insert(parts, "绑定会话已关闭")
			lark_tone = "warning"
		elseif lark.bind.enabled == true then
			table.insert(parts, "已启用")
		else
			table.insert(parts, "已暂停")
			lark_tone = "warning"
		end
		if type(lark.status) == "table" and lark.status.online == true then
			table.insert(parts, "监听在线")
		else
			table.insert(parts, lark_status_text(lark))
		end
		table.insert(parts, "会话「" .. clip(label, 40) .. "」")
		if type(lark.chat) == "table" then
			table.insert(parts, "聊天 " .. short_id(lark.chat.chatId))
		else
			table.insert(parts, "待绑定飞书聊天")
		end
		local pending = tonumber(lark.pendingCount) or 0
		if pending > 0 then
			table.insert(parts, "排队 " .. tostring(pending))
		end
		lark_text = table.concat(parts, " · ")
		if lark.bind.missing == true then
			lark_buttons = {
				button("解绑", "lark_unbind", { variant = "danger", icon = "x" }),
			}
		elseif lark.bind.enabled == true then
			lark_buttons = {
				button("暂停", "lark_toggle", { variant = "quiet", icon = "repeat" }),
				button("解绑", "lark_unbind", { variant = "danger", icon = "x" }),
			}
			lark_tone = "accent"
			if lark.bind.enabled == true and type(lark.status) == "table" and lark.status.online == true
				and type(lark.chat) == "table" then
				lark_tone = "success"
			end
		else
			lark_buttons = {
				button("开启", "lark_toggle", { variant = "primary", icon = "check" }),
				button("解绑", "lark_unbind", { variant = "danger", icon = "x" }),
			}
		end
		if type(lark.chat) == "table" then
			table.insert(lark_buttons, button("解绑聊天", "lark_unbind_chat", { variant = "quiet", icon = "x" }))
		end
	end
	if lark_mode_of(lark) ~= "auto" then
		local lark_chat_btn = lark_chat_button(lark)
		if lark_chat_btn ~= nil then
			table.insert(lark_buttons, lark_chat_btn)
		end
	end
	table.insert(children, capability_row("lark", "飞书桥接", lark_text, lark_tone, lark_buttons))

	-- WeChat
	local wx = snap.wx
	local wx_text = "未检测到桥接状态 · 只读（由 wechat-clawbot-bridge 管理）"
	local wx_tone = "muted"
	if type(wx) == "table" then
		local target = tostring(wx.title or "")
		if target == "" and wx.sessionId ~= nil then
			target = tostring(wx.sessionId)
		end
		if target == "" and wx.pane ~= nil then
			target = "pane " .. tostring(wx.pane)
		end
		if wx.online == true then
			wx_text = "在线 · 已绑定 " .. clip(target, 40) .. " · 只读（外部桥接管理）"
			wx_tone = "success"
		else
			wx_text = "离线 · 已绑定 " .. clip(target, 40) .. " · 只读（外部桥接管理）"
			wx_tone = "warning"
		end
	end
	table.insert(children, capability_row("wechat", "微信 ClawBot", wx_text, wx_tone, {}))

	return ui.card({ ui.span("绑定能力总览", "strong") }, children, {
		key = "overview",
		icon = "link",
		meta = "全局能力",
	})
end

local function main_view(state: any, _cx: any): any
	local loaded = load_view_data()
	local snap = loaded.snap
	local root: { any } = {}

	local stats_items: { any } = {
		{ label = "omp 会话", value = tostring(#(snap.agents or {})) },
		{ label = "已绑定会话", value = tostring(snap.bound_sessions or 0) },
		{ label = "活跃订阅", value = tostring(snap.active_count or 0) },
		{ label = "SSH 终端", value = tostring(#(loaded.terminals or {})), sub = "可用于配对" },
	}
	if (snap.bound_sessions or 0) > 0 then
		stats_items[2].tone = "success"
	end
	if (snap.active_count or 0) > 0 then
		stats_items[3].tone = "accent"
	end
	if #(snap.stale or {}) > 0 then
		table.insert(stats_items, {
			label = "失效绑定",
			value = tostring(#snap.stale),
			tone = "warning",
		})
	end
	local stats = ui.stats(stats_items)
	stats.p = stats.p or {}
	stats.p.key = "stats"

	local header = ui.node("row", {
		key = "header",
		gap = "sm",
		align = "center",
		wrap = true,
	}, {
		ui.node("icon", { name = "link", tone = "accent" }),
		ui.text({
			ui.span("OMP 会话绑定配置", "strong"),
			ui.span("  ·  统一管理 GitHub 自动解读、SSH 终端配对、飞书桥接与微信 ClawBot 绑定", "muted"),
		}),
		ui.node("row", { grow = 1 }),
		button("刷新", "refresh", { variant = "quiet", icon = "repeat" }),
		button("远程服务器", "open_remote", { variant = "quiet", icon = "server" }),
	})
	table.insert(root, header)
	table.insert(root, stats)

	if type(state.message) == "table" and tostring(state.message.text or "") ~= "" then
		table.insert(root, ui.node("row", {
			key = "message",
			gap = "sm",
			align = "center",
			wrap = true,
		}, {
			ui.text({ ui.span(tostring(state.message.text or ""), span_tone(state.message.tone)) }),
			ui.node("row", { grow = 1 }),
			button("关闭", "dismiss_message", { variant = "quiet", icon = "x" }),
		}))
	end

	table.insert(root, overview_card(loaded))

	local agents = snap.agents or {}
	if #agents == 0 then
		table.insert(root, ui.node("empty", {
			key = "no-sessions",
			icon = "link",
			title = "没有打开的 omp 会话",
			text = "打开一个 omp 会话后，这里会列出它的全部绑定能力。",
		}))
	else
		table.insert(root, ui.rule("omp 会话（" .. tostring(#agents) .. "）"))
		for _, agent in ipairs(agents) do
			table.insert(root, session_card(agent, loaded, state))
		end
	end

	local stale = snap.stale or {}
	if #stale > 0 then
		local stale_children: { any } = {}
		for i, item in ipairs(stale) do
			if item.kind == "github" then
				local label = tostring(item.label or ("pane " .. tostring(item.pane or "?")))
				table.insert(stale_children, capability_row("stg:" .. tostring(i), "GitHub 自动解读", "目标会话不在线 · " .. clip(label, 60), "warning", {
					button("解绑", "gh_unbind", { variant = "danger", icon = "x" }),
				}))
			elseif item.kind == "ssh" then
				table.insert(stale_children, capability_row("sts:" .. tostring(i), "SSH 终端配对", "目标 omp pane 不在线 · 终端 pane " .. tostring(item.terminal or "?"), "warning", {
					button("解除配对", "ssh_unpair:" .. tostring(item.ompPane or ""), { variant = "danger", icon = "x" }),
				}))
			elseif item.kind == "lark" then
				local label = tostring(item.label or ("pane " .. tostring(item.pane or "?")))
				table.insert(stale_children, capability_row("stl:" .. tostring(i), "飞书桥接", "目标会话不在线 · " .. clip(label, 60), "warning", {
					button("解绑", "lark_unbind", { variant = "danger", icon = "x" }),
				}))
			elseif item.kind == "wechat" then
				table.insert(stale_children, capability_row("stw:" .. tostring(i), "微信 ClawBot", "当前没有匹配的 omp 会话 · 只读", "warning", {}))
			end
		end
		table.insert(root, ui.card({ ui.span("失效 / 未匹配的绑定", "strong") }, stale_children, {
			key = "stale",
			icon = "link",
			meta = tostring(#stale) .. " 项",
			tone = "warning",
		}))
	end

	table.insert(root, ui.text({
		ui.span("提示：点击底栏「绑定 N」或运行命令「OMP 会话绑定配置」可随时回到此页。所有操作直接写入对应插件的数据文件；飞书桥接由 lark-bridge 监听 lark-cli 事件，微信 ClawBot 绑定由外部 wechat-clawbot-bridge 管理。", "muted"),
	}))

	return ui.col(root)
end

local function set_message(state: any, tone: string, text: string)
	state.message = { tone = tone, text = text }
end

local function handle_action(state: any, act: string, cx: any)
	local kind, rest = string.match(tostring(act or ""), "^([^:]+):?(.*)$")
	if kind == nil then
		kind = tostring(act or "")
		rest = ""
	end
	if kind == "dismiss_message" then
		state.message = nil
		return
	end
	if kind == "refresh" then
		state.message = nil
		state.pairing = nil
		return
	end
	if kind == "open_remote" then
		cx:open("tern-remote-servers://open")
		return
	end
	if kind == "focus" then
		local pane = tonumber(rest)
		if pane ~= nil then
			cx:open("tern-omp-bindings://focus/" .. tostring(pane))
		end
		return
	end

	local loaded = load_view_data()
	local snap = loaded.snap

	if kind == "gh_bind" then
		local pane = tonumber(rest)
		local agent = find_agent(snap, pane)
		if agent == nil then
			set_message(state, "warning", "目标 omp 会话不在线，无法绑定")
			return
		end
		local ok, err, title = data.bind_github(agent)
		if not ok then
			set_message(state, "error", tostring(err or "绑定 GitHub 失败"))
			return
		end
		set_message(state, "success", "已绑定 GitHub 自动解读到「" .. tostring(title or "会话") .. "」")
		return
	end

	if kind == "gh_toggle" then
		local ok, err, enabled, label = data.toggle_github()
		if not ok then
			set_message(state, "warning", tostring(err or "没有可切换的 GitHub 绑定"))
			return
		end
		if enabled then
			set_message(state, "success", "已开启 GitHub 自动解读（" .. tostring(label or "") .. "）")
		else
			set_message(state, "info", "已暂停 GitHub 自动解读（" .. tostring(label or "") .. "）")
		end
		return
	end

	if kind == "gh_unbind" then
		local ok, err, had = data.unbind_github()
		if not ok then
			set_message(state, "error", tostring(err or "解除 GitHub 绑定失败"))
			return
		end
		if had then
			set_message(state, "success", "已解除 GitHub 自动解读绑定")
		else
			set_message(state, "info", "GitHub 自动解读未绑定")
		end
		return
	end

	if kind == "ssh_menu" then
		local pane = tonumber(rest)
		if pane == nil then
			return
		end
		if state.pairing == pane then
			state.pairing = nil
		else
			state.pairing = pane
		end
		state.message = nil
		return
	end

	if kind == "ssh_pair" then
		local omp_pane, terminal_pane = string.match(rest, "^(%d+):(%d+)$")
		local omp = tonumber(omp_pane)
		local term = tonumber(terminal_pane)
		if omp == nil or term == nil then
			set_message(state, "error", "无效的 SSH 配对目标")
			return
		end
		local agent = find_agent(snap, omp)
		if agent == nil then
			set_message(state, "warning", "目标 omp 会话不在线，无法配对")
			return
		end
		local terminal_found = false
		for _, terminal in ipairs(loaded.terminals or {}) do
			if tonumber(terminal.pane) == term then
				terminal_found = true
				break
			end
		end
		if not terminal_found then
			set_message(state, "warning", "所选 SSH 终端已关闭或不在线")
			return
		end
		local ok, err = data.pair_ssh(omp, term)
		if not ok then
			set_message(state, "error", tostring(err or "配对 SSH 终端失败"))
			return
		end
		state.pairing = nil
		set_message(state, "success", "已将「" .. data.agent_title(agent) .. "」配对到 SSH 终端 pane " .. tostring(term))
		return
	end

	if kind == "ssh_unpair" then
		local omp = tonumber(rest)
		if omp == nil then
			set_message(state, "error", "无效的 SSH 配对目标")
			return
		end
		local pair = snap.ssh_by_omp[omp]
		local ok, err, existed = data.unpair_ssh(omp, pair)
		if not ok then
			set_message(state, "error", tostring(err or "解除 SSH 配对失败"))
			return
		end
		if state.pairing == omp then
			state.pairing = nil
		end
		if existed then
			set_message(state, "success", "已解除 SSH 终端配对")
		else
			set_message(state, "info", "SSH 配对已不存在")
		end
		return
	end

	if kind == "lark_bind" then
		local pane = tonumber(rest)
		local agent = find_agent(snap, pane)
		if agent == nil then
			set_message(state, "warning", "目标 omp 会话不在线，无法绑定")
			return
		end
		local ok, err, title = data.bind_lark(agent)
		if not ok then
			set_message(state, "error", tostring(err or "绑定飞书桥接失败"))
			return
		end
		set_message(state, "success", "已绑定飞书桥接到「" .. tostring(title or "会话") .. "」；如果尚未绑定飞书聊天，请点击「绑定飞书聊天」")
		return
	end

	if kind == "lark_mode_auto" or kind == "lark_mode_bound" then
		local mode = "auto"
		if kind == "lark_mode_bound" then
			mode = "bound"
		end
		local ok, err = data.set_lark_mode(mode)
		if not ok then
			set_message(state, "error", tostring(err or "切换飞书桥接模式失败"))
			return
		end
		if mode == "auto" then
			set_message(state, "success", "已切换到自动会话模式：每个飞书聊天自动创建/复用 omp 会话")
		else
			set_message(state, "info", "已切换到固定会话模式：请在下方卡片绑定 omp 会话与飞书聊天")
		end
		return
	end

	if kind == "lark_toggle" then
		local ok, err, enabled, label = data.toggle_lark()
		if not ok then
			set_message(state, "warning", tostring(err or "没有可切换的飞书绑定"))
			return
		end
		local lark = snap.lark or {}
		if lark_mode_of(lark) == "auto" then
			if enabled then
				set_message(state, "success", "已开启飞书自动会话桥接")
			else
				set_message(state, "info", "已暂停飞书自动会话桥接")
			end
			return
		end
		if enabled then
			set_message(state, "success", "已开启飞书桥接（" .. tostring(label or "") .. "）")
		else
			set_message(state, "info", "已暂停飞书桥接（" .. tostring(label or "") .. "）")
		end
		return
	end

	if kind == "lark_unbind" then
		local ok, err, had = data.unbind_lark()
		if not ok then
			set_message(state, "error", tostring(err or "解除飞书绑定失败"))
			return
		end
		if had then
			set_message(state, "success", "已解除飞书桥接的 omp 会话绑定")
		else
			set_message(state, "info", "飞书桥接未绑定 omp 会话")
		end
		return
	end

	if kind == "lark_bind_chat" then
		local lark = snap.lark or {}
		local last = lark.lastChat
		if type(last) ~= "table" or tostring(last.chatId or "") == "" then
			set_message(state, "warning", "还没有收到飞书消息，无法绑定最近聊天")
			return
		end
		local ok, err = data.bind_lark_chat(last.chatId, last.chatType)
		if not ok then
			set_message(state, "error", tostring(err or "绑定飞书聊天失败"))
			return
		end
		set_message(state, "success", "已绑定飞书聊天 " .. short_id(last.chatId))
		return
	end

	if kind == "lark_unmap" then
		local cid = tostring(rest or "")
		local ok, err, had = data.unmap_lark_session(cid)
		if not ok then
			set_message(state, "error", tostring(err or "解除飞书聊天会话关联失败"))
			return
		end
		if had then
			set_message(state, "success", "已解除飞书聊天与 omp 会话的关联（下一条消息将新建会话）")
		else
			set_message(state, "info", "该飞书聊天未关联 omp 会话")
		end
		return
	end

	if kind == "lark_unbind_chat" then
		local ok, err, had = data.unbind_lark_chat()
		if not ok then
			set_message(state, "error", tostring(err or "解除飞书聊天绑定失败"))
			return
		end
		if had then
			set_message(state, "success", "已解除飞书聊天绑定")
		else
			set_message(state, "info", "尚未绑定飞书聊天")
		end
		return
	end
end

tern.block.define("bindings", {
	init = function(cx, _args, saved)
		local state: any = {
			pairing = nil,
			message = nil,
			retired = false,
			timer = nil,
			snapshot_key = "",
		}
		if type(saved) == "table" then
			if type(saved.message) == "table" and type(saved.message.text) == "string" then
				state.message = saved.message
			end
		end
		blocks[cx.pane] = state
		local ok, current = pcall(tern.kv.get, "snapshot")
		if ok then
			local okEncode, encoded = pcall(tern.json.encode, current)
			if okEncode then
				state.snapshot_key = encoded
			end
		end
		local function tick()
			if state.retired then
				return
			end
			local okGet, raw = pcall(tern.kv.get, "snapshot")
			local key = ""
			if okGet then
				local okEncode, encoded = pcall(tern.json.encode, raw)
				if okEncode then
					key = encoded
				end
			end
			if key ~= state.snapshot_key then
				state.snapshot_key = key
				pcall(function()
					cx:render()
				end)
			end
			state.timer = tern.timer(REFRESH_MS, tick)
		end
		state.timer = tern.timer(REFRESH_MS, tick)
		return state
	end,

	unmount = function(state, cx)
		state.retired = true
		if state.timer then
			pcall(function()
				state.timer:cancel()
			end)
			state.timer = nil
		end
		if blocks[cx.pane] == state then
			blocks[cx.pane] = nil
		end
	end,

	title = function(_state): string?
		return BLOCK_TITLE
	end,

	save = function(state)
		return { message = state.message }
	end,

	view = function(state, cx): any
		return { main = main_view(state, cx) }
	end,

	event = function(state, ev, cx)
		if ev.ev ~= "action" then
			return
		end
		local ok, err = pcall(handle_action, state, tostring(ev.act or ""), cx)
		if not ok then
			toast(cx, "error", "OMP 绑定配置操作失败", clip(err, 160))
		end
	end,

	font = "sans",
})
