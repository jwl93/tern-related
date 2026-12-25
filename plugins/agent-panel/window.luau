--!nonstrict
-- Window half: a left-side panel of the agents working in the focused tab.
-- One tab is one project; a project may run several agents side by side.
-- The window half reads `cx.agents` and `cx.session`, feeds the panel bundle,
-- and handles its clicks and field submits.

local MOUNT_ID = "panel"
local POLL_MS = 1000
local KV_COLLAPSED = "collapsed"

local mounted = false
local last_sig = ""
local collapsed = tern.kv.get(KV_COLLAPSED) == true
local drafts: { [number]: string } = {}
local new_draft = ""
local finished: { [number]: string } = {}
local tasks: { [number]: string } = {}
local field_epoch = 0

-- Keep the panel clear of the Files pane when it is open beside the stage.
-- The mount itself sits outside the stage, so a global sheet moves it right
-- while `nav.ft` (the Files pane) is shown.
pcall(tern.css, "position", [[
html:has(nav.ft.on) .plugin-mount[data-plugin="agent-panel"][data-ui="panel"] {
	left: 352px !important;
}
]])

local function trim(s: any): string
	if type(s) ~= "string" then
		return ""
	end
	local text = string.gsub(s, "^%s+", "")
	text = string.gsub(text, "%s+$", "")
	return text
end

local function one_line(s: any, limit: number?): string
	if type(s) ~= "string" then
		return ""
	end
	local text = string.gsub(s, "[%s\r\n\t]+", " ")
	text = trim(text)
	if limit ~= nil and #text > limit then
		return string.sub(text, 1, limit - 1) .. "…"
	end
	return text
end

local function basename(path: any): string
	if type(path) ~= "string" or path == "" then
		return ""
	end
	local p = string.gsub(path, "/+$", "")
	local name = string.match(p, "([^/]+)$")
	if name == nil or name == "" then
		return p
	end
	return name
end

local function toast(cx, level: string, text: string, sub: string?)
	pcall(function()
		cx:toast(level, text, sub)
	end)
end

local function current_context(cx): any
	local focused: number? = nil
	pcall(function()
		focused = cx.session:focused()
	end)
	local tab_id: number? = nil
	if focused ~= nil then
		pcall(function()
			tab_id = cx.session:tab_of(focused)
		end)
	end
	local tabs: { any } = {}
	pcall(function()
		tabs = cx.session:tabs() or {}
	end)
	local info: any = nil
	if tab_id ~= nil then
		for _, t in ipairs(tabs) do
			if t.id == tab_id then
				info = t
				break
			end
		end
	end
	if info == nil then
		info = tabs[1]
		if info then
			tab_id = info.id
		end
	end
	return tab_id, info, focused
end

local function pane_title(cx, pane: number): string
	local title = ""
	pcall(function()
		local p = cx.session:pane(pane)
		if type(p) == "table" and type(p.title) == "string" then
			title = trim(p.title)
		end
	end)
	return title
end

local function task_of(cx, pane: number): string
	local cached = tasks[pane]
	if cached ~= nil then
		return cached
	end
	local task = ""
	local ok, messages = pcall(function()
		return cx.agents:transcript(pane, { last = 12 })
	end)
	if ok and type(messages) == "table" then
		for _, msg in ipairs(messages) do
			if type(msg) == "table" and msg.role == "user" then
				task = one_line(msg.text, 64)
				if task ~= "" then
					break
				end
			end
		end
	end
	tasks[pane] = task
	return task
end

local function status_of(state: string, unread_result: string?): (string, string)
	if state == "working" then
		return "工作中", "run"
	end
	if state == "waiting_input" then
		return "等待处理", "warn"
	end
	if state == "exited" then
		return "已结束", "dim"
	end
	if unread_result == "failed" then
		return "失败", "err"
	end
	if unread_result ~= nil then
		return "已完成", "ok"
	end
	return "空闲", "idle"
end

