--!nonstrict
-- GitHub activity widget: unread PR/Issue notifications and recently updated
-- PRs/issues involving the authenticated user. Uses the gh CLI's existing
-- login/keyring (no token is read or stored by this plugin).

local widget = require("./widget")

local REFRESH_MS = 60000
local GH_TIMEOUT_MS = 20000
local TRIGGER_LIMIT = 20
local SEEN_LIMIT = 500
local HOME = tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""

local snap: any = tern.kv.get("snapshot") or {}
local login: string = tostring(tern.kv.get("login") or "")
local polling = false
local pending = false
local scheduled = false
local poll: () -> ()

local function trim(s: any): string
	return (string.gsub(tostring(s or ""), "^%s+", ""):gsub("%s+$", ""))
end

-- 按字节上限截断并回退到 UTF-8 字符边界（Tern 1.0.8 起卡片文本要求合法 UTF-8）。
local function clip(s: any, max: number): string
	local text = tostring(s or "")
	if #text <= max then
		return text
	end
	local cut = max - 3
	while cut > 0 do
		local b = string.byte(text, cut + 1)
		if b == nil or b < 0x80 or b >= 0xC0 then
			break
		end
		cut -= 1
	end
	if cut <= 0 then
		return "…"
	end
	return string.sub(text, 1, cut) .. "…"
end

local function gh_bin(): string
	local explicit = tern.getenv("GH_BIN")
	if explicit and explicit ~= "" then
		return explicit
	end
	local candidates: { string } = {}
	if HOME ~= "" then
		table.insert(candidates, HOME .. "/.local/bin/gh")
	end
	if tern.runtime.os == "windows" then
		local localapp = tern.getenv("LOCALAPPDATA")
		if localapp and localapp ~= "" then
			table.insert(candidates, localapp .. "/GitHubCLI/bin/gh.exe")
		end
		table.insert(candidates, "C:/Program Files/GitHub CLI/gh.exe")
	else
		table.insert(candidates, "/opt/homebrew/bin/gh")
		table.insert(candidates, "/usr/local/bin/gh")
		table.insert(candidates, "/usr/bin/gh")
	end
	for _, path in ipairs(candidates) do
		if tern.fs.exists(path) then
			return path
		end
	end
	return "gh"
end

local function run_gh(args: { string }, callback: (any) -> ())
	local argv: { string } = { gh_bin() }
	for _, arg in ipairs(args) do
		table.insert(argv, arg)
	end
	local settled = false
	local ok, err = pcall(tern.process.run, argv, { timeout_ms = GH_TIMEOUT_MS }, function(result)
		if settled then
			return
		end
		settled = true
		callback(result)
	end)
	if not ok and not settled then
		settled = true
		callback({ status = -1, stdout = "", stderr = tostring(err) })
	end
end

local function error_detail(result: any): string
	local stderr = trim(result and result.stderr or result and result.stdout or "")
	if stderr == "" then
		return "exit " .. tostring(result and result.status or "?")
	end
	return clip(stderr, 160)
end

