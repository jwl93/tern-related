--!nonstrict
-- Window half: adds a compact "历史" entry to the left of the top tab strip
-- and a popover listing recent omp sessions. Picking a closed session opens a
-- new tab running `omp --resume <session file>`; a session already open in an
-- agent pane is focused instead.

local BTN_ID = "entry"
local POP_ID = "popup"
local BTN_W = 84
local BTN_H = 26
local BTN_GAP = 8
local POP_W = 380
local POP_GAP = 8
local MAX_ITEMS = 30
local POLL_MS = 1000
local GEOM_RETRY_MS = 2000
local SELECTOR = 'nav#tabbar > div.tb-in > div.tb-tabs'

local mounted_btn = false
local mounted_pop = false
local popup_open = false
local loading = false
local starting = false
local last_dismissed = -1e9
local geom: any = nil
local geom_request = false
local last_geom_try = -1e9
local btn_sig: string? = nil
local pop_sig: string? = nil
local load_seq = 0
local entries: any = {}
local pop_items: any = {}

local toggle_popup: any = nil
local refresh: any = nil
local on_pop_event: any = nil

pcall(tern.css, "place", [[
.plugin-mount[data-plugin="omp-sessions"] .os-btn {
	left: -9999px !important;
	top: -9999px !important;
}
.plugin-mount[data-plugin="omp-sessions"] .os-pop {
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
	return trim(string.gsub(s, "[%s\r\n\t]+", " "))
end

local function toast(cx: any, level: string, text: string, sub: string?)
	pcall(function()
		cx:toast(level, text, sub)
	end)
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

local function shell_quote(path: string): string
	local os_name = if tern.runtime then tostring(tern.runtime.os or "") else ""
	if os_name == "windows" then
		-- Tern's Windows shell is PowerShell; single quotes keep paths with
		-- spaces or `$` literal (an inner quote doubles).
		return "'" .. string.gsub(path, "'", "''") .. "'"
	end
	return "'" .. string.gsub(path, "'", "'\\''") .. "'"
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

local function parse_tabs_rect(stdout: string): any
	local ok, data = pcall(tern.json.decode, stdout)
	if not ok or type(data) ~= "table" or type(data.elements) ~= "table" then
		return nil
	end
	local vw, vh = nil, nil
	if type(data.header) == "table" and type(data.header.viewport) == "table" then
		vw = tonumber(data.header.viewport.width)
		vh = tonumber(data.header.viewport.height)
	end
	for _, el in ipairs(data.elements) do
		if type(el) == "table" and el.visible == true and type(el.rect) == "table" then
			local rect = el.rect
			local x, y, w, h = tonumber(rect[1]), tonumber(rect[2]), tonumber(rect[3]), tonumber(rect[4])
			if x ~= nil and y ~= nil and w ~= nil and h ~= nil and w > 0 and h > 0 then
				local onscreen = true
				if vw ~= nil and vh ~= nil then
					onscreen = x >= 0 and y >= 0 and x + w <= vw and y + h <= vh
				end
				if onscreen and y < 48 and h <= 64 and x >= 56 then
					return {
						tabs_x = x,
						tabs_y = y,
						tabs_h = h,
						vw = vw or (x + w),
						vh = vh or (y + h),
					}
				end
			end
		end
	end
	return nil
end

local last_place_css = ""
local function apply_place(): boolean
	if geom == nil then
		return false
	end
	local btn_x = geom.tabs_x - BTN_GAP - BTN_W
	if btn_x < 56 then
		return false
	end
	local btn_y = geom.tabs_y + (geom.tabs_h - BTN_H) / 2
	local pop_x = math.max(12, math.min(btn_x, geom.vw - POP_W - 12))
	local pop_y = btn_y + BTN_H + POP_GAP
	local pop_max_h = math.max(160, math.min(460, geom.vh - pop_y - 24))
	local css = string.format([[
.plugin-mount[data-plugin="omp-sessions"] .os-btn {
	left: %.2fpx !important;
	top: %.2fpx !important;
}
.plugin-mount[data-plugin="omp-sessions"] .os-pop {
	left: %.2fpx !important;
	top: %.2fpx !important;
	width: %dpx !important;
	max-height: %.2fpx !important;
}
]], btn_x, btn_y, pop_x, pop_y, POP_W, pop_max_h)
	if css ~= last_place_css then
		last_place_css = css
		pcall(tern.css, "place", css)
	end
	return true
end

local function push_button()
	local visible = geom ~= nil
	local sig = tostring(visible) .. "|" .. tostring(popup_open)
	if mounted_btn and sig == btn_sig then
		return
	end
	btn_sig = sig
	local model = { visible = visible, open = popup_open }
	if not mounted_btn then
		local ok = pcall(tern.ui.mount, BTN_ID, {
			ui = "button",
			slot = "overlay.panel",
			model = model,
			event = function(ev, cx)
				if type(ev) ~= "table" then
					return
				end
				if tostring(ev.ev or "") == "click" and cx ~= nil then
					toggle_popup(cx)
				end
			end,
			closed = function()
				mounted_btn = false
				btn_sig = nil
			end,
		})
		mounted_btn = ok
		return
	end
	local ok = pcall(tern.ui.update, BTN_ID, model)
	if not ok then
		mounted_btn = false
		btn_sig = nil
	end
end

local function pop_signature(model: any): string
	local parts = { tostring(model.loading and "1" or "0"), tostring(model.error or "") }
	local items = if type(model.items) == "table" then model.items else {}
	for _, item in ipairs(items) do
		parts[#parts + 1] = tostring(item.key or "") .. ":" .. tostring(item.title or "") .. ":" .. tostring(item.sub or "") .. ":" .. tostring(item.open and "1" or "0")
	end
	return table.concat(parts, "|")
end

local function push_popover(model: any, force: boolean?)
	local sig = pop_signature(model)
	if not force and mounted_pop and sig == pop_sig then
		return
	end
	pop_sig = sig
	if not mounted_pop then
		local ok = pcall(tern.ui.mount, POP_ID, {
			ui = "popover",
			slot = "statusbar.popover",
			model = model,
			event = function(ev, cx)
				on_pop_event(ev, cx)
			end,
			closed = function()
				mounted_pop = false
				pop_sig = nil
				if popup_open then
					popup_open = false
					last_dismissed = tern.now()
					push_button()
				end
			end,
		})
		mounted_pop = ok
		if not ok then
			popup_open = false
			push_button()
		end
		return
	end
	local ok = pcall(tern.ui.update, POP_ID, model)
	if not ok then
		mounted_pop = false
		pop_sig = nil
	end
end

local function close_popup()
	popup_open = false
	load_seq = load_seq + 1
	loading = false
	if mounted_pop then
		pcall(tern.ui.unmount, POP_ID)
		mounted_pop = false
	end
	pop_sig = nil
	push_button()
end

local function fill_items(cx: any, raw: any)
	entries = {}
	pop_items = {}
	local open_by_file: any = {}
	if cx ~= nil then
		local ok, agents = pcall(function()
			return cx.agents:list()
		end)
		if ok and type(agents) == "table" then
			for _, a in ipairs(agents) do
				if type(a) == "table" and type(a.omp_session_file) == "string" and a.pane ~= nil then
					open_by_file[a.omp_session_file] = a.pane
				end
			end
		end
	end
	local now = os.time()
	local count = 0
	if type(raw) == "table" then
		for _, s in ipairs(raw) do
			if type(s) == "table" and type(s.path) == "string" then
				count = count + 1
				if count > MAX_ITEMS then
					break
				end
				local key = "r" .. tostring(count)
				local title = trim(tostring(s.title or ""))
				if title == "" then
					title = "未命名会话"
				end
				local cwd = tostring(s.cwd or "")
				local project = "会话"
				if cwd ~= "" then
					local base = string.gsub(cwd, "[/\\]+$", "")
					project = string.match(base, "([^/\\]+)$") or base
				end
				local when = ""
				local mtime = tonumber(s.mtime)
				if mtime ~= nil then
					local d = os.date("*t", mtime)
					local t = os.date("*t", now)
					if d.year == t.year and d.yday == t.yday then
						when = os.date("%H:%M", mtime)
					elseif d.year == t.year then
						when = os.date("%m-%d %H:%M", mtime)
					else
						when = os.date("%Y-%m-%d", mtime)
					end
				end
				local pane = open_by_file[s.path]
				local sub = project
				if when ~= "" then
					sub = sub .. " · " .. when
				end
				if pane ~= nil then
					sub = sub .. " · 已打开"
				end
				entries[key] = { path = s.path, cwd = cwd, pane = pane, title = title }
				pop_items[#pop_items + 1] = {
					key = key,
					title = title,
					sub = sub,
					open = pane ~= nil,
				}
			end
		end
	end
end

local function load_sessions(cx: any, seq: number)
	local script = plugin_dir() .. "/sessions.py"
	local ok, err = pcall(tern.process.run, { python_bin(), script }, { timeout_ms = 6000 }, function(result, rcx)
		if seq ~= load_seq or not popup_open then
			return
		end
		if type(result) ~= "table" or result.status ~= 0 then
			loading = false
			entries = {}
			pop_items = {}
			push_popover({ loading = false, items = {}, error = "读取最近会话失败" }, true)
			return
		end
		local okd, data = pcall(tern.json.decode, tostring(result.stdout or ""))
		if not okd or type(data) ~= "table" then
			loading = false
			entries = {}
			pop_items = {}
			push_popover({ loading = false, items = {}, error = "会话列表无效" }, true)
			return
		end
		fill_items(rcx or cx, data)
		loading = false
		push_popover({ loading = false, items = pop_items }, true)
	end)
	if not ok then
		loading = false
		push_popover({ loading = false, items = {}, error = "无法运行 Python 读取会话" }, true)
	end
end

local function open_popup(cx: any)
	if cx == nil then
		return
	end
	popup_open = true
	loading = true
	load_seq = load_seq + 1
	entries = {}
	pop_items = {}
	push_button()
	push_popover({ loading = true, items = {} }, true)
	load_sessions(cx, load_seq)
end

toggle_popup = function(cx: any)
	if popup_open then
		last_dismissed = tern.now()
		close_popup()
		return
	end
	if tern.now() - last_dismissed < 250 then
		return
	end
	open_popup(cx)
end

local function resume_entry(cx: any, entry: any)
	if cx == nil or entry == nil then
		return
	end
	if entry.pane ~= nil then
		pcall(function()
			cx.layout:focus(entry.pane)
		end)
		return
	end
	if starting then
		return
	end
	starting = true
	local cwd = tostring(entry.cwd or "")
	local cwd_ok = false
	if cwd ~= "" then
		pcall(function()
			cwd_ok = tern.fs.exists(cwd) == true
		end)
	end
	if not cwd_ok then
		cwd = ""
		pcall(function()
			local focused = cx.session:focused()
			if focused ~= nil then
				local p = cx.session:pane(focused)
				if type(p) == "table" and type(p.cwd) == "string" and p.cwd ~= "" and tern.fs.exists(p.cwd) then
					cwd = p.cwd
				end
			end
		end)
		if cwd == "" then
			cwd = tostring(tern.getenv("HOME") or tern.getenv("USERPROFILE") or "/")
		end
	end
	local command = "omp --resume " .. shell_quote(entry.path)
	local ok, pane = pcall(function()
		return cx.layout:new_tab({ cwd = cwd, command = command })
	end)
	starting = false
	if not ok or pane == nil then
		toast(cx, "error", "恢复会话失败", one_line(tostring(pane)))
		return
	end
	pcall(function()
		local tab = cx.session:tab_of(pane)
		if tab ~= nil then
			cx.layout:name_tab(tab, entry.title)
		end
	end)
end

on_pop_event = function(ev: any, cx: any)
	if type(ev) ~= "table" then
		return
	end
	if tostring(ev.ev or "") ~= "click" then
		return
	end
	local raw = tostring(ev.key or "")
	local key = string.match(raw, "^row%-(.+)$") or raw
	local entry = entries[key]
	if entry == nil then
		return
	end
	close_popup()
	resume_entry(cx, entry)
end

local function request_geometry(force: boolean?)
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
	}, function(result)
		geom_request = false
		if type(result) ~= "table" or result.status ~= 0 then
			return
		end
		local rect = parse_tabs_rect(tostring(result.stdout or ""))
		if rect == nil then
			if geom ~= nil then
				geom = nil
				push_button()
			end
			return
		end
		geom = rect
		geom.at = tern.now()
		if not apply_place() then
			geom = nil
		end
		push_button()
	end)
	if not ok then
		geom_request = false
	end
end

refresh = function(cx: any)
	if cx == nil then
		return
	end
	if geom == nil then
		request_geometry(false)
	end
	push_button()
end

local function tick(cx: any)
	if cx ~= nil then
		local ok, err = pcall(refresh, cx)
		if not ok then
			tern.log.warn("omp-sessions: " .. tostring(err))
		end
	end
	tern.timer(POLL_MS, tick)
end

tern.command({
	id = "recent_sessions",
	title = "最近 omp 会话…",
	description = "打开最近 omp 会话列表：恢复已关闭的会话，或切到已打开的会话",
	group = "OMP Sessions",
	icon = "history",
	run = function(cx)
		toggle_popup(cx)
	end,
})

tern.on("focus", function(_ev, cx)
	pcall(refresh, cx)
end)
local function invalidate_geometry(cx: any)
	geom = nil
	last_geom_try = -1e9
	pcall(refresh, cx)
end

tern.on("split_resized", function(_ev, cx)
	invalidate_geometry(cx)
end)
tern.on("tab_created", function(_ev, cx)
	invalidate_geometry(cx)
end)
tern.on("tab_closed", function(_ev, cx)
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

push_button()
tern.timer(100, tick)
