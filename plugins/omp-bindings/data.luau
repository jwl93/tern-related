--!nonstrict
-- Pure data helpers shared by the window half (widget) and the host half
-- (configuration block). Reads sibling plugin kv.json files and the local
-- WeChat ClawBot bridge state; writes only the bindings owned by the sibling
-- plugins when the user asks for a change.

local M = {}

local MAX_JSON_BYTES = 512 * 1024
local WECHAT_STALE_MS = 15000

local function read_json_file(path: string): any
	local ok, text = pcall(tern.fs.read, path, MAX_JSON_BYTES)
	if not ok or type(text) ~= "string" or text == "" then
		return nil
	end
	local okDecode, value = pcall(tern.json.decode, text)
	if not okDecode or type(value) ~= "table" then
		return nil
	end
	return value
end

function M.sibling_dir(): string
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

function M.sibling_kv_path(id: string): string
	return M.sibling_dir() .. "/" .. id .. "/kv.json"
end

function M.read_sibling_kv(id: string): any
	local value = read_json_file(M.sibling_kv_path(id))
	if type(value) == "table" then
		return value
	end
	return {}
end

function M.write_sibling_kv(id: string, value: any): (boolean, string?)
	local ok, res = pcall(tern.fs.write, M.sibling_kv_path(id), tern.json.encode(value, true) .. "\n")
	if not ok then
		return false, tostring(res)
	end
	-- Tern 1.0.8+：write 返回 awaitable（后台线程写，错误经 :next 返回）；1.0.7 同步写入。
	-- 失败时记日志；窗口半段每 1.5 秒重读快照，页面随后按新状态刷新。
	if type(res) == "userdata" and type(res.next) == "function" then
		res:next(function(_, err)
			if err ~= nil then
				pcall(tern.log.warn, "omp-bindings: 写入 " .. tostring(id) .. "/kv.json 失败: " .. tostring(err))
			end
		end)
	end
	return true, nil
end

function M.basename(path: any): string
	local p = string.gsub(tostring(path or ""), "[/\\]+$", "")
	local base = string.match(p, "([^/\\]+)$")
	if base == nil then
		return ""
	end
	return base
end

function M.agent_title(agent: any): string
	if type(agent) ~= "table" then
		return "omp"
	end
	local title = tostring(agent.title or "")
	if title ~= "" then
		return title
	end
	local base = M.basename(agent.cwd)
	if base ~= "" then
		return base
	end
	if agent.pane ~= nil then
		return "pane " .. tostring(agent.pane)
	end
	return "omp"
end

function M.wechat_state_dir(): string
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

function M.load_wechat(): any
	local dir = M.wechat_state_dir()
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

function M.server_name(servers: any, id: any): string
	local sid = tostring(id or "")
	if type(servers) == "table" then
		for _, item in ipairs(servers) do
			if type(item) == "table" and tostring(item.id or "") == sid then
				local name = tostring(item.name or "")
				if name ~= "" then
					return name
				end
				local host = tostring(item.host or "")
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

function M.load_remote(remote_kv: any): any
	local kv = remote_kv
	if type(kv) ~= "table" then
		kv = M.read_sibling_kv("remote-servers")
	end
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
					server = M.server_name(servers, sid),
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
					server = M.server_name(servers, sid),
					serverId = sid,
				}
			end
		end
	end
	return by_omp
end

function M.github_matches(agent: any, bind: any): boolean
	if type(bind) ~= "table" or type(agent) ~= "table" then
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

function M.lark_matches(agent: any, bind: any): boolean
	if type(bind) ~= "table" or type(agent) ~= "table" then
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

