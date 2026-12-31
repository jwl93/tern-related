--!nonstrict
-- Host-side state for the skill library: catalog loaded from jwl93/skills,
-- installed skills under ~/.agents/skills, and install/remove operations.

local catalog = require("./catalog")

local M = {}

local CATALOG_URLS = {
	"https://jwl93.github.io/skills/catalog.json",
	"https://cdn.jsdelivr.net/gh/jwl93/skills@main/catalog.json",
	"https://raw.githubusercontent.com/jwl93/skills/main/catalog.json",
}
local CATALOG_TTL = 10 * 60
local CATALOG_TIMEOUT_MS = 20000

local catalog_state = {
	entries = {},
	categories = {},
	sources = {},
	meta = {},
	loading = false,
	error = nil,
	lastError = nil,
	fetchedAt = 0,
	lastAttempt = 0,
	sourceUrl = "",
}

local installed_state = {
	items = {},
	loading = false,
	error = nil,
	loadedAt = 0,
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

local function safe_name(s: any): boolean
	return type(s) == "string"
		and s ~= ""
		and s ~= "."
		and s ~= ".."
		and string.find(s, "^[%w%._%-]+$") ~= nil
end

local function string_list(raw: any): { string }
	local out: { string } = {}
	if type(raw) == "table" then
		for _, v in ipairs(raw) do
			local s = tostring(v or "")
			if s ~= "" then
				table.insert(out, s)
			end
		end
	end
	return out
end

local function parse_catalog(data: any): (any?, string?)
	if type(data) ~= "table" then
		return nil, "目录格式无效"
	end
	if tonumber(data.schema) ~= 2 then
		return nil, "不支持的技能目录版本（需要 schema 2）"
	end

	local cat_list: { any } = {}
	local cat_map: { [string]: any } = {}
	local raw_cats = if type(data.categories) == "table" then data.categories else {}
	for _, raw in ipairs(raw_cats) do
		if type(raw) == "table" and tostring(raw.id or "") ~= "" then
			local c = {
				id = tostring(raw.id),
				name = tostring(raw.name or raw.id),
				icon = tostring(raw.icon or "list"),
			}
			table.insert(cat_list, c)
			cat_map[c.id] = c
		end
	end

	local sources: { [string]: any } = {}
	if type(data.sources) == "table" then
		for key, raw in pairs(data.sources) do
			if type(raw) == "table" then
				local id = tostring(key)
				sources[id] = {
					id = id,
					name = tostring(raw.name or id),
					repo = tostring(raw.repo or ""),
					url = tostring(raw.url or ""),
					author = tostring(raw.author or ""),
					license = tostring(raw.license or ""),
					official = raw.official == true,
				}
			end
		end
	end

	local templates: { string } = {}
	local dist = data.distribution
	if type(dist) == "table" then
		for _, tpl in ipairs(string_list(dist.urls)) do
			table.insert(templates, tpl)
		end
	end

	local entries: { any } = {}
	local raw_skills = if type(data.skills) == "table" then data.skills else {}
	for _, raw in ipairs(raw_skills) do
		if type(raw) == "table" then
			local id = tostring(raw.id or "")
			if id ~= "" then
				local cat = cat_map[tostring(raw.category or "")] or { id = "other", name = "未分类", icon = "list" }
				local src = sources[tostring(raw.source or "")] or {
					id = tostring(raw.source or ""),
					name = tostring(raw.source or "本地"),
					url = "",
					author = "",
					license = "",
					official = false,
				}
				local tags = string_list(raw.tags)
				local deps = string_list(raw.dependsOn)
				local bins: { string } = {}
				local req = raw.requires
				if type(req) == "table" then
					bins = string_list(req.bins)
				end
				local urls: { string } = {}
				for _, tpl in ipairs(templates) do
					local resolved = string.gsub(tpl, "{id}", id)
					table.insert(urls, resolved)
				end
				local homepage = tostring(raw.homepage or src.url or data.homepage or "")
				local summary = tostring(raw.summary or "")
				local description = tostring(raw.description or "")
				local name = tostring(raw.name or id)
				local tags_text = table.concat(tags, "、")
				table.insert(entries, {
					key = "s" .. tostring(#entries + 1),
					index = #entries + 1,
					id = id,
					slug = id,
					name = name,
					summary = summary,
					description = description,
					tags = tags,
					tagsText = tags_text,
					icon = tostring(raw.icon or "sparkle"),
					categoryId = cat.id,
					categoryName = cat.name,
					categoryIcon = cat.icon,
					sourceId = tostring(raw.source or ""),
					source = src.name,
					sourceUrl = src.url,
					official = raw.official == true or src.official == true,
					featured = raw.featured == true,
					author = tostring(raw.author or src.author or ""),
					license = tostring(raw.license or src.license or ""),
					homepage = homepage,
					version = tostring(raw.version or ""),
					dependsOn = deps,
					requiresBins = bins,
					installUrls = urls,
					repo = tostring(data.repo or ""),
					kind = "skill",
					searchText = table.concat({ id, name, summary, description, cat.name, src.name, tags_text }, " "),
				})
			end
		end
	end

	local meta = {
		name = tostring(data.name or "技能库"),
		description = tostring(data.description or ""),
		repo = tostring(data.repo or ""),
		homepage = tostring(data.homepage or ""),
		updatedAt = tostring(data.updatedAt or ""),
	}
	return { entries = entries, categories = cat_list, sources = sources, meta = meta }
end

function M.counts()
	local official = 0
	local featured = 0
	for _, e in ipairs(catalog_state.entries) do
		if e.official then
			official += 1
		end
		if e.featured then
			featured += 1
		end
	end
	return {
		total = #catalog_state.entries,
		installed = #installed_state.items,
		official = official,
		featured = featured,
	}
end

function M.entries()
	return catalog_state.entries
end

function M.categories()
	return catalog_state.categories
end

function M.meta()
	return catalog_state.meta
end

function M.catalog_loading(): boolean
	return catalog_state.loading
end

function M.catalog_error(): string?
	return catalog_state.error
end

function M.catalog_fetched_at(): number
	return catalog_state.fetchedAt
end

function M.catalog_source(): string
	return catalog_state.sourceUrl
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

local function parse_skill_md(path: string): (string?, string?, string?, string?)
	local ok, text = pcall(tern.fs.read, path, 64 * 1024)
	if not ok or type(text) ~= "string" then
		return nil, nil, nil, nil
	end
	local name: string? = nil
	local desc: string? = nil
	local version: string? = nil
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
				elseif k == "version" then
					version = unquote(v)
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
	return name, desc, version, nil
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
			local name, desc, version = parse_skill_md(skill_md)
			table.insert(items, {
				id = dirname,
				dir = dir,
				name = name or dirname,
				slug = dirname,
				version = if version and version ~= "" then version else (if origin and type(origin.version) == "string" then origin.version else ""),
				description = desc or "",
				origin = origin,
				localSkill = origin == nil,
			})
		end
	end
	return items
end

local function save_summary()
	local counts = M.counts()
	local meta = catalog_state.meta
	pcall(tern.kv.set, "summary", {
		name = meta.name or "技能库",
		repo = meta.repo or "jwl93/skills",
		catalogCount = counts.total,
		installedCount = counts.installed,
		officialCount = counts.official,
		featuredCount = counts.featured,
		updatedAt = now(),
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
	local id = tostring(entry.id or entry.slug or "")
	for _, inst in ipairs(installed_state.items) do
		if inst.id == id or inst.slug == id then
			return inst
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
				slug = inst.id,
				name = inst.name or inst.id,
				summary = inst.description or "本机已安装的本地技能",
				description = inst.description or "",
				tags = {},
				tagsText = "",
				icon = "folder",
				categoryId = "local",
				categoryName = "本机已安装",
				categoryIcon = "folder",
				source = if inst.localSkill then "本机" else "本机已安装",
				sourceUrl = "",
				official = false,
				featured = false,
				author = "",
				license = "",
				homepage = "",
				version = inst.version or "",
				dependsOn = {},
				requiresBins = {},
				installUrls = {},
				repo = "",
				kind = "skill",
				orphan = inst,
			})
		end
	end
	return out
end

local function apply_catalog(parsed: any, fetched_at: number, source_url: string)
	catalog_state.entries = parsed.entries
	catalog_state.categories = parsed.categories
	catalog_state.sources = parsed.sources
	catalog_state.meta = parsed.meta
	catalog_state.fetchedAt = fetched_at
	catalog_state.sourceUrl = source_url
	catalog_state.error = nil
	pcall(tern.kv.set, "catalog", {
		schema = 2,
		entries = parsed.entries,
		categories = parsed.categories,
		sources = parsed.sources,
		meta = parsed.meta,
		fetchedAt = fetched_at,
		sourceUrl = source_url,
	})
	save_summary()
end

function M.load_cache()
	local ok, cached = pcall(tern.kv.get, "catalog")
	if ok and type(cached) == "table" and type(cached.entries) == "table" then
		catalog_state.entries = cached.entries
		catalog_state.categories = if type(cached.categories) == "table" then cached.categories else {}
		catalog_state.sources = if type(cached.sources) == "table" then cached.sources else {}
		catalog_state.meta = if type(cached.meta) == "table" then cached.meta else {}
		catalog_state.fetchedAt = tonumber(cached.fetchedAt) or 0
		catalog_state.sourceUrl = tostring(cached.sourceUrl or "")
	end
	M.refresh_installed()
end

function M.ensure_catalog(force: boolean?)
	local t = now()
	if catalog_state.loading then
		return
	end
	if not force and #catalog_state.entries > 0 and t - catalog_state.fetchedAt < CATALOG_TTL then
		return
	end
	if not force and t - catalog_state.lastAttempt < 30 then
		return
	end
	catalog_state.loading = true
	catalog_state.error = nil
	catalog_state.lastAttempt = t
	M.notify()

	local function attempt(idx: number)
		local url = CATALOG_URLS[idx]
		if url == nil then
			catalog_state.loading = false
			if #catalog_state.entries == 0 then
				catalog_state.error = catalog_state.lastError or "无法连接技能库"
			end
			M.notify()
			return
		end
		local function next_attempt(reason: string)
			catalog_state.lastError = reason
			attempt(idx + 1)
		end
		local ok, err = pcall(tern.fetch, url, { timeout_ms = CATALOG_TIMEOUT_MS }, function(res)
			if not res or res.error ~= nil then
				next_attempt("请求失败：" .. tostring(res and res.error or "无响应"))
				return
			end
			if res.status ~= 200 then
				next_attempt("HTTP " .. tostring(res.status))
				return
			end
			local okj, data = pcall(tern.json.decode, res.body or "")
			if not okj or type(data) ~= "table" then
				next_attempt("返回内容无法解析")
				return
			end
			local parsed, perr = parse_catalog(data)
			if parsed == nil then
				next_attempt(perr or "目录格式无效")
				return
			end
			catalog_state.loading = false
			catalog_state.lastError = nil
			apply_catalog(parsed, now(), url)
			M.notify()
		end)
		if not ok then
			next_attempt(tostring(err))
		end
	end
	attempt(1)
end

local function write_origin(dest: string, pkg: any)
	local data = {
		schema = 2,
		repo = tostring(pkg.repo or ""),
		id = tostring(pkg.id or ""),
		name = tostring(pkg.name or pkg.id or ""),
		version = tostring(pkg.version or ""),
		source = tostring(pkg.sourceId or ""),
		installedAt = now(),
	}
	-- Tern 1.0.8+ 写文件返回 awaitable（后台写入，错误在 :next）；1.0.7 同步写入。
	local w_ok, w_res = pcall(tern.fs.write, dest .. "/.skill-origin.json", tern.json.encode(data, true) .. "\n")
	if w_ok and type(w_res) == "userdata" and type(w_res.next) == "function" then
		w_res:next(function(_, err)
			if err ~= nil then
				pcall(tern.log.warn, "skill-market: 写入 .skill-origin.json 失败: " .. tostring(err))
			end
		end)
	end
end

local function script_path(): string
	local name = if tern.runtime.os == "windows" then "install-skill.ps1" else "install-skill.sh"
	return tern.plugin.dir .. "/scripts/" .. name
end

function M.start_operation(action: string, packages: { any }, on_line: ((string) -> ())?, on_exit: ((any) -> ())?)
	local argv: { string }
	local root = M.skills_dir()
	local installing = action == "install" or action == "update"

	if action == "remove" then
		local pkg = packages[1]
		local id = if type(pkg) == "table" then tostring(pkg.id or "") else ""
		if not safe_name(id) then
			return nil, "无效的技能目录名 " .. tostring(id)
		end
		local dest = root .. "/" .. id
		if tern.runtime.os == "windows" then
			local q = string.gsub(dest, "'", "''")
			argv = {
				"powershell.exe", "-NoProfile", "-Command",
				"if (Test-Path -LiteralPath '" .. q .. "') { Remove-Item -LiteralPath '" .. q .. "' -Recurse -Force }; exit 0",
			}
		else
			argv = { "rm", "-rf", dest }
		end
	elseif installing then
		local specs: { string } = {}
		for _, pkg in ipairs(packages) do
			if not safe_name(pkg.id) then
				return nil, "无效的技能目录名 " .. tostring(pkg.id)
			end
			if type(pkg.urls) ~= "table" or #pkg.urls == 0 then
				return nil, "缺少安装地址：" .. tostring(pkg.id)
			end
			table.insert(specs, pkg.id .. "|" .. table.concat(pkg.urls, "|"))
		end
		if tern.runtime.os == "windows" then
			argv = {
				"powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass",
				"-File", script_path(), "-DestRoot", root,
			}
		else
			argv = { "bash", script_path(), root }
		end
		for _, spec in ipairs(specs) do
			table.insert(argv, spec)
		end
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
			if installing and status == 0 then
				for _, pkg in ipairs(packages) do
					write_origin(root .. "/" .. pkg.id, pkg)
				end
				M.refresh_installed()
			elseif action == "remove" then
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
M.CATALOG_URLS = CATALOG_URLS

return M
