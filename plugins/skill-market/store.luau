--!nonstrict
-- Host-side state for the skill marketplace: SkillHub search results,
-- installed user skills under ~/.agents/skills, and install/remove operations.

local catalog = require("./catalog")

local M = {}

local API_BASE = "https://api.skillhub.cn"
local CATALOG_TTL = 10 * 60
local CATALOG_TIMEOUT_MS = 25000
local PAGE_SIZE = 100

local CATEGORY_NAMES: { [string]: string } = {
	["pay-skill"] = "付费技能",
	["office-efficiency"] = "办公效率",
	["content-creation"] = "内容创作",
	["dev-programming"] = "开发编程",
	["data-analysis"] = "数据分析",
	["design-media"] = "设计多媒体",
	["ai-agent"] = "AI Agent",
	["knowledge-management"] = "知识管理",
	["business-ops"] = "商业运营",
	["education"] = "教育学习",
	["professional"] = "行业专业",
	["it-ops-security"] = "IT 运维与安全",
	["life-service"] = "生活服务",
}

local SOURCE_NAMES: { [string]: string } = {
	community = "社区",
	clawhub = "ClawHub",
	official = "官方",
	partner = "合作方",
	pay = "付费技能",
}

local catalog_state = {
	entries = {},
	total = 0,
	query = "",
	page = 1,
	fetchedAt = 0,
	loading = false,
	loadingMore = false,
	error = nil,
	moreError = nil,
	lastAttempt = 0,
	seq = 0,
	pendingQuery = nil,
	debounceTimer = nil,
}

local installed_state = {
	items = {},
	loadedAt = 0,
	loading = false,
	error = nil,
}

local subscribers: { [number]: any } = {}

local function trim(s: string): string
	return catalog.trim(s)
end

local function now(): number
	return os.time()
end

local function home_dir(): string
	local home = tern.getenv("HOME")
	if type(home) ~= "string" or home == "" then
		home = tern.getenv("USERPROFILE")
	end
	return if type(home) == "string" then home else ""
end

function M.skills_dir(): string
	return home_dir() .. "/.agents/skills"
end

function M.plugins_dir(): string
	return M.skills_dir()
end

local function url_encode(s: string): string
	return (string.gsub(tostring(s or ""), "[^A-Za-z0-9%-%._~]", function(c)
		return string.format("%%%02X", string.byte(c))
	end))
end

local function safe_name(s: string): boolean
	return type(s) == "string"
		and s ~= ""
		and s ~= "."
		and s ~= ".."
		and string.find(s, "^[%w%._%-]+$") ~= nil
end

local function namespace_of(raw: any): string
	local ns = raw and raw.namespace
	if type(ns) == "table" then
		return tostring(ns.handle or ns.publicSlug or ns.displayName or "")
	end
	return tostring(ns or "")
end

local function tags_of(raw: any): string
	local parts: { string } = {}
	if type(raw and raw.subCategories) == "table" then
		for _, sub in ipairs(raw.subCategories) do
			if type(sub) == "table" and type(sub.name) == "string" and sub.name ~= "" then
				table.insert(parts, sub.name)
			end
		end
	end
	if type(raw and raw.tags) == "table" then
		for _, tag in ipairs(raw.tags) do
			table.insert(parts, tostring(tag))
		end
	end
	if type(raw and raw.labels) == "table" then
		if raw.labels.requires_api_key == "true" then
			table.insert(parts, "需要 API Key")
		end
	end
	return table.concat(parts, "、")
end