local function build_model(cx): any
	local tab_id, info, focused_pane = current_context(cx)
	local cwd = if info and type(info.cwd) == "string" then info.cwd else ""
	local tab_title = if info then (info.name or info.title or "") else ""
	local agents: { any } = {}
	local seen: { [number]: boolean } = {}
	local active_count = 0
	local overall = "idle"

	if tab_id ~= nil then
		local ok, list = pcall(function()
			return cx.agents:list()
		end)
		if ok and type(list) == "table" then
			for _, a in ipairs(list) do
				local pane = tonumber(a.pane)
				local in_tab = false
				if pane ~= nil then
					pcall(function()
						in_tab = cx.session:tab_of(pane) == tab_id
					end)
				end
				if pane ~= nil and in_tab then
					seen[pane] = true
					local state = tostring(a.state or "idle")
					local unread_result = finished[pane]
					local label, tone = status_of(state, unread_result)
					local task = task_of(cx, pane)
					local title = pane_title(cx, pane)
					local name = if task ~= "" then task elseif title ~= "" then title else tostring(a.command or "omp")
					local preview = one_line(a.last_message, 200)
					local has_preview = preview ~= ""
					if not has_preview then
						if state == "working" then
							preview = "正在处理…"
						elseif state == "exited" then
							preview = "已结束"
						else
							preview = "暂无回复"
						end
					end
					local tooltip_parts: { string } = {}
					if title ~= "" then
						table.insert(tooltip_parts, title)
					end
					if type(a.model) == "string" and a.model ~= "" then
						table.insert(tooltip_parts, a.model)
					end
					if type(a.cwd) == "string" and a.cwd ~= "" then
						table.insert(tooltip_parts, a.cwd)
					end
					if state == "working" then
						active_count = active_count + 1
						overall = "run"
					elseif state == "waiting_input" and overall ~= "run" then
						overall = "warn"
					elseif unread_result == "failed" and overall ~= "run" then
						overall = "err"
					elseif unread_result ~= nil and overall == "idle" then
						overall = "ok"
					end
					agents[#agents + 1] = {
						pane = pane,
						name = name,
						title = title,
						model = if type(a.model) == "string" then a.model else "",
						state = state,
						label = label,
						tone = tone,
						preview = preview,
						has_preview = has_preview,
						tooltip = one_line(a.last_message, 800),
						meta = table.concat(tooltip_parts, " · "),
						unread = unread_result ~= nil,
						active = focused_pane == pane,
						draft = drafts[pane] or "",
						can_reply = state ~= "exited",
						interruptible = state == "working",
					}
				end
			end
		end
	end

	table.sort(agents, function(x, y)
		return x.pane < y.pane
	end)

	for pane in pairs(finished) do
		if not seen[pane] then
			finished[pane] = nil
		end
	end
	for pane in pairs(drafts) do
		if not seen[pane] then
			drafts[pane] = nil
		end
	end
	for pane in pairs(tasks) do
		if not seen[pane] then
			tasks[pane] = nil
		end
	end

	local project = basename(cwd)
	if project == "" then
		project = if tab_title ~= "" then tab_title else "智能体"
	end
	local path_line = if cwd ~= "" then cwd elseif tab_title ~= "" then tab_title else ""
	return {
		collapsed = collapsed,
		project = project,
		tab_title = tab_title,
		path = path_line,
		agents = tern.json.array(agents),
		count = #agents,
		active_count = active_count,
		overall = overall,
		new_draft = new_draft,
		can_start = trim(new_draft) ~= "",
		field_epoch = field_epoch,
	}
end

local function signature(model: any): string
	local parts: { string } = {
		if model.collapsed then "1" else "0",
		tostring(model.project or ""),
		tostring(model.path or ""),
		tostring(model.count or 0),
		tostring(model.active_count or 0),
		tostring(model.overall or ""),
		if model.can_start then "1" else "0",
		tostring(model.new_draft or ""),
	}
	for _, a in ipairs(model.agents or {}) do
		parts[#parts + 1] = table.concat({
			tostring(a.pane),
			tostring(a.name or ""),
			tostring(a.label or ""),
			tostring(a.tone or ""),
			tostring(a.preview or ""),
			tostring(a.meta or ""),
			if a.unread then "1" else "0",
			if a.active then "1" else "0",
			if a.can_reply then "1" else "0",
			if a.interruptible then "1" else "0",
			tostring(a.draft or ""),
		}, "\t")
	end
	return table.concat(parts, "\n")
end

local on_event: any

