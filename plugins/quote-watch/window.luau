--!nonstrict
-- Paints the hover card's price row as a real line chart. The host half writes
-- a normalized intraday line to the shared kv (`priceLine`); this half turns
-- it into an SVG data URI and installs it as a CSS mask on the card's price
-- row, so the line takes Tern's up/down theme colors via background-color.
--
-- Also owns the stock picker: prompt for a name/code, search Tencent smartbox,
-- pick a match, then ask the host half (via plugin message) to update the
-- watchlist so it stays the only writer and polls immediately.

local watchlist = require("./watchlist")

local CHECK_MS = 1000
local SETTINGS_CHECK_MS = 5000
local WIDGET_ID = "quote-watch/market"

local last_key = ""
local line_shown = false
local widget_visible_cache = true
local widget_checked_at = -1e9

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

-- Replacing a style sheet restyles the whole window, so only install the
-- price-line mask while the quote widget is in the user's widget bar.
local function widget_visible(): boolean
	local now = tern.now()
	if now - widget_checked_at < SETTINGS_CHECK_MS then
		return widget_visible_cache
	end
	widget_checked_at = now
	local ok, text = pcall(tern.fs.read, config_dir() .. "/settings.json", 256 * 1024)
	if ok and type(text) == "string" then
		widget_visible_cache = string.find(text, WIDGET_ID, 1, true) ~= nil
	else
		widget_visible_cache = true
	end
	return widget_visible_cache
end

