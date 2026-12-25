--!nonstrict
-- Left-docked HUD with the latest commands of the focused omp session.
-- The window half reads the focused agent's transcript through `cx.agents`
-- and feeds a small model to the `panel` UI entry; it runs in every window.

local MOUNT_ID = "hud"
local MAX_ROWS = 10
local MAX_TODO_ROWS = 24
local POLL_MS = 500
local TRANSCRIPT_LAST = 80

local mounted = false
local last_sig = ""
local collapsed = tern.kv.get("collapsed") == true
local KV_HEIGHT = "height"
local function clamp_delta(v: any): number
	local n = tonumber(v)
	if n == nil or n ~= n then
		return 0
	end
	n = math.floor(n + 0.5)
	if n < -1200 then
		return -1200
	end
	if n > 0 then
		return 0
	end
	return n
end
local cmd_delta = clamp_delta(tern.kv.get(KV_HEIGHT))
local drag: any = nil
local function size_css(): string
	if cmd_delta == 0 then
		return ""
	end
	return string.format(":root { --cmd-delta: %dpx; }", cmd_delta)
end
local function apply_size_css()
	pcall(tern.css, "size", size_css())
end
apply_size_css()
local on_event: any
local guarded_update: any = nil
local todo_cache: any = nil
local todo_pending: any = nil
local todo_seq = 0

-- Share the left dock column with the multi-agent panel: the main border
-- shifts the stage (Files pane included) right so the dock never covers it.
pcall(tern.css, "dock", [[
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel:not(.hidden)) main#panel,
html:has(.plugin-mount[data-plugin="omp-commands"] .hud:not(.hidden)) main#panel {
	border-left: var(--tern-dock-w) solid transparent !important;
	box-sizing: border-box !important;
}
html:has(nav.ft.on) main#panel > .tn-stage {
	margin-left: 0 !important;
	right: var(--tern-files-w, 240px) !important;
}
html:has(nav.ft.on) main#panel > .tn-stage > nav.ft.on {
	left: 100% !important;
	right: auto !important;
	width: var(--tern-files-w, 240px) !important;
}
html:has(nav.ft.on) main#panel > .tn-stage > nav.ft.on > .ft-grip {
	display: none !important;
}
html:has(nav.ft.on) footer#widgetbar {
	margin-left: 0 !important;
	margin-right: var(--tern-files-w, 240px) !important;
}
]])

local function one_line(s: string): string
	local text = string.gsub(s, "[%s\r\n\t]+", " ")
	text = string.gsub(text, "^%s+", "")
	text = string.gsub(text, "%s+$", "")
	return text
end

local function trim_command(s: string): string
	local text = string.gsub(s, "^%s+", "")
	return string.gsub(text, "%s+$", "")
end

