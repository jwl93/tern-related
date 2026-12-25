--!nonstrict
-- Window half: left-docked "思考" panel showing the focused omp chat's
-- thinking process for the current turn, newest first. It reads the omp TSP
-- surface (`omp.thinking` / `omp.thinking.live` sections): a periodic full
-- read finds the turn's thinking nodes, then cheap `root` reads follow the
-- live one as its text streams. Start times come from live observation or
-- from the omp session file's thinking message timestamps. Inline thought
-- blocks in the chat are hidden via CSS.

local MOUNT_ID = "panel"
local MAX_STEPS = 4
local POLL_MS = 300
local IDLE_POLL_MS = 1000
local FULL_WORK_MS = 1000
local FULL_IDLE_MS = 5000

local mounted = false
local last_sig = ""
local collapsed = tern.kv.get("collapsed") == true
local full_at = -1e9
local root_target: string? = nil
local cached: any = nil
local on_event: any = nil

local observed: any = {}
local stamps_cache: any = nil
local stamps_pending: any = nil
local stamps_seq = 0
local stamps_at = -1e9
local guarded_update: any = nil

pcall(tern.css, "thinking-dock", [[
:root {
	--thk-h: clamp(160px, 26vh, 360px);
	--thk-c: 38px;
}
/* Thought blocks belong to the thinking panel, not the chat stream. */
.sf-main [data-chat-part="thought"] {
	display: none !important;
}
/* Keep the thinking panel in the dock under the multi-agent panel. */
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.collapsed) .plugin-mount[data-plugin="omp-thinking"][data-ui="panel"] {
	top: calc(var(--tn-bar, 38px) + 48px) !important;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.hidden) .plugin-mount[data-plugin="omp-thinking"][data-ui="panel"] {
	top: calc(var(--tn-bar, 38px) + 10px) !important;
}
/* Push the omp commands panel below the thinking panel while it shows. */
html:has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden):not(.collapsed)) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] {
	top: calc(30vh + var(--tn-bar, 38px) + 20px + var(--thk-h) + 8px) !important;
}
html:has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden):not(.collapsed)) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] .hud {
	max-height: calc(70vh - var(--tn-bar, 38px) - 76px - var(--thk-h) - 8px) !important;
}
html:has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden).collapsed) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] {
	top: calc(30vh + var(--tn-bar, 38px) + 20px + var(--thk-c) + 8px) !important;
}
html:has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden).collapsed) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] .hud {
	max-height: calc(70vh - var(--tn-bar, 38px) - 76px - var(--thk-c) - 8px) !important;
}
/* Multi-agent panel collapsed: dock starts at bar + 48px. */
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.collapsed):has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden):not(.collapsed)) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] {
	top: calc(var(--tn-bar, 38px) + 48px + var(--thk-h) + 8px) !important;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.collapsed):has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden):not(.collapsed)) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] .hud {
	max-height: calc(100vh - var(--tn-bar, 38px) - 124px - var(--thk-h) - 8px) !important;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.collapsed):has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden).collapsed) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] {
	top: calc(var(--tn-bar, 38px) + 48px + var(--thk-c) + 8px) !important;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.collapsed):has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden).collapsed) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] .hud {
	max-height: calc(100vh - var(--tn-bar, 38px) - 124px - var(--thk-c) - 8px) !important;
}
/* Multi-agent panel hidden: dock starts at bar + 10px. */
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.hidden):has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden):not(.collapsed)) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] {
	top: calc(var(--tn-bar, 38px) + 10px + var(--thk-h) + 8px) !important;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.hidden):has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden):not(.collapsed)) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] .hud {
	max-height: calc(100vh - var(--tn-bar, 38px) - 76px - var(--thk-h) - 8px) !important;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.hidden):has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden).collapsed) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] {
	top: calc(var(--tn-bar, 38px) + 10px + var(--thk-c) + 8px) !important;
}
html:has(.plugin-mount[data-plugin="agent-panel"] .ap-panel.hidden):has(.plugin-mount[data-plugin="omp-thinking"] .thk:not(.hidden).collapsed) .plugin-mount[data-plugin="omp-commands"][data-ui="panel"] .hud {
	max-height: calc(100vh - var(--tn-bar, 38px) - 76px - var(--thk-c) - 8px) !important;
}
]])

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

local function fmt_at(ms: any, now_sec: number): string
	local n = tonumber(ms)
	if n == nil or n <= 0 then
		return ""
	end
	local secs = math.floor(n / 1000)
	if os.date("%Y-%m-%d", secs) == os.date("%Y-%m-%d", now_sec) then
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