local function entry_from_api(raw: any, index: number): any
	local ns = namespace_of(raw)
	local slug = tostring(raw.slug or (type(raw.namespace) == "table" and raw.namespace.publicSlug) or "")
	local name = tostring(raw.name or slug)
	local desc = raw.description_zh
	if type(desc) ~= "string" or desc == "" then
		desc = raw.description
	end
	if type(desc) ~= "string" then
		desc = ""
	end
	desc = catalog.tail(trim(desc), 900)
	local category_key = tostring(raw.category or "")
	local category = CATEGORY_NAMES[category_key] or (if category_key ~= "" then category_key else "未分类")
	local source_key = tostring(raw.source or "community")
	local source_label = SOURCE_NAMES[source_key] or source_key
	local tags = tags_of(raw)
	local owner = tostring(raw.ownerName or raw.publisher or raw.upstream_owner_login or "")
	local url = "https://skillhub.cn/skills/" .. url_encode(ns) .. "/" .. url_encode(slug)
	local search_text = table.concat({
		name,
		slug,
		ns,
		desc,
		category,
		category_key,
		source_label,
		tags,
		owner,
	}, " ")
	return {
		key = "s" .. tostring(index),
		index = index,
		id = ns .. "/" .. slug,
		slug = slug,
		namespace = ns,
		name = name,
		url = url,
		kind = "skill",
		description = desc,
		category = category,
		topCategory = category,
		source = source_label,
		sourceKey = "src:" .. source_key,
		host = "skillhub.cn",
		installSrc = if safe_name(ns) and safe_name(slug) then ns .. "/" .. slug else nil,
		owner = owner,
		version = tostring(raw.version or ""),
		downloads = tonumber(raw.downloads) or 0,
		installs = tonumber(raw.installs) or 0,
		stars = tonumber(raw.stars) or 0,
		verified = raw.verified == true,
		rawSource = source_key,
		tags = tags,
		searchText = search_text,
		downloadable = safe_name(ns) and safe_name(slug),
	}
end

