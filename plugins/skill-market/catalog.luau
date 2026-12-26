--!nonstrict
-- Catalog parsing and small text helpers for the plugin marketplace.
-- The catalog is Awesome Tern's list.yml: a small YAML subset where each
-- entry is a `- name:` block with url, kind, description and optional repo.

local M = {}

local function trim(s: string): string
	return (string.gsub(string.gsub(s or "", "^%s+", ""), "%s+$", ""))
end
M.trim = trim

local function unquote(raw: string): string
	local v = trim(raw)
	if #v >= 2 then
		local first, last = string.sub(v, 1, 1), string.sub(v, -1)
		if first == "'" and last == "'" then
			return (string.gsub(string.sub(v, 2, -2), "''", "'"))
		elseif first == '"' and last == '"' then
			local inner = string.sub(v, 2, -2)
			inner = string.gsub(inner, '\\"', '"')
			inner = string.gsub(inner, "\\\\", "\\")
			return inner
		end
	end
	return v
end

local function decode_percent(s: string): string
	return (string.gsub(s, "%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16) or 0)
	end))
end

local function github_parts(url: string)
	local u = string.gsub(url or "", "^https?://", "")
	u = string.gsub(u, "^www%.", "")
	local owner, repo, rest = string.match(u, "^github%.com/([^/]+)/([^/]+)(.*)$")
	if not owner then
		return nil
	end
	repo = string.gsub(repo, "%.git$", "")
	rest = rest or ""
	local path = nil
	local tree_path = string.match(rest, "^/tree/[^/]+/(.*)$")
	if tree_path then
		path = decode_percent(tree_path)
		path = string.gsub(path, "/+$", "")
	end
	return {
		owner = owner,
		repo_name = repo,
		repo = string.lower(owner .. "/" .. repo),
		rest = rest,
		path = path or "",
	}
end

-- A human label and stable key for where an entry comes from: the GitHub
-- owner for repository links, otherwise the site's host (or 本地 for links
-- with no address).
function M.source_of(url: string)
	local p = github_parts(url)
	if p then
		return {
			label = p.owner,
			key = "gh:" .. string.lower(p.owner),
			host = "github.com",
		}
	end
	local u = string.gsub(url or "", "^https?://", "")
	u = string.gsub(u, "^www%.", "")
	local host = string.match(u, "^([^/#?]+)") or ""
	if host ~= "" then
		return {
			label = host,
			key = "host:" .. string.lower(host),
			host = host,
		}
	end
	return { label = "本地", key = "local" }
end

-- Top-level Awesome Tern category (`Agents · Orchestration` -> `Agents`).
function M.top_category(category: string?): string
	local top = string.match(category or "", "^([^·]+)")
	top = trim(top or "")
	return if top ~= "" then top else "未分类"
end

-- The install source for a catalog URL, in the form `tern plugin install`
-- takes (`github.com/OWNER/REPO[/PATH]`), or nil for links that do not name a
-- package directory (docs, apps, pull requests, single files).
function M.install_source(url: string): string?
	local p = github_parts(url)
	if not p then
		return nil
	end
	if p.rest == "" or p.rest == "/" then
		return "github.com/" .. p.owner .. "/" .. p.repo_name
	end
	local tree_path = string.match(p.rest, "^/tree/[^/]+/(.*)$")
	if tree_path and p.path ~= "" then
		return "github.com/" .. p.owner .. "/" .. p.repo_name .. "/" .. p.path
	end
	return nil
end

-- A comparable repository identity for matching an installed package's
-- `.tern-origin.json` against a catalog entry.
function M.repo_identity(url: string, path_override: any)
	local p = github_parts(url)
	if not p then
		return nil
	end
	local path = p.path
	if path_override ~= nil then
		path = decode_percent(tostring(path_override))
		path = string.gsub(path, "^/+", "")
		path = string.gsub(path, "/+$", "")
	end
	return { repo = p.repo, path = string.lower(path or "") }
end

