--!nonstrict
-- Pure view builder for the GitHub activity widget: bar text + hover card rows.

local M = {}

local function clip(s: any, max: number): string
	local text = tostring(s or "")
	if #text <= max then
		return text
	end
	return string.sub(text, 1, max - 1) .. "…"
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
	if state == "open" then
		return "打开"
	end
	if item.merged then
		return "已合并"
	end
	if state == "closed" then
		return "已关闭"
	end
	return state
end

local function safeHref(url: any): string?
	local u = tostring(url or "")
	if string.sub(u, 1, 8) == "https://" or string.sub(u, 1, 7) == "http://" then
		return u
	end
	return nil
end

local function addNotificationRows(rows: { any }, notes: any, max: number)
	local shown = 0
	if type(notes) == "table" then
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
					tone = "accent",
				}
				local href = safeHref(n.url)
				if href ~= nil then
					row.href = href
				end
				table.insert(rows, row)
				shown = shown + 1
			end
		end
	end
	if shown == 0 then
		table.insert(rows, { label = "通知", text = "没有未读 PR / Issue 通知", tone = "muted" })
	end
end

local function addItemRows(rows: { any }, items: any, max: number)
	local shown = 0
	if type(items) == "table" then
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
				shown = shown + 1
			end
		end
	end
	if shown == 0 then
		table.insert(rows, { label = "动态", text = "暂无最近 PR / Issue 动态", tone = "muted" })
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

	local count = num(snap.count) or 0
	local notes = if type(snap.notifications) == "table" then snap.notifications else {}
	local items = if type(snap.items) == "table" then snap.items else {}
	local total = num(snap.totalCount) or #items
	local err = snap.error

	local text = "GitHub " .. tostring(count)
	local tone: string? = nil
	if count > 0 then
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
	table.insert(rows, {
		heading = true,
		text = "未读 PR / Issue（" .. tostring(count) .. "）",
	})
	addNotificationRows(rows, notes, 5)
	table.insert(rows, {
		heading = true,
		text = "最近动态（共 " .. tostring(total) .. " 项）",
	})
	addItemRows(rows, items, 5)

	local login = tostring(snap.login or "")
	if login ~= "" then
		table.insert(rows, {
			label = "账号",
			text = login .. " · gh CLI",
			tone = "muted",
		})
	end
	local updatedAt = num(snap.updatedAt)
	local updatedText = "—"
	if updatedAt ~= nil then
		updatedText = os.date("%H:%M:%S", updatedAt)
	end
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
	table.insert(titleParts, "未读 PR/Issue " .. tostring(count))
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