function M.load_lark(lkv: any): any
	local kv = lkv
	if type(kv) ~= "table" then
		kv = M.read_sibling_kv("lark-bridge")
	end
	local nowMs = os.time() * 1000
	local bind = nil
	if type(kv.bind) == "table" then
		bind = kv.bind
	end
	local chat = nil
	if type(kv.chat) == "table" and tostring(kv.chat.chatId or "") ~= "" then
		chat = {
			chatId = tostring(kv.chat.chatId),
			chatType = tostring(kv.chat.chatType or ""),
			boundAt = tonumber(kv.chat.boundAt),
		}
	end
	local status = nil
	if type(kv.status) == "table" then
		local s = kv.status
		local updated = tonumber(s.updatedAt) or 0
		status = {
			running = s.running == true,
			ready = s.ready == true,
			starting = s.starting == true,
			online = s.running == true and s.ready == true and (nowMs - updated) < 30000,
			lastError = tostring(s.lastError or ""),
			updatedAt = updated,
		}
	end
	local pendingCount = 0
	if type(kv.pending) == "table" then
		pendingCount = #kv.pending
	end
	local lastChat = nil
	if type(kv.lastChat) == "table" and tostring(kv.lastChat.chatId or "") ~= "" then
		lastChat = {
			chatId = tostring(kv.lastChat.chatId),
			chatType = tostring(kv.lastChat.chatType or ""),
			text = tostring(kv.lastChat.text or ""),
			senderId = tostring(kv.lastChat.senderId or ""),
			at = tonumber(kv.lastChat.at),
		}
	end
	local stats = nil
	if type(kv.stats) == "table" then
		local s = kv.stats
		stats = {
			inboundCount = tonumber(s.inboundCount) or 0,
			replyCount = tonumber(s.replyCount) or 0,
			ignoredCount = tonumber(s.ignoredCount) or 0,
			lastError = tostring(s.lastError or ""),
			lastReplyAt = tonumber(s.lastReplyAt),
		}
	end
	local bot = nil
	if type(kv.bot) == "table" then
		local b = kv.bot
		bot = {
			configured = b.configured == true,
			appId = tostring(b.appId or ""),
			brand = tostring(b.brand or ""),
			identity = tostring(b.identity or ""),
			tokenStatus = tostring(b.tokenStatus or ""),
			available = b.available == true,
			message = tostring(b.message or ""),
			error = tostring(b.error or ""),
			checkedAt = tonumber(b.checkedAt),
		}
	end
	local mode = "auto"
	if kv.mode == "bound" then
		mode = "bound"
	end
	local sessions: { any } = {}
	if type(kv.sessions) == "table" then
		for _, s in pairs(kv.sessions) do
			if type(s) == "table" and tostring(s.chatId or "") ~= "" then
				table.insert(sessions, {
					chatId = tostring(s.chatId),
					chatType = tostring(s.chatType or ""),
					pane = tonumber(s.pane),
					sessionFile = tostring(s.ompSessionFile or s.sessionFile or ""),
					label = tostring(s.label or ""),
					cwd = tostring(s.cwd or ""),
					state = tostring(s.state or ""),
					online = s.online == true,
					lastUsedAt = tonumber(s.lastUsedAt),
					createdAt = tonumber(s.createdAt),
				})
			end
		end
	end
	table.sort(sessions, function(a, b)
		local am = tonumber(a.lastUsedAt) or 0
		local bm = tonumber(b.lastUsedAt) or 0
		if am ~= bm then
			return am > bm
		end
		return tostring(a.chatId) < tostring(b.chatId)
	end)
	return {
		bind = bind,
		chat = chat,
		status = status,
		pendingCount = pendingCount,
		lastChat = lastChat,
		stats = stats,
		bot = bot,
		mode = mode,
		paused = kv.paused == true,
		defaultCwd = tostring(kv.defaultCwd or ""),
		sessions = sessions,
		sessionCount = #sessions,
	}
end

function M.wechat_matches(agent: any, wx: any): boolean
	if type(agent) ~= "table" or type(wx) ~= "table" then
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
	return (tonumber(a.pane) or 0) < (tonumber(b.pane) or 0)
end

function M.sanitize_agents(list: any): { any }
	local out: { any } = {}
	if type(list) ~= "table" then
		return out
	end
	for _, raw in ipairs(list) do
		if type(raw) == "table" and tonumber(raw.pane) ~= nil then
			table.insert(out, {
				pane = tonumber(raw.pane),
				title = tostring(raw.title or ""),
				cwd = tostring(raw.cwd or ""),
				state = tostring(raw.state or ""),
				tab = raw.tab,
				omp_session_file = tostring(raw.omp_session_file or ""),
			})
		end
	end
	return out
end

