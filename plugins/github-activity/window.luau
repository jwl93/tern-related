--!nonstrict
-- Window half: widget card interactions, optional auto-interpret binding, and
-- delivery of new GitHub notification prompts to a bound agent session.

local widget = require("./widget")

local TICK_MS = 1500
local MISSING_TICKS = 5

local claiming = false
local missing_ticks = 0
local observed_snapshot: any = nil

local function kv_get(key: string): any
	local ok, value = pcall(tern.kv.get, key)
	if ok then
		return value
	end
	return nil
end

local function kv_set(key: string, value: any)
	pcall(tern.kv.set, key, value)
end

local function toast(cx: any, level: string, text: string, sub: string?)
	pcall(function()
		cx:toast(level, text, sub)
	end)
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

local function one_line(s: any): string
	return (string.gsub(tostring(s or ""), "%s+", " "))
end

local function bind_config(): any
	local bind = kv_get("bind")
	if type(bind) == "table" then
		return bind
	end
	return nil
end

local function queue_items(): { any }
	local queue = kv_get("pendingTriggers")
	if type(queue) == "table" then
		return queue
	end
	return {}
end

local function agents_list(cx: any): { any }
	local ok, agents = pcall(function()
		return cx.agents:list()
	end)
	if ok and type(agents) == "table" then
		return agents
	end
	return {}
end

local function resolve_bound_agent(agents: { any }, bind: any): any
	if type(bind) ~= "table" then
		return nil
	end
	local target = tonumber(bind.targetPane)
	if target ~= nil then
		for _, agent in ipairs(agents) do
			if tonumber(agent.pane) == target then
				return agent
			end
		end
	end
	local session_file = tostring(bind.ompSessionFile or "")
	if session_file ~= "" then
		for _, agent in ipairs(agents) do
			if tostring(agent.omp_session_file or "") == session_file then
				return agent
			end
		end
	end
	return nil
end

local function pane_label(cx: any, agent: any): string
	local title = ""
	local cwd = tostring(agent.cwd or "")
	pcall(function()
		local info = cx.session:pane(agent.pane)
		if type(info) == "table" then
			title = tostring(info.title or "")
			if tostring(info.cwd or "") ~= "" then
				cwd = tostring(info.cwd)
			end
		end
	end)
	if title ~= "" and title ~= "agent" then
		return clip(title, 48)
	end
	if cwd ~= "" then
		local base = string.match(cwd, "([^/\\]+)[/\\]*$")
		if base ~= nil and base ~= "" then
			return clip(base, 48)
		end
	end
	return "pane " .. tostring(agent.pane)
end

local function send_host(cx: any, data: any, on_answer: any?): boolean
	local ok = pcall(function()
		cx.hosts:send(nil, data):next(function(answer, err, cx2)
			if on_answer ~= nil then
				on_answer(answer, err, cx2)
			end
		end)
	end)
	return ok
end

local function clear_queue(cx: any)
	send_host(cx, { op = "clear_triggers" })
end

local function bind_current(cx: any)
	local agents = agents_list(cx)
	local focused = nil
	pcall(function()
		focused = cx.session:focused()
	end)
	local focused_tab = nil
	if focused ~= nil then
		pcall(function()
			focused_tab = cx.session:tab_of(focused)
		end)
	end
	local target = nil
	for _, agent in ipairs(agents) do
		if focused ~= nil and tonumber(agent.pane) == tonumber(focused) then
			target = agent
			break
		end
	end
	if target == nil and focused_tab ~= nil then
		for _, agent in ipairs(agents) do
			local tab = nil
			pcall(function()
				tab = cx.session:tab_of(agent.pane)
			end)
			if tab ~= nil and tab == focused_tab then
				target = agent
				break
			end
		end
	end
	if target == nil then
		toast(cx, "error", "无法绑定当前会话", "请先聚焦一个 agent / omp 会话面板")
		return
	end
	local label = pane_label(cx, target)
	kv_set("bind", {
		enabled = true,
		targetPane = target.pane,
		label = label,
		cwd = tostring(target.cwd or ""),
		ompSessionFile = tostring(target.omp_session_file or ""),
		boundAt = os.time(),
	})
	kv_set("lastTrigger", nil)
	missing_ticks = 0
	clear_queue(cx)
	toast(cx, "success", "已绑定当前会话", label)
	tern.chrome.refresh()
end

local function toggle_bind(cx: any)
	local bind = bind_config()
	if bind == nil or bind.targetPane == nil then
		toast(cx, "warning", "尚未绑定会话", "请先点击「绑定当前会话」")
		return
	end
	if bind.enabled == true then
		bind.enabled = false
		bind.missing = false
		kv_set("bind", bind)
		clear_queue(cx)
		toast(cx, "info", "已暂停自动解读", tostring(bind.label or ""))
	else
		bind.enabled = true
		bind.missing = false
		kv_set("bind", bind)
		missing_ticks = 0
		toast(cx, "success", "已开启自动解读", tostring(bind.label or ""))
	end
	tern.chrome.refresh()
