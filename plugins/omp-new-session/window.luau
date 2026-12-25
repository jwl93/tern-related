--!nonstrict
-- Window half: adds a "New session" button beside the focused omp chat's send
-- button. Reads the composer draft from the omp surface, forks the current
-- omp session into a new tab with that draft (so the new chat keeps the
-- original conversation's context), and clears the original draft so the
-- current conversation is left untouched.

local MOUNT_ID = "button"
local POLL_MS = 500
local GEOM_RETRY_MS = 2000
local VIEW_CHECK_MS = 2000
local BUTTON_W = 64
local BUTTON_H = 32
local GAP = 8
local PAD_RIGHT = BUTTON_W + GAP

local SELECTOR = 'section.tn-pane.foot.on [data-role="omp.composer.send"], section.tn-pane.foot.on [data-role="omp.composer.stop"]'

local mounted = false
local geom_request = false
local view_request = false
local last_view_check = -1e9
local last_viewport: string? = nil
local current_pane: number? = nil
local geom: any = nil
local geom_cache: { [number]: any } = {}
local last_geom_try = -1e9
local last_visible: boolean? = nil
local last_enabled: boolean? = nil
local sending = false

-- Reserve room in the focused omp composer bar for the new button, so the
-- send/stop button shifts left instead of being covered.
pcall(tern.css, "composer", string.format([[
section.tn-pane.foot.on .sf-dock [data-role="omp.composer.send"],
section.tn-pane.foot.on .sf-dock [data-role="omp.composer.stop"] {
	margin-right: %dpx !important;
}
]], PAD_RIGHT))

pcall(tern.css, "place", [[
.plugin-mount[data-plugin="omp-new-session"] .ons-btn {
	left: -9999px !important;
	top: -9999px !important;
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

local function one_line(s: any): string
	if type(s) ~= "string" then
		return ""
	end
	local text = string.gsub(s, "[%s\r\n\t]+", " ")
	return trim(text)
end

local function shell_quote(path: string): string
	local os_name = if tern.runtime then tostring(tern.runtime.os or "") else ""
	if os_name == "windows" then
		-- Tern's Windows shell is PowerShell; single quotes keep paths with
		-- spaces or `$` literal (an inner quote doubles).
		return "'" .. string.gsub(path, "'", "''") .. "'"
	end
	return "'" .. string.gsub(path, "'", "'\\''") .. "'"
end

-- The omp command that forks the current chat into a new session, or nil when
-- the chat has no saved session file to fork.
local function fork_command(agent: any): string?
	if type(agent) ~= "table" or type(agent.omp_session_file) ~= "string" or agent.omp_session_file == "" then
		return nil
	end
	local exists = false
	pcall(function()
		exists = tern.fs.exists(agent.omp_session_file) == true
	end)
	if not exists then
		return nil
	end
	return "omp --fork " .. shell_quote(agent.omp_session_file)
end

local function toast(cx, level: string, text: string, sub: string?)
	pcall(function()
		cx:toast(level, text, sub)
	end)
end

local function control_socket(): string
	local env_sock = tern.getenv("TERN_PANE_SOCKET")
	if type(env_sock) == "string" and env_sock ~= "" then
		return env_sock
	end
	local os_name = if tern.runtime then tostring(tern.runtime.os or "") else ""
	if os_name == "windows" then
		-- Window plugins do not inherit a pane's TERN_PANE_SOCKET. Tern's
		-- Windows daemon/window control endpoint is the named pipe below.
		local user = tern.getenv("USERNAME") or tern.getenv("USER") or ""
		if type(user) == "string" and user ~= "" then
			return "\\\\.\\pipe\\tern-" .. user .. "-admin"
		end
		return ""
	end
	local home = tern.getenv("HOME")
	if type(home) ~= "string" or home == "" then
		return ""
	end
	if os_name == "macos" then
		return home .. "/Library/Application Support/Tern/daemon.sock"
	end
	if os_name == "linux" then
		local xdg = tern.getenv("XDG_CONFIG_HOME")
		if type(xdg) == "string" and xdg ~= "" then
			return xdg .. "/tern/daemon.sock"
		end
		return home .. "/.config/tern/daemon.sock"
	end
	return ""
end

local function find_editor(node: any): any
	if type(node) ~= "table" then
		return nil
	end
	if node.k == "editor" then
		return node
	end
	if type(node.c) == "table" then
		for _, child in ipairs(node.c) do
			local found = find_editor(child)
			if found ~= nil then
				return found
			end
		end
	end
	return nil
end

-- The focused pane's omp composer state: nil when the focused pane is not an
-- omp chat with a composer, else the agent info, pane id and draft text.
local function composer_state(cx: any): any
	local pane = cx.session:focused()
	if pane == nil then
		return nil
	end
	local agent = nil
	local ok, agents = pcall(function()
		return cx.agents:list()
	end)
	if ok and type(agents) == "table" then
		for _, a in ipairs(agents) do
			if type(a) == "table" and a.pane == pane and type(a.omp_session_file) == "string" then
				agent = a
				break
			end
		end
	end
	if agent == nil then
		return nil
	end
	-- Read only the dock region: on long sessions the full surface can hit
	-- its node budget before the dock, leaving surf.dock empty.
	local ok_surf, surf = pcall(function()
		return cx.session:surface(pane, { root = "dock", nodes = 400, max_chars = 30000 })
	end)
	if not ok_surf or type(surf) ~= "table" then
		return nil
	end
	local dock = if type(surf.dock) == "table" then surf.dock else surf.main
	if type(dock) ~= "table" then
		return nil
	end
	local editor = find_editor(dock)
	if editor == nil or type(editor.p) ~= "table" then
		return nil
	end
	return {
		pane = pane,
		agent = agent,
		text = tostring(editor.p.text or ""),
	}
end

local function push_ui(visible: boolean, enabled: boolean)
	if mounted and visible == last_visible and enabled == last_enabled then
		return
	end
	last_visible = visible
	last_enabled = enabled
	local model = { visible = visible, enabled = enabled }
	if not mounted then
		local ok = pcall(tern.ui.mount, MOUNT_ID, {
			ui = "panel",
			slot = "overlay.panel",
			model = model,
			event = function() end,
			closed = function()
				mounted = false
			end,
		})
		mounted = ok
		return
	end
	local ok = pcall(tern.ui.update, MOUNT_ID, model)
	if not ok then
		-- Remount on the next state change instead of staying hidden.
		mounted = false
		last_visible = nil
		last_enabled = nil
	end
end

local last_place_css = ""
local function set_place(x: number, y: number)
	local css = string.format([[
.plugin-mount[data-plugin="omp-new-session"] .ons-btn {
	left: %.2fpx !important;
	top: %.2fpx !important;
}
]], x, y)
	if css == last_place_css then
		return
	end
	last_place_css = css
	pcall(tern.css, "place", css)
end

local function viewport_key_from_header(header: any): string?
	if type(header) ~= "table" or type(header.viewport) ~= "table" then
		return nil
	end
	local w = tonumber(header.viewport.width)
	local h = tonumber(header.viewport.height)
	local s = tonumber(header.viewport.deviceScaleFactor) or 1
	if w == nil or h == nil then
		return nil
	end
	return string.format("%.2f,%.2f,%.2f", w, h, s)
end

local function viewport_key_from_stats(stdout: string): string?
	local ok, data = pcall(tern.json.decode, stdout)
	if not ok or type(data) ~= "table" or type(data.viewport) ~= "table" then
		return nil
	end
	local w = tonumber(data.viewport[1])
	local h = tonumber(data.viewport[2])
	local s = tonumber(data.viewport[3]) or 1
	if w == nil or h == nil then
		return nil
	end
	return string.format("%.2f,%.2f,%.2f", w, h, s)
end

local function parse_send_rect(stdout: string): (number?, number?, string?)
	local ok, data = pcall(tern.json.decode, stdout)
	if not ok or type(data) ~= "table" or type(data.elements) ~= "table" then
		return nil, nil, nil
	end
	local vk = viewport_key_from_header(data.header)
	local vw, vh = nil, nil
	if type(data.header) == "table" and type(data.header.viewport) == "table" then
		vw = tonumber(data.header.viewport.width)
		vh = tonumber(data.header.viewport.height)
	end
	for _, el in ipairs(data.elements) do
		if type(el) == "table" and el.visible == true and type(el.rect) == "table" then
			local rect = el.rect
			local x, y, w, h = tonumber(rect[1]), tonumber(rect[2]), tonumber(rect[3]), tonumber(rect[4])
			-- Other tabs' panes stay in the DOM, slid off-screen beside the
			-- active one and still marked visible and `.on`; only take a rect
			-- that lies inside the viewport.
			local onscreen = x ~= nil and y ~= nil and w ~= nil and h ~= nil and w > 0 and h > 0
			if onscreen and vw ~= nil and vh ~= nil then
				onscreen = x >= 0 and y >= 0 and x + w <= vw and y + h <= vh
			end
			if onscreen then
				return x + w + GAP, y + (h - BUTTON_H) / 2, vk
			end
		end
	end
	return nil, nil, vk
end

local function request_geometry(pane: number, force: boolean?)
	if geom_request then
		return
	end
	local now = tern.now()
	if not force and now - last_geom_try < GEOM_RETRY_MS then
		return
	end
	last_geom_try = now
	local sock = control_socket()
	if sock == "" then
		return
	end
	geom_request = true
	local ok = pcall(tern.process.run, { "tern", "ctl", "dump", SELECTOR }, {
		env = { TERN_PANE_SOCKET = sock },
		timeout_ms = 2500,
	}, function(result, cb_cx)
		geom_request = false
		if type(result) ~= "table" or result.status ~= 0 then
			return
		end
		local x, y, vk = parse_send_rect(tostring(result.stdout or ""))
		if x == nil or y == nil then
			return
		end
		if pane ~= current_pane then
			return
		end
		if vk ~= nil then
			last_viewport = vk
		end
		geom = { pane = pane, x = x, y = y, at = tern.now() }
		geom_cache[pane] = { pane = pane, x = x, y = y, at = geom.at }
		set_place(x, y)
		if cb_cx ~= nil then
			local ok_refresh, err = pcall(function()
				local state = composer_state(cb_cx)
				local visible = state ~= nil and state.pane == pane
				local enabled = visible and trim(state.text) ~= ""
				push_ui(visible, enabled)
			end)
			if not ok_refresh then
				tern.log.warn("omp-new-session: " .. tostring(err))
			end
		end
	end)
	if not ok then
		geom_request = false
	end
end

local refresh: any = nil

local function check_viewport(cx: any)
	if view_request or geom_request then
		return
	end
	local now = tern.now()
	if now - last_view_check < VIEW_CHECK_MS then
		return
	end
	last_view_check = now
	local sock = control_socket()
	if sock == "" then
		return
	end
	view_request = true
	local ok = pcall(tern.process.run, { "tern", "ctl", "stats" }, {
		env = { TERN_PANE_SOCKET = sock },
		timeout_ms = 1500,
	}, function(result, cb_cx)
		view_request = false
		if type(result) ~= "table" or result.status ~= 0 then
			return
		end
		local vk = viewport_key_from_stats(tostring(result.stdout or ""))
		if vk == nil then
			return
		end
		if last_viewport == nil then
			-- Baseline for the first dump; no resize yet.
			last_viewport = vk
			return
		end
		if vk ~= last_viewport then
			last_viewport = vk
			geom = nil
			geom_cache = {}
			last_geom_try = -1e9
			if refresh ~= nil and cb_cx ~= nil then
				pcall(refresh, cb_cx)
			end
		end
	end)
	if not ok then
		view_request = false
	end
end

refresh = function(cx: any)
	if cx == nil then
		return
	end
	local pane = cx.session:focused()
	if pane == nil then
		current_pane = nil
		geom = nil
		push_ui(false, false)
		return
	end
	if pane ~= current_pane then
		current_pane = pane
		local cached = geom_cache[pane]
		geom = cached
		if cached == nil then
			last_geom_try = -1e9
		end
	end
	local state = composer_state(cx)
	if state == nil then
		push_ui(false, false)
		return
	end
	local have_geom = geom ~= nil and geom.pane == pane
	if not have_geom then
		request_geometry(pane, false)
	else
		check_viewport(cx)
	end
	push_ui(have_geom, trim(state.text) ~= "")
end

local function clear_draft(cx: any, pane: number, draft: string)
	-- Clear the whole draft regardless of where the caret sits. Walk to the
	-- last line and its end, then clear bottom-up: Ctrl-U deletes to the start
	-- of the line, Backspace joins the empty line with the one above. In omp's
	-- prompt keymap Ctrl-E is end of line, Ctrl-U is delete to start of line.
	local lines = 1
	for _ in string.gmatch(draft, "\n") do
		lines = lines + 1
	end
	local keys = {}
	for _ = 1, lines - 1 do
		keys[#keys + 1] = "\027[B" -- Down: walk to the last line
	end
	keys[#keys + 1] = "\005" -- Ctrl-E: end of line
	for i = 1, lines do
		keys[#keys + 1] = "\021" -- Ctrl-U: delete to start of line
		if i < lines then
			keys[#keys + 1] = "\127" -- Backspace: join with the line above
		end
	end
	pcall(function()
		cx:run(pane, table.concat(keys))
	end)
end

local function send_in_new_session(cx: any)
	if sending then
		return
	end
	local state = composer_state(cx)
	if state == nil then
		return
	end
	local prompt = trim(state.text)
	if prompt == "" then
		toast(cx, "info", "没有可发送的内容", "先在当前输入框写下要问的问题")
		return
	end
	local cwd = ""
	if type(state.agent) == "table" and type(state.agent.cwd) == "string" then
		cwd = state.agent.cwd
	end
	if cwd == "" then
		pcall(function()
			local p = cx.session:pane(state.pane)
			if type(p) == "table" and type(p.cwd) == "string" then
				cwd = p.cwd
			end
		end)
	end
	if cwd == "" then
		toast(cx, "error", "无法在新会话发送", "当前标签没有可用的工作目录")
		return
	end
	sending = true
	local command = fork_command(state.agent)
	local ok, new_pane = pcall(function()
		local opts: any = { prompt = prompt, cwd = cwd, how = "tab" }
		if command ~= nil then
			opts.command = command
		end
		return cx.agents:start(opts)
	end)
	if not ok then
		sending = false
		toast(cx, "error", "在新会话发送失败", one_line(tostring(new_pane)))
		return
	end
	clear_draft(cx, state.pane, state.text)
	tern.timer(300, function(cx2)
		sending = false
		refresh(cx2)
	end)
end

local function tick(cx: any)
	if cx ~= nil then
		local ok, err = pcall(refresh, cx)
		if not ok then
			tern.log.warn("omp-new-session: " .. tostring(err))
		end
	end
	tern.timer(POLL_MS, tick)
end

tern.command({
	id = "send_new_session",
	title = "在新会话发送当前输入",
	description = "把当前 omp 输入框的草稿发送到一个新的 omp 会话标签页（fork 当前会话以保留上下文），不发送到当前会话",
	group = "OMP New Session",
	icon = "sparkle",
	run = function(cx)
		send_in_new_session(cx)
	end,
})

tern.on("focus", function(_ev, cx)
	pcall(refresh, cx)
end)
local function invalidate_geometry(cx: any)
	geom = nil
	geom_cache = {}
	last_geom_try = -1e9
	pcall(refresh, cx)
end

tern.on("split_resized", function(_ev, cx)
	invalidate_geometry(cx)
end)
tern.on("pane_created", function(_ev, cx)
	invalidate_geometry(cx)
end)
tern.on("pane_closed", function(_ev, cx)
	invalidate_geometry(cx)
end)
tern.on("zoom_changed", function(_ev, cx)
	invalidate_geometry(cx)
end)

tern.ui.mount(MOUNT_ID, {
	ui = "panel",
	slot = "overlay.panel",
	model = { visible = false, enabled = false },
	event = function(ev, cx)
		if type(ev) ~= "table" then
			return
		end
		if tostring(ev.key or "") == "btn" and tostring(ev.ev or "") == "click" then
			send_in_new_session(cx)
		end
	end,
	closed = function()
		mounted = false
	end,
})
mounted = true

tern.timer(POLL_MS, tick)
