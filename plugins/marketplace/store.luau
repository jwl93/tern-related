--!nonstrict
-- Host-side shared state: Awesome Tern catalog cache, installed plugin
-- inventory, and the `tern plugin` CLI operations behind the marketplace.

local catalog = require("./catalog")

local M = {}

-- raw.githubusercontent.com is blocked or flaky on some networks (notably
-- mainland China), while jsDelivr's branch cache can lag behind main for
-- hours. Prefer the GitHub contents API in raw mode (fresh, no branch cache),
-- then raw.githubusercontent.com, and fall back to jsDelivr when unreachable.
local CATALOG_SOURCES = {
	{
		url = "https://api.github.com/repos/theblazehen/awesome-tern/contents/list.yml",
		headers = { Accept = "application/vnd.github.raw" },
	},
	{
		url = "https://raw.githubusercontent.com/theblazehen/awesome-tern/main/list.yml",
	},
	{
		url = "https://cdn.jsdelivr.net/gh/theblazehen/awesome-tern@main/list.yml",
	},
}
local CATALOG_URL = CATALOG_SOURCES[1].url
local CATALOG_TTL = 6 * 3600
local CATALOG_TIMEOUT_MS = 20000
local INSTALLED_TIMEOUT_MS = 20000

local catalog_state = {
	entries = {},
	text = "",
	fetchedAt = 0,
	loading = false,
	error = nil,
	lastAttempt = 0,
}

local installed_state = {
	items = {},
	loadedAt = 0,
	loading = false,
	error = nil,
	refreshPending = false,
}

local subscribers: { [number]: any } = {}

local function trim(s: string): string
	return catalog.trim(s)
end

local function now(): number
	return os.time()
end

local function config_dir(): string
	local explicit = tern.getenv("TERN_CONFIG_DIR")
	if explicit and explicit ~= "" then
		return explicit
	end
	local home = tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""
	local osname = tern.runtime.os
	if osname == "macos" then
		return home .. "/Library/Application Support/Tern"
	elseif osname == "windows" then
		local appdata = tern.getenv("APPDATA")
		if appdata and appdata ~= "" then
			return appdata .. "/Tern"
		end
		return home .. "/AppData/Roaming/Tern"
	end
	local xdg = tern.getenv("XDG_CONFIG_HOME")
	if xdg and xdg ~= "" then
		return xdg .. "/tern"
	end
	return home .. "/.config/tern"
end

function M.plugins_dir(): string
	return config_dir() .. "/plugins"
end

local function tern_bin(): string
	local explicit = tern.getenv("TERN_BIN")
	if explicit and explicit ~= "" then
		return explicit
	end
	if tern.runtime.os == "windows" then
		local local_app = tern.getenv("LOCALAPPDATA")
		if local_app and local_app ~= "" then
			-- tern.com is the console wrapper; it propagates exit codes and
			-- captured output to the spawning process, unlike the GUI tern.exe.
			local com = local_app .. "/Programs/Tern/tern.com"
			if tern.fs.exists(com) then
				return com
			end
			local exe = local_app .. "/Programs/Tern/tern.exe"
			if tern.fs.exists(exe) then
				return exe
			end
		end
		return "tern"
	end
	if tern.runtime.os == "macos" then
		local app = "/Applications/Tern.app/Contents/MacOS/tern"
		if tern.fs.exists(app) then
			return app
		end
	end
	return "tern"
end

local function save_summary()
	local counts = M.counts()
	local summary = {
		catalogCount = counts.total,
		pluginCount = counts.plugin,
		appCount = counts.app,
		otherCount = counts.other,
		installedCount = counts.installed,
		catalogFetched = catalog_state.fetchedAt,
		updatedAt = now(),
	}
	pcall(tern.kv.set, "summary", summary)
end

