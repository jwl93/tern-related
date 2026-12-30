--!nonstrict
-- Window half: the command that opens the skill library block and a small
-- widget-bar entry that jumps to it.

local KIND = "skill-market.market"
local BLOCK_TITLE = "技能市场"
local REPO_URL = "https://github.com/jwl93/skills"

local function open_marketplace(cx)
	for _, pane in cx.session:panes() do
		if type(pane.title) == "string" and string.sub(pane.title, 1, #BLOCK_TITLE) == BLOCK_TITLE then
			cx.layout:focus(pane.pane)
			return
		end
	end
	local pane = cx:new_block(KIND, nil, "tab")
	if pane == nil then
		cx:toast("error", "技能市场不可用", "请确认 skill-market 插件已在此主机加载")
	end
end

tern.command({
	id = "open",
	title = "打开技能市场",
	description = "浏览 jwl93 技能库，搜索、安装并管理 agent 技能",
	group = "技能市场",
	icon = "sparkle",
	run = open_marketplace,
})

local function summary()
	local ok, s = pcall(tern.kv.get, "summary")
	if ok and type(s) == "table" then
		return s
	end
	return {}
end

local function summary_key(s)
	return table.concat({
		tostring(s.catalogCount or 0),
		tostring(s.installedCount or 0),
		tostring(s.officialCount or 0),
		tostring(s.featuredCount or 0),
		tostring(s.updatedAt or 0),
	}, "|")
end

local last_key = ""

local function widget_view()
	local s = summary()
	local catalog_count = tonumber(s.catalogCount) or 0
	local installed_count = tonumber(s.installedCount) or 0
	local official_count = tonumber(s.officialCount) or 0
	local featured_count = tonumber(s.featuredCount) or 0
	local repo = tostring(s.repo or "jwl93/skills")
	local rows: { any } = {}
	if catalog_count > 0 then
		local parts = { catalog_count .. " 个技能", "已安装 " .. installed_count }
		if official_count > 0 then
			table.insert(parts, "官方 " .. official_count)
		end
		if featured_count > 0 then
			table.insert(parts, "精选 " .. featured_count)
		end
		table.insert(rows, {
			id = "counts",
			label = "技能库",
			text = table.concat(parts, " · "),
		})
	else
		table.insert(rows, {
			id = "counts",
			label = "技能库",
			text = "首次打开后获取 " .. repo .. " 的技能目录",
		})
	end
	table.insert(rows, {
		id = "source",
		label = "来源",
		text = repo,
		href = REPO_URL,
	})
	table.insert(rows, {
		id = "open",
		text = "搜索、安装、更新与卸载 agent 技能",
		actions = { { id = "open", label = "打开技能" } },
	})
	local widget_text = if catalog_count > 0 then "技能 " .. catalog_count else "技能"
	return {
		text = widget_text,
		icon = "sparkle",
		title = "技能市场",
		command = "plugin.skill-market.open",
		card = rows,
	}
end

tern.chrome.widget("skill-market", {
	name = "技能市场",
	description = "打开 jwl93 技能库技能市场",
	icon = "sparkle",
	styles = { "text" },
	render = function(_pane)
		return widget_view()
	end,
})

tern.on("widget_action", function(ev, cx)
	if ev.widget == "skill-market" and (ev.act == "open" or ev.row == "open") then
		open_marketplace(cx)
		return true
	end
	return nil
end)

local function refresh_if_changed()
	local key = summary_key(summary())
	if key ~= last_key then
		last_key = key
		tern.chrome.refresh()
	end
end

last_key = summary_key(summary())

local function tick()
	refresh_if_changed()
	tern.timer(5000, tick)
end

tern.timer(5000, tick)
tern.on("window_start", function()
	refresh_if_changed()
end)
tern.on("focus", function()
	refresh_if_changed()
end)