local function mount_now(model: any)
	last_sig = signature(model)
	local ok, err = pcall(tern.ui.mount, MOUNT_ID, {
		ui = "panel",
		slot = "overlay.panel",
		model = model,
		event = on_event,
		closed = function()
			mounted = false
		end,
	})
	mounted = ok
	if not ok then
		tern.log.warn("agent-panel: mount failed: " .. tostring(err))
	end
end

local function push_model(model: any, force: boolean?)
	local sig = signature(model)
	if not force and sig == last_sig and mounted then
		return
	end
	if not mounted then
		mount_now(model)
		return
	end
	last_sig = sig
	local ok, err = pcall(tern.ui.update, MOUNT_ID, model)
	if not ok then
		tern.log.warn("agent-panel: update failed: " .. tostring(err))
		mounted = false
		mount_now(model)
	end
end

local function refresh(cx: any, force: boolean?)
	if cx == nil then
		return
	end
	local ok, model = pcall(build_model, cx)
	if not ok then
		tern.log.warn("agent-panel: " .. tostring(model))
		return
	end
	push_model(model, force)
end

local function refresh_soon()
	-- Cleared fields are sent after the bundle finishes handling the event:
	-- a field op applied synchronously from its own submit handler is lost.
	-- Force the push and tell the bundle to re-apply every field: typing does
	-- not change the last model, and updates caused by the start/finish of a
	-- pane can land synchronously inside the event handler, where field ops are
	-- dropped. The epoch is bumped here, not before the timer, so a refresh
	-- those events trigger in the meantime cannot consume the forced pass.
	tern.timer(60, function(cx: any)
		field_epoch = field_epoch + 1
		refresh(cx, true)
	end)
end

local function start_agent(cx: any)
	local prompt = trim(new_draft)
	if prompt == "" then
		return
	end
	local _, info = current_context(cx)
	local cwd = if info and type(info.cwd) == "string" then info.cwd else ""
	if cwd == "" then
		local focused: number? = nil
		pcall(function()
			focused = cx.session:focused()
		end)
		if focused ~= nil then
			pcall(function()
				local p = cx.session:pane(focused)
				if type(p) == "table" and type(p.cwd) == "string" then
					cwd = p.cwd
				end
			end)
		end
	end
	if cwd == "" then
		toast(cx, "error", "无法启动智能体", "当前标签没有可用的项目目录")
		return
	end
	local ok, pane = pcall(function()
		return cx.agents:start({ prompt = prompt, cwd = cwd, how = "split" })
	end)
	if not ok then
		toast(cx, "error", "启动智能体失败", one_line(tostring(pane), 120))
		return
	end
	new_draft = ""
	if type(pane) == "number" then
		tasks[pane] = one_line(prompt, 64)
	end
	refresh_soon()
end

local function send_followup(cx: any, pane: number)
	local text = trim(drafts[pane] or "")
	if text == "" then
		return
	end
	local ok, res = pcall(function()
		return cx.agents:try_ask(pane, text)
	end)
	if not ok then
		toast(cx, "error", "发送失败", one_line(tostring(res), 120))
		refresh(cx)
		return
	end
	local status = if type(res) == "table" then tostring(res.status or "") else ""
	if status == "accepted" or status == "queued" then
		drafts[pane] = ""
		finished[pane] = nil
		if status == "queued" then
			toast(cx, "info", "已加入队列", "智能体完成当前轮次后会收到")
		end
		refresh_soon()
		return
	elseif status == "busy" then
		toast(cx, "warning", "该智能体正在处理上一轮任务", "等它完成后再发送")
	elseif status == "exited" then
		toast(cx, "warning", "该智能体已结束", "请在面板里启动一个新的智能体")
	else
		toast(cx, "warning", "发送状态：" .. (status ~= "" and status or "未知"))
	end
	refresh(cx)
end

local function open_agent(cx: any, pane: number)
	finished[pane] = nil
	pcall(function()
		cx.layout:focus(pane)
	end)
	refresh(cx)
end