function M.compute_snapshot(raw_agents: any, focused: any): any
	local gh_kv = M.read_sibling_kv("github-activity")
	local remote_kv = M.read_sibling_kv("remote-servers")
	local ssh_by_omp = M.load_remote(remote_kv)
	local wx = M.load_wechat()
	local lark = M.load_lark()
	local gh_bind = nil
	if type(gh_kv.bind) == "table" then
		gh_bind = gh_kv.bind
	end
	local gh_last = nil
	if type(gh_kv.lastTrigger) == "table" then
		gh_last = gh_kv.lastTrigger
	end
	local gh_pending = 0
	if type(gh_kv.pendingTriggers) == "table" then
		gh_pending = #gh_kv.pendingTriggers
	end

	-- In auto mode each Feishu chat maps to its own omp session; index those
	-- sessions by pane and session file so the config page can label them.
	local lark_mode = "auto"
	if type(lark) == "table" and lark.mode == "bound" then
		lark_mode = "bound"
	end
	local lark_auto_by_pane: any = {}
	local lark_auto_by_file: any = {}
	if lark_mode == "auto" and type(lark) == "table" and type(lark.sessions) == "table" then
		for _, s in ipairs(lark.sessions) do
			if type(s) == "table" then
				if tonumber(s.pane) ~= nil then
					lark_auto_by_pane[tonumber(s.pane)] = s
				end
				if tostring(s.sessionFile or "") ~= "" then
					lark_auto_by_file[tostring(s.sessionFile)] = s
				end
			end
		end
	end
	local matched_lark_auto: any = {}

	local agents: { any } = {}
	local matched_gh = false
	local matched_ssh: any = {}
	local matched_wx = false
	local matched_lark = false
	local list = raw_agents
	if type(list) ~= "table" then
		list = {}
	end
	for _, raw in ipairs(list) do
		if type(raw) == "table" then
			local pane = tonumber(raw.pane)
			local bindings: { any } = {}
			if gh_bind ~= nil and M.github_matches(raw, gh_bind) then
				matched_gh = true
				table.insert(bindings, {
					kind = "github",
					enabled = gh_bind.enabled == true,
					missing = gh_bind.missing == true,
				})
			end
			if pane ~= nil and ssh_by_omp[pane] ~= nil then
				local pair = ssh_by_omp[pane]
				matched_ssh[pane] = true
				table.insert(bindings, {
					kind = "ssh",
					terminal = pair.terminal,
					server = pair.server,
					serverId = pair.serverId,
				})
			end
			if lark_mode == "bound" and lark.bind ~= nil and M.lark_matches(raw, lark.bind) then
				matched_lark = true
				local lark_online = false
				if type(lark.status) == "table" and lark.status.online == true then
					lark_online = true
				end
				table.insert(bindings, {
					kind = "lark",
					enabled = lark.bind.enabled == true,
					missing = lark.bind.missing == true,
					online = lark_online,
					chatBound = lark.chat ~= nil,
					pending = lark.pendingCount or 0,
				})
			end
			if lark_mode == "auto" then
				local auto_s = nil
				if pane ~= nil and lark_auto_by_pane[pane] ~= nil then
					auto_s = lark_auto_by_pane[pane]
				elseif tostring(raw.omp_session_file or "") ~= ""
					and lark_auto_by_file[tostring(raw.omp_session_file)] ~= nil then
					auto_s = lark_auto_by_file[tostring(raw.omp_session_file)]
				end
				if auto_s ~= nil then
					matched_lark_auto[auto_s.chatId] = true
					local lark_online = type(lark.status) == "table" and lark.status.online == true
					table.insert(bindings, {
						kind = "lark",
						auto = true,
						enabled = lark.paused ~= true and lark_online,
						missing = false,
						online = lark_online,
						chatBound = true,
						chatId = tostring(auto_s.chatId),
						chatType = tostring(auto_s.chatType or ""),
						pending = lark.pendingCount or 0,
					})
				end
			end
			if wx ~= nil and M.wechat_matches(raw, wx) then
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
				focused = pane ~= nil and focused ~= nil and tonumber(focused) == pane,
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
	for omp_pane, pair in pairs(ssh_by_omp) do
		if not matched_ssh[omp_pane] then
			table.insert(stale, {
				kind = "ssh",
				ompPane = omp_pane,
				terminal = pair.terminal,
				server = pair.server,
			})
		end
	end
	if wx ~= nil and not matched_wx and (wx.pane ~= nil or (wx.sessionId ~= nil and wx.sessionId ~= "")) then
		table.insert(stale, { kind = "wechat", pane = wx.pane, sessionId = wx.sessionId })
	end
	if lark_mode == "bound" and lark.bind ~= nil and not matched_lark then
		table.insert(stale, {
			kind = "lark",
			pane = lark.bind.targetPane,
			label = lark.bind.label or lark.bind.cwd or ("pane " .. tostring(lark.bind.targetPane or "?")),
		})
	end

	local active_count = 0
	local bound_sessions = 0
	for _, agent in ipairs(agents) do
		if agent._bindings_count > 0 then
			bound_sessions = bound_sessions + 1
		end
		for _, b in ipairs(agent.bindings) do
			if b.kind == "github" then
				if b.enabled == true and b.missing ~= true then
					active_count = active_count + 1
				end
			elseif b.kind == "lark" then
				if b.enabled == true and b.missing ~= true and b.chatBound == true then
					active_count = active_count + 1
				end
			else
				active_count = active_count + 1
			end
		end
	end

	return {
		agents = agents,
		stale = stale,
		active_count = active_count,
		bound_sessions = bound_sessions,
		has_github = gh_bind ~= nil,
		gh_bind = gh_bind,
		gh_last = gh_last,
		gh_pending = gh_pending,
		ssh_by_omp = ssh_by_omp,
		wx = wx,
		has_lark = (lark_mode == "bound" and lark.bind ~= nil)
			or (lark_mode == "auto" and (tonumber(lark.sessionCount) or 0) > 0),
		lark = lark,
	}