local function empty_model()
	return { visible = false, collapsed = collapsed, status = "", steps = tern.json.array({}) }
end

local function build_signature(model: any): string
	local parts: { string } = {
		if model.visible then "1" else "0",
		if model.collapsed then "1" else "0",
		tostring(model.status or ""),
	}
	for _, step in ipairs(model.steps or {}) do
		parts[#parts + 1] = tostring(step.at or "") .. "\t" .. tostring(step.label or "") .. "\t" .. tostring(step.took or "") .. "\t" .. tostring(step.text or "")
	end
	return table.concat(parts, "\n")
end

local function mount_now(model: any)
	local ok = pcall(tern.ui.mount, MOUNT_ID, {
		ui = "panel",
		slot = "overlay.panel",
		model = model,
		event = function(ev, cx)
			if on_event then
				on_event(ev, cx)
			end
		end,
		closed = function()
			mounted = false
		end,
	})
	mounted = ok
end

local function push(model: any)
	local sig = build_signature(model)
	if sig == last_sig and mounted then
		return
	end
	last_sig = sig
	if not mounted then
		mount_now(model)
		return
	end
	local ok = pcall(tern.ui.update, MOUNT_ID, model)
	if not ok then
		mounted = false
		last_sig = ""
		mount_now(model)
	end
end

local function focused_omp(cx: any): any
	if cx == nil then
		return nil
	end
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

local function is_thinking(node: any): boolean
	if type(node) ~= "table" or type(node.p) ~= "table" then
		return false
	end
	local role = tostring(node.p.role or "")
	return role == "omp.thinking" or role == "omp.thinking.live"
end

local function thinking_body(node: any): string
	local parts = {}
	if type(node.c) == "table" then
		for _, child in ipairs(node.c) do
			if type(child) == "table" and child.k == "md" and type(child.p) == "table" and type(child.p.text) == "string" then
				parts[#parts + 1] = child.p.text
			end
		end
		if #parts == 0 then
			for i = 2, #node.c do
				local child = node.c[i]
				if type(child) == "table" and type(child.p) == "table" then
					if type(child.p.text) == "string" then
						parts[#parts + 1] = child.p.text
					elseif type(child.p.spans) == "table" then
						local spans = {}
						for _, sp in ipairs(child.p.spans) do
							if type(sp) == "table" and type(sp.t) == "string" then
								spans[#spans + 1] = sp.t
							end
						end
						parts[#parts + 1] = table.concat(spans)
					end
				end
			end
		end
	end
	return table.concat(parts, "\n")
end

local function parse_step(node: any): any
	local p = if type(node.p) == "table" then node.p else {}
	local role = tostring(p.role or "")
	return {
		id = tostring(node.id or ""),
		live = role == "omp.thinking.live" or p.live == true,
		took = tonumber(p.took),
		text = thinking_body(node),
	}
end

local function collect_thinking(node: any, out: any)
	if type(node) ~= "table" then
		return
	end
	if is_thinking(node) then
		out[#out + 1] = parse_step(node)
		return
	end
	if type(node.c) == "table" then
		for _, child in ipairs(node.c) do
			collect_thinking(child, out)
		end
	end
end

local function role_of(node: any): string
	if type(node) ~= "table" or type(node.p) ~= "table" then
		return ""
	end
	return tostring(node.p.role or "")
end

local function chat_part_of(node: any): string
	if type(node) ~= "table" or type(node.p) ~= "table" then
		return ""
	end
	return tostring(node.p.chatPart or "")
end

-- Read the whole surface once and collect the current turn's thinking steps:
-- everything after the last user prompt in main.
local function scan_full(cx: any, pane: number): any
	local ok, surf = pcall(function()
		return cx.session:surface(pane, { nodes = 5000, max_chars = 200000 })
	end)
	if not ok or type(surf) ~= "table" or type(surf.main) ~= "table" then
		return nil
	end
	local tops = if type(surf.main.c) == "table" then surf.main.c else {}
	local last_prompt = nil
	local prompt_key = ""
	for i = #tops, 1, -1 do
		local node = tops[i]
		local role = role_of(node)
		if role == "omp.user" or chat_part_of(node) == "prompt" then
			last_prompt = i
			prompt_key = tostring(node.id or "")
			break
		end
	end
	if last_prompt == nil then
		return { steps = {}, count = 0, last_top = nil, prompt_key = "" }
	end
	local steps = {}
	local last_top = nil
	for i = last_prompt + 1, #tops do
		local before = #steps
		collect_thinking(tops[i], steps)
		if #steps > before then
			last_top = tostring(tops[i].id or "")
			if last_top == "" then
				last_top = nil
			end
		end
	end
	for i, step in ipairs(steps) do
		step.index = i
	end
	return { steps = steps, count = #steps, last_top = last_top, prompt_key = prompt_key }
end

-- Wall-clock start (and monotonic anchor) for each step, for the time column.
local function apply_stamps(session: string, steps: any, prompt_key: string)
	local stamps = nil
	if stamps_cache ~= nil and stamps_cache.path == session and stamps_cache.prompt == prompt_key then
		stamps = stamps_cache.stamps
	end
	local now_wall = os.time() * 1000
	local now_mono = tern.now()
	local finished = {}
	for _, step in ipairs(steps) do
		local key = session .. "|" .. tostring(step.id)
		local obs = observed[key]
		if obs == nil and step.live then
			obs = { wall = now_wall, mono = now_mono }
			observed[key] = obs
		end
		if obs ~= nil then
			step.at = obs.wall
			step.mono_start = obs.mono
		end
		if not step.live then
			finished[#finished + 1] = step
		end
	end
	if type(stamps) ~= "table" then
		return
	end
	-- JSONL falls behind only at the end; align from the newest finished step
	-- when the surface dropped older steps.
	local offset = math.max(0, #stamps - #finished)
	for k, step in ipairs(finished) do
		if step.at == nil then
			local end_ms = tonumber(stamps[offset + k])
			if end_ms ~= nil then
				local obs = { wall = end_ms - (tonumber(step.took) or 0), mono = now_mono }
				observed[session .. "|" .. tostring(step.id)] = obs
				step.at = obs.wall
				step.mono_start = obs.mono
			end
		end
	end
end

local function ensure_stamps(cx: any, agent: any, prompt_key: string, force: boolean?)
	local session = tostring(agent.omp_session_file or "")
	if session == "" then
		return
	end
	if stamps_pending ~= nil and stamps_pending.path == session and stamps_pending.prompt == prompt_key then
		return
	end
	local cached = stamps_cache ~= nil and stamps_cache.path == session and stamps_cache.prompt == prompt_key
	if cached and not force then
		return
	end
	if cached and force and tern.now() - stamps_at < 1500 then
		return
	end
	stamps_at = tern.now()
	stamps_seq = stamps_seq + 1
	local seq = stamps_seq
	stamps_pending = { path = session, prompt = prompt_key, seq = seq }
	local ok = pcall(tern.process.run, { python_bin(), plugin_dir() .. "/thinking_times.py", session }, {
		timeout_ms = 4000,
	}, function(result, rcx)
		if stamps_pending ~= nil and stamps_pending.seq == seq then
			stamps_pending = nil
		end
		if type(result) ~= "table" or result.status ~= 0 then
			return
		end
		local okd, data = pcall(tern.json.decode, tostring(result.stdout or ""))
		if not okd or type(data) ~= "table" then
			return
		end
		local stamps = {}
		for i, v in ipairs(data) do
			local n = tonumber(v)
			if n ~= nil then
				stamps[i] = n
			end
		end
		stamps_cache = { path = session, prompt = prompt_key, stamps = stamps }
		stamps_at = tern.now()
		full_at = -1e9
		local cx2 = rcx or cx
		if cx2 ~= nil and guarded_update ~= nil then
			guarded_update(cx2)
		end
	end)
	if not ok and stamps_pending ~= nil and stamps_pending.seq == seq then
		stamps_pending = nil
	end
end

-- Cheap live read of the top-level node holding the latest thought.
local function refresh_root(cx: any, agent: any, pane: number)
	if cached == nil or root_target == nil then
		return
	end
	local ok, surf = pcall(function()
		return cx.session:surface(pane, { root = root_target, nodes = 300, max_chars = 40000 })
	end)
	if not ok or type(surf) ~= "table" or type(surf.main) ~= "table" then
		return
	end
	local found = {}
	collect_thinking(surf.main, found)
	if #found == 0 then
		return
	end
	local fresh = found[#found]
	local list = cached.steps
	local last = list[#list]
	if last == nil then
		return
	end
	fresh.index = last.index
	local session = tostring(agent.omp_session_file or "")
	local obs = observed[session .. "|" .. tostring(fresh.id)] or observed[session .. "|" .. tostring(last.id)]
	if obs ~= nil then
		fresh.at = obs.wall
		fresh.mono_start = obs.mono
	end
	list[#list] = fresh
end

local function build_model(agent: any, state: any): any
	if state == nil or #state.steps == 0 then
		return nil
	end
	local now = os.time()
	local rows = {}
	-- Newest first, like the omp commands panel.
	for i = #state.steps, 1, -1 do
		local step = state.steps[i]
		local label = "思考 " .. tostring(step.index)
		local took = ""
		if step.live then
			took = "思考中…"
		elseif step.took ~= nil then
			took = fmt_took(step.took)
		end
		rows[#rows + 1] = {
			index = step.index,
			live = step.live == true,
			at = fmt_at(step.at, now),
			label = label,
			took = took,
			text = step.text or "",
		}
	end
	local last = state.steps[#state.steps]
	local live = last.live == true
	local status = tostring(state.count) .. " 段"
	if live then
		status = status .. " · 思考中"
	elseif last.took ~= nil then
		status = status .. " · " .. fmt_took(last.took)
	end
	return {
		visible = true,
		collapsed = collapsed,
		state = tostring(agent.state or ""),
		live = live,
		status = status,
		count = state.count,
		steps = tern.json.array(rows),
	}
end

local function update(cx: any): boolean
	if cx == nil then
		return false
	end
	local agent = focused_omp(cx)
	if agent == nil then
		cached = nil
		root_target = nil
		full_at = -1e9
		push(empty_model())
		return false
	end
	if cached ~= nil and cached.pane ~= agent.pane then
		cached = nil
		root_target = nil
		full_at = -1e9
	end
	local now = tern.now()
	local working = tostring(agent.state or "") == "working"
	local full_interval = if working then FULL_WORK_MS else FULL_IDLE_MS
	local full_due = cached == nil or now - full_at >= full_interval
	if full_due then
		local result = scan_full(cx, agent.pane)
		full_at = now
		if result == nil then
			cached = nil
			root_target = nil
			push(empty_model())
			return working
		end
		local all = result.steps
		local count = result.count
		local session = tostring(agent.omp_session_file or "")
		ensure_stamps(cx, agent, result.prompt_key or "")
		apply_stamps(session, all, result.prompt_key or "")
		local missing_at = false
		for _, step in ipairs(all) do
			if not step.live and step.at == nil then
				missing_at = true
				break
			end
		end
		if missing_at then
			ensure_stamps(cx, agent, result.prompt_key or "", true)
		end
		local trimmed = {}
		local first = math.max(1, count - MAX_STEPS + 1)
		for i = first, count do
			trimmed[#trimmed + 1] = all[i]
		end
		cached = {
			pane = agent.pane,
			steps = trimmed,
			count = count,
			state = tostring(agent.state or ""),
		}
		root_target = result.last_top
	else
		cached.state = tostring(agent.state or "")
		if root_target ~= nil then
			refresh_root(cx, agent, agent.pane)
		end
	end
	local model = build_model(agent, cached)
	if model == nil then
		push(empty_model())
	else
		push(model)
	end
	local still_live = cached ~= nil and cached.steps[#cached.steps] ~= nil and cached.steps[#cached.steps].live == true
	return working or still_live
end

guarded_update = function(cx: any)
	if cx == nil then
		return
	end
	local ok, err = pcall(update, cx)
	if not ok then
		tern.log.warn("omp-thinking: " .. tostring(err))
	end
end

on_event = function(ev: any, cx: any)
	if type(ev) ~= "table" or ev.ev ~= "click" then
		return
	end
	if tostring(ev.key or "") == "head" then
		collapsed = not collapsed
		tern.kv.set("collapsed", collapsed)
		full_at = -1e9
		guarded_update(cx)
	end
end

local function tick(cx: any)
	local active = false
	if cx ~= nil then
		local ok, resumed = pcall(update, cx)
		if ok then
			active = resumed == true
		else
			tern.log.warn("omp-thinking: " .. tostring(resumed))
		end
	end
	tern.timer(if active then POLL_MS else IDLE_POLL_MS, tick)
end

local function kick(cx: any)
	full_at = -1e9
	guarded_update(cx)
end

push(empty_model())

tern.on("window_start", function(_ev, cx)
	kick(cx)
end)
tern.on("focus", function(_ev, cx)
	kick(cx)
end)
tern.on("agent_state", function(_ev, cx)
	kick(cx)
end)
tern.on("agent_finished", function(_ev, cx)
	kick(cx)
end)
tern.on("title", function(_ev, cx)
	guarded_update(cx)
end)
tern.on("pane_created", function(_ev, cx)
	kick(cx)
end)
tern.on("pane_closed", function(_ev, cx)
	kick(cx)
end)

tern.timer(0, tick)
