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
local POLL_MS = 600
local IDLE_POLL_MS = 2000
local FULL_WORK_MS = 2500
local FULL_IDLE_MS = 15000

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
	if n < -900 then
		return -900
	end
	if n > 1200 then
		return 1200
	end
	return n
end
local height_delta = clamp_delta(tern.kv.get(KV_HEIGHT))
local drag: any = nil
local function size_css(): string
	if height_delta == 0 then
		return ""
	end
	local expr = if height_delta > 0
		then string.format("calc(clamp(140px, 26vh, 360px) + %dpx)", height_delta)
		else string.format("calc(clamp(140px, 26vh, 360px) - %dpx)", -height_delta)
	local eff = string.format(
		"clamp(72px, %s, calc(100vh - var(--tn-bar, 38px) - 192px))",
		expr
	)
	return ":root { --thk-h: " .. eff .. "; }"
end
local function apply_size_css()
	pcall(tern.css, "size", size_css())
end
apply_size_css()

local last_dock_state = ""
local function apply_dock_state(model: any)
	local visible = model ~= nil and model.visible == true
	local is_collapsed = model ~= nil and model.collapsed == true
	local state = if not visible then "H" elseif is_collapsed then "C" else "E"
	if state == last_dock_state then
		return
	end
	last_dock_state = state
	local block = if not visible then "0px"
		elseif is_collapsed then "calc(var(--thk-c, 38px) + var(--tern-dock-gap, 8px))"
		else "calc(var(--thk-h, clamp(140px, 26vh, 360px)) + var(--tern-dock-gap, 8px))"
	pcall(tern.css, "dock-state", ":root { --thk-block: " .. block .. "; }")
end
apply_dock_state(nil)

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
/* Thought blocks belong to the thinking panel, not the chat stream. */
.sf-main [data-chat-part="thought"] {
	display: none !important;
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
	apply_dock_state(model)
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

-- Read only the recent tail of the current turn instead of the whole surface:
-- a shallow pass lists the top-level nodes (depth 1, no bodies), then we walk
-- the newest messages backwards until enough thinking steps for the panel are
-- found. Keep the window at about twice the visible steps; older messages
-- stay out of the scan until a future on-demand view asks for them.
local SCAN_TOP_NODES = 5000
local SCAN_TOP_CHARS = 8000
local SCAN_SUBTREE_NODES = 600
local SCAN_SUBTREE_CHARS = 24000
local SCAN_MAX_MESSAGES = 8

local function scan_full(cx: any, pane: number): any
	local ok, surf = pcall(function()
		return cx.session:surface(pane, { nodes = SCAN_TOP_NODES, max_chars = SCAN_TOP_CHARS, depth = 1 })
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
	local scanned = 0
	for i = #tops, last_prompt + 1, -1 do
		if scanned >= SCAN_MAX_MESSAGES or #steps >= MAX_STEPS then
			break
		end
		scanned = scanned + 1
		local id = tostring(tops[i].id or "")
		if id ~= "" then
			local ok2, sub = pcall(function()
				return cx.session:surface(pane, { root = id, nodes = SCAN_SUBTREE_NODES, max_chars = SCAN_SUBTREE_CHARS })
			end)
			if ok2 and type(sub) == "table" and type(sub.main) == "table" then
				local found = {}
				collect_thinking(sub.main, found)
				if #found > 0 then
					if last_top == nil then
						last_top = id
					end
					for k = #found, 1, -1 do
						table.insert(steps, 1, found[k])
					end
				end
			end
		end
	end
	if #steps > MAX_STEPS then
		local trimmed = {}
		local first = #steps - MAX_STEPS + 1
		for i = first, #steps do
			trimmed[#trimmed + 1] = steps[i]
		end
		steps = trimmed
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
	if cached and force and tern.now() - stamps_at < 5000 then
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
		return cx.session:surface(pane, { root = root_target, nodes = 150, max_chars = 20000 })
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
	if type(ev) ~= "table" then
		return
	end
	local kind = tostring(ev.ev or "")
	local key = tostring(ev.key or "")
	if kind == "click" and key == "head" then
		collapsed = not collapsed
		tern.kv.set("collapsed", collapsed)
		full_at = -1e9
		guarded_update(cx)
		return
	end
	if key == "grip" and kind == "dblclick" then
		height_delta = 0
		tern.kv.set(KV_HEIGHT, 0)
		apply_size_css()
		return
	end
	if key == "grip" and kind == "pointerdown" then
		drag = {
			start_y = tonumber(ev.clientY) or 0,
			base = height_delta,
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
					if next_delta ~= height_delta then
						height_delta = next_delta
						apply_size_css()
					end
				end
			end
			if kind == "pointerup" or kind == "pointercancel" then
				tern.kv.set(KV_HEIGHT, height_delta)
				drag = nil
			end
		end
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
