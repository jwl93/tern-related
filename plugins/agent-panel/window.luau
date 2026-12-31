--!nonstrict
-- Window half: a left-dock panel of the agents working in the focused tab.
-- One tab is one project; a project may run several agents side by side.
-- The window half reads `cx.agents` and `cx.session`, feeds the panel bundle,
-- and handles its clicks and field submits.

local MOUNT_ID = "panel"
local POLL_MS = 1000
local KV_COLLAPSED = "collapsed"
local KV_HEIGHT = "height"
local KV_WIDTH = "width"
local KV_FILES = "files_width"
local KV_TITLES = "titles"
local FILES_DEFAULT = 240
local FILES_MIN = 160
local FILES_MAX = 640

local mounted = false
local last_sig = ""
local collapsed = tern.kv.get(KV_COLLAPSED) == true
local new_draft = ""
local finished: { [number]: string } = {}
local tasks: { [number]: string } = {}
local field_epoch = 0

-- Left dock column outside the session stage: the panel sits at its top and
-- the command HUD directly below it. The main border shifts the whole stage
-- (Files pane included) right, so Tern lays its splits out beside the dock.
pcall(tern.css, "dock", [[
:root {
	--tern-dock-w: 420px;
	--tern-dock-panel: 400px;
	--tern-files-w: 240px;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel:not(.hidden)) #panel,
html:has(.plugin-mount[data-plugin="omp-commands"] .hud:not(.hidden)) #panel {
	border-left: var(--tern-dock-w) solid transparent !important;
	box-sizing: border-box !important;
}
html:has(nav.ft.on) #panel > .tn-stage {
	margin-left: 0 !important;
	right: var(--tern-files-w, 240px) !important;
}
html:has(nav.ft.on) #panel > .tn-stage > nav.ft.on {
	left: 100% !important;
	right: auto !important;
	width: var(--tern-files-w, 240px) !important;
}
html:has(nav.ft.on) #panel > .tn-stage > nav.ft.on > .ft-grip {
	display: none !important;
}
.plugin-mount[data-plugin="agent-panel"] .ap-wgrip {
	display: none;
	position: fixed;
	top: calc(var(--tn-bar, 38px) + 4px);
	bottom: calc(var(--tern-dock-bottom, 56px) - 4px);
	left: calc(var(--tern-dock-w, 420px) - 5px);
	width: 10px;
	z-index: 60;
	cursor: ew-resize;
	pointer-events: auto;
	touch-action: none;
	border-radius: 5px;
	background: linear-gradient(to right, transparent 4px, var(--l1, rgba(255, 255, 255, 0.10)) 4px 6px, transparent 6px) no-repeat;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel:not(.hidden)) .plugin-mount[data-plugin="agent-panel"] .ap-wgrip {
	display: block;
}
.plugin-mount[data-plugin="agent-panel"] .ap-wgrip:hover {
	background: color-mix(in srgb, var(--accent, #6ea8fe) 35%, transparent);
}
.plugin-mount[data-plugin="agent-panel"] .ap-fgrip {
	display: none;
	position: fixed;
	top: calc(var(--tn-bar, 38px) + 4px);
	bottom: 40px;
	right: calc(var(--tern-files-w, 240px) - 5px);
	width: 10px;
	z-index: 60;
	cursor: ew-resize;
	pointer-events: auto;
	border-radius: 5px;
	background: linear-gradient(to right, transparent 4px, var(--l2, rgba(255, 255, 255, 0.16)) 4px 6px, transparent 6px) no-repeat;
}
html:has(nav.ft.on) .plugin-mount[data-plugin="agent-panel"] .ap-fgrip {
	display: block;
}
.plugin-mount[data-plugin="agent-panel"] .ap-fgrip:hover {
	background: color-mix(in srgb, var(--accent, #6ea8fe) 45%, transparent);
}
html:has(nav.ft.on) footer#widgetbar {
	margin-left: 0 !important;
	margin-right: var(--tern-files-w, 240px) !important;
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
		local cut = limit - 3
		while cut > 0 do
			local b = string.byte(text, cut + 1)
			if b == nil or b < 0x80 or b >= 0xC0 then
				break
			end
			cut -= 1
		end
		return string.sub(text, 1, math.max(0, cut)) .. "…"
	end
	return text
end

local function basename(path: any): string
	if type(path) ~= "string" or path == "" then
		return ""
	end
	local p = string.gsub(path, "[/\\]+$", "")
	local name = string.match(p, "([^/\\]+)$")
	if name == nil or name == "" then
		return p
	end
	return name
end

local function clamp_int(v: any, lo: number, hi: number): number
	local n = tonumber(v)
	if n == nil or n ~= n then
		return 0
	end
	n = math.floor(n + 0.5)
	if n < lo then
		return lo
	end
	if n > hi then
		return hi
	end
	return n
end

local height_delta = clamp_int(tern.kv.get(KV_HEIGHT), -900, 1200)
local width_delta = clamp_int(tern.kv.get(KV_WIDTH), -120, 320)
local files_delta = clamp_int(tern.kv.get(KV_FILES), FILES_MIN - FILES_DEFAULT, FILES_MAX - FILES_DEFAULT)
local custom_titles: { [string]: string } = {}
do
	local raw = tern.kv.get(KV_TITLES)
	if type(raw) == "table" then
		for k, v in pairs(raw) do
			local title = one_line(v, 64)
			if title ~= "" then
				custom_titles[tostring(k)] = title
			end
		end
	end
end
local editing_pane: number? = nil
local edit_draft = ""
local display_names: { [number]: string } = {}
local drag: any = nil

local function size_css(): string
	local rules: { string } = {}
	if height_delta ~= 0 then
		local expr = if height_delta > 0
			then string.format("calc(30vh + %dpx)", height_delta)
			else string.format("calc(30vh - %dpx)", -height_delta)
		rules[#rules + 1] = ":root { --ap-h: " .. expr .. "; }"
	end
	if width_delta ~= 0 then
		local panel = if width_delta > 0
			then string.format("calc(400px + %dpx)", width_delta)
			else string.format("calc(400px - %dpx)", -width_delta)
		local dock = if width_delta > 0
			then string.format("calc(420px + %dpx)", width_delta)
			else string.format("calc(420px - %dpx)", -width_delta)
		rules[#rules + 1] = ":root { --tern-dock-panel: " .. panel .. "; --tern-dock-w: " .. dock .. "; }"
	end
	if files_delta ~= 0 then
		local files = if files_delta > 0
			then string.format("calc(240px + %dpx)", files_delta)
			else string.format("calc(240px - %dpx)", -files_delta)
		rules[#rules + 1] = ":root { --tern-files-w: " .. files .. "; }"
	end
	return table.concat(rules, "\n")
end

local function apply_size_css()
	pcall(tern.css, "size", size_css())
end
apply_size_css()

local last_dock_state = ""
local function apply_dock_state(model: any)
	local hidden = model == nil or model.hidden == true
	local is_collapsed = model ~= nil and model.collapsed == true
	local state = if hidden then "H" elseif is_collapsed then "C" else "E"
	if state == last_dock_state then
		return
	end
	last_dock_state = state
	local block = if hidden then "0px"
		elseif is_collapsed then "calc(var(--ap-c, 38px) + var(--tern-dock-gap, 8px))"
		else "calc(clamp(110px, var(--ap-h, 30vh), calc(100vh - var(--tn-bar, 38px) - 192px)) + var(--tern-dock-gap, 8px))"
	pcall(tern.css, "dock-state", ":root { --ap-block: " .. block .. "; }")
end
apply_dock_state(nil)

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
	local focused_kind = ""
	if focused_pane ~= nil then
		pcall(function()
			local p = cx.session:pane(focused_pane)
			if type(p) == "table" and type(p.kind) == "string" then
				focused_kind = p.kind
			end
		end)
	end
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
					local task = tasks[pane] or ""
					local title = pane_title(cx, pane)
					local alias = custom_titles[tostring(pane)] or ""
					local name = if alias ~= ""
						then alias
						elseif task ~= ""
						then task
						elseif title ~= ""
						then title
						else tostring(a.command or "omp")
					display_names[pane] = name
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
	for pane in pairs(tasks) do
		if not seen[pane] then
			tasks[pane] = nil
		end
	end
	for pane in pairs(display_names) do
		if not seen[pane] then
			display_names[pane] = nil
		end
	end
	if editing_pane ~= nil and not seen[editing_pane] then
		editing_pane = nil
		edit_draft = ""
	end

	local project = basename(cwd)
	if project == "" then
		project = if tab_title ~= "" then tab_title else "智能体"
	end
	local path_line = if cwd ~= "" then cwd elseif tab_title ~= "" then tab_title else ""
	-- A tab showing no agent panes and focused outside a terminal (a file,
	-- plugin block such as the marketplace, browser and so on) has nothing to
	-- manage: hide the panel so the block gets the whole width back.
	local hidden = #agents == 0
		and focused_kind ~= ""
		and focused_kind ~= "terminal"
		and focused_kind ~= "agent"
	return {
		hidden = hidden,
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
		editing = editing_pane or 0,
		edit_value = edit_draft,
	}
end

local function signature(model: any): string
	local parts: { string } = {
		if model.hidden then "H" else "V",
		if model.collapsed then "1" else "0",
		tostring(model.project or ""),
		tostring(model.path or ""),
		tostring(model.count or 0),
		tostring(model.active_count or 0),
		tostring(model.overall or ""),
		if model.can_start then "1" else "0",
		tostring(model.new_draft or ""),
		tostring(model.editing or 0),
		tostring(model.edit_value or ""),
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
			if a.interruptible then "1" else "0",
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
	apply_dock_state(model)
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

local function open_agent(cx: any, pane: number)
	finished[pane] = nil
	pcall(function()
		cx.layout:focus(pane)
	end)
	refresh(cx)
end

local function save_titles()
	local out: { [string]: string } = {}
	for k, v in pairs(custom_titles) do
		if type(v) == "string" and v ~= "" then
			out[tostring(k)] = v
		end
	end
	pcall(tern.kv.set, KV_TITLES, out)
end

local function commit_title(cx: any, pane: number, value: any)
	local clean = one_line(if type(value) == "string" then value else edit_draft, 64)
	local key = tostring(pane)
	if clean == "" then
		custom_titles[key] = nil
	else
		custom_titles[key] = clean
	end
	save_titles()
	editing_pane = nil
	edit_draft = ""
	refresh(cx, true)
end

local function start_editing(cx: any, pane: number)
	editing_pane = pane
	edit_draft = custom_titles[tostring(pane)] or display_names[pane] or ""
	refresh(cx, true)
end

local function cancel_editing(_cx: any)
	-- Escape is claimed by the edit field's shortcut; hide the field after the
	-- shortcut handler returns so its focus hand-back stays clean.
	editing_pane = nil
	edit_draft = ""
	tern.timer(0, function(cx: any)
		refresh(cx, true)
	end)
end

local function parse_xy(value: any): (number?, number?, string)
	if type(value) ~= "string" then
		return nil, nil, ""
	end
	local x, y, pid = string.match(value, "^([%-%d%.]+),([%-%d%.]+),(.*)$")
	return tonumber(x), tonumber(y), tostring(pid or "")
end

local function same_pointer(a: any, b: any): boolean
	if a == nil or b == nil then
		return true
	end
	return tostring(a) == tostring(b)
end

local function begin_drag(kind: string, x: any, y: any, pointer: string)
	if kind == "height" then
		drag = { kind = "height", start_y = tonumber(y) or 0, base = height_delta, pointer = pointer }
	elseif kind == "files" then
		drag = { kind = "files", start_x = tonumber(x) or 0, base = files_delta, pointer = pointer }
	else
		drag = { kind = "width", start_x = tonumber(x) or 0, base = width_delta, pointer = pointer }
	end
end

local function move_drag(x: number?, y: number?)
	if drag == nil then
		return
	end
	if drag.kind == "height" then
		if y == nil then
			return
		end
		local next_delta = clamp_int(drag.base + (y - drag.start_y), -900, 1200)
		if next_delta ~= height_delta then
			height_delta = next_delta
			apply_size_css()
		end
	elseif drag.kind == "width" then
		if x == nil then
			return
		end
		local next_delta = clamp_int(drag.base + (x - drag.start_x), -120, 320)
		if next_delta ~= width_delta then
			width_delta = next_delta
			apply_size_css()
		end
	elseif drag.kind == "files" then
		if x == nil then
			return
		end
		local next_delta = clamp_int(drag.base + (drag.start_x - x), FILES_MIN - FILES_DEFAULT, FILES_MAX - FILES_DEFAULT)
		if next_delta ~= files_delta then
			files_delta = next_delta
			apply_size_css()
		end
	end
end

on_event = function(ev: any, cx: any)
	if type(ev) ~= "table" then
		return
	end
	local key = tostring(ev.key or "")
	local kind = tostring(ev.ev or "")
	local value = ev.value
	local edit_input_pane = tonumber(string.match(key, "^a(%d+)%-edit%-input$"))
	if kind == "input" then
		if key == "new-input" then
			new_draft = tostring(value or "")
		elseif edit_input_pane ~= nil and editing_pane == edit_input_pane then
			edit_draft = tostring(value or "")
		end
		return
	end
	if kind == "submit" then
		if key == "new-input" then
			if type(value) == "string" then
				new_draft = value
			end
			start_agent(cx)
		elseif edit_input_pane ~= nil and editing_pane == edit_input_pane then
			commit_title(cx, edit_input_pane, value)
		end
		return
	end
	if kind == "blur" then
		if edit_input_pane ~= nil and editing_pane == edit_input_pane then
			commit_title(cx, edit_input_pane, edit_draft)
		end
		return
	end
	if kind == "shortcut" then
		if tostring(value or "") == "cancel_edit" then
			cancel_editing(cx)
		end
		return
	end
	if kind == "pointerdown" then
		local x, y, pid = parse_xy(value)
		if key == "grip" then
			begin_drag("height", x, y, pid)
		elseif key == "wgrip" then
			begin_drag("width", x, y, pid)
		elseif key == "fgrip" then
			begin_drag("files", x, y, pid)
		end
		return
	end
	if kind == "pointermove" or kind == "pointerup" or kind == "pointercancel" then
		if drag ~= nil then
			local x, y, pid = parse_xy(value)
			if same_pointer(drag.pointer, pid) then
				if kind ~= "pointercancel" then
					move_drag(x, y)
				end
				if kind == "pointerup" or kind == "pointercancel" then
					if drag.kind == "height" then
						tern.kv.set(KV_HEIGHT, height_delta)
					elseif drag.kind == "files" then
						tern.kv.set(KV_FILES, files_delta)
					else
						tern.kv.set(KV_WIDTH, width_delta)
					end
					drag = nil
				end
			end
		end
		return
	end
	if kind == "dblclick" then
		if key == "grip" then
			height_delta = 0
			tern.kv.set(KV_HEIGHT, 0)
			apply_size_css()
			return
		elseif key == "wgrip" then
			width_delta = 0
			tern.kv.set(KV_WIDTH, 0)
			apply_size_css()
			return
		elseif key == "fgrip" then
			files_delta = 0
			tern.kv.set(KV_FILES, 0)
			apply_size_css()
			return
		end
		local name_pane = tonumber(string.match(key, "^a(%d+)%-name$"))
		if name_pane ~= nil then
			start_editing(cx, name_pane)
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
		if act == "edit" then
			start_editing(cx, pane)
			return
		end
		if act == "interrupt" then
			pcall(function()
				cx.agents:interrupt(pane)
			end)
			refresh(cx)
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
tern.on("pane_closed", function(ev, cx)
	if type(ev) == "table" then
		local pane = tonumber(ev.pane)
		if pane ~= nil then
			local key = tostring(pane)
			if custom_titles[key] ~= nil then
				custom_titles[key] = nil
				save_titles()
			end
			if editing_pane == pane then
				editing_pane = nil
				edit_draft = ""
			end
		end
	end
	guarded(cx)
end)
tern.on("tab_created", function(_ev, cx)
	guarded(cx)
end)
tern.on("tab_closed", function(_ev, cx)
	guarded(cx)
end)

mount_now({
	hidden = false,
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
	editing = 0,
	edit_value = "",
})

tern.timer(0, tick)

