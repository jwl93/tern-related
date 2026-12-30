--!nonstrict
-- Window half: manages the subscription/binding relationships of every omp
-- session. It reads the sibling plugin data (GitHub Activity, Remote Servers,
-- WeChat ClawBot) and writes only the bindings owned by this manager when the
-- user asks, keeping each plugin's kv.json as the source of truth.

local widget = require("./widget")

local REFRESH_MS = 1500
local MAX_JSON_BYTES = 512 * 1024
local WECHAT_STALE_MS = 15000

local snapshot: any = nil
local snapshot_key = ""

local function read_json_file(path: string): any
	local ok, text = pcall(tern.fs.read, path, MAX_JSON_BYTES)
	if not ok or type(text) ~= "string" or text == "" then
		return nil
	end
	local okDecode, data = pcall(tern.json.decode, text)
	if not okDecode or type(data) ~= "table" then
		return nil
	end
	return data
end

local function sibling_dir(): string
	local data = ""
	if type(tern.plugin) == "table" and type(tern.plugin.data) == "string" then
		data = tern.plugin.data
	end
	local parent = string.match(data, "^(.*)[/\\][^/\\]+[/\\]*$")
	if parent == nil then
		return "."
	end
	return parent
end

local function sibling_kv_path(id: string): string
	return sibling_dir() .. "/" .. id .. "/kv.json"
end

local function read_sibling_kv(id: string): any
	local data = read_json_file(sibling_kv_path(id))
	if type(data) == "table" then
		return data
	end
	return {}
end

local function write_sibling_kv(id: string, data: any): boolean
	local ok, err = pcall(tern.fs.write, sibling_kv_path(id), tern.json.encode(data, true) .. "\n")
	if not ok then
		return false, err
	end
	return true, nil
end

local function toast(cx: any, level: string, text: string, sub: string?)
	pcall(function()
		cx:toast(level, text, sub)
	end)
end

local function basename(path: any): string
	local p = string.gsub(tostring(path or ""), "[/\\]+$", "")
	local base = string.match(p, "([^/\\]+)$")
	if base == nil then
		return ""
	end
	return base
end

local function wechat_state_dir(): string
	local ok, value = pcall(tern.getenv, "WECHAT_BRIDGE_STATE_DIR")
	if ok and type(value) == "string" and value ~= "" then
		return value
	end
	local home = tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""
	if home ~= "" then
		return home .. "/.wechat-clawbot-bridge/.state"
	end
	return ""
end

local function load_wechat(): any
	local dir = wechat_state_dir()
	if dir == "" then
		return nil
	end
	local hb = read_json_file(dir .. "/heartbeat.json")
	local cfg = read_json_file(dir .. "/bridge.json")
	if type(hb) ~= "table" and type(cfg) ~= "table" then
		return nil
	end
	local sessionId = nil
	local pane = nil
	if type(cfg) == "table" then
		if cfg.sessionId ~= nil then
			sessionId = tostring(cfg.sessionId)
		end
		pane = tonumber(cfg.pane)
	end
	if type(hb) == "table" then
		if sessionId == nil and hb.sessionId ~= nil then
			sessionId = tostring(hb.sessionId)
		end
		if pane == nil then
			pane = tonumber(hb.pane)
		end
	end
	local updated = 0
	local title = ""
	if type(hb) == "table" then
		updated = tonumber(hb.updatedAt) or 0
		title = tostring(hb.sessionTitle or "")
	end
	local nowMs = os.time() * 1000
	local online = type(hb) == "table" and hb.running ~= false and (nowMs - updated) < WECHAT_STALE_MS
	return {
		sessionId = sessionId,
		pane = pane,
		online = online,
		title = title,
	}
end

local function server_name(servers: any, id: any): string
	local sid = tostring(id or "")
	if type(servers) == "table" then
		for _, s in ipairs(servers) do
			if type(s) == "table" and tostring(s.id or "") == sid then
				local name = tostring(s.name or "")
				if name ~= "" then
					return name
				end
				local host = tostring(s.host or "")
				if host ~= "" then
					return host
				end
			end
		end
	end
	if sid ~= "" then
		return sid
	end
	return "SSH"
end