end

function M.available_terminals(remote_kv: any, panes: any, agents: any): { any }
	local kv = remote_kv
	if type(kv) ~= "table" then
		kv = M.read_sibling_kv("remote-servers")
	end
	local agent_panes: any = {}
	local agent_by_pane: any = {}
	if type(agents) == "table" then
		for _, agent in ipairs(agents) do
			local pane = type(agent) == "table" and tonumber(agent.pane) or nil
			if pane ~= nil then
				agent_panes[pane] = true
				agent_by_pane[pane] = agent
			end
		end
	end
	local bound_by_term: any = {}
	for key, value in pairs(kv) do
		local term = tonumber(string.match(tostring(key), "^ai_omp:(%d+)$"))
		if term ~= nil and tonumber(value) ~= nil then
			bound_by_term[term] = tonumber(value)
		end
	end
	local servers = kv.servers
	local out: { any } = {}
	if type(panes) ~= "table" then
		return out
	end
	for _, pane_info in ipairs(panes) do
		if type(pane_info) == "table" then
			local pane = tonumber(pane_info.pane)
			if pane ~= nil and not agent_panes[pane] then
				local sid = kv["ssh_terminal_rev:" .. tostring(pane)]
				local program = tostring(pane_info.program or "")
				if sid ~= nil or program == "ssh" then
					local server = ""
					if sid ~= nil then
						server = M.server_name(servers, sid)
					end
					local title = tostring(pane_info.title or "")
					local cwd = tostring(pane_info.cwd or "")
					local name = server
					if name == "" then
						name = title
					end
					if name == "" then
						name = cwd
					end
					if name == "" then
						name = "SSH 终端"
					end
					local bound = bound_by_term[pane]
					local bound_label = nil
					if bound ~= nil then
						local agent = agent_by_pane[bound]
						if agent ~= nil then
							bound_label = M.agent_title(agent)
						else
							bound_label = "pane " .. tostring(bound)
						end
					end
					table.insert(out, {
						pane = pane,
						server = server,
						serverId = sid,
						label = name,
						detail = title,
						cwd = cwd,
						boundOmp = bound,
						boundLabel = bound_label,
					})
				end
			end
		end
	end
	table.sort(out, function(a, b)
		if tostring(a.label or "") ~= tostring(b.label or "") then
			return tostring(a.label or "") < tostring(b.label or "")
		end
		return (tonumber(a.pane) or 0) < (tonumber(b.pane) or 0)
	end)
	return out
end

-- Writes --------------------------------------------------------------------

local function write_github_kv(kv: any): (boolean, string?)
	return M.write_sibling_kv("github-activity", kv)
end

function M.bind_github(agent: any): (boolean, string?, string?)
	if type(agent) ~= "table" or tonumber(agent.pane) == nil then
		return false, "目标会话不在线", nil
	end
	local pane = tonumber(agent.pane)
	local title = M.agent_title(agent)
	local kv = M.read_sibling_kv("github-activity")
	kv.bind = {
		enabled = true,
		targetPane = pane,
		label = title,
		cwd = tostring(agent.cwd or ""),
		ompSessionFile = tostring(agent.omp_session_file or ""),
		boundAt = os.time(),
	}
	kv.pendingTriggers = {}
	local ok, err = write_github_kv(kv)
	if not ok then
		return false, "写入 github-activity 失败: " .. tostring(err), nil
	end
	return true, nil, title
