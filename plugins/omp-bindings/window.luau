--!nonstrict
-- Window half: manages the subscription/binding relationships of every omp
-- session and opens the configuration block. It reads the sibling plugin data
-- (GitHub Activity, Remote Servers, WeChat ClawBot) through ./data and writes
-- only the bindings owned by this manager when the user asks, keeping each
-- plugin's kv.json as the source of truth.

local data = require("./data")
local widget = require("./widget")

local REFRESH_MS = 1500
local BLOCK_KIND = "omp-bindings.bindings"
local BLOCK_TITLE = "OMP 会话绑定配置"

local snapshot: any = nil
local snapshot_key = ""

local function toast(cx: any, level: string, text: string, sub: string?)
	pcall(function()
		cx:toast(level, text, sub)
	end)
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
		if data.basename(first) == "omp" then
			return true
		end
	end
	if data.basename(raw.program) == "omp" then
		return true
	end
	return false
end

local function load_snapshot(cx: any): any
	local raw_agents: { any } = {}
	local ok_agents, listed = pcall(function()
		return cx.agents:list()
	end)
	if ok_agents and type(listed) == "table" then
		for _, raw in ipairs(listed) do
			if is_omp_agent(raw) then
				table.insert(raw_agents, raw)
			end
		end
	end
	local focused: number? = nil
	pcall(function()
		focused = cx.session:focused()
	end)
	local clean = data.sanitize_agents(raw_agents)
	local snap = data.compute_snapshot(clean, focused)
	snap.rawAgents = clean
	snap.focused = focused
	snap.now = os.time()
	return snap
end

local function refresh(cx: any)
	local snap = load_snapshot(cx)
	snapshot = snap
	local key = tern.json.encode(snap)
	if key ~= snapshot_key then
		snapshot_key = key
		pcall(function()
			tern.kv.set("snapshot", snap)
		end)
		tern.chrome.refresh()
	end
end

local function find_agent(snap: any, pane: any): any
	local target = tonumber(pane)
	if target == nil or snap == nil then
		return nil
	end
	for _, a in ipairs(snap.agents or {}) do
		if tonumber(a.pane) == target then
			return a
		end
	end
	return nil
end

local function handle_github_bind(cx: any, snap: any, pane: number)
	local agent = find_agent(snap, pane)
	if agent == nil then
		toast(cx, "warning", "目标会话不在线")
		return
	end
	local ok, err, title = data.bind_github(agent)
	if not ok then
		toast(cx, "error", "更新 GitHub 绑定失败", tostring(err))
		return
	end
	toast(cx, "success", "已绑定 GitHub 自动解读到 " .. tostring(title or "会话"))
	refresh(cx)
end

local function handle_github_toggle(cx: any, snap: any, pane: number)
	local agent = find_agent(snap, pane)
	local kv = data.read_sibling_kv("github-activity")
	local bind = kv.bind
	if type(bind) ~= "table" then
		toast(cx, "warning", "没有可切换的 GitHub 绑定")
		return
	end
	if agent ~= nil and not data.github_matches(agent, bind) then
		toast(cx, "warning", "绑定目标不是这个会话")
		return
	end
	local ok, err, enabled = data.toggle_github()
	if not ok then
		toast(cx, "error", "更新 GitHub 绑定失败", tostring(err))
		return
	end
	if enabled then
		toast(cx, "success", "已开启 GitHub 自动解读")
	else
		toast(cx, "info", "已暂停 GitHub 自动解读")
	end
	refresh(cx)
end

local function handle_github_unbind(cx: any)
	local ok, err, had = data.unbind_github()
	if not ok then
		toast(cx, "error", "解除 GitHub 绑定失败", tostring(err))
		return
	end
	if had then
		toast(cx, "success", "已解除 GitHub 自动解读绑定")
	else
		toast(cx, "info", "GitHub 自动解读未绑定")
	end
	refresh(cx)
end

local function handle_ssh_unpair(cx: any, snap: any, omp_pane: any)
	local target = tonumber(omp_pane)
	if target == nil then
		return
	end
	local pair = snap.ssh_by_omp[target]
	if pair == nil then
		toast(cx, "info", "SSH 配对已不存在")
		return
	end
	local ok, err, existed = data.unpair_ssh(target, pair)
	if not ok then
		toast(cx, "error", "解除 SSH 配对失败", tostring(err))
		return
	end
	if existed then
		toast(cx, "success", "已解除 SSH 终端配对")
	else
		toast(cx, "info", "SSH 配对已不存在")
	end
	refresh(cx)
end

