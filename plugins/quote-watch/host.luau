--!nonstrict
-- 自选行情：腾讯公开行情接口（web.ifzq.gtimg.cn）。每个标的每次轮询一次请求，
-- 同时拿到实时报价和当日分时。自选列表存在插件数据目录的 watchlist.json，
-- 每个轮询周期重新读取，改文件即自动生效。

local widget = require("./widget")
local watchlist = require("./watchlist")

local REFRESH_OPEN_MS = 5000
local REFRESH_CLOSED_MS = 30000
local FETCH_TIMEOUT_MS = 8000

-- web.ifzq.gtimg.cn started answering 501 (Tencent WAF) for minute queries;
-- ifzq.gtimg.cn and the proxy.finance.qq.com mirror serve the same payload.
-- Try them in order so a blocked host falls back without losing the quote.
local QUOTE_BASES = {
	"https://ifzq.gtimg.cn",
	"https://proxy.finance.qq.com/ifzqgtimg",
}

local state = {
	order = {},
	quotes = {},
	trends = {},
	errors = {},
	primary = "",
	statusText = "",
	watchlistPath = "",
}

local fetching = false
local refresh_pending = false
local timer_handle = nil
local poll

-- MARK: - Helpers

local function market_of(id: string): string
	return watchlist.market(id)
end

local function apply_order(list: { string })
	state.order = list
	local keep = {}
	for _, id in ipairs(list) do
		keep[id] = true
	end
	for id in pairs(state.quotes) do
		if not keep[id] then state.quotes[id] = nil end
	end
	for id in pairs(state.trends) do
		if not keep[id] then state.trends[id] = nil end
	end
	for id in pairs(state.errors) do
		if not keep[id] then state.errors[id] = nil end
	end

	local ok, saved = pcall(tern.kv.get, "primary")
	if ok and type(saved) == "string" and keep[saved] then
		state.primary = saved
	else
		state.primary = list[1] or ""
	end
end

local function sync_order()
	local list = watchlist.read()
	if list ~= nil then
		apply_order(list)
	end
end

-- Approximate trading phase from UTC (HK/CN = UTC+8, US = UTC-5/-4).
-- Returns "auction" for the pre-open call auctions (HK 09:00–09:30,
-- A-share 09:15–09:30), "open" for continuous trading and "closed" otherwise.
local function market_phase(id: string, now: number): string
	local t = os.date("!*t", now)
	if t.wday == 0 or t.wday == 7 then
		return "closed"
	end
	local mins = t.hour * 60 + t.min
	local market = market_of(id)
	if market == "hk" then
		if mins >= 60 and mins < 90 then
			return "auction"
		end
		if (mins >= 90 and mins < 240) or (mins >= 300 and mins < 480) then
			return "open"
		end
	elseif market == "sh" or market == "sz" then
		if mins >= 75 and mins < 90 then
			return "auction"
		end
		if (mins >= 90 and mins < 210) or (mins >= 300 and mins < 420) then
			return "open"
		end
	elseif market == "us" then
		if mins >= 810 and mins < 1260 then
			return "open"
		end
	end
	return "closed"
end

local function compute_status(): number
	local now = os.time()
	local phase = "closed"
	for _, id in ipairs(state.order) do
		local p = market_phase(id, now)
		if p == "open" then
			phase = "open"
			break
		elseif p == "auction" then
			phase = "auction"
		end
	end
	if phase == "open" then
		state.statusText = "交易中 · 每 5 秒刷新"
		return REFRESH_OPEN_MS
	elseif phase == "auction" then
		state.statusText = "集合竞价 · 每 5 秒刷新"
		return REFRESH_OPEN_MS
	end
	state.statusText = "休市 · 每 30 秒刷新"
	return REFRESH_CLOSED_MS
end

-- MARK: - Parsing

local function decimals_for(price_text: any, market: string): number
	local frac = string.match(tostring(price_text or ""), "%.(%d+)$")
	if frac then
		local d = #frac
		if d < 2 then d = 2 end
		if d > 4 then d = 4 end
		return d
	end
	return if market == "hk" then 3 else 2
end