end

local function unbind(cx: any)
	kv_set("bind", nil)
	kv_set("lastTrigger", nil)
	missing_ticks = 0
	clear_queue(cx)
	toast(cx, "info", "已解绑自动解读")
	tern.chrome.refresh()
end

local function reason_label(reason: any): string
	local raw = tostring(reason or "")
	local labels = {
		author = "我创建的",
		mention = "提到我",
		team_mention = "提到团队",
		comment = "评论",
		review_requested = "请求 Review",
		assign = "指派给我",
		ci_activity = "CI",
		subscribed = "关注中",
		manual = "手动",
		state_change = "状态变化",
		security_alert = "安全提醒",
		invitation = "邀请",
	}
	return labels[raw] or raw
end

local function kind_label(kind: any): string
	local raw = tostring(kind or "")
	if raw == "PullRequest" or raw == "pr" then
		return "PR"
	end
	if raw == "Issue" or raw == "issue" then
		return "Issue"
	end
	return raw
end

local function build_prompt(item: any): string
	local lines: { string } = {}
	table.insert(lines, "GitHub 有新通知，请直接查看并解读，不需要先问我。")
	local repo = tostring(item.repo or "")
	if repo ~= "" then
		local ref = repo
		if item.number ~= nil then
			ref = ref .. " #" .. tostring(item.number)
		end
		table.insert(lines, "- 仓库：" .. ref)
	end
	local meta = { kind_label(item.kind) }
	if tostring(item.reason or "") ~= "" then
		table.insert(meta, reason_label(item.reason))
	end
	if #meta > 0 then
		table.insert(lines, "- 类型：" .. table.concat(meta, " · "))
	end
	local title = one_line(item.title)
	if title ~= "" then
		table.insert(lines, "- 标题：" .. title)
	end
	local url = tostring(item.url or "")
	if url ~= "" then
		table.insert(lines, "- 链接：" .. url)
	end
	local comment = item.latestComment
	if type(comment) == "table" then
		local author = tostring(comment.author or "未知用户")
		local body = one_line(comment.body)
		if body ~= "" then
			table.insert(lines, "- 最新回复（" .. author .. "）：" .. clip(body, 260))
		end
	end
	table.insert(lines, "请查看完整讨论，然后用中文简要说明：1) 发生了什么；2) 是否可能需要我处理或回复；3) 如需要，给出建议回复。")
	table.insert(lines, "不要自动发表评论、关闭 Issue/PR 或修改任何 GitHub 状态。")
	return table.concat(lines, "\n")
end

-- Feishu delivery: when the bound omp session is a lark-bridge chat session,
-- drop the notification into lark-bridge's inbox so it arrives in the Feishu
-- chat (lark-bridge then answers the session and sends the interpretation back).
local function sibling_dir(id: string): string
	local data = ""
	if type(tern.plugin) == "table" and type(tern.plugin.data) == "string" then
		data = tern.plugin.data
	end
	local parent = string.match(data, "^(.*)[/\\][^/\\]+[/\\]*$")
	if parent == nil then
		return "."
	end
	return parent .. "/" .. id
end

local function lark_chat_for_agent(agent: any): string?
	local ok, text = pcall(tern.fs.read, sibling_dir("lark-bridge") .. "/kv.json", 524288)
	if not ok or type(text) ~= "string" or text == "" then
		return nil
	end
	local dok, kv = pcall(tern.json.decode, text)
	if not dok or type(kv) ~= "table" then
		return nil
	end
	local pane = tonumber(agent.pane)
	if pane == nil then
		return nil
	end
	local sf = tostring(agent.ompSessionFile or "")
	local sessions = kv.sessions
	if type(sessions) == "table" then
		for chat_id, s in pairs(sessions) do
			if type(s) == "table" then
				local spane = tonumber(s.pane)
				local ssf = tostring(s.ompSessionFile or "")
				if (spane ~= nil and spane == pane) or (sf ~= "" and ssf == sf) then
					return tostring(chat_id)
				end
			end
		end
	end
	if type(kv.bind) == "table" and kv.bind.enabled == true and kv.bind.missing ~= true then
		local target = tonumber(kv.bind.targetPane)
		local chat = kv.chat
		if target == pane and type(chat) == "table" and tostring(chat.chatId or "") ~= "" then
			return tostring(chat.chatId)
		end
	end
	return nil
end