on_event = function(ev: any, cx: any)
	if type(ev) ~= "table" then
		return
	end
	local key = tostring(ev.key or "")
	local kind = tostring(ev.ev or "")
	local value = ev.value
	if kind == "input" then
		local pane = tonumber(string.match(key, "^a(%d+)%-input$"))
		if pane ~= nil then
			drafts[pane] = tostring(value or "")
		elseif key == "new-input" then
			new_draft = tostring(value or "")
		end
		return
	end
	if kind == "submit" then
		local pane = tonumber(string.match(key, "^a(%d+)%-input$"))
		if pane ~= nil then
			if type(value) == "string" then
				drafts[pane] = value
			end
			send_followup(cx, pane)
		elseif key == "new-input" then
			if type(value) == "string" then
				new_draft = value
			end
			start_agent(cx)
		end
		return
	end
	if kind == "confirm" then
		local pane = tonumber(string.match(key, "^a(%d+)%-close$"))
		if pane ~= nil and value == "confirm" then
			local ok, err = pcall(function()
				cx.agents:stop(pane)
			end)
			if ok then
				drafts[pane] = nil
				finished[pane] = nil
				tasks[pane] = nil
			else
				toast(cx, "error", "关闭智能体失败", one_line(tostring(err), 120))
			end
			refresh(cx)
		end
		return
	end
	if kind ~= "click" then
		return
	end
	if key == "head" then
		collapsed = not collapsed
		tern.kv.set(KV_COLLAPSED, collapsed)
		refresh(cx)
		return
	end
	if key == "new-send" then
		start_agent(cx)
		return
	end
	local pane_str, act = string.match(key, "^a(%d+)%-(%a+)$")
	local pane = tonumber(pane_str)
	if pane ~= nil then
		if act == "interrupt" then
			pcall(function()
				cx.agents:interrupt(pane)
			end)
			refresh(cx)
			return
		end
		if act == "send" then
			send_followup(cx, pane)
			return
		end
		if act == "main" or act == "preview" then
			open_agent(cx, pane)
			return
		end
	end
end

local function guarded(cx: any)
	if cx == nil then
		return
	end
	local ok, err = pcall(refresh, cx)
	if not ok then
		tern.log.warn("agent-panel: " .. tostring(err))
	end
end

local function tick(cx: any)
	guarded(cx)
	tern.timer(POLL_MS, tick)
end

tern.command({
	id = "toggle",
	title = "显示/收起智能体面板",
	description = "左侧多智能体维护面板：查看当前标签的智能体、启动新智能体、查看结果并跟进",
	group = "智能体面板",
	icon = "sparkle",
	run = function(cx)
		collapsed = not collapsed
		tern.kv.set(KV_COLLAPSED, collapsed)
		refresh(cx)
	end,
})

tern.on("window_start", function(_ev, cx)
	guarded(cx)
end)
tern.on("focus", function(ev, cx)
	if type(ev) == "table" then
		local pane = tonumber(ev.pane)
		if pane ~= nil then
			finished[pane] = nil
		end
	end
	guarded(cx)
end)
tern.on("agent_state", function(_ev, cx)
	guarded(cx)
end)
tern.on("agent_finished", function(ev, cx)
	if type(ev) == "table" then
		local pane = tonumber(ev.pane)
		if pane ~= nil then
			local result = tostring(ev.result or "")
			if result == "done" or result == "failed" then
				local focused: number? = nil
				pcall(function()
					focused = cx.session:focused()
				end)
				if focused ~= pane then
					finished[pane] = result
				end
			else
				finished[pane] = nil
				drafts[pane] = nil
				tasks[pane] = nil
			end
		end
	end
	guarded(cx)
end)
tern.on("title", function(_ev, cx)
	guarded(cx)
end)
tern.on("pane_created", function(_ev, cx)
	guarded(cx)
end)
tern.on("pane_closed", function(_ev, cx)
	guarded(cx)
end)
tern.on("tab_created", function(_ev, cx)
	guarded(cx)
end)
tern.on("tab_closed", function(_ev, cx)
	guarded(cx)
end)

mount_now({
	collapsed = collapsed,
	project = "智能体",
	tab_title = "",
	path = "",
	agents = tern.json.array({}),
	count = 0,
	active_count = 0,
	overall = "idle",
	new_draft = new_draft,
	can_start = false,
	field_epoch = field_epoch,
})

tern.timer(0, tick)