local function fmt_took(ms: any): string
	local n = tonumber(ms)
	if n == nil or n < 0 then
		return ""
	end
	if n < 1000 then
		return string.format("%.1fs", n / 1000)
	end
	local s = math.floor(n / 1000 + 0.5)
	if s < 60 then
		return s .. "s"
	end
	return string.format("%dm%02ds", s // 60, s % 60)
end

local function fmt_at(ms: any, now: number): string
	local n = tonumber(ms)
	if n == nil or n <= 0 then
		return ""
	end
	local secs = math.floor(n / 1000)
	if os.date("%Y-%m-%d", secs) == os.date("%Y-%m-%d", now) then
		return os.date("%H:%M:%S", secs)
	end
	return os.date("%m-%d %H:%M", secs)
end

local function python_bin(): string
	local env = tern.getenv("PYTHON_BIN")
	if type(env) == "string" and env ~= "" then
		return env
	end
	if tern.runtime and tostring(tern.runtime.os or "") == "windows" then
		return "python"
	end
	if tern.fs.exists("/usr/bin/python3") then
		return "/usr/bin/python3"
	end
	return "python3"
end

local function plugin_dir(): string
	if tern.plugin and type(tern.plugin.dir) == "string" then
		return tern.plugin.dir
	end
	return "."
end

local TODO_STATUS = {
	in_progress = "active",
	active = "active",
	completed = "done",
	done = "done",
	abandoned = "dropped",
	dropped = "dropped",
	blocked = "blocked",
	pending = "pending",
}

local function request_todo(cx: any, session: string, sig: string)
	if session == "" then
		return
	end
	if todo_pending ~= nil and todo_pending.path == session and todo_pending.sig == sig then
		return
	end
	todo_seq = todo_seq + 1
	local seq = todo_seq
	todo_pending = { path = session, sig = sig, seq = seq }
	local ok = pcall(tern.process.run, { python_bin(), plugin_dir() .. "/todo_timeline.py", session }, {
		timeout_ms = 4000,
	}, function(result, rcx)
		if todo_pending ~= nil and todo_pending.seq == seq then
			todo_pending = nil
		end
		if type(result) ~= "table" or result.status ~= 0 then
			return
		end
		local okd, data = pcall(tern.json.decode, tostring(result.stdout or ""))
		if not okd or type(data) ~= "table" then
			return
		end
		local snaps = {}
		for _, snap in ipairs(data) do
			if type(snap) == "table" and tonumber(snap.at) ~= nil and type(snap.phases) == "table" then
				snaps[#snaps + 1] = snap
			end
		end
		todo_cache = { path = session, sig = sig, snaps = snaps }
		if rcx ~= nil and guarded_update ~= nil then
			guarded_update(rcx)
		end
	end)
	if not ok and todo_pending ~= nil and todo_pending.seq == seq then
		todo_pending = nil
	end
end

-- The active todo phase/item when a command started, from the latest todo
-- snapshot at or before its start time.
local function task_for(snaps: any, at_ms: any): (string, string)
	local at = tonumber(at_ms)
	if type(snaps) ~= "table" or at == nil then
		return "", ""
	end
	local snap = nil
	for _, item in ipairs(snaps) do
		local t = tonumber(item.at)
		if t ~= nil and t <= at then
			snap = item
		elseif t ~= nil and t > at then
			break
		end
	end
	if snap == nil then
		return "", ""
	end
	for _, phase in ipairs(snap.phases or {}) do
		local pname = trim_command(tostring(phase.name or ""))
		for _, task in ipairs(phase.tasks or {}) do
			local status = tostring(task.status or "")
			if status == "in_progress" or status == "active" then
				local text = one_line(tostring(task.content or ""))
				if text == "" then
					return "", ""
				end
				local label = if pname ~= "" then pname .. " · " .. text else text
				local tip = if pname ~= "" then "阶段：" .. pname .. " · 任务：" .. text else "任务：" .. text
				return label, tip
			end
		end
	end
	return "", ""
end

local function build_todo(snaps: any): (any, number, number)
	if type(snaps) ~= "table" or #snaps == 0 then
		return nil, 0, 0
	end
	local snap = snaps[#snaps]
	local rows = {}
	local done, total = 0, 0
	for _, phase in ipairs(snap.phases or {}) do
		local name = trim_command(tostring(phase.name or ""))
		local tasks = if type(phase.tasks) == "table" then phase.tasks else {}
		local p_done = 0
		for _, task in ipairs(tasks) do
			local st = TODO_STATUS[tostring(task.status or "pending")] or "pending"
			if st == "done" or st == "dropped" then
				p_done = p_done + 1
				done = done + 1
			end
			total = total + 1
		end
		if name ~= "" or #tasks > 0 then
			rows[#rows + 1] = {
				kind = "phase",
				text = if name ~= "" then name else "任务",
				prog = tostring(p_done) .. "/" .. tostring(#tasks),
			}
			for _, task in ipairs(tasks) do
				local st = TODO_STATUS[tostring(task.status or "pending")] or "pending"
				rows[#rows + 1] = {
					kind = "item",
					status = st,
					text = one_line(tostring(task.content or "")),
				}
			end
		end
	end
	if #rows == 0 then
		return nil, 0, 0
	end
	if #rows > MAX_TODO_ROWS then
		local extra = #rows - (MAX_TODO_ROWS - 1)
		local trimmed = {}
		for i = 1, MAX_TODO_ROWS - 1 do
			trimmed[i] = rows[i]
		end
		trimmed[MAX_TODO_ROWS] = { kind = "more", text = "… 还有 " .. tostring(extra) .. " 行" }
		rows = trimmed
	end
	return rows, done, total
end

local function is_command(tool: any): boolean
	if type(tool) ~= "table" then
		return false
	end
	return tool.name == "bash" or tool.name == "eval"
end

local function describe(tool: any): string
	if tool.name == "bash" then
		local command = tool.command
		if type(command) == "string" and command ~= "" then
			return trim_command(command)
		end
	end
	for _, field in { tool.target, tool.intent, tool.title, tool.name } do
		if type(field) == "string" and field ~= "" then
			local prefix = if tool.name == "eval" then "eval · " else ""
			return prefix .. one_line(field)
		end
	end
	return "bash"
end

local function tone(status: any): string
	if status == "running" then
		return "run"
	end
	if status == "error" or status == "failed" then
		return "err"
	end
	if status == "cancelled" or status == "stopped" then
		return "dim"
	end
	return "ok"
end

local function empty_model()
	return { visible = false, state = "", rows = tern.json.array({}), total = 0, collapsed = collapsed }
end

local function push(model)
	-- Build a stable signature so unchanged polls do not reach the UI.
	local parts: { string } = {
		if model.visible then "1" else "0",
		if model.collapsed then "1" else "0",
		tostring(model.state or ""),
		tostring(model.total or 0),
	}
	for _, row in ipairs(model.rows or {}) do
		parts[#parts + 1] = (row.tone or "") .. "\t" .. (row.at or "") .. "\t" .. (row.task or "") .. "\t" .. (row.task_title or "") .. "\t" .. (row.text or "") .. "\t" .. (row.took or "")
	end
	if type(model.todo) == "table" then
		parts[#parts + 1] = "todo:" .. tostring(model.todo.done or 0) .. "/" .. tostring(model.todo.total or 0)
		for _, trow in ipairs(model.todo.rows or {}) do
			parts[#parts + 1] = (trow.kind or "") .. "\t" .. (trow.status or "") .. "\t" .. (trow.text or "") .. "\t" .. (trow.prog or "")
		end
	end
	local sig = table.concat(parts, "\n")
	if sig == last_sig then
		return
	end
	last_sig = sig
	if not mounted then
		local ok = pcall(tern.ui.mount, MOUNT_ID, {
			ui = "panel",
			slot = "overlay.panel",
			model = model,
			event = function(ev, cx)
				if on_event then
					on_event(ev, cx)
				end
			end,
		})
		mounted = ok
		return
	end
	local ok = pcall(tern.ui.update, MOUNT_ID, model)
	if not ok then
		mounted = pcall(tern.ui.mount, MOUNT_ID, {
			ui = "panel",
			slot = "overlay.panel",
			model = model,
			event = function(ev, cx)
				if on_event then
					on_event(ev, cx)
				end
			end,
		})
	end
end

local function focused_omp(cx): any
	local pane = cx.session:focused()
	if pane == nil then
		return nil
	end
	local ok, agents = pcall(function()
		return cx.agents:list()
	end)
	if not ok or type(agents) ~= "table" then
		return nil
	end
	for _, agent in ipairs(agents) do
		if type(agent) == "table" and agent.pane == pane and type(agent.omp_session_file) == "string" then
			return agent
		end
	end
	return nil
end

local function build(agent, cx)
	local ok, messages = pcall(function()
		return cx.agents:transcript(agent.pane, { last = TRANSCRIPT_LAST })
	end)
	local commands: { any } = {}
	local todo_sig = ""
	if ok and type(messages) == "table" then
		local todo_seen = 0
		for _, message in ipairs(messages) do
			local tools = message.tools
			if type(tools) == "table" then
				for _, tool in ipairs(tools) do
					if is_command(tool) then
						commands[#commands + 1] = tool
					elseif type(tool) == "table" and tool.name == "todo" then
						todo_seen = todo_seen + 1
						todo_sig = tostring(tool.key or "") .. ":" .. tostring(tool.status or "") .. "#" .. tostring(todo_seen)
					end
				end
			end
		end
	end
	local session = tostring(agent.omp_session_file or "")
	if session ~= "" then
		local cached_same = todo_cache ~= nil and todo_cache.path == session
		if not cached_same or (todo_sig ~= "" and todo_cache.sig ~= todo_sig) then
			request_todo(cx, session, todo_sig)
		end
	end
	local snaps = if todo_cache ~= nil and todo_cache.path == session then todo_cache.snaps else nil
	local rows = {}
	local first = math.max(1, #commands - MAX_ROWS + 1)
	local now = os.time()
	for i = #commands, first, -1 do
		local tool = commands[i]
		local task, task_title = task_for(snaps, tool.at)
		rows[#rows + 1] = {
			text = describe(tool),
			tone = tone(tool.status),
			at = fmt_at(tool.at, now),
			task = task,
			task_title = task_title,
			took = fmt_took(if tool.took ~= nil then tool.took else tool.age),
		}
	end
	local todo_rows, todo_done, todo_total = build_todo(snaps)
	local model: any = {
		visible = true,
		collapsed = collapsed,
		state = tostring(agent.state or ""),
		rows = tern.json.array(rows),
		total = #commands,
	}
	if todo_rows ~= nil then
		model.todo = {
			rows = tern.json.array(todo_rows),
			done = todo_done,
			total = todo_total,
		}
	end
	return model
end

local function update(cx)
	local agent = focused_omp(cx)
	if agent == nil then
		push(empty_model())
		return
	end
	push(build(agent, cx))
end

guarded_update = function(cx)
	if cx == nil then
		return
	end
	local ok, err = pcall(update, cx)
	if not ok then
		tern.log.warn("omp-commands: " .. tostring(err))
	end
end

on_event = function(ev, cx)
	if type(ev) ~= "table" then
		return
	end
	local kind = tostring(ev.ev or "")
	local key = tostring(ev.key or "")
	if kind == "click" and key == "head" then
		collapsed = not collapsed
		tern.kv.set("collapsed", collapsed)
		guarded_update(cx)
		return
	end
	if key == "grip" and kind == "dblclick" then
		cmd_delta = 0
		tern.kv.set(KV_HEIGHT, 0)
		apply_size_css()
		return
	end
	if key == "grip" and kind == "pointerdown" then
		drag = {
			start_y = tonumber(ev.clientY) or 0,
			base = cmd_delta,
			pointer = tostring(ev.pointerId or ""),
		}
		return
	end
	if drag ~= nil and (kind == "pointermove" or kind == "pointerup" or kind == "pointercancel") then
		local pid = tostring(ev.pointerId or "")
		if drag.pointer == "" or pid == "" or drag.pointer == pid then
			if kind ~= "pointercancel" then
				local y = tonumber(ev.clientY)
				if y ~= nil then
					local next_delta = clamp_delta(drag.base + (y - drag.start_y))
					if next_delta ~= cmd_delta then
						cmd_delta = next_delta
						apply_size_css()
					end
				end
			end
			if kind == "pointerup" or kind == "pointercancel" then
				tern.kv.set(KV_HEIGHT, cmd_delta)
				drag = nil
			end
		end
	end
end

local function tick(cx)
	guarded_update(cx)
	tern.timer(POLL_MS, tick)
end

push(empty_model())

tern.on("window_start", function(_ev, cx)
	guarded_update(cx)
end)
tern.on("focus", function(_ev, cx)
	guarded_update(cx)
end)
tern.on("agent_state", function(_ev, cx)
	guarded_update(cx)
end)
tern.on("agent_finished", function(_ev, cx)
	guarded_update(cx)
end)
tern.on("title", function(_ev, cx)
	guarded_update(cx)
end)
tern.on("pane_created", function(_ev, cx)
	guarded_update(cx)
end)
tern.on("pane_closed", function(_ev, cx)
	guarded_update(cx)
end)

tern.timer(0, tick)