end

function M.toggle_github(): (boolean, string?, boolean?, string?)
	local kv = M.read_sibling_kv("github-activity")
	local bind = kv.bind
	if type(bind) ~= "table" then
		return false, "没有可切换的 GitHub 绑定", nil, nil
	end
	local enable = not (bind.enabled == true)
	bind.enabled = enable
	if enable then
		bind.missing = nil
	end
	kv.bind = bind
	local ok, err = write_github_kv(kv)
	if not ok then
		return false, "写入 github-activity 失败: " .. tostring(err), nil, nil
	end
	return true, nil, enable, tostring(bind.label or ("pane " .. tostring(bind.targetPane or "?")))
end

function M.unbind_github(): (boolean, string?, boolean?)
	local kv = M.read_sibling_kv("github-activity")
	local had = kv.bind ~= nil or kv.pendingTriggers ~= nil
	kv.bind = nil
	kv.pendingTriggers = {}
	local ok, err = write_github_kv(kv)
	if not ok then
		return false, "写入 github-activity 失败: " .. tostring(err), false
	end
	return true, nil, had
end

function M.pair_ssh(omp_pane: any, terminal_pane: any): (boolean, string?)
	local omp = tonumber(omp_pane)
	local term = tonumber(terminal_pane)
	if omp == nil or term == nil then
		return false, "无效的会话或终端 pane"
	end
	local kv = M.read_sibling_kv("remote-servers")
	local to_delete: { string } = {}
	for key, value in pairs(kv) do
		local k = tostring(key)
		local t = tonumber(string.match(k, "^ai_omp:(%d+)$"))
		if t ~= nil and tonumber(value) == omp and t ~= term then
			table.insert(to_delete, k)
		end
		local op = tonumber(string.match(k, "^ai_omp_rev:(%d+)$"))
		if op ~= nil and op ~= omp and type(value) == "table" and tonumber(value.terminal) == term then
			table.insert(to_delete, k)
		end
	end
	for _, k in ipairs(to_delete) do
		kv[k] = nil
	end
	kv["ai_omp:" .. tostring(term)] = omp
	kv["ai_omp_rev:" .. tostring(omp)] = { terminal = term }
	local ok, err = M.write_sibling_kv("remote-servers", kv)
	if not ok then
		return false, "写入 remote-servers 失败: " .. tostring(err)
	end
	return true, nil
end

function M.unpair_ssh(omp_pane: any, pair: any): (boolean, string?, boolean?)
	local target = tonumber(omp_pane)
	if target == nil then
		return false, "无效的会话 pane", false
	end
	local kv = M.read_sibling_kv("remote-servers")
	local existed = false
	local rev = kv["ai_omp_rev:" .. tostring(target)]
	if type(rev) == "table" and tonumber(rev.terminal) ~= nil then
		local term = tonumber(rev.terminal)
		if kv["ai_omp:" .. tostring(term)] ~= nil then
			existed = true
		end
		kv["ai_omp:" .. tostring(term)] = nil
		existed = true
	end
	kv["ai_omp_rev:" .. tostring(target)] = nil
	if type(pair) == "table" and tonumber(pair.terminal) ~= nil then
		local term = tonumber(pair.terminal)
		local cur = tonumber(kv["ai_omp:" .. tostring(term)])
		if cur == nil or cur == target then
			if kv["ai_omp:" .. tostring(term)] ~= nil then
				existed = true
			end
			kv["ai_omp:" .. tostring(term)] = nil
		end
	end
	if not existed then
		return true, nil, false
	end
	local ok, err = M.write_sibling_kv("remote-servers", kv)
	if not ok then
		return false, "写入 remote-servers 失败: " .. tostring(err), false
	end
	return true, nil, true
end

