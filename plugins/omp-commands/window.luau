--!nonstrict
-- Left-docked HUD with the latest commands of the focused omp session.
-- The window half reads the focused agent's transcript through `cx.agents`
-- and feeds a small model to the `panel` UI entry; it runs in every window.

local MOUNT_ID = "hud"
local MAX_ROWS = 10
local POLL_MS = 500
local TRANSCRIPT_LAST = 60

local mounted = false
local last_sig = ""
local collapsed = tern.kv.get("collapsed") == true
local on_event: any

-- Share the left dock column with the multi-agent panel: the main border
-- shifts the stage (Files pane included) right so the dock never covers it.
pcall(tern.css, "dock", [[
:root { --tern-dock-w: 420px; --tern-dock-panel: 400px; --tern-files-w: 240px; }
@media (max-width: 1500px) { :root { --tern-dock-w: 340px; --tern-dock-panel: 320px; } }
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
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.collapsed) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] {
	top: calc(var(--tn-bar, 38px) + 48px) !important;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.collapsed) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] .hud {
	max-height: calc(100vh - var(--tn-bar, 38px) - 124px) !important;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.hidden) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] {
	top: calc(var(--tn-bar, 38px) + 10px) !important;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.hidden) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] .hud {
	max-height: calc(100vh - var(--tn-bar, 38px) - 76px) !important;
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
		parts[#parts + 1] = (row.tone or "") .. "\t" .. (row.at or "") .. "\t" .. (row.text or "") .. "\t" .. (row.took or "")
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
	if ok and type(messages) == "table" then
		for _, message in ipairs(messages) do
			local tools = message.tools
			if type(tools) == "table" then
				for _, tool in ipairs(tools) do
					if is_command(tool) then
						commands[#commands + 1] = tool
					end
				end
			end
		end
	end
	local rows = {}
	local first = math.max(1, #commands - MAX_ROWS + 1)
	local now = os.time()
	for i = #commands, first, -1 do
		local tool = commands[i]
		rows[#rows + 1] = {
			text = describe(tool),
			tone = tone(tool.status),
			at = fmt_at(tool.at, now),
			took = fmt_took(if tool.took ~= nil then tool.took else tool.age),
		}
	end
	return {
		visible = true,
		collapsed = collapsed,
		state = tostring(agent.state or ""),
		rows = tern.json.array(rows),
		total = #commands,
	}
end

local function update(cx)
	local agent = focused_omp(cx)
	if agent == nil then
		push(empty_model())
		return
	end
	push(build(agent, cx))
end

local function guarded_update(cx)
	if cx == nil then
		return
	end
	local ok, err = pcall(update, cx)
	if not ok then
		tern.log.warn("omp-commands: " .. tostring(err))
	end
end

on_event = function(ev, cx)
	if type(ev) ~= "table" or ev.ev ~= "click" then
		return
	end
	if tostring(ev.key or "") == "head" then
		collapsed = not collapsed
		tern.kv.set("collapsed", collapsed)
		guarded_update(cx)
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
