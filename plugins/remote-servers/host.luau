--!nonstrict
-- Host half: inventory, SSH health checks and diagnostics, the manager block,
-- and the quick-connect widget. Terminal tabs are opened by the window half
-- through the tern-remote-servers: link scheme.

local servers = require("./servers")
local ui = tern.ui

local BLOCK_KIND = servers.BLOCK_KIND
local LIST_PREFIX = "main.results."
local HEALTH_TTL = 300
local CHECK_TIMEOUT_MS = 9000
local DIAG_TIMEOUT_MS = 30000

local blocks: { [number]: any } = {}
local checking: { [string]: boolean } = {}
local diagRunning: { [string]: boolean } = {}

local FORM_FIELDS = { "address", "name", "key", "note" }
local FORM_IDS = {
	address = "layer.form.f-address.address",
	name = "layer.form.f-name.name",
	key = "layer.form.f-key.key",
	note = "layer.form.f-note.note",
}
local FORM_LIMITS = { address = 300, name = 80, key = 300, note = 200 }

-- Utils ---------------------------------------------------------------------

local function set_key(node, key)
	local p = node.p or {}
	p.key = key
	node.p = p
	return node
end

local function trim(s: any): string
	return servers.trim(s)
end

local function fmt_time(ts: any): string
	local n = tonumber(ts)
	if not n then
		return "—"
	end
	local now = os.date("*t")
	local t = os.date("*t", n)
	if now.year == t.year and now.month == t.month and now.day == t.day then
		return os.date("%H:%M", n)
	end
	return os.date("%m-%d %H:%M", n)
end

local function error_summary(result: any): string
	if result and result.timed_out then
		return "连接超时"
	end
	local raw = ""
	if result then
		raw = tostring(result.stderr or "")
		if trim(raw) == "" then
			raw = tostring(result.stdout or "")
		end
	end
	local cleaned = servers.clean_log(raw)
	local kept: { string } = {}
	for line in string.gmatch(cleaned, "[^\n]+") do
		local t = trim(line)
		if t ~= "" and not string.find(t, "Warning: Permanently added", 1, true) then
			table.insert(kept, t)
		end
	end
	local msg = table.concat(kept, " · ")
	if msg == "" then
		if result and result.status == 0 then
			return "无输出"
		end
		return "退出码 " .. tostring(result and result.status or "?")
	end
	if string.find(msg, "Host key verification failed", 1, true) then
		return "主机指纹未确认，请先点「连接」完成首次确认"
	elseif string.find(msg, "Permission denied", 1, true) then
		return "认证失败，请检查私钥路径、权限或 ssh-agent"
	elseif string.find(msg, "Connection refused", 1, true) then
		return "连接被拒绝，端口未开放或 SSH 服务未启动"
	elseif string.find(msg, "No route to host", 1, true) or string.find(msg, "Network is unreachable", 1, true) then
		return "网络不可达，请检查地址或网络"
	end
	return servers.tail(msg, 220)
end

local function refresh_all()
	for pane, st in pairs(blocks) do
		if not st.retired then
			pcall(function()
				st.cx:render()
			end)
		end
	end
	pcall(tern.chrome.refresh)
end

local function set_message(state, tone: string, text: string?)
	if state then
		if text and text ~= "" then
			state.message = { tone = tone, text = servers.tail(text, 200) }
		else
			state.message = nil
		end
	end
end

local function toast(cx, tone: string, text: string, sub: string?)
	if cx then
		pcall(function()
			cx:toast(tone, text, sub)
		end)
	end
end

local function clear_focus(cx)
	if cx then
		pcall(function()
			cx:frame({ { "focus", tern.json.null } })
		end)
	end
end

local function focus_search(state, cx)
	state.searching = true
	state.pendingDelete = nil
	if cx then
		pcall(function()
			cx:frame({ { "focus", "main.search" } })
		end)
	end
end

local function focus_form(state, cx, field: string, delay: number?)
	if not state.form then
		return
	end
	state.form.focus = field
	local id = FORM_IDS[field] or FORM_IDS.address
	local function send()
		if state.form and state.form.focus == field then
			pcall(function()
				cx:frame({ { "focus", id } })
			end)
		end
	end
	if delay and delay > 0 then
		tern.timer(delay, send)
	else
		send()
	end
end

-- State and KV helpers ------------------------------------------------------

local function update_health(id: string, entry: any)
	local map = servers.health()
	if entry == nil then
		map[id] = nil
	else
		map[id] = entry
	end
	servers.save_health(map)
end

local function update_diag(id: string, entry: any)
	local map = servers.diag()
	if entry == nil then
		map[id] = nil
	else
		map[id] = entry
	end
	servers.save_diag(map)
end

local function filtered_list(state)
	local list = servers.all()
	local q = string.lower(trim(state and state.query or ""))
	if q == "" then
		return list
	end
	local out: { any } = {}
	for _, s in ipairs(list) do
		local hay = table.concat({
			tostring(s.name or ""),
			tostring(s.host or ""),
			tostring(s.user or ""),
			servers.address(s),
			tostring(s.note or ""),
		}, "\n")
		if string.find(string.lower(hay), q, 1, true) then
			table.insert(out, s)
		end
	end
	return out
end

local function sync_selection_with_query(state)
	state.pendingDelete = nil
	local visible = filtered_list(state)
	if #visible == 0 then
		return
	end
	for _, s in ipairs(visible) do
		if s.id == state.selectedId then
			return
		end
	end
	state.selectedId = visible[1].id
end

local function selected_server(state)
	local list = filtered_list(state)
	local s = nil
	if state.selectedId then
		s = servers.find(list, state.selectedId)
	end
	if not s then
		s = list[1]
		state.selectedId = s and s.id or nil
	end
	return s
end