local function load_remote(): any
	local kv = read_sibling_kv("remote-servers")
	local by_omp: any = {}
	local servers = kv.servers
	for key, value in pairs(kv) do
		local k = tostring(key)
		local omp_pane = tonumber(string.match(k, "^ai_omp_rev:(%d+)$"))
		if omp_pane ~= nil and type(value) == "table" and value.terminal ~= nil then
			local term = tonumber(value.terminal)
			if term ~= nil then
				local sid = kv["ssh_terminal_rev:" .. tostring(term)]
				by_omp[omp_pane] = {
					terminal = term,
					server = server_name(servers, sid),
					serverId = sid,
				}
			end
		end
	end
	-- Fallback for older pairings that only have the forward key.
	for key, value in pairs(kv) do
		local k = tostring(key)
		local term = tonumber(string.match(k, "^ai_omp:(%d+)$"))
		if term ~= nil and tonumber(value) ~= nil then
			local omp_pane = tonumber(value)
			if by_omp[omp_pane] == nil then
				local sid = kv["ssh_terminal_rev:" .. tostring(term)]
				by_omp[omp_pane] = {
					terminal = term,
					server = server_name(servers, sid),
					serverId = sid,
				}
			end
		end
	end
	return by_omp
end

local function github_matches(agent: any, bind: any): boolean
	if type(bind) ~= "table" then
		return false
	end
	if tonumber(bind.targetPane) ~= nil and tonumber(bind.targetPane) == tonumber(agent.pane) then
		return true
	end
	local file = tostring(bind.ompSessionFile or "")
	if file ~= "" and tostring(agent.omp_session_file or "") == file then
		return true
	end
	return false
end

local function wechat_matches(agent: any, wx: any): boolean
	if type(wx) ~= "table" then
		return false
	end
	if wx.pane ~= nil and tonumber(wx.pane) == tonumber(agent.pane) then
		return true
	end
	local sid = tostring(wx.sessionId or "")
	if sid ~= "" and string.find(tostring(agent.omp_session_file or ""), sid, 1, true) ~= nil then
		return true
	end
	return false
end

local function agent_sort(a: any, b: any): boolean
	if a.focused ~= b.focused then
		return a.focused == true
	end
	if tostring(a.title or "") ~= tostring(b.title or "") then
		return tostring(a.title or "") < tostring(b.title or "")
	end
	return tonumber(a.pane) < tonumber(b.pane)
end

local function load_snapshot(cx: any): any
	local raw_agents: { any } = {}
	local ok_agents, listed = pcall(function()
		return cx.agents:list()
	end)
	if ok_agents and type(listed) == "table" then
		raw_agents = listed
	end
	local focused: number? = nil
	pcall(function()
		focused = cx.session:focused()
	end)

	local gh_kv = read_sibling_kv("github-activity")
	local gh_bind = nil
	if type(gh_kv.bind) == "table" then
		gh_bind = gh_kv.bind
	end
	local ssh_by_omp = load_remote()
	local wx = load_wechat()

	local agents: { any } = {}
	local matched_gh = false
	local matched_ssh: any = {}
	local matched_wx = false
	for _, raw in ipairs(raw_agents) do
		if type(raw) == "table" then
			local pane = tonumber(raw.pane)
			local bindings: { any } = {}
			if gh_bind ~= nil and github_matches(raw, gh_bind) then
				matched_gh = true
				table.insert(bindings, {
					kind = "github",
					enabled = gh_bind.enabled == true,
					missing = gh_bind.missing == true,
				})
			end
			if pane ~= nil and ssh_by_omp[pane] ~= nil then
				local s = ssh_by_omp[pane]
				matched_ssh[pane] = true
				table.insert(bindings, {
					kind = "ssh",
					terminal = s.terminal,
					server = s.server,
					serverId = s.serverId,
				})
			end
			if wx ~= nil and wechat_matches(raw, wx) then
				matched_wx = true
				table.insert(bindings, {
					kind = "wechat",
					online = wx.online == true,
				})
			end
			local bindings_count = #bindings
			local has_gh = false
			for _, b in ipairs(bindings) do
				if b.kind == "github" then
					has_gh = true
				end
			end
			table.insert(agents, {
				pane = pane,
				title = tostring(raw.title or ""),
				cwd = tostring(raw.cwd or ""),
				state = tostring(raw.state or ""),
				tab = raw.tab,
				focused = pane ~= nil and focused == pane,
				omp_session_file = tostring(raw.omp_session_file or ""),
				bindings = bindings,
				_has_gh = has_gh,
				_bindings_count = bindings_count,
			})
		end
	end
	table.sort(agents, agent_sort)

	local stale: { any } = {}
	if gh_bind ~= nil and not matched_gh then
		table.insert(stale, {
			kind = "github",
			pane = gh_bind.targetPane,
			label = gh_bind.label or gh_bind.cwd or ("pane " .. tostring(gh_bind.targetPane or "?")),
		})
	end
	for omp_pane, s in pairs(ssh_by_omp) do
		if not matched_ssh[omp_pane] then
			table.insert(stale, {
				kind = "ssh",
				ompPane = omp_pane,
				terminal = s.terminal,
				server = s.server,
			})
		end
	end
	if wx ~= nil and not matched_wx and (wx.pane ~= nil or wx.sessionId ~= nil) then
		table.insert(stale, { kind = "wechat", pane = wx.pane, sessionId = wx.sessionId })
	end

	local active_count = 0
	local bound_sessions = 0
	for _, a in ipairs(agents) do
		if a._bindings_count > 0 then
			bound_sessions = bound_sessions + 1
		end
		for _, b in ipairs(a.bindings) do
			if b.kind == "github" then
				if b.enabled == true and b.missing ~= true then
					active_count = active_count + 1
				end
			else
				active_count = active_count + 1
			end
		end
	end
	return {
		now = os.time(),
		agents = agents,
		stale = stale,
		active_count = active_count,
		bound_sessions = bound_sessions,
		has_github = gh_bind ~= nil,
		gh_bind = gh_bind,
		ssh_by_omp = ssh_by_omp,
		wx = wx,
	}