-- cb(pushed, err, cx)：1.0.7 同步回调；Tern 1.0.8+ 写入返回 awaitable，写入完成后异步回调。
local function push_lark_inbox(chat_id: string, text: string, cb: ((boolean, string?, any?) -> ())?): (boolean, string?)
	local dir = sibling_dir("lark-bridge") .. "/inbox"
	local mkdir_ok, mkdir_err = pcall(tern.fs.mkdir, dir)
	if not mkdir_ok then
		local err = tostring(mkdir_err)
		if cb then
			cb(false, err)
		end
		return false, err
	end
	local id = string.format("%d-%06d", os.time(), math.random(0, 999999))
	local payload = {
		id = id,
		kind = "github_notification",
		chatId = chat_id,
		senderId = "github-activity",
		text = text,
		at = os.time(),
	}
	local write_ok, write_res = pcall(tern.fs.write, dir .. "/" .. id .. ".json", tern.json.encode(payload, true) .. "\n")
	if not write_ok then
		local err = tostring(write_res)
		if cb then
			cb(false, err)
		end
		return false, err
	end
	if type(write_res) == "userdata" and type(write_res.next) == "function" then
		write_res:next(function(_, err, cx2)
			if err ~= nil then
				if cb then
					cb(false, tostring(err), cx2)
				end
				return
			end
			if cb then
				cb(true, nil, cx2)
			end
		end)
		return true, nil
	end
	if cb then
		cb(true, nil)
	end
	return true, nil
end

local function remember_trigger(item: any, agent: any, bind: any, status: string)
	kv_set("lastTrigger", {
		at = os.time(),
		threadId = tostring(item.threadId or ""),
		repo = tostring(item.repo or ""),
		number = item.number,
		title = tostring(item.title or ""),
		targetPane = agent.pane,
		targetLabel = tostring(bind.label or ""),
		status = status,
	})
end

local function process_queue(cx: any, bind: any, agent: any)
	if claiming then
		return
	end
	if bind == nil or bind.enabled ~= true or bind.missing == true or agent == nil then
		return
	end
	if tostring(agent.state or "") == "working" or tostring(agent.state or "") == "waiting_input" then
		return
	end
	if #queue_items() == 0 then
		return
	end
	local function send_direct(cx2: any, item: any)
		claiming = false
		local ok, result = pcall(function()
			return cx2.agents:try_ask(agent.pane, build_prompt(item))
		end)
		if not ok then
			local b = bind_config()
			if b ~= nil then
				b.enabled = false
				b.missing = true
				kv_set("bind", b)
			end
			send_host(cx2, { op = "requeue", item = item })
			toast(cx2, "error", "自动解读失败", clip(result, 160))
			tern.chrome.refresh()
			return
		end
		local status = type(result) == "table" and tostring(result.status or "") or ""
		if status == "accepted" or status == "queued" then
			remember_trigger(item, agent, bind, status)
			tern.chrome.refresh()
		elseif status == "busy" then
			send_host(cx2, { op = "requeue", item = item })
		elseif status == "exited" then
			local b = bind_config()
			if b ~= nil then
				b.enabled = false
				b.missing = true
				kv_set("bind", b)
			end
			send_host(cx2, { op = "requeue", item = item })
			toast(cx2, "warning", "绑定的会话已关闭", "自动解读已暂停；重新绑定当前会话后继续")
			tern.chrome.refresh()
		else
			send_host(cx2, { op = "requeue", item = item })
		end
	end

	claiming = true
	local sent = send_host(cx, { op = "claim" }, function(answer, err, cx2)
		if err ~= nil or type(answer) ~= "table" or type(answer.item) ~= "table" then
			claiming = false
			return
		end
		local item = answer.item
		local chat_id = lark_chat_for_agent(agent)
		if chat_id ~= nil and chat_id ~= "" then
			push_lark_inbox(chat_id, build_prompt(item), function(pushed, push_err, cx3)
				if pushed then
					claiming = false
					remember_trigger(item, agent, bind, "feishu")
					tern.chrome.refresh()
					return
				end
				local c = cx3 or cx2
				pcall(function()
					c:toast("warning", "飞书推送失败，改为直接发到会话", clip(push_err, 120))
				end)
				send_direct(c, item)
			end)
			return
		end
		send_direct(cx2, item)
	end)
	if not sent then
		claiming = false
	end
end

