--!nonstrict
-- Pure view builder for the GitHub activity widget: bar text + hover card rows.

local M = {}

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

local function num(v: any): number?
	local n = tonumber(v)
	if n == nil or n ~= n then
		return nil
	end
	return n
end

local function relativeTime(epoch: number?): string
	if epoch == nil then
		return ""
	end
	local now = os.time()
	local diff = now - epoch
	if diff < 0 then
		diff = 0
	end
	if diff < 60 then
		return "刚刚"
	end
	if diff < 3600 then
		return tostring(math.floor(diff / 60)) .. " 分钟前"
	end
	if diff < 86400 then
		return tostring(math.floor(diff / 3600)) .. " 小时前"
	end
	if diff < 86400 * 7 then
		return tostring(math.floor(diff / 86400)) .. " 天前"
	end
	return os.date("%m-%d", epoch)
end

local function reasonLabel(reason: any): string
	local r = tostring(reason or "")
	local labels = {
		author = "我创建的",
		mention = "提到我",
		team_mention = "提到团队",
		comment = "评论",
		review_requested = "请求 Review",
		assign = "指派给我",
		ci_activity = "CI",
		subscribed = "关注中",
		manual = "手动",
		state_change = "状态变化",
		security_alert = "安全提醒",
		invitation = "邀请",
	}
	return labels[r] or r
end

local function kindLabel(kind: any): string
	local k = tostring(kind or "")
	if k == "PullRequest" or k == "pr" then
		return "PR"
	end
	if k == "Issue" or k == "issue" then
		return "Issue"
	end
	return k
end

local function stateLabel(item: any): string
	local state = tostring(item.state or "")
	if item.merged then
		return "已合并"
	end
	if state == "open" then
		return "打开"
	end
	if state == "closed" then
		return "已关闭"
	end
	return state
end

local function isCompletedPR(n: any): boolean
	if type(n) ~= "table" or n.kind ~= "PullRequest" then
		return false
	end
	return n.merged == true or tostring(n.state or "") == "closed"
end

local function safeHref(url: any): string?
	local u = tostring(url or "")
	if string.sub(u, 1, 8) == "https://" or string.sub(u, 1, 7) == "http://" then
		return u
	end
	return nil
end

local function addCommentRow(rows: { any }, entry: any, url: any)
	local comment = type(entry) == "table" and entry.latestComment or nil
	if type(comment) ~= "table" then
		return
	end
	local body = tostring(comment.body or "")
	if body == "" then
		return
	end
	local author = tostring(comment.author or "")
	local label = "↳ 最新回复"
	if author ~= "" then
		label = "↳ " .. author
	end
	local row: any = {
		label = clip(label, 48),
		text = clip(body, 180),
		tone = "muted",
	}
	local href = safeHref(url)
	if href ~= nil then
		row.href = href
	end
	table.insert(rows, row)
end

local function addNotificationRows(rows: { any }, notes: { any }, max: number, tone: string?, completed: boolean?)
	local shown = 0
	for _, n in ipairs(notes) do
		if shown >= max then
			break
		end
		if type(n) == "table" then
			local ref = tostring(n.repo or "")
			if n.number ~= nil then
				ref = ref .. " #" .. tostring(n.number)
			end
			local parts = { kindLabel(n.kind) }
			if completed then
				table.insert(parts, stateLabel(n))
			end
			if tostring(n.reason or "") ~= "" then
				table.insert(parts, reasonLabel(n.reason))
			end
			local when = relativeTime(num(n.updatedAt))
			if when ~= "" then
				table.insert(parts, when)
			end
			local row: any = {
				label = clip(ref, 48),
				text = clip(tostring(n.title or "(无标题)") .. " · " .. table.concat(parts, " · "), 190),
				tone = tone or "accent",
			}
			local href = safeHref(n.url)
			if href ~= nil then
				row.href = href
			end
			local thread_id = tostring(n.threadId or "")
			if thread_id ~= "" then
				row.id = "notif:" .. thread_id
				row.actions = { { id = "read", label = "标已读" } }
			end
			table.insert(rows, row)
			addCommentRow(rows, n, n.url)
			shown = shown + 1
		end
	end
end

local function addItemRows(rows: { any }, items: { any }, max: number)
	local shown = 0
	for _, it in ipairs(items) do
		if shown >= max then
			break
		end
		if type(it) == "table" then
			local ref = tostring(it.repo or "")
			if it.number ~= nil then
				ref = ref .. " #" .. tostring(it.number)
			end
			local parts = { kindLabel(it.kind), stateLabel(it) }
			local comments = num(it.comments)
			if comments and comments > 0 then
				table.insert(parts, tostring(comments) .. " 条评论")
			end
			local when = relativeTime(num(it.updatedAt))
			if when ~= "" then
				table.insert(parts, when)
			end
			local tone = "muted"
			if tostring(it.state or "") == "open" then
				tone = "ok"
			elseif it.merged then
				tone = "ok"
			end
			local row: any = {
				label = clip(ref, 48),
				text = clip(tostring(it.title or "(无标题)") .. " · " .. table.concat(parts, " · "), 190),
				tone = tone,
			}
			local href = safeHref(it.url)
			if href ~= nil then
				row.href = href
			end
			table.insert(rows, row)
			addCommentRow(rows, it, it.url)
			shown = shown + 1
		end
	end