function M.parse(text: string)
	local entries: { any } = {}
	local category = ""
	local subcategory: string? = nil
	local cur: any = nil

	local function flush()
		if cur and cur.name and cur.url and cur.kind and cur.description then
			local cat = category
			if subcategory and subcategory ~= "" then
				cat = cat .. " · " .. subcategory
			end
			local src = M.source_of(cur.url)
			local idx = #entries + 1
			local entry = {
				key = "e" .. idx,
				index = idx,
				id = cur.url .. "|" .. cur.name,
				name = cur.name,
				url = cur.url,
				kind = cur.kind,
				description = cur.description,
				repo = cur.repo,
				category = cat,
				topCategory = M.top_category(cat),
				source = src.label,
				sourceKey = src.key,
				host = src.host,
				installSrc = if cur.kind == "plugin" then M.install_source(cur.url) else nil,
			}
			table.insert(entries, entry)
		end
		cur = nil
	end

	for line in string.gmatch(text or "", "[^\r\n]+") do
		if not string.match(line, "^%s*$") then
			local stripped = trim(line)
			if string.sub(stripped, 1, 1) ~= "#" then
				local indent = #(string.match(line, "^(%s*)") or "")
				local title = string.match(stripped, "^%-%s+title:%s*(.*)$")
				if title then
					flush()
					if indent == 0 then
						category = unquote(title)
						subcategory = nil
					else
						subcategory = unquote(title)
					end
				else
					local name = string.match(stripped, "^%-%s+name:%s*(.*)$")
					if name then
						flush()
						cur = { name = unquote(name) }
					elseif cur then
						local k, v = string.match(stripped, "^([%w_%-]+):%s*(.*)$")
						if k and (k == "url" or k == "kind" or k == "description" or k == "repo") then
							cur[k] = unquote(v)
						end
					end
				end
			end
		end
	end
	flush()
	return entries
end

local KIND_INFO: { [string]: any } = {
	skill = { icon = "sparkle", label = "技能" },
	installed = { icon = "check", label = "已安装" },
}

function M.kind_info(kind: string): any
	return KIND_INFO[kind] or { icon = "list", label = "资源" }
end

function M.matches(entry: any, tokens: { string }, installed: any): boolean
	if #tokens == 0 then
		return true
	end
	local parts = {
		entry.name or "",
		entry.description or "",
		entry.kind or "",
		entry.category or "",
		entry.source or "",
		entry.installSrc or "",
		entry.slug or "",
		entry.namespace or "",
		entry.tags or "",
		entry.searchText or "",
		if installed then (installed.name or "") .. " " .. (installed.id or "") else "",
	}
	local hay = string.lower(table.concat(parts, " "))
	for _, tok in ipairs(tokens) do
		if string.find(hay, tok, 1, true) == nil then
			return false
		end
	end
	return true
end

function M.tokens(query: string): { string }
	local out: { string } = {}
	for tok in string.gmatch(string.lower(query or ""), "%S+") do
		table.insert(out, tok)
	end
	return out
end

function M.pretty_url(url: string): string
	local u = string.gsub(url or "", "^https?://", "")
	u = string.gsub(u, "^www%.", "")
	if #u > 72 then
		u = string.sub(u, 1, 71) .. "…"
	end
	return u
end

-- Collapse whitespace and cut to roughly `max` UTF-8 characters, adding an ellipsis.
function M.excerpt(s: string, max: number): string
	local text = string.gsub(s or "", "%s+", " ")
	text = string.gsub(text, "^%s+", "")
	text = string.gsub(text, "%s+$", "")
	if max <= 1 or #text <= max then
		return text
	end
	local count, i, len = 0, 1, #text
	while i <= len do
		if count >= max - 1 then
			break
		end
		local b = string.byte(text, i) or 0
		local step = 1
		if b >= 0xF0 then
			step = 4
		elseif b >= 0xE0 then
			step = 3
		elseif b >= 0x80 then
			step = 2
		end
		count += 1
		i += step
	end
	return string.sub(text, 1, i - 1) .. "…"
end

-- UTF-8-aware last-character removal for the search field.
function M.drop_last(s: string): string
	local i = #s
	while i > 0 do
		local b = string.byte(s, i) or 0
		if b < 0x80 or b >= 0xC0 then
			break
		end
		i -= 1
	end
	if i <= 1 then
		return ""
	end
	return string.sub(s, 1, i - 1)
end

-- UTF-16 code units, what input cursors count.
function M.utf16_len(s: string): number
	local i, n = 1, 0
	local len = #s
	while i <= len do
		local b = string.byte(s, i) or 0
		if b < 0x80 then
			i += 1
		elseif b < 0xE0 then
			i += 2
		elseif b < 0xF0 then
			i += 3
		else
			i += 4
			n += 2
		end
		n += 1
	end
	return n
end

function M.tail(text: string, max: number): string
	if #text <= max then
		return text
	end
	local start = #text - max + 1
	local b = string.byte(text, start) or 0
	while start < #text and b >= 0x80 and b < 0xC0 do
		start += 1
		b = string.byte(text, start) or 0
	end
	return "…" .. string.sub(text, start)
end

function M.clean_log(text: string): string
	local s = string.gsub(text or "", "\27%[[%d;?]*[%a]", "")
	s = string.gsub(s, "\r\n", "\n")
	s = string.gsub(s, "\r", "\n")
	s = string.gsub(s, "\n+$", "")
	return s
end

return M