function M.counts()
	local counts = { total = 0, plugin = 0, app = 0, other = 0, installed = #installed_state.items }
	for _, e in ipairs(catalog_state.entries) do
		counts.total += 1
		if e.kind == "plugin" then
			counts.plugin += 1
		elseif e.kind == "app" then
			counts.app += 1
		else
			counts.other += 1
		end
	end
	return counts
end

function M.notify()
	for _, cx in pairs(subscribers) do
		pcall(function()
			cx:render()
		end)
	end
end

function M.register(cx)
	if cx and cx.pane ~= nil then
		subscribers[cx.pane] = cx
	end
end

function M.unregister(cx)
	if cx and cx.pane ~= nil and subscribers[cx.pane] == cx then
		subscribers[cx.pane] = nil
	end
end

function M.catalog_entries()
	return catalog_state.entries
end

function M.catalog_loading(): boolean
	return catalog_state.loading
end

function M.catalog_error(): string?
	return catalog_state.error
end

function M.installed_items()
	return installed_state.items
end

function M.installed_loading(): boolean
	return installed_state.loading
end

function M.installed_error(): string?
	return installed_state.error
end

local function norm_path(p: any): string
	local s = string.gsub(tostring(p or ""), "\\", "/")
	s = string.gsub(s, "^/+", "")
	s = string.gsub(s, "/+$", "")
	return string.lower(s)
end

function M.installed_for(entry: any)
	if type(entry) ~= "table" then
		return nil
	end
	if entry.orphan then
		return entry.orphan
	end
	local ident = catalog.repo_identity(entry.url)
	if ident then
		for _, inst in ipairs(installed_state.items) do
			if inst.origin then
				local oid = catalog.repo_identity(inst.origin.url, inst.origin.path)
				if oid and oid.repo == ident.repo and norm_path(oid.path) == norm_path(ident.path) then
					return inst
				end
			end
		end
	end
	local name = string.lower(entry.name or "")
	if name ~= "" then
		for _, inst in ipairs(installed_state.items) do
			if string.lower(inst.id or "") == name or string.lower(inst.name or "") == name then
				return inst
			end
		end
	end
	return nil
end

function M.orphan_entries()
	local matched: { [string]: boolean } = {}
	for _, e in ipairs(catalog_state.entries) do
		local inst = M.installed_for(e)
		if inst then
			matched[inst.id] = true
		end
	end
	local out: { any } = {}
	for _, inst in ipairs(installed_state.items) do
		if not matched[inst.id] then
			local url = ""
			if inst.origin and type(inst.origin.url) == "string" then
				url = inst.origin.url
			end
			local src = catalog.source_of(url)
			table.insert(out, {
				key = "installed-" .. inst.id,
				id = "installed|" .. inst.id,
				name = inst.name or inst.id,
				url = url,
				kind = "installed",
				description = inst.description or "",
				category = "本机已安装",
				topCategory = "本机已安装",
				source = src.label,
				sourceKey = src.key,
				host = src.host,
				installSrc = nil,
				orphan = inst,
			})
		end
	end
	return out
end

local function read_json_file(path: string, max_bytes: number)
	local ok, text = pcall(tern.fs.read, path, max_bytes)
	if not ok or type(text) ~= "string" then
		return nil
	end
	local okj, data = pcall(tern.json.decode, text)
	if not okj or type(data) ~= "table" then
		return nil
	end
	return data
end

local function read_origin(dir: string, id: string)
	local data = read_json_file(dir .. "/" .. id .. "/.tern-origin.json", 64 * 1024)
	if not data then
		return nil
	end
	return {
		url = if type(data.url) == "string" then data.url else nil,
		path = if type(data.path) == "string" then data.path else "",
		commit = if type(data.commit) == "string" then data.commit else nil,
	}
end

local function read_link(dir: string, id: string): string?
	local ok, text = pcall(tern.fs.read, dir .. "/" .. id .. ".path", 16 * 1024)
	if ok and type(text) == "string" then
		return trim(text)
	end
	return nil
end

local function save_installed_cache()
	pcall(tern.kv.set, "installed", {
		items = installed_state.items,
		loadedAt = installed_state.loadedAt,
	})
end

function M.load_cache()
	local ok, cached = pcall(tern.kv.get, "catalog")
	if ok and type(cached) == "table" and type(cached.text) == "string" then
		local okp, entries = pcall(catalog.parse, cached.text)
		if okp and type(entries) == "table" then
			catalog_state.text = cached.text
			catalog_state.entries = entries
			catalog_state.fetchedAt = tonumber(cached.fetchedAt) or 0
		end
	end
	local oki, cached_inst = pcall(tern.kv.get, "installed")
	if oki and type(cached_inst) == "table" and type(cached_inst.items) == "table" then
		installed_state.items = cached_inst.items
		installed_state.loadedAt = tonumber(cached_inst.loadedAt) or 0
	end
	save_summary()
end

local function fetch_catalog(index: number, last_error: string?)
	local source = CATALOG_SOURCES[index]
	if source == nil then
		catalog_state.loading = false
		catalog_state.error = last_error or "无响应"
		save_summary()
		M.notify()
		return
	end
	local opts = { timeout_ms = CATALOG_TIMEOUT_MS }
	if source.headers ~= nil then
		opts.headers = source.headers
	end
	local ok, err = pcall(tern.fetch, source.url, opts, function(res)
		if not res or res.error ~= nil or res.status ~= 200 then
			local reason = if res and res.error ~= nil then tostring(res.error)
				elseif res then "HTTP " .. tostring(res.status)
				else "无响应"
			fetch_catalog(index + 1, reason)
			return
		end
		local okp, entries = pcall(catalog.parse, res.body or "")
		if not okp or type(entries) ~= "table" or #entries == 0 then
			fetch_catalog(index + 1, "目录内容无法解析")
			return
		end
		catalog_state.loading = false
		catalog_state.text = res.body
		catalog_state.entries = entries
		catalog_state.fetchedAt = now()
		catalog_state.error = nil
		pcall(tern.kv.set, "catalog", { text = res.body, fetchedAt = catalog_state.fetchedAt })
		save_summary()
		M.notify()
	end)
	if not ok then
		fetch_catalog(index + 1, tostring(err))
	end
end

function M.ensure_catalog(force: boolean?)
	local t = now()
	if catalog_state.loading then
		return
	end
	if not force then
		if #catalog_state.entries > 0 and t - catalog_state.fetchedAt < CATALOG_TTL then
			return
		end
		if t - catalog_state.lastAttempt < 60 then
			return
		end
	end
	catalog_state.loading = true
	catalog_state.error = nil
	catalog_state.lastAttempt = t
	M.notify()
	fetch_catalog(1, nil)
end

local function parse_installed_json(stdout: string)
	local ok, data = pcall(tern.json.decode, stdout or "")
	if not ok or type(data) ~= "table" or type(data.plugins) ~= "table" then
		return nil, "tern plugin list 输出无法解析"
	end
	local dir = M.plugins_dir()
	local out: { any } = {}
	for _, p in ipairs(data.plugins) do
		if type(p) == "table" and type(p.id) == "string" then
			local status = p.status
			if type(status) == "table" and status.failed ~= nil then
				status = "failed: " .. tostring(status.failed)
			end
			table.insert(out, {
				id = p.id,
				name = if type(p.name) == "string" and p.name ~= "" then p.name else p.id,
				version = if type(p.version) == "string" then p.version else "",
				description = if type(p.description) == "string" then p.description else "",
				status = if type(status) == "string" then status else "ready",
				origin = read_origin(dir, p.id),
				linked = read_link(dir, p.id),
			})
		end
	end
	return out, nil
end

local function refresh_installed_now()
	installed_state.loading = true
	installed_state.error = nil
	local done = function(ok: boolean, err: string?)
		installed_state.loading = false
		if not ok then
			installed_state.error = err or "无法读取已安装插件"
		end
		save_summary()
		M.notify()
		if installed_state.refreshPending then
			installed_state.refreshPending = false
			refresh_installed_now()
		end
	end

	local ok, err = pcall(
		tern.process.run,
		{ tern_bin(), "plugin", "list", "--json" },
		{ timeout_ms = INSTALLED_TIMEOUT_MS },
		function(res)
			if not res or res.timed_out then
				done(false, "tern plugin list 超时")
				return
			end
			if res.status ~= 0 then
				local detail = trim(if (res.stderr or "") ~= "" then res.stderr else (res.stdout or ""))
				done(false, if detail ~= "" then detail else "tern plugin list 退出码 " .. tostring(res.status))
				return
			end
			local items, perr = parse_installed_json(res.stdout or "")
			if not items then
				done(false, perr)
				return
			end
			installed_state.items = items
			installed_state.loadedAt = now()
			installed_state.error = nil
			save_installed_cache()
			done(true, nil)
		end
	)
	if not ok then
		done(false, tostring(err))
	end
end

function M.refresh_installed()
	if tern.runtime.os == "ios" then
		installed_state.error = "iOS 无法运行 tern CLI"
		M.notify()
		return
	end
	if installed_state.loading then
		installed_state.refreshPending = true
		return
	end
	refresh_installed_now()
end

-- Start a mutating `tern plugin` command. Its output streams to `on_line`,
-- and `on_exit` receives `{pid, status, stdout, stderr, timed_out}`. The
-- child outlives a plugin reload; host.luau's process_exit handler picks the
-- end up there.
function M.start_operation(action: string, target: string, on_line: ((string) -> ())?, on_exit: ((any) -> ())?, plugin_id: string?)
	local args: { string } = { "plugin" }
	local argv: { string } = { tern_bin() }
	if action == "update" and tern.runtime.os == "windows" and type(plugin_id) == "string" and plugin_id ~= "" then
		-- A running Tern holds loaded plugin files open on Windows, so
		-- install --force fails with os error 32. Unload/remove first, then
		-- install the update in one PowerShell command chain.
		local function psq(s: string): string
			return "'" .. string.gsub(s, "'", "''") .. "'"
		end
		local tern = psq(tern_bin())
		local command = "& " .. tern .. " plugin remove " .. psq(plugin_id)
			.. "; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }; & "
			.. tern .. " plugin install " .. psq(target) .. " --force; exit $LASTEXITCODE"
		argv = { "powershell.exe", "-NoProfile", "-Command", command }
	else
		if action == "install" then
			table.insert(args, "install")
			table.insert(args, target)
		elseif action == "update" then
			table.insert(args, "install")
			table.insert(args, "--force")
			table.insert(args, target)
		elseif action == "remove" then
			table.insert(args, "remove")
			table.insert(args, target)
		elseif action == "unlink" then
			table.insert(args, "unlink")
			table.insert(args, target)
		else
			return nil, "unknown operation " .. tostring(action)
		end
		for _, a in ipairs(args) do
			table.insert(argv, a)
		end
	end

	local ok, child_or_err = pcall(tern.process.spawn, argv, {
		split = "lines",
		stdout = function(line)
			if on_line then
				on_line(line)
			end
		end,
		stderr = function(line)
			if on_line then
				on_line(line)
			end
		end,
		exit = function(result)
			if on_exit then
				on_exit({
					pid = result.pid,
					status = result.status,
					stdout = "",
					stderr = result.stderr or "",
					timed_out = false,
				})
			end
		end,
	})
	if not ok then
		return nil, tostring(child_or_err)
	end
	local child = child_or_err
	pcall(function()
		child:close_stdin()
	end)
	return child, nil
end

M.CATALOG_URL = CATALOG_URL
M.CATALOG_TTL = CATALOG_TTL

return M