end

local function refresh(cx: any)
	local snap = load_snapshot(cx)
	snapshot = snap
	local key = tern.json.encode(snap)
	if key ~= snapshot_key then
		snapshot_key = key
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

local function update_github(cx: any, mutator: any, ok_text: string)
	local kv = read_sibling_kv("github-activity")
	mutator(kv)
	local ok, err = write_sibling_kv("github-activity", kv)
	if not ok then
		toast(cx, "error", "更新 GitHub 绑定失败", tostring(err))
		return
	end
	toast(cx, "success", ok_text)
	refresh(cx)
end

local function handle_github_bind(cx: any, snap: any, pane: number)
	local agent = find_agent(snap, pane)
	if agent == nil then
		toast(cx, "warning", "目标会话不在线")
		return
	end
	local title = tostring(agent.title or "")
	if title == "" then
		title = basename(agent.cwd)
	end
	if title == "" then
		title = "pane " .. tostring(pane)
	end
	update_github(cx, function(kv: any)
		kv.bind = {
			enabled = true,
			targetPane = pane,
			label = title,
			cwd = tostring(agent.cwd or ""),
			ompSessionFile = tostring(agent.omp_session_file or ""),
			boundAt = os.time(),
		}
		kv.pendingTriggers = {}
	end, "已绑定 GitHub 自动解读到 " .. title)
end

local function handle_github_toggle(cx: any, snap: any, pane: number)
	local agent = find_agent(snap, pane)
	local kv = read_sibling_kv("github-activity")
	local bind = kv.bind
	if type(bind) ~= "table" then
		toast(cx, "warning", "没有可切换的 GitHub 绑定")
		return
	end
	if agent ~= nil and not github_matches(agent, bind) then
		toast(cx, "warning", "绑定目标不是这个会话")
		return
	end
	local enable = not (bind.enabled == true)
	local ok_text = "已暂停 GitHub 自动解读"
	if enable then
		ok_text = "已开启 GitHub 自动解读"
	end
	update_github(cx, function(data: any)
		if type(data.bind) == "table" then
			data.bind.enabled = enable
			if enable then
				data.bind.missing = nil
			end
		end
	end, ok_text)
end

local function handle_github_unbind(cx: any)
	local kv = read_sibling_kv("github-activity")
	if kv.bind == nil and kv.pendingTriggers == nil then
		toast(cx, "info", "GitHub 自动解读未绑定")
		return
	end
	update_github(cx, function(data: any)
		data.bind = nil
		data.pendingTriggers = {}
	end, "已解除 GitHub 自动解读绑定")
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
	local kv = read_sibling_kv("remote-servers")
	kv["ai_omp_rev:" .. tostring(target)] = nil
	kv["ai_omp:" .. tostring(pair.terminal)] = nil
	local ok, err = write_sibling_kv("remote-servers", kv)
	if not ok then
		toast(cx, "error", "解除 SSH 配对失败", tostring(err))
		return
	end
	toast(cx, "success", "已解除 SSH 终端配对")
	refresh(cx)
end

local function handle_widget_action(cx: any, row: string, act: string)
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

tern.chrome.widget("bindings", {
	name = "OMP 会话订阅",
	description = "查看每个 omp 会话的订阅绑定关系：GitHub 自动解读、SSH 终端配对、微信 ClawBot；点击卡片中的按钮可聚焦会话/终端或管理 GitHub 绑定",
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
	description = "查看每个 omp 会话的订阅绑定关系摘要（完整操作在底栏「绑定」卡片）",
	group = "OMP 会话绑定",
	icon = "link",
	run = function(cx)
		local snap = load_snapshot(cx)
		local count = #(snap.agents or {})
		local active = tonumber(snap.active_count) or 0
		local bound = tonumber(snap.bound_sessions) or 0
		toast(cx, "info", string.format("OMP 会话 %d 个 · 已绑定 %d 个 · 活跃订阅 %d 个", count, bound, active), "点击底栏「绑定 N」查看与管理")
	end,
})

tern.timer(0, tick)