local function move_selection(state, delta: number)
	local list = filtered_list(state)
	if #list == 0 then
		return false
	end
	local cur = 1
	for i, s in ipairs(list) do
		if s.id == state.selectedId then
			cur = i
			break
		end
	end
	cur = math.clamp(cur + delta, 1, #list)
	state.selectedId = list[cur].id
	state.pendingDelete = nil
	return true
end

local function status_info(server, health_entry)
	local h = health_entry
	if type(h) ~= "table" then
		return {
			state = "unknown",
			text = "未检测",
			tone = "muted",
			cardTone = "muted",
		}
	end
	if h.state == "online" then
		local latency = tonumber(h.latencyMs)
		local text = "在线"
		if latency then
			text = text .. " · " .. tostring(math.floor(latency)) .. "ms"
		end
		return {
			state = "online",
			text = text,
			short = "在线",
			tone = "success",
			cardTone = "ok",
			latencyMs = latency,
			hostname = h.hostname,
			kernel = h.kernel,
			checkedAt = h.checkedAt,
		}
	elseif h.state == "offline" then
		return {
			state = "offline",
			text = "离线",
			short = "离线",
			tone = "error",
			cardTone = "error",
			error = h.error,
			checkedAt = h.checkedAt,
		}
	elseif h.state == "checking" then
		return {
			state = "checking",
			text = "检测中…",
			short = "检测中",
			tone = "warning",
			cardTone = "warn",
		}
	end
	return {
		state = "unknown",
		text = "未检测",
		short = "未检测",
		tone = "muted",
		cardTone = "muted",
		checkedAt = h.checkedAt,
	}
end

-- Health checks -------------------------------------------------------------

local function check_server(server, start_refresh: boolean?)
	local id = server.id
	if checking[id] then
		return false
	end
	if tern.runtime.os == "ios" then
		update_health(id, { state = "offline", error = "iOS 上无法运行 SSH 检测", checkedAt = os.time() })
		refresh_all()
		return false
	end
	checking[id] = true
	update_health(id, { state = "checking", startedAt = os.time() })
	local started = tern.now()
	local argv = servers.ssh_probe_argv(server)
	table.insert(argv, "sh")
	table.insert(argv, "-s")

	local ok, err = pcall(tern.process.run, argv, {
		stdin = servers.PROBE_SCRIPT,
		timeout_ms = CHECK_TIMEOUT_MS,
	}, function(result)
		checking[id] = false
		if servers.by_id(id) == nil then
			update_health(id, nil)
			refresh_all()
			return
		end
		local latency = math.max(0, math.floor(tern.now() - started))
		if result.status == 0 and not result.timed_out then
			local lines: { string } = {}
			for line in string.gmatch(servers.clean_log(result.stdout or ""), "[^\n]+") do
				table.insert(lines, trim(line))
				if #lines >= 2 then
					break
				end
			end
			update_health(id, {
				state = "online",
				latencyMs = latency,
				hostname = lines[1] or "",
				kernel = lines[2] or "",
				checkedAt = os.time(),
			})
		else
			update_health(id, {
				state = "offline",
				error = error_summary(result),
				latencyMs = latency,
				checkedAt = os.time(),
			})
		end
		refresh_all()
	end)
	if not ok then
		checking[id] = false
		update_health(id, {
			state = "offline",
			error = "无法启动 ssh：" .. tostring(err),
			checkedAt = os.time(),
		})
		refresh_all()
		return false
	end
	if start_refresh ~= false then
		refresh_all()
	end
	return true
end

local function refresh_all_health(force: boolean?)
	local list = servers.all()
	local health = servers.health()
	local now = os.time()
	local started_any = false
	for _, s in ipairs(list) do
		if not checking[s.id] then
			local h = health[s.id]
			local stale = force
				or type(h) ~= "table"
				or h.state == "unknown"
				or (h.state == "checking" and now - (tonumber(h.startedAt) or 0) > 30)
				or (h.state ~= "checking" and now - (tonumber(h.checkedAt) or 0) > HEALTH_TTL)
			if stale then
				if check_server(s, false) then
					started_any = true
				end
			end
		end
	end
	if started_any or force then
		refresh_all()
	end
end

-- Diagnostics ---------------------------------------------------------------

local ai_seq = 0
local AI_BAR_MAX = 1000

local function write_ai_context_file(server, kind: string, cx, extra: string?): string?
	local d = servers.diag()[server.id]
	local has_output = type(d) == "table" and type(d.output) == "string" and d.output ~= ""
	if kind == "diagnostic" and not has_output then
		toast(cx, "error", "暂无诊断输出", "请先运行诊断")
		return nil
	end
	local dir = tern.plugin.data .. "/ai"
	pcall(tern.fs.mkdir, dir)
	ai_seq += 1
	local path = dir .. "/" .. tostring(server.id) .. "-" .. tostring(math.floor(tern.now())) .. "-" .. tostring(ai_seq) .. ".md"
	local text = servers.ai_context(server, servers.health()[server.id], d, kind)
	if extra and extra ~= "" then
		text = text .. extra
	end
	local ok, err = pcall(tern.fs.write, path, text)
	if not ok then
		toast(cx, "error", "无法写入 AI 上下文", tostring(err))
		return nil
	end
	return path
end

local function open_ai(server, kind: string, mode: string, cx)
	local path = write_ai_context_file(server, kind, cx)
	if not path then
		return nil
	end
	cx:open(servers.ai_link(server.id, mode, kind, path))
	return path
end

local function submit_ai_bar(state, cx)
	local server = servers.by_id(state.serverId)
	if not server then
		state.notice = { tone = "error", text = "服务器已被删除" }
		return
	end
	local question = trim(state.text)
	if question == "" then
		state.notice = { tone = "error", text = "先输入问题" }
		return
	end
	local path = write_ai_context_file(server, "terminal", cx, "\n## 用户问题\n\n" .. question .. "\n")
	if not path then
		state.notice = { tone = "error", text = "无法写入 AI 上下文" }
		return
	end
	state.text = ""
	state.focused = false
	state.notice = { tone = "info", text = "已发送：" .. servers.single_line(question, 36) }
	cx:open(servers.ai_link(server.id, "beside", "terminal", path, state.terminalPane, cx.pane))
end

local function run_diag(server, state)
	local id = server.id
	if diagRunning[id] then
		return false
	end
	if tern.runtime.os == "ios" then
		update_diag(id, {
			state = "error",
			error = "iOS 上无法运行 SSH 诊断",
			ranAt = os.time(),
		})
		refresh_all()
		return false
	end
	diagRunning[id] = true
	update_diag(id, { state = "running", startedAt = os.time(), output = "" })
	if state then
		state.showDiagId = id
		state.pendingDelete = nil
	end
	refresh_all()

	local started = tern.now()
	local argv = servers.ssh_probe_argv(server)
	table.insert(argv, "sh")
	table.insert(argv, "-s")

	local ok, err = pcall(tern.process.run, argv, {
		stdin = servers.DIAG_SCRIPT,
		timeout_ms = DIAG_TIMEOUT_MS,
	}, function(result)
		diagRunning[id] = false
		if servers.by_id(id) == nil then
			update_diag(id, nil)
			refresh_all()
			return
		end
		local duration = math.max(0, math.floor(tern.now() - started))
		local stdout = servers.clean_log(result.stdout or "")
		local stderr = servers.clean_log(result.stderr or "")
		local output = stdout
		if stderr ~= "" then
			output = output .. (if output ~= "" then "\n" else "") .. stderr
		end
		local entry: any = {
			state = "done",
			output = servers.tail(output, 24000),
			exitStatus = result.status,
			durationMs = duration,
			ranAt = os.time(),
		}
		if result.timed_out then
			entry.state = "error"
			entry.error = "诊断超时（30 秒）"
		elseif result.status ~= 0 then
			entry.state = "error"
			if trim(stdout) == "" then
				entry.error = error_summary(result)
			else
				entry.error = "远端命令退出码 " .. tostring(result.status)
			end
		end
		update_diag(id, entry)
		refresh_all()
	end)
	if not ok then
		diagRunning[id] = false
		update_diag(id, {
			state = "error",
			error = "无法启动 ssh：" .. tostring(err),
			ranAt = os.time(),
		})
		refresh_all()
		return false
	end
	return true
end

-- Inventory operations ------------------------------------------------------

local function cleanup_stale_state()
	local health = servers.health()
	local changed = false
	for id, h in pairs(health) do
		if type(h) == "table" and h.state == "checking" then
			h.state = "unknown"
			h.startedAt = nil
			changed = true
		end
	end
	if changed then
		servers.save_health(health)
	end
	local diag = servers.diag()
	local dchanged = false
	for id, d in pairs(diag) do
		if type(d) == "table" and d.state == "running" then
			d.state = "error"
			d.error = "诊断在插件重载时中断，请重新运行"
			d.ranAt = d.ranAt or os.time()
			dchanged = true
		end
	end
	if dchanged then
		servers.save_diag(diag)
	end
end

local function delete_server(state, cx, id: string)
	local list = servers.all()
	local target = servers.find(list, id)
	if not target then
		return
	end
	local kept: { any } = {}
	for _, s in ipairs(list) do
		if s.id ~= id then
			table.insert(kept, s)
		end
	end
	servers.save_all(kept)
	update_health(id, nil)
	update_diag(id, nil)
	state.pendingDelete = nil
	if state.showDiagId == id then
		state.showDiagId = nil
	end
	if state.selectedId == id then
		state.selectedId = kept[1] and kept[1].id or nil
	end
	set_message(state, "success", "已删除 " .. (target.name or target.host))
	toast(cx, "success", "已删除服务器", target.name or target.host)
	refresh_all()
end

local function open_form(state, cx, mode: string, server: any?)
	if mode == "edit" and server then
		state.form = {
			mode = "edit",
			id = server.id,
			address = servers.address(server),
			name = tostring(server.name or ""),
			key = tostring(server.identityFile or ""),
			note = tostring(server.note or ""),
			focus = "address",
			error = nil,
		}
	else
		state.form = {
			mode = "add",
			id = nil,
			address = "",
			name = "",
			key = "",
			note = "",
			focus = "address",
			error = nil,
		}
	end
	state.pendingDelete = nil
	state.showDiagId = nil
	focus_form(state, cx, "address", 60)
end

local function close_form(state, cx)
	state.form = nil
	clear_focus(cx)
end

local function save_form(state, cx)
	local f = state.form
	if not f then
		return
	end
	local parsed, perr = servers.parse_address(f.address)
	if not parsed then
		f.error = perr or "连接地址无效"
		focus_form(state, cx, "address")
		return
	end
	local identity = servers.single_line(f.key or "", 300)
	if string.find(identity, "%c", 1) then
		f.error = "私钥路径包含控制字符"
		focus_form(state, cx, "key")
		return
	end
	local name = servers.single_line(f.name or "", 80)
	if name == "" then
		name = parsed.host
	end
	local note = servers.single_line(f.note or "", 200)
	local list = servers.all()
	for _, s in ipairs(list) do
		if s.id ~= f.id
			and tostring(s.user or "root") == parsed.user
			and tostring(s.host or "") == parsed.host
			and tonumber(s.port or 22) == parsed.port then
			f.error = "已存在相同地址的服务器：" .. tostring(s.name or s.host)
			focus_form(state, cx, "address")
			return
		end
	end
	local server: any
	if f.mode == "edit" and f.id then
		server = servers.find(list, f.id)
		if not server then
			f.error = "要编辑的服务器已不存在"
			return
		end
		server.name = name
		server.user = parsed.user
		server.host = parsed.host
		server.port = parsed.port
		server.identityFile = identity
		server.note = note
	else
		server = {
			id = servers.next_id(list),
			name = name,
			user = parsed.user,
			host = parsed.host,
			port = parsed.port,
			identityFile = identity,
			note = note,
			createdAt = os.time(),
		}
		table.insert(list, server)
	end
	servers.save_all(list)
	update_health(server.id, nil)
	state.selectedId = server.id
	state.form = nil
	clear_focus(cx)
	state.message = { tone = "success", text = (if f.mode == "edit" then "已保存 " else "已添加 ") .. name }
	toast(cx, "success", if f.mode == "edit" then "已保存服务器" else "已添加服务器", servers.address(server))
	check_server(server, false)
	refresh_all()
end

local function import_ssh_config(state, cx)
	local home = servers.home()
	local path = if home ~= "" then home .. "/.ssh/config" else "~/.ssh/config"
	local okRead, text = pcall(tern.fs.read, path, 512 * 1024)
	if not okRead or type(text) ~= "string" then
		local msg = "读取 ~/.ssh/config 失败：" .. tostring(text)
		set_message(state, "error", msg)
		toast(cx, "error", "导入失败", msg)
		refresh_all()
		return
	end
	local default_user = tern.getenv("USER") or tern.getenv("USERNAME") or "root"
	local candidates = servers.parse_ssh_config(text, default_user)
	local list = servers.all()
	local existing: { [string]: boolean } = {}
	for _, s in ipairs(list) do
		existing[tostring(s.user or "root") .. "@" .. tostring(s.host or "") .. ":" .. tostring(tonumber(s.port) or 22)] = true
	end
	local added: { any } = {}
	for _, c in ipairs(candidates) do
		local key = c.user .. "@" .. c.host .. ":" .. tostring(c.port)
		if not existing[key] then
			existing[key] = true
			c.id = servers.next_id(list)
			c.createdAt = os.time()
			table.insert(list, c)
			table.insert(added, c)
		end
	end
	if #added == 0 then
		set_message(state, "info", "没有发现新的 Host（已存在的地址不会重复导入）")
		toast(cx, "info", "没有新的服务器", "~/.ssh/config 中的地址已在列表中")
		refresh_all()
		return
	end
	servers.save_all(list)
	state.selectedId = added[1].id
	set_message(state, "success", "已从 ~/.ssh/config 导入 " .. tostring(#added) .. " 台服务器")
	toast(cx, "success", "已导入 " .. tostring(#added) .. " 台服务器", added[1].name or added[1].host)
	for _, c in ipairs(added) do
		check_server(c, false)
	end
	refresh_all()
end

-- Form helpers --------------------------------------------------------------

local function form_cycle(state, cx, delta: number)
	local f = state.form
	if not f then
		return
	end
	local cur = 1
	for i, name in ipairs(FORM_FIELDS) do
		if name == f.focus then
			cur = i
			break
		end
	end
	local next_i = ((cur - 1 + delta) % #FORM_FIELDS) + 1
	focus_form(state, cx, FORM_FIELDS[next_i])
end

local function form_input(state, key)
	local f = state.form
	if not f then
		return false
	end
	local field = f.focus or "address"
	local name = key.name or ""
	local text = key.text
	local ctrl, alt, meta = key.ctrl, key.alt, key.meta
	local modded = ctrl or alt or meta

	if name == "escape" then
		close_form(state, state.cx)
		return true
	elseif name == "tab" then
		form_cycle(state, state.cx, if key.shift then -1 else 1)
		return true
	elseif name == "enter" then
		save_form(state, state.cx)
		return true
	elseif name == "backspace" then
		if ctrl or meta then
			f[field] = ""
		else
			f[field] = servers.drop_last(f[field] or "")
		end
		f.error = nil
		return true
	elseif name == "paste" then
		local pasted = string.gsub(text or "", "[\r\n]+", " ")
		if pasted ~= "" then
			f[field] = servers.tail((f[field] or "") .. pasted, FORM_LIMITS[field] or 200)
			f.error = nil
		end
		return true
	end

	if modded then
		if (meta or ctrl) and name == "u" then
			f[field] = ""
			f.error = nil
			return true
		end
		return false
	end
	if type(text) == "string" and text ~= "" then
		local typed = string.gsub(text, "[\r\n]+", " ")
		f[field] = servers.tail((f[field] or "") .. typed, FORM_LIMITS[field] or 200)
		f.error = nil
		return true
	end
	return false
end

-- Views ---------------------------------------------------------------------

local function list_lines(cx, extra: number): number
	return math.max(4, math.floor((cx.rows - 17 - (extra or 0)) * 0.70))
end

local function detail_view(state, server, health, diag, cx)
	local info = status_info(server, health[server.id])
	local d = diag[server.id]
	local body: { any } = {}

	local status_spans: { any } = {}
	if info.state == "online" then
		table.insert(status_spans, ui.span("● 在线", "success"))
		local parts: { string } = {}
		if info.latencyMs then
			table.insert(parts, tostring(math.floor(info.latencyMs)) .. " ms")
		end
		if info.hostname and info.hostname ~= "" then
			table.insert(parts, info.hostname)
		end
		if info.kernel and info.kernel ~= "" then
			table.insert(parts, info.kernel)
		end
		if #parts > 0 then
			table.insert(status_spans, ui.span("  ·  " .. table.concat(parts, " · "), "muted"))
		end
	elseif info.state == "offline" then
		table.insert(status_spans, ui.span("● 离线", "error"))
		if info.error and info.error ~= "" then
			table.insert(status_spans, ui.span("  ·  " .. servers.single_line(info.error, 120), "muted"))
		end
	elseif info.state == "checking" then
		table.insert(status_spans, ui.span("● 检测中…", "warning"))
	else
		table.insert(status_spans, ui.span("● 未检测", "muted"))
	end
	table.insert(body, set_key(ui.text(status_spans), "status"))

	if server.note and server.note ~= "" then
		table.insert(body, set_key(ui.text({
			ui.span("备注：", "muted"),
			ui.span(server.note),
		}), "note"))
	end

	if type(d) == "table" then
		if d.state == "running" then
			table.insert(body, set_key(ui.node("row", { gap = "sm" }, {
				ui.node("icon", { name = "stethoscope", tone = "accent" }),
				ui.text({ ui.span("诊断进行中…", "warning") }),
			}), "diag-running"))
		elseif d.state == "done" then
			table.insert(body, set_key(ui.text({
				ui.span("上次诊断：", "muted"),
				ui.span("成功", "success"),
				ui.span(" · " .. fmt_time(d.ranAt) .. (if d.durationMs then " · " .. tostring(math.floor(d.durationMs)) .. " ms" else ""), "muted"),
			}), "diag-sum"))
		elseif d.state == "error" then
			table.insert(body, set_key(ui.text({
				ui.span("上次诊断：", "muted"),
				ui.span(d.error or "失败", "error"),
				ui.span(" · " .. fmt_time(d.ranAt), "muted"),
			}), "diag-sum"))
		end
	end

	if state.pendingDelete == server.id then
		table.insert(body, set_key(ui.text({
			ui.span("确定删除 ", "warning"),
			ui.span(server.name or server.host, "strong"),
			ui.span("？只移除列表，不会断开现有 SSH 会话。", "warning"),
		}), "confirm"))
		table.insert(body, set_key(ui.row({
			ui.button("确认删除", {
				icon = "trash",
				variant = "danger",
				keys = { "y" },
				actions = { click = "delete-confirm" },
			}),
			ui.button("取消", {
				variant = "quiet",
				keys = { "esc" },
				actions = { click = "delete-cancel" },
			}),
		}), "confirm-actions"))
	else
		local diagBusy = diagRunning[server.id] == true or (type(d) == "table" and d.state == "running")
		local checkingNow = checking[server.id] == true or info.state == "checking"
		local primary = set_key(ui.row({
			ui.button("连接", {
				icon = "terminal",
				variant = "primary",
				keys = { "enter" },
				actions = { click = "connect" },
			}),
			ui.button("分屏", {
				icon = "split",
				keys = { "s" },
				actions = { click = "split" },
			}),
			ui.button("诊断", {
				icon = "stethoscope",
				keys = { "d" },
				disabled = diagBusy and "诊断进行中" or false,
				actions = { click = "diag" },
			}),
			ui.button("检测", {
				icon = "activity",
				keys = { "t" },
				disabled = checkingNow and "检测中" or false,
				actions = { click = "test" },
			}),
			ui.button("AI 命令", {
				icon = "sparkle",
				keys = { "g" },
				title = "让 AI 生成复杂命令并解释风险",
				actions = { click = "ai-command" },
			}),
		}), "primary-actions")
		table.insert(body, primary)

		local secondary_items: { any } = {
			ui.button("复制命令", {
				icon = "copy",
				size = "sm",
				variant = "quiet",
				actions = { click = "copy" },
			}),
			ui.button("编辑", {
				icon = "pen",
				size = "sm",
				variant = "quiet",
				keys = { "e" },
				actions = { click = "edit" },
			}),
			ui.button("删除", {
				icon = "trash",
				size = "sm",
				variant = "quiet",
				keys = { "x" },
				actions = { click = "delete" },
			}),
		}
		if type(d) == "table" and (d.state == "done" or (d.state == "error" and d.output and d.output ~= "")) then
			table.insert(secondary_items, 1, ui.button("诊断结果", {
				icon = "doc",
				size = "sm",
				variant = "quiet",
				actions = { click = "diag-open" },
			}))
			table.insert(secondary_items, 2, ui.button("AI 排查", {
				icon = "sparkle",
				size = "sm",
				variant = "quiet",
				title = "把诊断结果发给 AI 分析",
				actions = { click = "ai-diag" },
			}))
		end
		table.insert(body, set_key(ui.row(secondary_items), "secondary-actions"))
	end

	local card = ui.node("card", {
		key = "detail",
		icon = "server",
		head = { ui.span(server.name or server.host or "服务器", "strong") },
		meta = servers.address(server),
	}, body)
	return card
end

local function form_view(state)
	local f = state.form
	if not f then
		return nil
	end
	local editing = f.mode == "edit"
	local overlay = ui.node("overlay", {
		key = "form",
		anchor = "top",
		size = "md",
		modal = true,
		icon = if editing then "pen" else "server",
		head = if editing then "编辑服务器" else "添加服务器",
		meta = "Enter 保存 · Tab 切换 · Esc 取消",
		["end"] = "layer.form.end",
		foot = "layer.form.foot",
		actions = { outside = "form-cancel" },
	}, {
		ui.node("row", { key = "end", gap = "sm" }, {
			ui.button("", {
				key = "close",
				icon = "x",
				variant = "quiet",
				title = "关闭",
				aria = "关闭",
				actions = { click = "form-cancel" },
			}),
		}),
		ui.node("field", {
			key = "f-address",
			label = "连接地址",
			hint = "user@host[:port]；不写用户时默认 root",
			required = true,
			error = f.error,
		}, {
			ui.node("input", {
				key = "address",
				text = f.address,
				cursor = servers.utf16_len(f.address),
				placeholder = "root@203.0.113.10 或 203.0.113.10:22",
				icon = "server",
			}),
		}),
		ui.node("field", {
			key = "f-name",
			label = "显示名称",
			hint = "留空则使用主机地址",
		}, {
			ui.node("input", {
				key = "name",
				text = f.name,
				cursor = servers.utf16_len(f.name),
				placeholder = "例如：生产机 / 阿里云",
			}),
		}),
		ui.node("field", {
			key = "f-key",
			label = "私钥文件（可选）",
			hint = "例如 ~/.ssh/id_ed25519；留空使用默认密钥或 ssh-agent",
		}, {
			ui.node("input", {
				key = "key",
				text = f.key,
				cursor = servers.utf16_len(f.key),
				placeholder = "~/.ssh/id_ed25519",
				icon = "key",
			}),
		}),
		ui.node("field", {
			key = "f-note",
			label = "备注（可选）",
		}, {
			ui.node("input", {
				key = "note",
				text = f.note,
				cursor = servers.utf16_len(f.note),
				placeholder = "用途、环境等",
			}),
		}),
		ui.node("row", { key = "foot", gap = "sm" }, {
			ui.button("取消", {
				key = "cancel",
				variant = "quiet",
				keys = { "esc" },
				actions = { click = "form-cancel" },
			}),
			ui.button(if editing then "保存" else "添加", {
				key = "save",
				icon = "check",
				variant = "primary",
				keys = { "enter" },
				actions = { click = "form-save" },
			}),
		}),
	})
	return ui.col({ overlay })
end

local function diag_view(state, server)
	local id = state.showDiagId
	if not id then
		return nil
	end
	local d = servers.diag()[id]
	local head_spans: { any } = {
		ui.span("诊断 · ", "strong"),
		ui.span(server.name or server.host or id),
	}
	local meta = servers.address(server)
	if type(d) == "table" then
		if d.state == "running" then
			meta = "运行中…"
		else
			local parts: { string } = {}
			if d.ranAt then
				table.insert(parts, fmt_time(d.ranAt))
			end
			if d.durationMs then
				table.insert(parts, tostring(math.floor(d.durationMs)) .. " ms")
			end
			if d.exitStatus ~= nil then
				table.insert(parts, "退出码 " .. tostring(d.exitStatus))
			end
			if #parts > 0 then
				meta = table.concat(parts, " · ")
			end
		end
	end

	local body: { any } = {}
	local has_output = false
	if type(d) ~= "table" then
		table.insert(body, ui.text({ ui.span("尚未运行诊断。", "muted") }))
	elseif d.state == "running" then
		table.insert(body, ui.node("row", { gap = "sm" }, {
			ui.node("spinner", { style = "dots" }),
			ui.text({ ui.span("正在收集系统信息…", "muted") }),
		}))
		table.insert(body, ui.text({ ui.span("ssh " .. servers.address(server), "path") }))
	else
		has_output = type(d.output) == "string" and d.output ~= ""
		if d.state == "error" and d.error and d.error ~= "" then
			table.insert(body, ui.text({ ui.span(d.error, "error") }))
		end
		if has_output then
			table.insert(body, ui.code(d.output))
		elseif d.state ~= "error" then
			table.insert(body, ui.text({ ui.span("没有输出。", "muted") }))
		end
	end

	local running = type(d) == "table" and d.state == "running"
	local children: { any } = {
		ui.node("row", { key = "end", gap = "sm" }, {
			ui.button("", {
				key = "close",
				icon = "x",
				variant = "quiet",
				title = "关闭",
				aria = "关闭",
				actions = { click = "diag-close" },
			}),
		}),
	}
	for _, node in ipairs(body) do
		table.insert(children, node)
	end
	table.insert(children, ui.node("row", { key = "foot", gap = "sm" }, {
		ui.button("问 AI", {
			key = "ai",
			icon = "sparkle",
			variant = "primary",
			keys = { "a" },
			disabled = (not has_output or running) and "诊断完成后可用" or false,
			title = "把诊断和当前 SSH 终端上下文交给 AI 排查",
			actions = { click = "diag-ai" },
		}),
		ui.button("AI 分屏", {
			key = "ai-split",
			icon = "split",
			variant = "quiet",
			disabled = (not has_output or running) and "诊断完成后可用" or false,
			title = "在分屏中打开 AI 排查",
			actions = { click = "diag-ai-split" },
		}),
		ui.button("复制输出", {
			key = "copy",
			icon = "copy",
			variant = "quiet",
			size = "sm",
			disabled = not has_output and "暂无输出" or false,
			actions = { click = "diag-copy" },
		}),
		ui.button("重新诊断", {
			key = "rerun",
			icon = "repeat",
			keys = { "r" },
			disabled = running and "诊断进行中" or false,
			actions = { click = "diag-rerun" },
		}),
		ui.button("关闭", {
			key = "done",
			icon = "check",
			variant = "quiet",
			keys = { "esc" },
			actions = { click = "diag-close" },
		}),
	}))
	local overlay = ui.node("overlay", {
		key = "diag",
		side = "right",
		size = 0.62,
		variant = "inset",
		icon = "stethoscope",
		head = head_spans,
		meta = meta,
		["end"] = "layer.diag.end",
		foot = "layer.diag.foot",
		actions = { outside = "diag-close" },
	}, children)
	return ui.col({ overlay })
end

local function main_view(state, cx)
	local all = servers.all()
	local query = trim(state.query or "")
	local list = filtered_list(state)
	local health = servers.health()
	local diag = servers.diag()
	local selected = selected_server(state)
	local online, offline, checking_n = 0, 0, 0
	for _, s in ipairs(list) do
		local st = status_info(s, health[s.id])
		if st.state == "online" then
			online += 1
		elseif st.state == "offline" then
			offline += 1
		elseif st.state == "checking" then
			checking_n += 1
		end
	end

	local head_spans: { any } = {
		ui.span("远程服务器", "strong"),
	}
	if #all == 0 then
		table.insert(head_spans, ui.span("  ·  还没有服务器", "muted"))
	else
		local parts: { string } = {}
		if query ~= "" then
			table.insert(parts, "匹配 " .. tostring(#list) .. " / " .. tostring(#all) .. " 台")
		else
			table.insert(parts, tostring(#all) .. " 台")
		end
		if online > 0 then
			table.insert(parts, tostring(online) .. " 在线")
		end
		if offline > 0 then
			table.insert(parts, tostring(offline) .. " 离线")
		end
		if checking_n > 0 then
			table.insert(parts, tostring(checking_n) .. " 检测中")
		end
		table.insert(head_spans, ui.span("  ·  " .. table.concat(parts, " · "), "muted"))
	end

	local header = set_key(ui.row({
		ui.node("icon", { name = "server", tone = "accent" }),
		ui.text(head_spans),
		ui.node("row", { grow = 1 }),
		ui.button("导入 SSH", {
			icon = "download",
			size = "sm",
			variant = "quiet",
			keys = { "i" },
			title = "从 ~/.ssh/config 导入",
			actions = { click = "import" },
		}),
		ui.button("刷新", {
			icon = "repeat",
			size = "sm",
			variant = "quiet",
			keys = { "r" },
			actions = { click = "refresh" },
		}),
		ui.button("添加", {
			icon = "plus",
			size = "sm",
			variant = "primary",
			keys = { "a" },
			actions = { click = "add" },
		}),
	}), "header")

	local root: { any } = { header }

	if state.message then
		local tone = if state.message.tone == "error" then "error"
			elseif state.message.tone == "success" then "success"
			elseif state.message.tone == "warning" then "warning"
			else "muted"
		table.insert(root, set_key(ui.text({ ui.span(state.message.text or "", tone) }), "message"))
	end

	if #all == 0 then
		table.insert(root, ui.node("empty", {
			key = "empty",
			icon = "server",
			title = "还没有服务器",
			text = "添加一台服务器，或从 ~/.ssh/config 导入已有的 Host。",
		}, {
			ui.button("添加服务器", {
				icon = "plus",
				variant = "primary",
				keys = { "a" },
				actions = { click = "add" },
			}),
			ui.button("导入 ~/.ssh/config", {
				icon = "download",
				keys = { "i" },
				actions = { click = "import" },
			}),
		}))
		return ui.col(root)
	end

	table.insert(root, ui.node("input", {
		key = "search",
		text = state.query or "",
		cursor = servers.utf16_len(state.query or ""),
		placeholder = "搜索名称 / 地址 / 备注…",
		icon = "search",
		clear = true,
	}))

	local items: { any } = {}
	for _, s in ipairs(list) do
		local st = status_info(s, health[s.id])
		local value: any
		if st.state == "online" then
			value = { ui.span(st.short, "success") }
		elseif st.state == "offline" then
			value = { ui.span(st.short, "error") }
		elseif st.state == "checking" then
			value = { ui.span(st.short, "warning") }
		else
			value = { ui.span(st.short, "muted") }
		end
		local item: any = {
			label = s.name or s.host or "服务器",
			detail = servers.address(s),
			value = value,
			icon = "server",
			tone = (if st.tone ~= "muted" then st.tone else nil),
		}
		table.insert(items, item)
	end
	local list_node = set_key(ui.list(items), "results")
	local lp = list_node.p or {}
	lp.selected = if selected then LIST_PREFIX .. tostring(selected.id) else nil
	lp.filter = query
	lp.empty = { ui.span(if query ~= "" then "没有匹配「" .. query .. "」的服务器" else "没有服务器", "muted") }
	lp.max = { lines = list_lines(cx, state.message and 1 or 0) }
	lp.virtual = true
	list_node.p = lp
	if list_node.c then
		for i, s in ipairs(list) do
			if list_node.c[i] then
				list_node.c[i].p = list_node.c[i].p or {}
				list_node.c[i].p.key = s.id
			end
		end
	end
	table.insert(root, list_node)

	if selected then
		table.insert(root, detail_view(state, selected, health, diag, cx))
	end
	local hint = if state.searching
		then "输入关键词筛选名称 / 地址 / 备注 · ↑↓ 选择 · Enter 连接 · Esc 清除"
		else "↑↓ 选择 · / 搜索 · Enter 连接 · s 分屏 · d 诊断 · t 检测 · g AI 命令 · e 编辑 · a 添加 · i 导入"
	table.insert(root, set_key(ui.text({
		ui.span(hint, "muted"),
	}), "hint"))
	return ui.col(root)
end

-- Widget --------------------------------------------------------------------

local function widget_view()
	local list = servers.all()
	local health = servers.health()
	local online, offline = 0, 0
	local rows: { any } = {}
	if #list == 0 then
		table.insert(rows, {
			id = "empty",
			label = "暂无服务器",
			text = "打开管理添加一台",
		})
	else
		table.insert(rows, { id = "heading", heading = true, text = "快速连接" })
	end
	local max_rows = 8
	for i, s in ipairs(list) do
		if i > max_rows then
			break
		end
		local st = status_info(s, health[s.id])
		if st.state == "online" then
			online += 1
		elseif st.state == "offline" then
			offline += 1
		end
		local text
		if tostring(s.name or "") == tostring(s.host or "") and tonumber(s.port or 22) == 22 then
			text = tostring(s.user or "root")
		else
			text = servers.single_line(servers.address(s), 70)
		end
		if st.state == "online" then
			text = text .. " · 在线"
		elseif st.state == "offline" then
			text = text .. " · 离线"
		elseif st.state == "checking" then
			text = text .. " · 检测中"
		end
		table.insert(rows, {
			id = "s-" .. tostring(s.id),
			label = servers.single_line(s.name or s.host or "服务器", 60),
			text = text,
			tone = st.cardTone,
			actions = {
				{ id = "connect", label = "连接" },
				{ id = "split", label = "分屏" },
			},
		})
	end
	if #list > max_rows then
		table.insert(rows, {
			id = "more",
			text = "还有 " .. tostring(#list - max_rows) .. " 台服务器",
		})
	end
	table.insert(rows, {
		id = "manage",
		text = "打开管理面板",
		actions = { { id = "open", label = "打开" } },
	})
	local tone: string? = nil
	if #list > 0 then
		if offline > 0 then
			tone = "error"
		elseif online > 0 then
			tone = "accent"
		else
			tone = "muted"
		end
	end
	return {
		text = tostring(#list) .. " 台",
		icon = "server",
		tone = tone,
		title = "远程服务器",
		command = "plugin.remote-servers.open",
		card = rows,
	}
end

-- Initialisation ------------------------------------------------------------

servers.seed_if_missing()
cleanup_stale_state()

tern.chrome.widget("servers", {
	name = "远程服务器",
	description = "快速连接和管理远端服务器（SSH）",
	icon = "server",
	styles = { "text" },
	render = widget_view,
})

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "servers" then
		return nil
	end
	if ev.row == "manage" and ev.act == "open" then
		cx:open(servers.link("open"))
		return true
	end
	local id = string.match(tostring(ev.row or ""), "^s%-(.+)$")
	if id then
		if ev.act == "connect" then
			cx:open(servers.link("connect", id, "tab"))
			return true
		elseif ev.act == "split" then
			cx:open(servers.link("connect", id, "split"))
			return true
		end
	end
	return nil
end)

tern.block.define("ai-bar", {
	init = function(cx, args, saved)
		local st: any = {
			cx = cx,
			serverId = tostring(args and args[1] or ""),
			terminalPane = args and tonumber(args[2]) or nil,
			text = "",
			focused = false,
			notice = nil,
		}
		if type(saved) == "table" and type(saved.text) == "string" then
			st.text = saved.text
		end
		return st
	end,

	title = function(_state)
		return "AI 问答"
	end,

	view = function(state, _cx)
		local server = servers.by_id(state.serverId)
		local can_send = trim(state.text) ~= ""
		local meta_spans: { any } = {
			ui.span(if server then servers.address(server) else "服务器不存在", "muted"),
			ui.span(" · 回答在右侧 · Enter 发送 · Esc 清空", "muted"),
		}
		local hint_spans: { any } = {
			ui.span("AI 可直接读取并操作当前 SSH 终端；只读检查会直接执行，变更前先说明。", "muted"),
		}
		if type(state.notice) == "table" and state.notice.text then
			table.insert(meta_spans, ui.span(" · " .. tostring(state.notice.text), if state.notice.tone == "error" then "error" else "success"))
		end
		return {
			main = ui.col({
				ui.node("row", { key = "ai-bar-row" }, {
					ui.node("input", {
						key = "ask",
						text = state.text,
						cursor = servers.utf16_len(state.text),
						placeholder = "问 AI：这段输出什么意思？接下来怎么做？",
						icon = "sparkle",
					}),
					ui.button("问 AI", {
						key = "send",
						icon = "sparkle",
						variant = "primary",
						size = "sm",
						disabled = not can_send and "先输入问题" or false,
						title = "附带当前 SSH 终端上下文，在右侧打开 AI 回答",
						actions = { click = "ai-bar-ask" },
					}),
				}),
				ui.text(meta_spans),
				ui.text(hint_spans),
			}),
		}
	end,

	key = function(state, key, cx)
		state.cx = cx
		local name = key.name or ""
		local text = key.text
		local ctrl, alt, meta = key.ctrl, key.alt, key.meta
		local modded = ctrl or alt or meta
		if name == "escape" then
			state.text = ""
			state.notice = nil
			return true
		elseif name == "enter" then
			submit_ai_bar(state, cx)
			return true
		elseif name == "backspace" then
			if ctrl or meta then
				state.text = ""
			else
				state.text = servers.drop_last(state.text or "")
			end
			state.notice = nil
			return true
		elseif name == "paste" then
			local pasted = string.gsub(text or "", "[\r\n]+", " ")
			if pasted ~= "" then
				state.text = servers.tail((state.text or "") .. pasted, AI_BAR_MAX)
				state.notice = nil
			end
			return true
		end
		if modded then
			if (meta or ctrl) and name == "u" then
				state.text = ""
				state.notice = nil
				return true
			end
			return false
		end
		if type(text) == "string" and text ~= "" then
			local typed = string.gsub(text, "[\r\n]+", " ")
			state.text = servers.tail((state.text or "") .. typed, AI_BAR_MAX)
			state.notice = nil
			if not state.focused then
				state.focused = true
				pcall(function()
					cx:frame({ { "focus", "main.ask" } })
				end)
			end
			return true
		end
		return false
	end,

	event = function(state, ev, cx)
		if ev.ev == "focus" and ev.id == "main.ask" then
			state.focused = true
			pcall(function()
				cx:frame({ { "focus", "main.ask" } })
			end)
			return
		elseif ev.ev == "action" then
			if ev.act == "ai-bar-ask" then
				submit_ai_bar(state, cx)
			end
		end
	end,

	save = function(state): any
		return { text = state.text }
	end,

	font = "sans",
})

tern.block.define("servers", {
	init = function(cx, _args, saved)
		local st: any = {
			cx = cx,
			selectedId = nil,
			query = "",
			searching = false,
			form = nil,
			showDiagId = nil,
			pendingDelete = nil,
			message = nil,
			retired = false,
		}
		if type(saved) == "table" then
			if type(saved.selectedId) == "string" then
				st.selectedId = saved.selectedId
			end
			if type(saved.showDiagId) == "string" then
				st.showDiagId = saved.showDiagId
			end
			if type(saved.message) == "table" and type(saved.message.text) == "string" then
				st.message = saved.message
			end
		end
		blocks[cx.pane] = st
		refresh_all_health(false)
		return st
	end,

	unmount = function(state, cx)
		state.retired = true
		if blocks[cx.pane] == state then
			blocks[cx.pane] = nil
		end
	end,

	title = function(_state): string?
		local n = #servers.all()
		if n > 0 then
			return "远程服务器 (" .. tostring(n) .. ")"
		end
		return "远程服务器"
	end,

	view = function(state, cx): BlockView
		state.cx = cx
		local view: any = { main = main_view(state, cx) }
		if state.form then
			view.layer = form_view(state)
		elseif state.showDiagId then
			local server = servers.by_id(state.showDiagId)
			if server then
				view.layer = diag_view(state, server)
			else
				state.showDiagId = nil
			end
		end
		return view
	end,

	key = function(state, key, cx): boolean?
		state.cx = cx
		if state.form then
			return form_input(state, key)
		end

		local name = key.name or ""
		local text = key.text
		local ctrl, alt, meta = key.ctrl, key.alt, key.meta
		local modded = ctrl or alt or meta

		if state.showDiagId then
			if name == "escape" then
				state.showDiagId = nil
				return true
			elseif not modded and name == "r" then
				local server = servers.by_id(state.showDiagId)
				if server then
					run_diag(server, state)
				end
				return true
			elseif not modded and name == "a" then
				local server = servers.by_id(state.showDiagId)
				if server and open_ai(server, "diagnostic", "tab", cx) then
					state.showDiagId = nil
				end
				return true
			elseif not modded and name == "c" then
				local d = servers.diag()[state.showDiagId]
				if type(d) == "table" and type(d.output) == "string" and d.output ~= "" then
					pcall(function()
						cx:copy(d.output)
					end)
					toast(cx, "success", "已复制诊断输出")
				end
				return true
			end
			return false
		end

		if state.pendingDelete then
			if name == "escape" or (name == "n" and not modded) then
				state.pendingDelete = nil
				return true
			elseif name == "y" and not modded then
				delete_server(state, cx, state.pendingDelete)
				return true
			end
		end

		local nav_key = name == "up" or name == "down" or name == "page_up" or name == "page_down"
			or name == "home" or name == "end" or name == "enter"
		if state.searching then
			if name == "escape" then
				state.query = ""
				state.searching = false
				state.pendingDelete = nil
				clear_focus(cx)
				return true
			elseif name == "backspace" then
				state.query = if ctrl or meta then "" else servers.drop_last(state.query or "")
				sync_selection_with_query(state)
				return true
			elseif name == "paste" then
				local pasted = string.gsub(text or "", "[\r\n]+", " ")
				if pasted ~= "" then
					state.query = servers.tail((state.query or "") .. pasted, 80)
					sync_selection_with_query(state)
				end
				return true
			elseif not nav_key then
				if modded then
					if (meta or ctrl) and name == "u" then
						state.query = ""
						sync_selection_with_query(state)
						return true
					end
					return false
				end
				if type(text) == "string" and text ~= "" and text ~= "\r" and text ~= "\n" then
					state.query = servers.tail((state.query or "") .. text, 80)
					sync_selection_with_query(state)
					return true
				end
				return true
			end
		end

		if name == "up" then
			return move_selection(state, -1)
		elseif name == "down" then
			return move_selection(state, 1)
		elseif name == "page_up" then
			return move_selection(state, -10)
		elseif name == "page_down" then
			return move_selection(state, 10)
		elseif name == "home" then
			return move_selection(state, -100000)
		elseif name == "end" then
			return move_selection(state, 100000)
		end
	if (ctrl or meta) and name == "f" then
		focus_search(state, cx)
		return true
	end
		if modded then
			return false
		end
		if name == "escape" and trim(state.query or "") ~= "" then
			state.query = ""
			sync_selection_with_query(state)
			clear_focus(cx)
			return true
		end
	if name == "/" or name == "slash" or text == "/" then
		focus_search(state, cx)
		return true
	end
		local k = name
		if k == "j" then
			return move_selection(state, 1)
		elseif k == "k" then
			return move_selection(state, -1)
		end
		local selected = selected_server(state)
		if not selected then
			if k == "a" then
				open_form(state, cx, "add")
				return true
			elseif k == "i" then
				import_ssh_config(state, cx)
				return true
			elseif k == "r" then
				refresh_all_health(true)
				return true
			end
			return false
		end

		if name == "enter" or k == "c" then
			cx:open(servers.link("connect", selected.id, "tab"))
			return true
		elseif k == "s" then
			cx:open(servers.link("connect", selected.id, "split"))
			return true
		elseif k == "d" then
			state.showDiagId = selected.id
			if not diagRunning[selected.id] then
				run_diag(selected, state)
			else
				refresh_all()
			end
			return true
		elseif k == "t" then
			check_server(selected, true)
			return true
		elseif k == "g" then
			open_ai(selected, "command", "tab", cx)
			return true
		elseif k == "e" then
			open_form(state, cx, "edit", selected)
			return true
		elseif k == "a" then
			open_form(state, cx, "add")
			return true
		elseif k == "i" then
			import_ssh_config(state, cx)
			return true
		elseif k == "r" then
			refresh_all_health(true)
			return true
		elseif k == "x" or k == "delete" then
			state.pendingDelete = selected.id
			return true
		end
		return false
	end,

	event = function(state, ev, cx)
		state.cx = cx
		if (ev.ev == "focus" or ev.ev == "click") and ev.id == "main.search" then
			focus_search(state, cx)
			return
		elseif ev.ev == "blur" and ev.id == "main.search" then
			state.searching = false
			return
		elseif ev.ev == "action" and ev.id == "main.search" and ev.act == "clear" then
			state.query = ""
			focus_search(state, cx)
			return
		end
		if ev.ev == "select" and ev.id == "main.results" then
			if type(ev.item) == "string" and string.sub(ev.item, 1, #LIST_PREFIX) == LIST_PREFIX then
				local id = string.sub(ev.item, #LIST_PREFIX + 1)
				if servers.by_id(id) then
					state.selectedId = id
					state.pendingDelete = nil
				end
			end
			state.searching = false
			clear_focus(cx)
			return
		elseif ev.ev == "activate" and ev.id == "main.results" then
			if type(ev.item) == "string" and string.sub(ev.item, 1, #LIST_PREFIX) == LIST_PREFIX then
				local id = string.sub(ev.item, #LIST_PREFIX + 1)
				local server = servers.by_id(id)
				if server then
					state.selectedId = id
					cx:open(servers.link("connect", id, "tab"))
				end
			end
			return
		elseif ev.ev == "focus" and state.form then
			for field, id in pairs(FORM_IDS) do
				if ev.id == id then
					focus_form(state, cx, field)
					return
				end
			end
			return
		end

		if ev.ev ~= "action" then
			return
		end
		if state.searching then
			state.searching = false
			clear_focus(cx)
		end
		local act = ev.act
		local selected = selected_server(state)

		if act == "form-cancel" then
			close_form(state, cx)
		elseif act == "form-save" then
			save_form(state, cx)
		elseif act == "diag-close" then
			state.showDiagId = nil
		elseif act == "diag-rerun" then
			local server = state.showDiagId and servers.by_id(state.showDiagId)
			if server then
				run_diag(server, state)
			end
		elseif act == "diag-copy" then
			local d = state.showDiagId and servers.diag()[state.showDiagId]
			if type(d) == "table" and type(d.output) == "string" and d.output ~= "" then
				pcall(function()
					cx:copy(d.output)
				end)
				toast(cx, "success", "已复制诊断输出")
			end
		elseif act == "diag-ai" or act == "diag-ai-split" then
			local server = state.showDiagId and servers.by_id(state.showDiagId)
			if server and open_ai(server, "diagnostic", if act == "diag-ai-split" then "split" else "tab", cx) then
				state.showDiagId = nil
			end
		elseif act == "refresh" then
			set_message(state, "info", nil)
			refresh_all_health(true)
		elseif act == "import" then
			import_ssh_config(state, cx)
		elseif act == "add" then
			open_form(state, cx, "add")
		elseif act == "delete-cancel" then
			state.pendingDelete = nil
		elseif act == "delete-confirm" then
			if selected then
				delete_server(state, cx, selected.id)
			end
		elseif selected then
			if act == "connect" then
				cx:open(servers.link("connect", selected.id, "tab"))
			elseif act == "split" then
				cx:open(servers.link("connect", selected.id, "split"))
			elseif act == "test" then
				check_server(selected, true)
			elseif act == "diag" then
				state.showDiagId = selected.id
				if not diagRunning[selected.id] then
					run_diag(selected, state)
				else
					refresh_all()
				end
			elseif act == "diag-open" then
				state.showDiagId = selected.id
				refresh_all()
			elseif act == "ai-command" then
				open_ai(selected, "command", "tab", cx)
			elseif act == "ai-diag" then
				open_ai(selected, "diagnostic", "tab", cx)
			elseif act == "copy" then
				pcall(function()
					cx:copy(servers.ssh_command(selected))
				end)
				set_message(state, "success", "已复制 SSH 命令")
				toast(cx, "success", "已复制 SSH 命令", servers.address(selected))
				refresh_all()
			elseif act == "edit" then
				open_form(state, cx, "edit", selected)
			elseif act == "delete" then
				state.pendingDelete = selected.id
			end
		end
	end,

	save = function(state): any
		return {
			selectedId = state.selectedId,
			showDiagId = state.showDiagId,
			message = state.message,
		}
	end,

	font = "sans",
})

-- Seed the example and start checking stale servers shortly after load, once
-- the widget and block registration are in place.
tern.timer(80, function()
	refresh_all_health(false)
	pcall(tern.chrome.refresh)
end)