local function open_config(cx: any)
	for _, pane in cx.session:panes() do
		if type(pane) == "table" and type(pane.title) == "string"
			and string.sub(pane.title, 1, #BLOCK_TITLE) == BLOCK_TITLE then
			pcall(function()
				cx.layout:focus(pane.pane)
			end)
			return
		end
	end
	local pane = cx:new_block(BLOCK_KIND, nil, "tab")
	if pane == nil then
		toast(cx, "error", "无法打开绑定配置", "请确认 omp-bindings 插件已在此主机加载")
	end
end

local function handle_widget_action(cx: any, row: string, act: string)
	if row == "open" or act == "open" then
		open_config(cx)
		return
	end
	refresh(cx)
	local snap = load_snapshot(cx)
	snapshot = snap
	if row == "refresh" or act == "refresh" then
		tern.chrome.refresh()
		return
	end
	local pane = tonumber(string.match(row, "^agent:(%d+)$"))
	if pane ~= nil and act == "focus" then
		pcall(function()
			cx.layout:focus(pane)
		end)
		return
	end
	if pane ~= nil and act == "gh_bind" then
		handle_github_bind(cx, snap, pane)
		return
	end
	local gh_pane = tonumber(string.match(row, "^gh:(%d+)$"))
	if gh_pane ~= nil then
		if act == "gh_bind" then
			handle_github_bind(cx, snap, gh_pane)
		elseif act == "gh_toggle" then
			handle_github_toggle(cx, snap, gh_pane)
		elseif act == "gh_unbind" then
			handle_github_unbind(cx)
		end
		return
	end
	if row == "stale_gh" then
		if act == "gh_unbind" then
			handle_github_unbind(cx)
		end
		return
	end
	local ssh_pane = tonumber(string.match(row, "^ssh:(%d+)$"))
	if ssh_pane ~= nil then
		local pair = snap.ssh_by_omp[ssh_pane]
		if pair ~= nil then
			if act == "ssh_focus" then
				pcall(function()
					cx.layout:focus(pair.terminal)
				end)
			elseif act == "ssh_unpair" then
				handle_ssh_unpair(cx, snap, ssh_pane)
			end
		end
		return
	end
	local stale_ssh = tonumber(string.match(row, "^stale_ssh:(%d+)$"))
	if stale_ssh ~= nil and act == "ssh_unpair" then
		handle_ssh_unpair(cx, snap, stale_ssh)
		return
	end
end

local function tick(cx: any)
	local ok, err = pcall(refresh, cx)
	if not ok then
		tern.log.warn("omp-bindings: " .. tostring(err))
	end
	tern.timer(REFRESH_MS, tick)
end

tern.command({
	id = "open",
	title = "OMP 会话绑定配置",
	description = "打开统一的 omp 会话绑定配置页面（GitHub 自动解读、SSH 终端配对、微信 ClawBot）",
	group = "OMP 会话绑定",
	icon = "link",
	run = open_config,
})

tern.route.link(function(link, cx)
	local url = type(link) == "table" and tostring(link.url or "") or ""
	local pane = tonumber(string.match(url, "^[Tt][Ee][Rr][Nn]%-[Oo][Mm][Pp]%-[Bb][Ii][Nn][Dd][Ii][Nn][Gg][Ss]://focus/(%d+)/?$"))
	if pane == nil then
		return nil
	end
	pcall(function()
		cx.layout:focus(pane)
	end)
	return { handled = true }
end)

tern.chrome.widget("bindings", {
	name = "OMP 会话订阅",
	description = "查看每个 omp 会话的订阅绑定关系：GitHub 自动解读、SSH 终端配对、微信 ClawBot；点击卡片或底栏按钮可打开完整配置页面",
	icon = "link",
	styles = { "text" },
	render = function(_pane)
		return widget.build(snapshot)
	end,
})

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "bindings" then
		return nil
	end
	local row = tostring(ev.row or "")
	local act = tostring(ev.act or "")
	handle_widget_action(cx, row, act)
	return true
end)

tern.on("focus", function(_ev, cx)
	pcall(refresh, cx)
end)
tern.on("pane_created", function(_ev, cx)
	pcall(refresh, cx)
end)
tern.on("pane_closed", function(_ev, cx)
	pcall(refresh, cx)
end)
tern.on("tab_created", function(_ev, cx)
	pcall(refresh, cx)
end)
tern.on("tab_closed", function(_ev, cx)
	pcall(refresh, cx)
end)
tern.on("agent_state", function(_ev, cx)
	pcall(refresh, cx)
end)

tern.command({
	id = "summary",
	title = "OMP 会话订阅…",
	description = "查看每个 omp 会话的订阅绑定关系摘要（完整操作在底栏「绑定」卡片或命令「OMP 会话绑定配置」）",
	group = "OMP 会话绑定",
	icon = "link",
	run = function(cx)
		local snap = load_snapshot(cx)
		local count = #(snap.agents or {})
		local active = tonumber(snap.active_count) or 0
		local bound = tonumber(snap.bound_sessions) or 0
		toast(cx, "info", string.format("OMP 会话 %d 个 · 已绑定 %d 个 · 活跃订阅 %d 个", count, bound, active), "点击底栏「绑定 N」或运行「OMP 会话绑定配置」管理")
	end,
})

tern.timer(0, tick)