function M.bind_lark(agent: any): (boolean, string?, string?)
	if type(agent) ~= "table" or tonumber(agent.pane) == nil then
		return false, "目标会话不在线", nil
	end
	local pane = tonumber(agent.pane)
	local title = M.agent_title(agent)
	local kv = M.read_sibling_kv("lark-bridge")
	kv.bind = {
		enabled = true,
		targetPane = pane,
		label = title,
		cwd = tostring(agent.cwd or ""),
		ompSessionFile = tostring(agent.omp_session_file or ""),
		boundAt = os.time() * 1000,
	}
	kv.pending = {}
	kv.inflight = nil
	local ok, err = M.write_sibling_kv("lark-bridge", kv)
	if not ok then
		return false, "写入 lark-bridge 失败: " .. tostring(err), nil
	end
	return true, nil, title
end

function M.toggle_lark(): (boolean, string?, boolean?, string?)
	local kv = M.read_sibling_kv("lark-bridge")
	if kv.mode ~= "bound" then
		local paused = not (kv.paused == true)
		kv.paused = paused
		local ok, err = M.write_sibling_kv("lark-bridge", kv)
		if not ok then
			return false, "写入 lark-bridge 失败: " .. tostring(err), nil, nil
		end
		return true, nil, not paused, "自动会话"
	end
	local bind = kv.bind
	if type(bind) ~= "table" then
		return false, "没有可切换的飞书绑定", nil, nil
	end
	local enable = not (bind.enabled == true)
	bind.enabled = enable
	if enable then
		bind.missing = nil
	end
	kv.bind = bind
	local ok, err = M.write_sibling_kv("lark-bridge", kv)
	if not ok then
		return false, "写入 lark-bridge 失败: " .. tostring(err), nil, nil
	end
	return true, nil, enable, tostring(bind.label or ("pane " .. tostring(bind.targetPane or "?")))
end

function M.set_lark_mode(mode: any): (boolean, string?)
	local next_mode = "auto"
	if tostring(mode or "") == "bound" then
		next_mode = "bound"
	end
	local kv = M.read_sibling_kv("lark-bridge")
	kv.mode = next_mode
	kv.pending = {}
	kv.inflight = nil
	local ok, err = M.write_sibling_kv("lark-bridge", kv)
	if not ok then
		return false, "写入 lark-bridge 失败: " .. tostring(err)
	end
	return true, nil
end

function M.unbind_lark(): (boolean, string?, boolean?)
	local kv = M.read_sibling_kv("lark-bridge")
	local had = kv.bind ~= nil or kv.pending ~= nil
	kv.bind = nil
	kv.pending = {}
	kv.inflight = nil
	local ok, err = M.write_sibling_kv("lark-bridge", kv)
	if not ok then
		return false, "写入 lark-bridge 失败: " .. tostring(err), false
	end
	return true, nil, had
end

function M.bind_lark_chat(chatId: any, chatType: any?): (boolean, string?)
	local cid = tostring(chatId or "")
	if cid == "" then
		return false, "缺少飞书聊天 ID"
	end
	local kv = M.read_sibling_kv("lark-bridge")
	local ctype = tostring(chatType or "")
	if ctype == "" and type(kv.lastChat) == "table" and tostring(kv.lastChat.chatId or "") == cid then
		ctype = tostring(kv.lastChat.chatType or "")
	end
	kv.chat = {
		chatId = cid,
		chatType = ctype,
		boundAt = os.time() * 1000,
	}
	kv.pending = {}
	kv.inflight = nil
	local ok, err = M.write_sibling_kv("lark-bridge", kv)
	if not ok then
		return false, "写入 lark-bridge 失败: " .. tostring(err)
	end
	return true, nil
end

function M.unmap_lark_session(chatId: any): (boolean, string?, boolean?)
	local cid = tostring(chatId or "")
	if cid == "" then
		return false, "缺少飞书聊天 ID", false
	end
	local kv = M.read_sibling_kv("lark-bridge")
	if type(kv.sessions) ~= "table" or kv.sessions[cid] == nil then
		return true, nil, false
	end
	kv.sessions[cid] = nil
	local ok, err = M.write_sibling_kv("lark-bridge", kv)
	if not ok then
		return false, "写入 lark-bridge 失败: " .. tostring(err), false
	end
	return true, nil, true
end

function M.unbind_lark_chat(): (boolean, string?, boolean?)
	local kv = M.read_sibling_kv("lark-bridge")
	local had = kv.chat ~= nil
	kv.chat = nil
	kv.pending = {}
	kv.inflight = nil
	local ok, err = M.write_sibling_kv("lark-bridge", kv)
	if not ok then
		return false, "写入 lark-bridge 失败: " .. tostring(err), false
	end
	return true, nil, had
end

return M