-- "2026/12/24 11:59:59" / "2026-12-23 16:00:01" / "20261224161454" -> "12-24 11:59:59"
local function display_time(raw: any): string
	local s = string.gsub(tostring(raw or ""), "/", "-")
	if not string.find(s, "-", 1, true) and #s >= 14 then
		s = string.sub(s, 1, 4)
			.. "-"
			.. string.sub(s, 5, 6)
			.. "-"
			.. string.sub(s, 7, 8)
			.. " "
			.. string.sub(s, 9, 10)
			.. ":"
			.. string.sub(s, 11, 12)
			.. ":"
			.. string.sub(s, 13, 14)
	end
	if #s >= 16 and string.sub(s, 5, 5) == "-" then
		return string.sub(s, 6)
	end
	return s
end

local function parse_payload(id: string, root: any): any
	local data = root and root.data
	if type(data) ~= "table" then
		return nil
	end
	local node = data[id]
	if type(node) ~= "table" then
		return nil
	end
	local qt = node.qt and node.qt[id]
	if type(qt) ~= "table" or #qt < 35 then
		return nil
	end
	local market = market_of(id)

	local raw_price = tonumber(qt[4]) or 0
	local prev_close = tonumber(qt[5]) or raw_price
	local price = if raw_price > 0 then raw_price else prev_close
	-- Before the auction matches, Tencent reports 0 for open/high/low; show
	-- them as "—" instead of a misleading 0.000.
	local open_raw = tonumber(qt[6])
	local high_raw = tonumber(qt[34])
	local low_raw = tonumber(qt[35])
	local open = if open_raw and open_raw > 0 then open_raw else nil
	local high = if high_raw and high_raw > 0 then high_raw else nil
	local low = if low_raw and low_raw > 0 then low_raw else nil
	local change = tonumber(qt[32]) or (price - prev_close)
	local pct = tonumber(qt[33])
		or (if prev_close > 0 then (price - prev_close) / prev_close * 100 else 0)
	local volume = tonumber(qt[37]) or tonumber(qt[7]) or 0
	local amount = tonumber(qt[38]) or 0
	if market == "sh" or market == "sz" then
		volume = volume * 100      -- 手 -> 股
		amount = amount * 10000    -- 万元 -> 元
	end

	local quote = {
		quoteID = id,
		name = tostring(qt[2] or ""),
		code = tostring(qt[3] or ""),
		price = price,
		prevClose = prev_close,
		open = open,
		high = high,
		low = low,
		change = change,
		changePct = pct,
		volume = volume,
		amount = amount,
		decimals = decimals_for(qt[4], market),
		updatedText = display_time(qt[31]),
	}

	-- Minute rows: "0930 469.000 79100 37097900.000" (time, price, cum volume, cum amount).
	local raw_rows = node.data and node.data.data
	local pts = {}
	if type(raw_rows) == "table" then
		for _, row in ipairs(raw_rows) do
			local parts = {}
			for token in string.gmatch(tostring(row), "%S+") do
				parts[#parts + 1] = token
			end
			local pt_price = tonumber(parts[2])
			if #parts >= 3 and pt_price then
				local stamp = parts[1]
				local time = if #stamp == 4
					then string.sub(stamp, 1, 2) .. ":" .. string.sub(stamp, 3, 4)
					else stamp
				pts[#pts + 1] = {
					time = time,
					price = pt_price,
					volume = tonumber(parts[3]) or 0,
					-- Cumulative turnover; 0 when the feed has no amount column (US).
					amount = tonumber(parts[4]) or 0,
				}
			end
		end
	end

	-- Tencent pads some sessions with flat, zero-increment minutes
	-- (e.g. HK half-day trading padded through 16:00). Trim those tails.
	while #pts > 3 do
		local last = pts[#pts]
		local prev = pts[#pts - 1]
		if last.volume == prev.volume and last.price == prev.price then
			table.remove(pts)
		else
			break
		end
	end

	return {
		quote = quote,
		trend = { prevClose = prev_close, points = pts },
	}
end

-- MARK: - Polling

local function schedule(ms: number)
	if timer_handle then
		pcall(function()
			timer_handle:cancel()
		end)
		timer_handle = nil
	end
	timer_handle = tern.timer(ms, function()
		timer_handle = nil
		poll()
	end)
end

local function apply_results(results: any, order: { string })
	local new_quotes, new_trends, new_errors = {}, {}, {}
	for _, id in ipairs(order) do
		local r = results[id]
		if r and r.quote then
			new_quotes[id] = r.quote
			new_trends[id] = r.trend
		else
			-- Keep the last good quote on failure; report the error in the card.
			if state.quotes[id] then
				new_quotes[id] = state.quotes[id]
			end
			if state.trends[id] then
				new_trends[id] = state.trends[id]
			end
			new_errors[id] = (r and r.error) or "请求失败"
		end
	end
	state.quotes = new_quotes
	state.trends = new_trends
	state.errors = new_errors
end

-- Normalized intraday price line for the hover card (0..1000 x, 0..100 y),
-- stored in the shared kv so the window half can paint it as an SVG mask.
local function build_line(primary: string, quote: any, trend: any): any?
	local pts = trend and trend.points
	if type(pts) ~= "table" or #pts < 2 then
		return nil
	end
	local lo, hi = math.huge, -math.huge
	for _, p in ipairs(pts) do
		if p.price < lo then lo = p.price end
		if p.price > hi then hi = p.price end
	end
	local span = hi - lo
	local target = 80
	local sampled = {}
	if #pts <= target then
		for i, p in ipairs(pts) do
			sampled[i] = p
		end
	else
		for i = 1, target do
			local idx = math.floor((i - 1) * (#pts - 1) / (target - 1) + 0.5) + 1
			if idx > #pts then idx = #pts end
			sampled[i] = pts[idx]
		end
	end
	local function x_of(i: number): number
		if #sampled <= 1 then
			return 0
		end
		return math.floor((i - 1) * 1000 / (#sampled - 1) + 0.5)
	end
	local function y_of(v: number): number
		if span <= 0 then
			return 50
		end
		local y = math.floor((1 - (v - lo) / span) * 92 + 4 + 0.5)
		if y < 2 then y = 2 elseif y > 98 then y = 98 end
		return y
	end
	local parts = {}
	for i, p in ipairs(sampled) do
		parts[i] = (if i == 1 then "M" else "L") .. tostring(x_of(i)) .. "," .. tostring(y_of(p.price))
	end
	local path = table.concat(parts)
	local area = path .. "L1000,100 L0,100 Z"
	local prev_y = -1
	local pc = tonumber(trend.prevClose)
	if pc and span > 0 and pc >= lo and pc <= hi then
		prev_y = y_of(pc)
	end
	local change = tonumber(quote.change) or 0
	local tone = "muted"
	if change > 0.000001 then
		tone = "bad"
	elseif change < -0.000001 then
		tone = "ok"
	end
	return {
		key = primary .. "|" .. tostring(quote.updatedText or "") .. "|" .. tostring(#sampled) .. "|" .. tostring(change),
		tone = tone,
		path = path,
		area = area,
		prev = prev_y,
	}
end

local function publish_line()
	local primary = state.primary
	local quote = if primary ~= "" then state.quotes[primary] else nil
	local trend = if primary ~= "" then state.trends[primary] else nil
	local snap = if quote and trend then build_line(primary, quote, trend) else nil
	local ok, prev = pcall(tern.kv.get, "priceLine")
	if snap == nil then
		if ok and prev ~= nil then
			pcall(tern.kv.set, "priceLine", nil)
		end
		return
	end
	if ok and type(prev) == "table" and prev.key == snap.key then
		return
	end
	pcall(tern.kv.set, "priceLine", snap)
end

-- skip_sync：刚在本进程用 watchlist.write 改过文件时跳过重读。
-- Tern 1.0.8+ 的 tern.fs.write 在后台线程写，立刻重读可能拿到旧内容。
poll = function(skip_sync: boolean?)
	if fetching then
		refresh_pending = true
		return
	end
	if not skip_sync then
		sync_order()
	end
	local order = state.order
	if #order == 0 then
		compute_status()
		publish_line()
		tern.chrome.refresh()
		schedule(REFRESH_CLOSED_MS)
		return
	end

	fetching = true
	local pending = #order
	local results = {}

	local function finish()
		if pending > 0 then
			return
		end
		fetching = false
		apply_results(results, order)
		publish_line()
		local again = refresh_pending
		refresh_pending = false
		tern.chrome.refresh()
		if again then
			poll()
		else
			schedule(compute_status())
		end
	end

	local function fetch_symbol(id: string, on_done: (any) -> ())
		local endpoint = if market_of(id) == "us" then "usMinute" else "minute"
		local function attempt(index: number)
			local url = QUOTE_BASES[index] .. "/appstock/app/" .. endpoint .. "/query?code=" .. id
			local function settle(result: any)
				if (type(result) == "table" and result.quote ~= nil) or index >= #QUOTE_BASES then
					on_done(result)
				else
					attempt(index + 1)
				end
			end
			local ok, err = pcall(tern.fetch, url, {
				timeout_ms = FETCH_TIMEOUT_MS,
				headers = {
					["User-Agent"] = "Mozilla/5.0 (Macintosh; Intel Mac OS X) TernQuoteWatch",
					["Referer"] = "https://gu.qq.com/",
				},
			}, function(res)
				local result
				if res.error then
					result = { error = tostring(res.error) }
				elseif res.status ~= 200 then
					result = { error = "HTTP " .. tostring(res.status) }
				else
					local okd, data = pcall(tern.json.decode, res.body)
					if not okd or type(data) ~= "table" then
						result = { error = "数据解析失败" }
					elseif data.code ~= nil and tonumber(data.code) ~= 0 then
						result = { error = "接口返回错误" }
					else
						result = parse_payload(id, data) or { error = "暂无行情数据" }
					end
				end
				settle(result)
			end)
			if not ok then
				settle({ error = "无法发起请求: " .. tostring(err) })
			end
		end
		attempt(1)
	end

	for _, id in ipairs(order) do
		local ok, err = pcall(fetch_symbol, id, function(result)
			results[id] = result
			pending = pending - 1
			finish()
		end)
		if not ok then
			results[id] = { error = "无法发起请求: " .. tostring(err) }
			pending = pending - 1
		end
	end
	finish()
end

local function remove_symbol(id: string): (boolean?, string?)
	local removed, err = watchlist.remove(id)
	if not removed then
		return false, err
	end
	local out = {}
	for _, s in ipairs(state.order) do
		if s ~= id then
			out[#out + 1] = s
		end
	end
	local was_primary = state.primary == id
	apply_order(out)
	state.quotes[id] = nil
	state.trends[id] = nil
	state.errors[id] = nil
	if was_primary then
		state.primary = out[1] or ""
		pcall(tern.kv.set, "primary", state.primary)
	end
	publish_line()
	tern.chrome.refresh()
	poll(true)
	return true, nil
end

-- MARK: - Widget and actions

tern.chrome.widget("market", {
	name = "自选行情",
	description = "A股 / 港股 / 美股：价格、涨跌幅、分时走势",
	icon = "chart",
	styles = { "graph", "text" },
	render = function()
		return widget.view(state)
	end,
})

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "market" then
		return nil
	end
	local row = tostring(ev.row or "")
	local act = tostring(ev.act or "")
	if row == "refresh" and act == "refresh" then
		poll()
		return true
	end
	if row == "add" and act == "add" then
		-- Window half shows the search/pick flow (it owns cx:prompt / cx:pick).
		pcall(function()
			cx:open("tern-quote-watch://add")
		end)
		return true
	end
	if act == "primary" then
		for _, id in ipairs(state.order) do
			if id == row then
				state.primary = row
				pcall(tern.kv.set, "primary", row)
				publish_line()
				tern.chrome.refresh()
				break
			end
		end
		return true
	end
	if act == "remove" then
		remove_symbol(row)
		return true
	end
	return nil
end)

-- Window half asks for list / add / remove through plugin messages, so the
-- host stays the only writer of the watchlist and can poll immediately.
tern.on("message", function(ev, _cx)
	local data = ev.data
	if type(data) ~= "table" then
		return { ok = false, error = "unknown message" }
	end
	if data.op == "list" then
		local items = {}
		for _, id in ipairs(state.order) do
			local quote = state.quotes[id]
			local name = if quote and quote.name and quote.name ~= "" then quote.name else id
			local code = if quote and quote.code and quote.code ~= "" then quote.code else id
			local detail = watchlist.market_tag(id) .. " " .. code
			if id == state.primary then
				detail = detail .. " · 当前显示"
			end
			table.insert(items, { quoteID = id, label = name, detail = detail })
		end
		return { ok = true, items = items }
	end
	if data.op == "add" then
		local id, added, err = watchlist.add(data.symbol)
		if id == nil then
			return { ok = false, error = err or "无法添加" }
		end
		if added == true then
			table.insert(state.order, id)
		end
		pcall(tern.kv.set, "primary", id)
		state.primary = id
		poll(true)
		return { ok = true, quoteID = id, added = added == true }
	end
	if data.op == "remove" then
		local id = tostring(data.quoteID or "")
		local removed, err = remove_symbol(id)
		if not removed then
			return { ok = false, error = err or "不在自选中" }
		end
		return { ok = true, quoteID = id }
	end
	if data.op == "refresh" then
		poll()
		return { ok = true }
	end
	return { ok = false, error = "unknown op" }
end)

state.watchlistPath = watchlist.path()
sync_order()
poll()