local function tick(cx: any)
	local bind = bind_config()
	local agents = agents_list(cx)
	local agent = nil
	if bind ~= nil and bind.enabled == true and bind.missing ~= true then
		agent = resolve_bound_agent(agents, bind)
		if agent == nil then
			missing_ticks = missing_ticks + 1
			if missing_ticks >= MISSING_TICKS then
				bind.enabled = false
				bind.missing = true
				kv_set("bind", bind)
				missing_ticks = 0
				toast(cx, "warning", "绑定的会话已关闭", "自动解读已暂停；重新绑定当前会话后继续")
				tern.chrome.refresh()
			end
		else
			missing_ticks = 0
		end
	end
	local snap = kv_get("snapshot")
	if snap ~= observed_snapshot then
		observed_snapshot = snap
		tern.chrome.refresh()
	end
	if bind ~= nil and bind.enabled == true and agent ~= nil then
		process_queue(cx, bind, agent)
	end
	tern.timer(TICK_MS, tick)
end

local function bind_view()
	local bind = bind_config()
	local rows: { any } = {}
	table.insert(rows, { heading = true, text = "新通知自动解读" })
	if bind == nil or bind.targetPane == nil then
		table.insert(rows, {
			id = "bind",
			label = "自动解读",
			text = "未绑定 · 绑定当前会话后，有新通知会自动发送解读请求",
			actions = { { id = "bind", label = "绑定当前会话" } },
		})
		return rows, false
	end
	local label = tostring(bind.label or ("pane " .. tostring(bind.targetPane)))
	local text = ""
	local actions: { any } = {}
	local bound_enabled = false
	if bind.missing == true then
		text = "绑定会话已关闭（" .. label .. "）· 重新绑定当前会话即可恢复"
		actions = {
			{ id = "bind", label = "重新绑定" },
			{ id = "unbind", label = "解绑" },
		}
	elseif bind.enabled == true then
		bound_enabled = true
		text = "已绑定 " .. label .. " · 发现新通知后自动查看并解读"
		actions = {
			{ id = "toggle", label = "暂停" },
			{ id = "unbind", label = "解绑" },
		}
	else
		text = "已暂停（" .. label .. "）· 新通知不会触发会话"
		actions = {
			{ id = "toggle", label = "开启" },
			{ id = "bind", label = "重新绑定" },
			{ id = "unbind", label = "解绑" },
		}
	end
	local tone = "muted"
	if bound_enabled then
		tone = "accent"
	end
	table.insert(rows, {
		id = "bind",
		label = "自动解读",
		text = text,
		tone = tone,
		actions = actions,
	})
	local last = kv_get("lastTrigger")
	if type(last) == "table" and tonumber(last.at) ~= nil then
		local ref = tostring(last.repo or "")
		if last.number ~= nil then
			ref = ref .. " #" .. tostring(last.number)
		end
		local when = os.date("%H:%M", tonumber(last.at))
		local summary = tostring(last.title or "")
		table.insert(rows, {
			label = "上次解读",
			text = clip(when .. " · " .. ref .. " " .. summary, 190),
			tone = "muted",
		})
	end
	return rows, bound_enabled
end

local function view()
	local snap = kv_get("snapshot")
	local base = widget.build(snap)
	local bind_rows, bound_enabled = bind_view()
	local rows: { any } = {}
	for _, row in ipairs(bind_rows) do
		table.insert(rows, row)
	end
	if type(base.card) == "table" then
		for _, row in ipairs(base.card) do
			table.insert(rows, row)
		end
	end
	base.card = rows
	if bound_enabled then
		base.title = tostring(base.title or "GitHub 动态") .. " · 自动解读已绑定"
	end
	return base
end

tern.chrome.widget("feed", {
	name = "GitHub 动态",
	description = "未读 PR / Issue 通知与最近 PR / Issue 动态（通过 gh CLI 登录态读取），可绑定会话自动解读新通知",
	icon = "pull",
	styles = { "text" },
	render = function(_pane)
		return view()
	end,
})

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "feed" then
		return nil
	end
	local row = tostring(ev.row or "")
	local act = tostring(ev.act or "")
	if row == "refresh" and act == "refresh" then
		send_host(cx, { op = "refresh" }, function(_answer, err, cx2)
			if err ~= nil then
				toast(cx2, "error", "刷新失败", clip(err, 140))
			end
		end)
		return true
	end
	local thread_id = string.match(row, "^notif:(.+)$")
	if thread_id ~= nil and act == "read" then
		send_host(cx, { op = "read", threadId = thread_id }, function(_answer, err, cx2)
			if err ~= nil then
				toast(cx2, "error", "标为已读失败", clip(err, 140))
			else
				tern.chrome.refresh()
			end
		end)
		return true
	end
	if row == "bind" then
		if act == "bind" then
			bind_current(cx)
			return true
		elseif act == "toggle" then
			toggle_bind(cx)
			return true
		elseif act == "unbind" then
			unbind(cx)
			return true
		end
	end
	return nil
end)

tern.on("focus", function(_ev, _cx)
	tern.chrome.refresh()
end)

tern.timer(0, tick)
