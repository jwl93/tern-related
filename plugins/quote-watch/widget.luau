--!nonstrict
-- Pure view builder: turns the host's quote snapshot into a Tern widget view
-- (text + sparkline series for the bar, rows + minute chart for the hover card).

local M = {}

-- The hover card's chart area is 272 pt wide and each bar takes 4 pt
-- (2 pt bar + 2 pt gap), so keep at most 64 bars to stay inside the card.
local MAX_BARS = 64
local MAX_GRAPH = 60

-- 按字节上限截断并回退到 UTF-8 字符边界（Tern 1.0.8 起卡片文本要求合法 UTF-8）。
local function clip(s: string, max: number): string
	if #s <= max then
		return s
	end
	local cut = max - 3
	while cut > 0 do
		local b = string.byte(s, cut + 1)
		if b == nil or b < 0x80 or b >= 0xC0 then
			break
		end
		cut -= 1
	end
	if cut <= 0 then
		return "…"
	end
	return string.sub(s, 1, cut) .. "…"
end

local function signed(v: number, digits: number): string
	local s = string.format("%." .. tostring(digits) .. "f", math.abs(v))
	if v > 0 then
		return "+" .. s
	end
	if v < 0 then
		return "-" .. s
	end
	return s
end

local function priceText(v: number?, decimals: number?): string
	if v == nil then
		return "—"
	end
	return string.format("%." .. tostring(decimals or 2) .. "f", v)
end

local function pctText(v: number?): string
	if v == nil then
		return "—"
	end
	return signed(v, 2) .. "%"
end

local function arrow(v: number?): string
	if v == nil then
		return ""
	end
	if v > 0.000001 then
		return "▲"
	end
	if v < -0.000001 then
		return "▼"
	end
	return ""
end

local function compact(v: number?): string
	if v == nil then
		return "—"
	end
	local a = math.abs(v)
	if a >= 100000000 then
		return string.format("%.2f亿", v / 100000000)
	end
	if a >= 10000 then
		return string.format("%.2f万", v / 10000)
	end
	return string.format("%.0f", v)
end

-- Chinese market convention: red = up, green = down. Tern's color tones for
-- those are "bad" (red) and "ok" (green).
local function dirTone(change: number?): string?
	if change == nil then
		return nil
	end
	if change > 0.000001 then
		return "bad"
	end
	if change < -0.000001 then
		return "ok"
	end
	return "muted"
end

-- Evenly spaced sample of at most `limit` points, always keeping the newest.
local function pick(points: any, limit: number): { any }
	local n = #points
	local out = {}
	if n <= limit then
		for i = 1, n do
			out[i] = points[i]
		end
		return out
	end
	for i = 1, limit do
		local idx = math.floor((i - 1) * (n - 1) / (limit - 1) + 0.5) + 1
		if idx > n then
			idx = n
		end
		out[i] = points[idx]
	end
	return out
end

-- 0..1 samples for the bar's sparkline (graph style).
local function graphSeries(trend: any): { number }?
	if type(trend) ~= "table" or type(trend.points) ~= "table" or #trend.points < 2 then
		return nil
	end
	local lo, hi = math.huge, -math.huge
	for _, p in ipairs(trend.points) do
		local v = p.price
		if v < lo then lo = v end
		if v > hi then hi = v end
	end
	local pc = tonumber(trend.prevClose)
	if pc then
		if pc < lo then lo = pc end
		if pc > hi then hi = pc end
	end
	local span = hi - lo
	if span <= 0 then
		span = 1
	end
	local pts = pick(trend.points, MAX_GRAPH)
	local out = {}
	for i, p in ipairs(pts) do
		local x = (p.price - lo) / span
		if x < 0.02 then
			x = 0.02
		elseif x > 0.98 then
			x = 0.98
		end
		out[i] = x
	end
	return out
end

-- Price trend as a text sparkline: one block glyph per sampled minute close,
-- 8 height levels (the connecting top edge reads as the price line). Hover
-- card chart rows only draw bars, so the price trend lives in the row's text.
local SPARK_GLYPHS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