function M.counts()
	local counts = { total = #catalog_state.entries, installed = #installed_state.items }
	return counts
end

function M.catalog_total(): number
	return catalog_state.total
end

function M.catalog_loaded(): number
	return #catalog_state.entries
end

function M.catalog_has_more(): boolean
	return #catalog_state.entries < catalog_state.total
end

function M.catalog_loading_more(): boolean
	return catalog_state.loadingMore
end

function M.catalog_more_error(): string?
	return catalog_state.moreError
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

function M.catalog_query(): string
	return catalog_state.query
end

function M.installed_items()
	return installed_state.items
end

function M.installed_error(): string?
	return installed_state.error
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

local function unquote(s: string): string
	local v = trim(s or "")
	if #v >= 2 then
		local first, last = string.sub(v, 1, 1), string.sub(v, -1)
		if (first == '"' and last == '"') or (first == "'" and last == "'") then
			return string.sub(v, 2, -2)
		end
	end
	return v
end

local function parse_skill_md(path: string): (string?, string?)
	local ok, text = pcall(tern.fs.read, path, 64 * 1024)
	if not ok or type(text) ~= "string" then
		return nil, nil
	end
	local name: string? = nil
	local desc: string? = nil
	local body_start = 1
	if string.sub(text, 1, 3) == "---" then
		local close = string.find(text, "\n%-%-%-", 4)
		if close then
			local fm = string.sub(text, 4, close - 1)
			for line in string.gmatch(fm, "[^\r\n]+") do
				local k, v = string.match(line, "^([%w_%-]+):%s*(.*)$")
				if k == "name" then
					name = unquote(v)
				elseif k == "description" then
					desc = unquote(v)
				end
			end
			body_start = close + 4
		end
	end
	if not desc or desc == "" then
		local rest = string.sub(text, body_start)
		for line in string.gmatch(rest, "[^\r\n]+") do
			local t = trim(line)
			if t ~= "" and string.sub(t, 1, 1) ~= "#" then
				desc = t
				break
			end
		end
	end
	return name, desc
end

local function scan_installed()
	local items: { any } = {}
	local root = M.skills_dir()
	if root == "" or not tern.fs.exists(root) then
		return items
	end
	local ok, names = pcall(tern.fs.list, root)
	if not ok or type(names) ~= "table" then
		return items
	end
	for _, dirname in ipairs(names) do
		local dir = root .. "/" .. dirname
		local skill_md = dir .. "/SKILL.md"
		if tern.fs.exists(skill_md) then
			local origin = read_json_file(dir .. "/.skill-origin.json", 32 * 1024)
			local name, desc = parse_skill_md(skill_md)
			local slug = if origin and type(origin.slug) == "string" and origin.slug ~= "" then origin.slug else dirname
			local ns = if origin and type(origin.namespace) == "string" then origin.namespace else ""
			table.insert(items, {
				id = dirname,
				dir = dir,
				name = name or dirname,
				slug = slug,
				namespace = ns,
				version = if origin and type(origin.version) == "string" then origin.version else "",
				description = desc or "",
				origin = origin,
				localSkill = origin == nil,
			})
		end
	end
	return items
end

local function save_summary()
	local verified = 0
	for _, e in ipairs(catalog_state.entries) do
		if e.verified == true then
			verified += 1
		end
	end
	pcall(tern.kv.set, "summary", {
		catalogCount = catalog_state.total,
		loadedCount = #catalog_state.entries,
		installedCount = #installed_state.items,
		verifiedCount = verified,
		updatedAt = now(),
		source = API_BASE,
	})
end

function M.refresh_installed()
	installed_state.loading = true
	installed_state.error = nil
	local ok, items = pcall(scan_installed)
	if ok and type(items) == "table" then
		installed_state.items = items
		installed_state.loadedAt = now()
	else
		installed_state.error = "无法扫描 " .. M.skills_dir()
	end
	installed_state.loading = false
	save_summary()
	M.notify()
end

function M.installed_for(entry: any)
	if type(entry) ~= "table" then
		return nil
	end
	if entry.orphan then
		return entry.orphan
	end
	local slug = tostring(entry.slug or "")
	local ns = tostring(entry.namespace or "")
	for _, inst in ipairs(installed_state.items) do
		if inst.slug == slug then
			if ns == "" then
				return inst
			elseif inst.namespace == ns then
				return inst
			elseif inst.namespace == "" and not inst.localSkill then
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
			table.insert(out, {
				key = "installed-" .. inst.id,
				id = "installed|" .. inst.id,
				name = inst.name or inst.id,
				slug = inst.slug or inst.id,
				namespace = inst.namespace or "",
				version = inst.version or "",
				url = "",
				kind = "installed",
				description = inst.description or "",
				category = "本机已安装",
				topCategory = "本机已安装",
				source = if inst.localSkill then "本机" else "本机已安装",
				sourceKey = "local",
				host = "",
				installSrc = nil,
				orphan = inst,
			})
		end
	end
	return out
end

function M.load_cache()
	local ok, cached = pcall(tern.kv.get, "catalog")
	if ok and type(cached) == "table" and type(cached.entries) == "table" then
		catalog_state.entries = cached.entries
		catalog_state.total = tonumber(cached.total) or #cached.entries
		catalog_state.query = if type(cached.query) == "string" then cached.query else ""
		catalog_state.page = tonumber(cached.page) or 1
		catalog_state.fetchedAt = tonumber(cached.fetchedAt) or 0
	end
	catalog_state.loadingMore = false
	catalog_state.moreError = nil
	M.refresh_installed()
end

local function fetch_page(query: string, seq: number, page: number, append: boolean)
	local url = API_BASE .. "/api/skills?page=" .. tostring(page) .. "&pageSize=" .. tostring(PAGE_SIZE)
		.. "&sortBy=downloads&order=desc"
	if query ~= "" then
		url = url .. "&keyword=" .. url_encode(query)
	end
	local finish = function(err: string?)
		if seq ~= catalog_state.seq then
			return
		end
		if append then
			catalog_state.loadingMore = false
			catalog_state.moreError = err
		else
			catalog_state.loading = false
			catalog_state.error = err
			if err ~= nil then
				catalog_state.lastAttempt = now()
			end
		end
		M.notify()
		local pending = catalog_state.pendingQuery
		if pending ~= nil and pending ~= catalog_state.query then
			catalog_state.pendingQuery = nil
			M.ensure_catalog(true, pending)
		end
	end
	local ok, err = pcall(tern.fetch, url, { timeout_ms = CATALOG_TIMEOUT_MS }, function(res)
		if seq ~= catalog_state.seq then
			return
		end
		if not res or res.error ~= nil then
			local reason = if res and res.error ~= nil then tostring(res.error) else "无响应"
			finish("SkillHub 请求失败：" .. reason)
			return
		end
		if res.status ~= 200 then
			finish("SkillHub HTTP " .. tostring(res.status))
			return
		end
		local okj, data = pcall(tern.json.decode, res.body or "")
		if not okj or type(data) ~= "table" then
			finish("SkillHub 返回内容无法解析")
			return
		end
		if data.code ~= nil and tonumber(data.code) ~= 0 then
			finish("SkillHub 错误：" .. tostring(data.message or data.code))
			return
		end
		local payload = data.data
		local skills = if type(payload) == "table" and type(payload.skills) == "table" then payload.skills else {}
		local incoming: { any } = {}
		for i, raw in ipairs(skills) do
			if type(raw) == "table" then
				local e = entry_from_api(raw, #incoming + 1)
				if e.slug ~= "" then
					table.insert(incoming, e)
				end
			end
		end
		local entries: { any } = if append then catalog_state.entries else {}
		local seen: { [string]: boolean } = {}
		for _, e in ipairs(entries) do
			seen[e.id] = true
		end
		for _, e in ipairs(incoming) do
			if not seen[e.id] then
				seen[e.id] = true
				e.index = #entries + 1
				e.key = "s" .. tostring(e.index)
				table.insert(entries, e)
			end
		end
		catalog_state.entries = entries
		local next_total = #entries
		if type(payload) == "table" and tonumber(payload.total) ~= nil then
			next_total = tonumber(payload.total)
		elseif append then
			next_total = catalog_state.total
		end
		if append and #incoming == 0 then
			next_total = #entries
		end
		catalog_state.total = next_total
		catalog_state.query = query
		catalog_state.page = page
		catalog_state.moreError = nil
		catalog_state.fetchedAt = now()
		catalog_state.error = nil
		catalog_state.lastAttempt = now()
		pcall(tern.kv.set, "catalog", {
			entries = entries,
			total = catalog_state.total,
			query = query,
			page = catalog_state.page,
			fetchedAt = catalog_state.fetchedAt,
		})
		save_summary()
		finish(nil)
	end)
	if not ok then
		finish("SkillHub 请求失败：" .. tostring(err))
	end
end

function M.ensure_catalog(force: boolean?, query: string?)
	local q = if type(query) == "string" then query else catalog_state.query
	local changed = q ~= catalog_state.query
	local t = now()
	if catalog_state.loading then
		if changed then
			catalog_state.pendingQuery = q
		end
		return
	end
	if catalog_state.loadingMore then
		if changed or force then
			catalog_state.seq += 1
			catalog_state.loadingMore = false
			catalog_state.moreError = nil
		else
			return
		end
	end
	if not force and not changed then
		if #catalog_state.entries > 0 and t - catalog_state.fetchedAt < CATALOG_TTL then
			return
		end
		if t - catalog_state.lastAttempt < 60 then
			return
		end
	end
	catalog_state.seq += 1
	local seq = catalog_state.seq
	catalog_state.loading = true
	catalog_state.loadingMore = false
	catalog_state.error = nil
	catalog_state.moreError = nil
	catalog_state.lastAttempt = t
	catalog_state.query = q
	M.notify()
	fetch_page(q, seq, 1, false)
end

function M.load_more()
	if catalog_state.loading or catalog_state.loadingMore then
		return
	end
	if #catalog_state.entries == 0 or #catalog_state.entries >= catalog_state.total then
		return
	end
	catalog_state.seq += 1
	local seq = catalog_state.seq
	catalog_state.loadingMore = true
	catalog_state.moreError = nil
	M.notify()
	fetch_page(catalog_state.query, seq, catalog_state.page + 1, true)
end

-- Debounce search-box changes so typing does not issue a request per key.
function M.schedule_query(query: string?)
	local q = if type(query) == "string" then query else ""
	catalog_state.pendingQuery = q
	if catalog_state.debounceTimer then
		pcall(function()
			catalog_state.debounceTimer:cancel()
		end)
		catalog_state.debounceTimer = nil
	end
	if catalog_state.loading or catalog_state.loadingMore then
		return
	end
	if q == catalog_state.query and (#catalog_state.entries > 0 or catalog_state.error == nil) then
		return
	end
	catalog_state.debounceTimer = tern.timer(350, function()
		catalog_state.debounceTimer = nil
		local pending = catalog_state.pendingQuery
		catalog_state.pendingQuery = nil
		if pending ~= nil and pending ~= catalog_state.query then
			M.ensure_catalog(true, pending)
		end
	end)
end

local function parse_target(target: string): (string?, string?)
	if type(target) ~= "string" then
		return nil, nil
	end
	local ns, slug = string.match(target, "^([^/]+)/(.+)$")
	if ns == nil or slug == nil then
		slug = target
		ns = ""
	end
	if not safe_name(slug) or (ns ~= "" and not safe_name(ns)) then
		return nil, nil
	end
	return ns, slug
end

local function script_path(): string
	local name = if tern.runtime.os == "windows" then "install-skill.ps1" else "install-skill.sh"
	return tern.plugin.dir .. "/scripts/" .. name
end

local function write_origin(dest: string, ns: string, slug: string)
	local meta = nil
	for _, e in ipairs(catalog_state.entries) do
		if e.slug == slug and (ns == "" or e.namespace == ns) then
			meta = e
			break
		end
	end
	local data = {
		source = "skillhub",
		namespace = if ns ~= "" then ns else (meta and meta.namespace or ""),
		slug = slug,
		name = if meta then meta.name else slug,
		version = if meta then meta.version else "",
		url = if meta then meta.url else "",
		installedAt = now(),
	}
	pcall(tern.fs.write, dest .. "/.skill-origin.json", tern.json.encode(data, true) .. "\n")
end

function M.start_operation(action: string, target: string, on_line: ((string) -> ())?, on_exit: ((any) -> ())?, _plugin_id: string?)
	local argv: { string }
	local origin: any = nil
	local dest: string

	if action == "remove" or action == "unlink" then
		if not safe_name(target) then
			return nil, "无效的技能目录名 " .. tostring(target)
		end
		dest = M.skills_dir() .. "/" .. target
		if tern.runtime.os == "windows" then
			local q = string.gsub(dest, "'", "''")
			argv = {
				"powershell.exe", "-NoProfile", "-Command",
				"if (Test-Path -LiteralPath '" .. q .. "') { Remove-Item -LiteralPath '" .. q .. "' -Recurse -Force }; exit 0",
			}
		else
			argv = { "rm", "-rf", dest }
		end
	elseif action == "install" or action == "update" then
		local ns, slug = parse_target(target)
		if slug == nil then
			return nil, "无效的技能标识 " .. tostring(target)
		end
		local dirname = slug
		for _, inst in ipairs(installed_state.items) do
			if inst.slug == slug and inst.namespace ~= "" and inst.namespace ~= (ns or "") then
				dirname = slug .. "--" .. (ns or "local")
				break
			end
		end
		dest = M.skills_dir() .. "/" .. dirname
		local url = API_BASE .. "/api/v1/download?slug=" .. url_encode(slug) .. "&namespace=" .. url_encode(ns or "")
		if tern.runtime.os == "windows" then
			argv = {
				"powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script_path(),
				"-Url", url, "-Dest", dest,
			}
		else
			argv = { "bash", script_path(), url, dest }
		end
		origin = { ns = ns or "", slug = slug }
	else
		return nil, "unknown operation " .. tostring(action)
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
			local status = result.status or 1
			if origin and status == 0 then
				write_origin(dest, origin.ns, origin.slug)
				M.refresh_installed()
			elseif action == "remove" or action == "unlink" then
				M.refresh_installed()
			end
			if on_exit then
				on_exit({
					pid = result.pid,
					status = status,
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

M.CATALOG_TTL = CATALOG_TTL
M.API_BASE = API_BASE

return M