-- Parse an RFC 3339 UTC timestamp to an epoch. `os.time` takes a local table,
-- so undo the local offset to recover the UTC instant.
local function parse_iso(s: any): number?
	local y, mo, d, h, mi, sec = string.match(tostring(s or ""), "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if y == nil then
		return nil
	end
	local naive = os.time({
		year = tonumber(y),
		month = tonumber(mo),
		day = tonumber(d),
		hour = tonumber(h),
		min = tonumber(mi),
		sec = tonumber(sec),
		isdst = false,
	})
	if naive == nil then
		return nil
	end
	local offset = os.time(os.date("*t", naive)) - os.time(os.date("!*t", naive))
	return naive + offset
end

local function number_from_url(url: any): string?
	local n = string.match(tostring(url or ""), "/(%d+)/?$")
	return n
end

local function notification_url(n: any): string?
	local subject = type(n) == "table" and n.subject or nil
	local url = type(subject) == "table" and tostring(subject.url or "") or ""
	local owner, repo, num = string.match(url, "/repos/([^/]+)/([^/]+)/pulls/(%d+)")
	if owner ~= nil then
		return "https://github.com/" .. owner .. "/" .. repo .. "/pull/" .. num
	end
	owner, repo, num = string.match(url, "/repos/([^/]+)/([^/]+)/issues/(%d+)")
	if owner ~= nil then
		return "https://github.com/" .. owner .. "/" .. repo .. "/issues/" .. num
	end
	local repo_full = type(n) == "table" and type(n.repository) == "table" and tostring(n.repository.full_name or "") or ""
	local number = number_from_url(url)
	if repo_full ~= "" and number ~= nil then
		local path = "issues"
		if type(subject) == "table" and tostring(subject.type or "") == "PullRequest" then
			path = "pull"
		end
		return "https://github.com/" .. repo_full .. "/" .. path .. "/" .. number
	end
	return nil
end

local function notification_list(raw: any): { any }
	local list: { any } = {}
	if type(raw) ~= "table" then
		return list
	end
	for _, n in ipairs(raw) do
		if type(n) == "table" then
			local subject = type(n.subject) == "table" and n.subject or {}
			local kind = tostring(subject.type or "")
			local unread = n.unread ~= false
			if unread and (kind == "PullRequest" or kind == "Issue") then
				local repo = ""
				if type(n.repository) == "table" then
					repo = tostring(n.repository.full_name or "")
				end
				local url = notification_url(n)
				local number = number_from_url(subject.url)
					table.insert(list, {
						title = tostring(subject.title or "(无标题)"),
						repo = repo,
						number = number and tonumber(number) or nil,
						url = url,
						threadId = tostring(n.id or ""),
						kind = kind,
						reason = tostring(n.reason or ""),
						updatedAt = parse_iso(n.updated_at),
					})
			end
		end
	end
	table.sort(list, function(a, b)
		return (tonumber(a.updatedAt) or 0) > (tonumber(b.updatedAt) or 0)
	end)
	return list
end

local function apply_latest_comment(entry: any, connection: any)
	if type(connection) ~= "table" or type(connection.nodes) ~= "table" then
		return
	end
	local comment = connection.nodes[1]
	if type(comment) ~= "table" then
		return
	end
	local author = "未知用户"
	if type(comment.author) == "table" and tostring(comment.author.login or "") ~= "" then
		author = tostring(comment.author.login)
	end
	local body = trim((string.gsub(tostring(comment.body or ""), "%s+", " ")))
	if body == "" then
		return
	end
	entry.latestComment = {
		author = author,
		body = clip(body, 300),
		createdAt = parse_iso(comment.createdAt),
	}
end

local function augment_notes(notes: { any }, callback: ({ any }) -> ())
	local parts: { string } = {}
	local targets: { any } = {}
	for _, n in ipairs(notes) do
		if (n.kind == "PullRequest" or n.kind == "Issue") and n.number ~= nil and n.repo ~= "" then
			local owner, name = string.match(tostring(n.repo), "^([^/]+)/(.+)$")
			if owner ~= nil then
				local idx = #targets + 1
				table.insert(targets, n)
				if n.kind == "Issue" then
					table.insert(parts, string.format(
						'i%d: repository(owner: "%s", name: "%s") { issue(number: %d) { comments(last: 1) { nodes { author { login } body createdAt } } } }',
						idx,
						owner,
						name,
						n.number
					))
				else
					table.insert(parts, string.format(
						'p%d: repository(owner: "%s", name: "%s") { pullRequest(number: %d) { state merged comments(last: 1) { nodes { author { login } body createdAt } } } }',
						idx,
						owner,
						name,
						n.number
					))
				end
			end
		end
	end
	if #targets == 0 then
		callback(notes)
		return
	end
	local query = "query { " .. table.concat(parts, " ") .. " }"
	run_gh({ "api", "graphql", "-f", "query=" .. query }, function(result)
		if result.status == 0 then
			local okd, data = pcall(tern.json.decode, tostring(result.stdout or ""))
			if okd and type(data) == "table" and type(data.data) == "table" then
				for i, n in ipairs(targets) do
					if n.kind == "Issue" then
						local obj = data.data["i" .. tostring(i)]
						if type(obj) == "table" and type(obj.issue) == "table" then
							apply_latest_comment(n, obj.issue.comments)
						end
					else
						local p = data.data["p" .. tostring(i)]
						if type(p) == "table" and type(p.pullRequest) == "table" then
							n.state = tostring(p.pullRequest.state or "")
							n.merged = p.pullRequest.merged == true
							apply_latest_comment(n, p.pullRequest.comments)
						end
					end
				end
			end
		end
		callback(notes)
	end)
end

local function enrich_item_comments(items: { any }, callback: ({ any }) -> ())
	local parts: { string } = {}
	local targets: { any } = {}
	local pr_count = 0
	local issue_count = 0
	for _, it in ipairs(items) do
		local take = false
		if it.kind == "pr" and pr_count < 2 then
			pr_count = pr_count + 1
			take = true
		else
			if it.kind == "issue" and issue_count < 2 then
				issue_count = issue_count + 1
				take = true
			end
		end
		if take and it.number ~= nil and tostring(it.repo or "") ~= "" then
			local owner, name = string.match(tostring(it.repo), "^([^/]+)/(.+)$")
			if owner ~= nil then
				local idx = #targets + 1
				table.insert(targets, it)
				local repo = string.format('repository(owner: "%s", name: "%s")', owner, name)
				if it.kind == "pr" then
					table.insert(parts, string.format(
						'c%d: %s { pullRequest(number: %d) { comments(last: 1) { nodes { author { login } body createdAt } } } }',
						idx,
						repo,
						it.number
					))
				else
					table.insert(parts, string.format(
						'c%d: %s { issue(number: %d) { comments(last: 1) { nodes { author { login } body createdAt } } } }',
						idx,
						repo,
						it.number
					))
				end
			end
		end
	end
	if #targets == 0 then
		callback(items)
		return
	end
	local query = "query { " .. table.concat(parts, " ") .. " }"
	run_gh({ "api", "graphql", "-f", "query=" .. query }, function(result)
		if result.status == 0 then
			local okd, data = pcall(tern.json.decode, tostring(result.stdout or ""))
			if okd and type(data) == "table" and type(data.data) == "table" then
				for i, it in ipairs(targets) do
					local obj = data.data["c" .. tostring(i)]
					if type(obj) == "table" then
						if it.kind == "pr" then
							if type(obj.pullRequest) == "table" then
								apply_latest_comment(it, obj.pullRequest.comments)
							end
						else
							if type(obj.issue) == "table" then
								apply_latest_comment(it, obj.issue.comments)
							end
						end
					end
				end
			end
		end
		callback(items)
	end)
end

local function notification_counts(notes: { any }): (number, number)
	local active = 0
	local completed = 0
	for _, n in ipairs(notes) do
		local is_pr = n.kind == "PullRequest"
		if is_pr and (n.merged == true or tostring(n.state or "") == "closed") then
			completed = completed + 1
		else
			active = active + 1
		end
	end
	return active, completed
end

local function search_items(raw: any): { any }
	local list: { any } = {}
	if type(raw) ~= "table" or type(raw.items) ~= "table" then
		return list
	end
	for _, item in ipairs(raw.items) do
		if type(item) == "table" then
			local repo = ""
			local owner, name = string.match(tostring(item.repository_url or ""), "/repos/([^/]+)/([^/]+)/?$")
			if owner ~= nil then
				repo = owner .. "/" .. name
			end
			local is_pr = type(item.pull_request) == "table"
			local merged = false
			if is_pr and item.pull_request.merged_at ~= nil then
				merged = true
			end
			table.insert(list, {
				title = tostring(item.title or "(无标题)"),
				repo = repo,
				number = tonumber(item.number) or nil,
				url = item.html_url,
				kind = if is_pr then "pr" else "issue",
				state = tostring(item.state or ""),
				merged = merged,
				comments = tonumber(item.comments) or 0,
				updatedAt = parse_iso(item.updated_at),
			})
		end
	end
	return list
end

local function table_value(key: string): any
	local ok, value = pcall(tern.kv.get, key)
	if ok and type(value) == "table" then
		return value
	end
	return {}
end

local function set_kv(key: string, value: any)
	pcall(tern.kv.set, key, value)
end

-- Remember every unread thread we have seen and queue only genuinely new or
-- updated threads for the window half's auto-interpret binding. The first
-- successful poll only establishes the baseline, so existing unread items do
-- not trigger a burst of prompts after install or upgrade.
local function note_threads(notes: { any })
	local seen = table_value("seenThreads")
	local initialized = tern.kv.get("seenInitialized") == true
	local fresh: { any } = {}
	for _, n in ipairs(notes) do
		local id = tostring(n.threadId or "")
		if id ~= "" then
			local updated = tonumber(n.updatedAt) or 0
			local previous = tonumber(seen[id])
			if initialized and (previous == nil or updated > previous) then
				table.insert(fresh, n)
			end
			seen[id] = updated
		end
	end
	local count = 0
	for _ in pairs(seen) do
		count = count + 1
	end
	if count > SEEN_LIMIT then
		local rows: { any } = {}
		for id, updated in pairs(seen) do
			table.insert(rows, { id = id, updated = tonumber(updated) or 0 })
		end
		table.sort(rows, function(a, b)
			return (a.updated or 0) > (b.updated or 0)
		end)
		local trimmed: any = {}
		for i = 1, math.min(#rows, SEEN_LIMIT) do
			trimmed[rows[i].id] = rows[i].updated
		end
		seen = trimmed
	end
	set_kv("seenThreads", seen)
	if not initialized then
		set_kv("seenInitialized", true)
		return
	end
	if #fresh == 0 then
		return
	end
	local bind = tern.kv.get("bind")
	if type(bind) ~= "table" or bind.enabled ~= true or bind.targetPane == nil or bind.missing == true then
		return
	end
	local queue = table_value("pendingTriggers")
	for _, n in ipairs(fresh) do
		local entry = {
			threadId = tostring(n.threadId or ""),
			repo = tostring(n.repo or ""),
			number = n.number,
			title = tostring(n.title or ""),
			kind = tostring(n.kind or ""),
			reason = tostring(n.reason or ""),
			url = tostring(n.url or ""),
			updatedAt = tonumber(n.updatedAt) or 0,
			latestComment = n.latestComment,
		}
		local replaced = false
		for i, q in ipairs(queue) do
			if tostring(q.threadId or "") == entry.threadId then
				queue[i] = entry
				replaced = true
				break
			end
		end
		if not replaced then
			table.insert(queue, entry)
		end
	end
	while #queue > TRIGGER_LIMIT do
		table.remove(queue, 1)
	end
	set_kv("pendingTriggers", queue)
end

local marking: { [string]: boolean } = {}
local function mark_read(thread_id: string)
	if thread_id == "" or marking[thread_id] then
		return
	end
	marking[thread_id] = true
	run_gh({ "api", "-X", "PATCH", "notifications/threads/" .. thread_id }, function(result)
		marking[thread_id] = nil
		if result.status ~= 0 then
			if type(snap) == "table" then
				snap.error = "标为已读失败: " .. error_detail(result)
				snap.updatedAt = os.time()
				tern.kv.set("snapshot", snap)
				tern.chrome.refresh()
			end
			return
		end
		if type(snap) == "table" and type(snap.notifications) == "table" then
			local kept: { any } = {}
			for _, n in ipairs(snap.notifications) do
				if tostring(n.threadId or "") ~= thread_id then
					table.insert(kept, n)
				end
			end
			snap.notifications = kept
			snap.updatedAt = os.time()
			tern.kv.set("snapshot", snap)
			tern.chrome.refresh()
		end
		poll()
	end)
end

local function schedule()
	if scheduled then
		return
	end
	scheduled = true
	tern.timer(REFRESH_MS, function()
		scheduled = false
		poll()
	end)
end

poll = function()
	if polling then
		pending = true
		return
	end
	polling = true

	local function finish()
		polling = false
		if pending then
			pending = false
			poll()
		else
			schedule()
		end
	end

	local function fail(message: string)
		local base = if type(snap) == "table" then snap else {}
		base.error = message
		base.updatedAt = os.time()
		snap = base
		tern.kv.set("snapshot", snap)
		tern.chrome.refresh()
		finish()
	end

		local function fetch_search(user: string, notes: { any })
			local count, completedCount = notification_counts(notes)
			local args = {
			"api",
			"-X",
			"GET",
			"search/issues",
			"-f",
			"q=involves:" .. user,
			"-f",
			"sort=updated",
			"-f",
			"order=desc",
			"-f",
			"per_page=10",
		}
		run_gh(args, function(result)
			if result.status == nil or result.status ~= 0 then
				snap = {
					count = count,
					completedCount = completedCount,
					notifications = notes,
					items = {},
					totalCount = 0,
					login = user,
					updatedAt = os.time(),
					error = "搜索动态失败: " .. error_detail(result),
				}
				tern.kv.set("snapshot", snap)
				tern.chrome.refresh()
				finish()
				return
			end
			local okd, data = pcall(tern.json.decode, tostring(result.stdout or ""))
			if not okd or type(data) ~= "table" then
				snap = {
					count = count,
					completedCount = completedCount,
					notifications = notes,
					items = {},
					totalCount = 0,
					login = user,
					updatedAt = os.time(),
					error = "动态响应不是有效 JSON",
				}
				tern.kv.set("snapshot", snap)
				tern.chrome.refresh()
				finish()
				return
			end
				local items = search_items(data)
				if #items > 10 then
					local trimmed: { any } = {}
					for i = 1, 10 do
						trimmed[i] = items[i]
					end
					items = trimmed
				end
				enrich_item_comments(items, function(enriched)
					snap = {
						count = count,
						completedCount = completedCount,
						notifications = notes,
						items = enriched,
						totalCount = tonumber(data.total_count) or #enriched,
						login = user,
						updatedAt = os.time(),
						error = nil,
					}
					tern.kv.set("snapshot", snap)
					tern.chrome.refresh()
					finish()
				end)
			end)
		end

	run_gh({
		"api",
		"notifications?all=false&per_page=30",
	}, function(result)
		if result.status == nil or result.status ~= 0 then
			fail("读取 GitHub 通知失败: " .. error_detail(result))
			return
		end
		local okd, data = pcall(tern.json.decode, tostring(result.stdout or ""))
		if not okd or type(data) ~= "table" then
			fail("GitHub 通知响应不是有效 JSON")
			return
		end
			local notes = notification_list(data)
			local count, completedCount = notification_counts(notes)
			local function with_user(user: string)
				login = user
				tern.kv.set("login", user)
				augment_notes(notes, function(classified)
					note_threads(classified)
					fetch_search(user, classified)
				end)
			end
		if login ~= "" then
			with_user(login)
			return
		end
		run_gh({ "api", "user", "--jq", ".login" }, function(userResult)
			if userResult.status == nil or userResult.status ~= 0 then
				snap = {
					count = count,
					completedCount = completedCount,
					notifications = notes,
					items = {},
					totalCount = 0,
					login = "",
					updatedAt = os.time(),
					error = "读取 GitHub 账号失败: " .. error_detail(userResult),
				}
				tern.kv.set("snapshot", snap)
				tern.chrome.refresh()
				finish()
				return
			end
			local user = trim(userResult.stdout)
			if user == "" then
				snap = {
					count = count,
					completedCount = completedCount,
					notifications = notes,
					items = {},
					totalCount = 0,
					login = "",
					updatedAt = os.time(),
					error = "gh 未返回 GitHub 用户名",
				}
				tern.kv.set("snapshot", snap)
				tern.chrome.refresh()
				finish()
				return
			end
			with_user(user)
		end)
	end)
end

tern.chrome.widget("feed", {
	name = "GitHub 动态",
	description = "未读 PR / Issue 通知与最近 PR / Issue 动态（通过 gh CLI 登录态读取）",
	icon = "pull",
	styles = { "text" },
	render = function()
		return widget.build(snap)
	end,
})

tern.on("widget_action", function(ev)
	if ev.widget ~= "feed" then
		return nil
	end
	if tostring(ev.row or "") == "refresh" and tostring(ev.act or "") == "refresh" then
		poll()
		return true
	end
	local thread_id = string.match(tostring(ev.row or ""), "^notif:(.+)$")
	if thread_id and tostring(ev.act or "") == "read" then
		mark_read(thread_id)
		return true
	end
	return nil
end)

-- The window half asks the host half to poll, mark read, and claim queued
-- triggers. The host half is the only writer of the notification queue.
tern.on("message", function(ev, _cx)
	local data = ev.data
	if type(data) ~= "table" then
		return { ok = false, error = "unknown message" }
	end
	if data.op == "refresh" then
		poll()
		return { ok = true }
	end
	if data.op == "read" then
		mark_read(tostring(data.threadId or ""))
		return { ok = true }
	end
	if data.op == "claim" then
		local queue = table_value("pendingTriggers")
		if #queue == 0 then
			return { ok = true }
		end
		local item = table.remove(queue, 1)
		set_kv("pendingTriggers", queue)
		return { ok = true, item = item }
	end
	if data.op == "requeue" then
		local item = data.item
		if type(item) == "table" then
			local queue = table_value("pendingTriggers")
			local duplicate = false
			for _, q in ipairs(queue) do
				if tostring(q.threadId or "") == tostring(item.threadId or "") and tostring(q.updatedAt or "") == tostring(item.updatedAt or "") then
					duplicate = true
					break
				end
			end
			if not duplicate then
				table.insert(queue, 1, item)
				while #queue > TRIGGER_LIMIT do
					table.remove(queue)
				end
				set_kv("pendingTriggers", queue)
			end
		end
		return { ok = true }
	end
	if data.op == "clear_triggers" then
		set_kv("pendingTriggers", {})
		return { ok = true }
	end
	return { ok = false, error = "unknown op" }
end)

poll()