local function priceLine(trend: any, width: number): string?
	if type(trend) ~= "table" or type(trend.points) ~= "table" or #trend.points < 2 then
		return nil
	end
	local lo, hi = math.huge, -math.huge
	for _, p in ipairs(trend.points) do
		if p.price < lo then lo = p.price end
		if p.price > hi then hi = p.price end
	end
	local span = hi - lo
	local samples = pick(trend.points, width)
	local out = {}
	for i, p in ipairs(samples) do
		local level = 4
		if span > 0 then
			level = math.floor((p.price - lo) / span * 7 + 0.5) + 1
			if level < 1 then level = 1 elseif level > 8 then level = 8 end
		end
		out[i] = SPARK_GLYPHS[level]
	end
	return table.concat(out)
end

-- Per-minute turnover from the feed's cumulative amount, or cumulative
-- volume × price when the feed has no amount column (US stocks).
local function turnoverPoints(trend: any): { any }
	local out = {}
	if type(trend) ~= "table" or type(trend.points) ~= "table" then
		return out
	end
	local prev_amount, prev_volume = 0, 0
	local prev_price = tonumber(trend.prevClose)
	for _, p in ipairs(trend.points) do
		local amount = tonumber(p.amount) or 0
		local volume = tonumber(p.volume) or 0
		local turnover
		if amount > 0 then
			turnover = math.max(amount - prev_amount, 0)
			prev_amount = amount
			prev_volume = volume
		else
			local delta_volume = math.max(volume - prev_volume, 0)
			prev_volume = volume
			turnover = delta_volume * p.price
		end
		local tone = nil
		if prev_price then
			if p.price > prev_price + 0.000001 then
				tone = "bad"
			elseif p.price < prev_price - 0.000001 then
				tone = "ok"
			end
		end
		prev_price = p.price
		out[#out + 1] = { time = p.time, price = p.price, turnover = turnover, tone = tone }
	end
	return out
end

-- Hover-card row: one bar per minute of 成交额, colored by that minute's price
-- move, with the peak and the day's total in the row text.
local function turnoverRow(trend: any, quote: any, decimals: number): any?
	local minutes = turnoverPoints(trend)
	if #minutes < 2 then
		return nil
	end
	local peak = 0
	for _, m in ipairs(minutes) do
		if m.turnover > peak then
			peak = m.turnover
		end
	end
	if peak <= 0 then
		return nil
	end
	local sampled = pick(minutes, MAX_BARS)
	local series = {}
	for i, m in ipairs(sampled) do
		series[i] = {
			value = m.turnover,
			title = clip(
				tostring(m.time)
					.. " · 成交额 "
					.. compact(m.turnover)
					.. " · "
					.. priceText(m.price, decimals),
				120
			),
			tone = m.tone,
		}
	end
	local total = if quote and tonumber(quote.amount) and quote.amount > 0 then quote.amount else 0
	if total <= 0 then
		for _, m in ipairs(minutes) do
			total = total + m.turnover
		end
	end
	return {
		label = "成交额",
		text = "峰值 " .. compact(peak) .. " · 全天 " .. compact(total),
		chart = {
			kind = "bars",
			series = series,
			min = 0,
			max = peak * 1.08,
		},
	}
end

function M.view(state: any): any
	if type(state) ~= "table" then
		return nil
	end
	local order = state.order or {}
	local configPath = clip(tostring(state.watchlistPath or ""), 180)
	if #order == 0 then
		return {
			text = "行情 · 未配置自选",
			tone = "muted",
			card = {
				{ heading = true, text = "自选行情" },
				{
					id = "add",
					label = "自选",
					text = "还没有自选股",
					actions = { { id = "add", label = "选股…" } },
				},
				{ label = "说明", text = "点「选股…」搜索名称或代码加入自选。" },
				{ label = "自选文件", text = configPath },
			},
		}
	end

	local primary = state.primary
	if primary == nil or primary == "" then
		primary = order[1]
	end
	local quotes = state.quotes or {}
	local trends = state.trends or {}
	local errors = state.errors or {}
	local quote = quotes[primary]
	local trend = trends[primary]
	local name = if quote and quote.name and quote.name ~= "" then quote.name else primary

	local card: { any } = {}
	local text: string
	local tone: string?
	local series: { number }?

	if quote == nil then
		text = name .. " --"
		tone = "muted"
		local err = errors[primary]
		table.insert(card, {
			label = "状态",
			text = clip(if err then tostring(err) else "加载中…", 160),
			tone = if err then "error" else "muted",
		})
	else
		local d = quote.decimals or 2
		text = string.format(
			"%s %s %s %s",
			name,
			priceText(quote.price, d),
			arrow(quote.change),
			pctText(quote.changePct)
		)
		tone = dirTone(quote.change)
		series = graphSeries(trend)

		table.insert(card, {
			label = "最新",
			text = priceText(quote.price, d)
				.. "  "
				.. arrow(quote.change)
				.. " "
				.. pctText(quote.changePct)
				.. "  ("
				.. signed(quote.change or 0, d)
				.. ")",
			tone = dirTone(quote.change),
		})
		table.insert(card, {
			label = "今开 / 昨收",
			text = priceText(quote.open, d) .. " / " .. priceText(quote.prevClose, d),
		})
		table.insert(card, {
			label = "最高 / 最低",
			text = priceText(quote.high, d) .. " / " .. priceText(quote.low, d),
		})
		table.insert(card, {
			label = "成交量 / 成交额",
			text = compact(quote.volume) .. " / " .. compact(quote.amount),
		})
		local err = errors[primary]
		if err then
			table.insert(card, { label = "刷新失败", text = clip(tostring(err), 160), tone = "error" })
		end
		table.insert(card, {
			label = "更新时间",
			text = tostring(quote.updatedText or "—") .. " · " .. tostring(state.statusText or ""),
		})

		table.insert(card, { heading = true, text = "分时走势" })
		local pts = trend and trend.points
		if type(pts) == "table" and #pts >= 2 then
			local prevClose = tonumber(trend.prevClose)
			local rangeText = tostring(pts[1].time) .. " – " .. tostring(pts[#pts].time)
			if prevClose then
				rangeText = rangeText .. " · 昨收 " .. priceText(prevClose, d)
			end
			table.insert(card, { label = "区间", text = rangeText })
			table.insert(card, {
				id = "price",
				label = "价格",
				text = priceLine(trend, 36) or "—",
				tone = dirTone(quote.change),
			})
			local turnover = turnoverRow(trend, quote, d)
			if turnover then
				table.insert(card, turnover)
			else
				table.insert(card, { label = "成交额", text = "暂无分时成交数据", tone = "muted" })
			end
		else
			table.insert(card, { label = "分时", text = "暂无分时数据", tone = "muted" })
		end
	end

	table.insert(card, { heading = true, text = "自选" })
	for _, id in ipairs(order) do
		local q = quotes[id]
		local rowName = if q and q.name and q.name ~= "" then q.name else tostring(id)
		local rowText: string
		local rowTone: string?
		if q then
			local d = q.decimals or 2
			rowText = priceText(q.price, d) .. " " .. arrow(q.change) .. " " .. pctText(q.changePct)
			rowTone = dirTone(q.change)
		else
			local e = errors[id]
			rowText = if e then "失败" else "加载中…"
			rowTone = if e then "error" else "muted"
		end
		table.insert(card, {
			id = tostring(id),
			label = clip(rowName, 40),
			text = rowText,
			tone = rowTone,
			actions = {
				{ id = "primary", label = "置顶", selected = id == primary },
				{ id = "remove", label = "移除" },
			},
		})
	end
	table.insert(card, {
		id = "add",
		label = "添加",
		text = "搜索名称或代码",
		actions = {
			{ id = "add", label = "选股…" },
		},
	})

	table.insert(card, { heading = true, text = "数据" })
	table.insert(card, {
		id = "refresh",
		label = "来源",
		text = "腾讯行情 · " .. tostring(state.statusText or ""),
		actions = { { id = "refresh", label = "刷新" } },
	})
	table.insert(card, { label = "自选文件", text = configPath })

	return { text = text, tone = tone, series = series, card = card }
end

return M