local function percent_encode(s: string): string
	local out = {}
	for i = 1, #s do
		local c = string.sub(s, i, i)
		if string.match(c, "[%w%-%._~:/=,()]") then
			out[#out + 1] = c
		else
			out[#out + 1] = string.format("%%%02X", string.byte(c))
		end
	end
	return table.concat(out)
end

local function svg_uri(snap: any): string
	local parts = {
		"<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 1000 100' preserveAspectRatio='none'>",
	}
	local area = snap.area
	if type(area) == "string" and area ~= "" then
		table.insert(
			parts,
			"<path d='" .. area .. "' fill='black' fill-opacity='0.16'/>"
		)
	end
	local prev = tonumber(snap.prev)
	if prev and prev >= 0 then
		table.insert(
			parts,
			"<line x1='0' y1='" .. tostring(prev) .. "' x2='1000' y2='" .. tostring(prev) .. "' stroke='black' stroke-width='2' stroke-dasharray='10 12' stroke-opacity='0.5'/>"
		)
	end
	table.insert(
		parts,
		"<path d='" .. tostring(snap.path) .. "' fill='none' stroke='black' stroke-width='4' stroke-linejoin='round' stroke-linecap='round'/>"
	)
	table.insert(parts, "</svg>")
	return "data:image/svg+xml;utf8," .. percent_encode(table.concat(parts))
end

local function price_row_css(snap: any): string
	local tone = tostring(snap.tone or "muted")
	local color = if tone == "bad" then "var(--bad)" elseif tone == "ok" then "var(--ok)" else "var(--t3)"
	local uri = svg_uri(snap)
	local selector = "#widgetbar .wgc[data-widget='quote-watch/market'] .wgc-plugin-row[data-id='price'] .wgc-v"
	return table.concat({
		selector .. " {\n",
		"\tcolor: transparent;\n",
		"\tbackground-color: " .. color .. ";\n",
		"\t-webkit-mask-image: url(\"" .. uri .. "\");\n",
		"\tmask-image: url(\"" .. uri .. "\");\n",
		"}\n",
	}, "")
end

local function tick()
	local ok, snap = pcall(tern.kv.get, "priceLine")
	if ok and type(snap) == "table" and type(snap.path) == "string" then
		if widget_visible() then
			local key = tostring(snap.key or "")
			if key ~= last_key then
				last_key = key
				line_shown = true
				local okCss, err = pcall(tern.css, "price-line", price_row_css(snap))
				if not okCss then
					tern.log.warn("quote-watch: price line css failed", err)
				end
			end
		elseif line_shown then
			last_key = ""
			line_shown = false
			pcall(tern.css, "price-line", "")
		end
	elseif last_key ~= "" or line_shown then
		last_key = ""
		line_shown = false
		pcall(tern.css, "price-line", "")
	end
	tern.timer(CHECK_MS, tick)
end

tern.timer(0, tick)

-- MARK: - Stock picker

local function trim(s: string): string
	return (string.gsub(s, "^%s+", ""):gsub("%s+$", ""))
end

local function toast(cx: any, level: string, text: string, sub: string?)
	pcall(function()
		cx:toast(level, text, sub)
	end)
end

local function add_symbol_flow(cx: any)
	cx:prompt({
		placeholder = "股票名称或代码，如 600519、00700、NVDA",
		icon = "chart",
		action = "搜索",
	}):next(function(query, _err, cx2)
		if not cx2 or type(query) ~= "string" then
			return
		end
		local q = trim(query)
		if q == "" then
			return
		end
		watchlist.search(q, function(results, err, cx3)
			local ctx = cx3 or cx2
			if err then
				toast(ctx, "error", "搜索失败", tostring(err))
				return
			end
			if #results == 0 then
				toast(ctx, "warn", "没有找到匹配的股票", q)
				return
			end
			local current = watchlist.read() or {}
			local in_list = {}
			for _, id in ipairs(current) do
				in_list[id] = true
			end
			local items = {}
			for _, r in ipairs(results) do
				local detail = tostring(r.marketTag) .. " " .. tostring(r.code)
				if in_list[r.quoteID] then
					detail = detail .. " · 已在自选"
				end
				items[#items + 1] = {
					label = tostring(r.name),
					detail = detail,
					icon = "chart",
					quoteID = r.quoteID,
				}
			end
			ctx:pick({
				placeholder = "选择股票加入自选",
				icon = "chart",
				action = "加入自选",
				items = items,
			}):next(function(item, _err2, cx4)
				if not item or not cx4 then
					return
				end
				cx4.hosts:send(nil, { op = "add", symbol = item.quoteID }):next(function(answer, err2, cx5)
					if not cx5 then
						return
					end
					if err2 then
						toast(cx5, "error", "添加自选失败", tostring(err2))
						return
					end
					if type(answer) == "table" and answer.ok then
						if answer.added then
							toast(cx5, "success", "已加入自选", tostring(item.label))
						else
							toast(cx5, "info", "已在自选，已切到该标的", tostring(item.label))
						end
					else
						toast(cx5, "warn", "未添加", (type(answer) == "table" and answer.error) or "未知错误")
					end
				end)
			end)
		end)
	end)
end

local function remove_symbol_flow(cx: any)
	cx.hosts:send(nil, { op = "list" }):next(function(answer, err, cx2)
		if not cx2 then
			return
		end
		if err then
			toast(cx2, "error", "自选行情不可用", tostring(err))
			return
		end
		local source = if type(answer) == "table" and type(answer.items) == "table" then answer.items else {}
		if #source == 0 then
			toast(cx2, "info", "自选为空")
			return
		end
		local items = {}
		for _, it in ipairs(source) do
			items[#items + 1] = {
				label = tostring(it.label or it.quoteID),
				detail = it.detail,
				icon = "chart",
				quoteID = it.quoteID,
			}
		end
		cx2:pick({
			placeholder = "选择要移除的自选",
			icon = "chart",
			action = "移除",
			items = items,
		}):next(function(item, _err, cx3)
			if not item or not cx3 then
				return
			end
			cx3.hosts:send(nil, { op = "remove", quoteID = item.quoteID }):next(function(res, err2, cx4)
				if not cx4 then
					return
				end
				if err2 then
					toast(cx4, "error", "移除失败", tostring(err2))
				elseif type(res) == "table" and res.ok then
					toast(cx4, "success", "已移除自选", tostring(item.label))
				else
					toast(cx4, "warn", "未移除", (type(res) == "table" and res.error) or "未知错误")
				end
			end)
		end)
	end)
end

tern.route.link(function(link, cx)
	local url = type(link) == "table" and link.url or nil
	if url == "tern-quote-watch://add" then
		add_symbol_flow(cx)
		return { handled = true }
	end
	if url == "tern-quote-watch://remove" then
		remove_symbol_flow(cx)
		return { handled = true }
	end
	return nil
end)

tern.command({
	id = "add",
	title = "添加自选股…",
	description = "搜索 A股 / 港股 / 美股并加入行情小组件",
	group = "自选行情",
	icon = "chart",
	run = function(cx)
		add_symbol_flow(cx)
	end,
})

tern.command({
	id = "remove",
	title = "移除自选股…",
	description = "从行情小组件自选中移除一只股票",
	group = "自选行情",
	icon = "chart",
	run = function(cx)
		remove_symbol_flow(cx)
	end,
})

tern.command({
	id = "refresh",
	title = "刷新自选行情",
	description = "立即重新拉取自选股报价与分时",
	group = "自选行情",
	icon = "chart",
	run = function(cx)
		cx.hosts:send(nil, { op = "refresh" })
	end,
})