end

function M.build(snap: any): any
	if type(snap) ~= "table" then
		return {
			text = "GitHub —",
			title = "GitHub 动态",
			card = {
				{ label = "状态", text = "尚未读取 GitHub 数据", tone = "muted" },
			},
		}
	end

	local notes = if type(snap.notifications) == "table" then snap.notifications else {}
	local items = if type(snap.items) == "table" then snap.items else {}
	local err = snap.error

	local open_pr: { any } = {}
	local issue_notes: { any } = {}
	local done_pr: { any } = {}
	for _, n in ipairs(notes) do
		if type(n) == "table" then
			if n.kind == "PullRequest" then
				if isCompletedPR(n) then
					table.insert(done_pr, n)
				else
					table.insert(open_pr, n)
				end
			else
				table.insert(issue_notes, n)
			end
		end
	end
	local pr_items: { any } = {}
	local issue_items: { any } = {}
	for _, it in ipairs(items) do
		if type(it) == "table" then
			if tostring(it.kind or "") == "pr" then
				table.insert(pr_items, it)
			else
				table.insert(issue_items, it)
			end
		end
	end

	local active = #open_pr + #issue_notes
	local completed = #done_pr
	local text = "GitHub " .. tostring(active)
	local tone: string? = nil
	if active > 0 then
		tone = "accent"
	elseif err ~= nil then
		tone = "error"
	else
		tone = "muted"
	end

	local rows: { any } = {}
	if err ~= nil then
		table.insert(rows, { label = "错误", text = clip(err, 180), tone = "error" })
	end

	if active == 0 and completed == 0 then
		table.insert(rows, { heading = true, text = "未读 PR / Issue（0）" })
		table.insert(rows, { label = "通知", text = "没有未读 PR / Issue 通知", tone = "muted" })
	else
		if #open_pr > 0 then
			table.insert(rows, { heading = true, text = "未读 PR（GitHub 通知 " .. tostring(#open_pr) .. "）" })
			addNotificationRows(rows, open_pr, 3, "accent", false)
		end
		if #issue_notes > 0 then
			table.insert(rows, { heading = true, text = "未读 Issue（GitHub 通知 " .. tostring(#issue_notes) .. "）" })
			addNotificationRows(rows, issue_notes, 3, "accent", false)
		end
		if completed > 0 then
			table.insert(rows, {
				heading = true,
				text = "已合并 / 已关闭 PR（" .. tostring(completed) .. "）· 不计未读",
			})
			addNotificationRows(rows, done_pr, 2, "muted", true)
		end
	end

	if #pr_items > 0 then
		table.insert(rows, { heading = true, text = "最近 PR 动态" })
		addItemRows(rows, pr_items, 2)
	end
	if #issue_items > 0 then
		table.insert(rows, { heading = true, text = "最近 Issue 动态" })
		addItemRows(rows, issue_items, 2)
	end
	if #pr_items == 0 and #issue_items == 0 then
		table.insert(rows, { heading = true, text = "最近动态" })
		table.insert(rows, { label = "动态", text = "暂无最近 PR / Issue 动态", tone = "muted" })
	end

	local updatedAt = num(snap.updatedAt)
	local updatedText = "—"
	if updatedAt ~= nil then
		updatedText = os.date("%H:%M:%S", updatedAt)
	end
	table.insert(rows, {
		label = "已读",
		text = "以 GitHub 通知为准；打开链接不自动已读，点行内「标已读」同步",
		tone = "muted",
	})
	table.insert(rows, {
		id = "refresh",
		label = "刷新",
		text = updatedText .. " · 每 60 秒自动刷新",
		actions = { { id = "refresh", label = "刷新" } },
	})
	table.insert(rows, {
		label = "打开通知",
		text = "github.com/notifications",
		href = "https://github.com/notifications",
	})

	local titleParts = { "GitHub 动态" }
	table.insert(titleParts, "通知未读 " .. tostring(active))
	if completed > 0 then
		table.insert(titleParts, "已完结 PR " .. tostring(completed))
	end
	local login = tostring(snap.login or "")
	if login ~= "" then
		table.insert(titleParts, login)
	end
	return {
		text = text,
		icon = "pull",
		tone = tone,
		title = table.concat(titleParts, " · "),
		card = rows,
	}
end

return M
