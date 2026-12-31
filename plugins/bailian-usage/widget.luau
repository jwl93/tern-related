--!nonstrict
-- Pure view builder: turns the host's snapshot into a Tern widget view
-- (bar text + tone) and the hover card rows (windows, reset times, how to
-- enable quota reporting, refresh).

local M = {}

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

local function pct(v: number?): string
	if v == nil then
		return "—"
	end
	return string.format("%.1f%%", v)
end

local function fraction(v: number?): number?
	if v == nil then
		return nil
	end
	return math.min(1, math.max(0, v / 100))
end

-- Tern's card tones: error for an exhausted window, warn when nearly spent.
local function tone(remaining: number?): string?
	if remaining == nil then
		return nil
	end
	if remaining <= 5 then
		return "error"
	end
	if remaining <= 20 then
		return "warn"
	end
	return "ok"
end

local function remainingText(remaining: number?): string
	if remaining == nil then
		return "—"
	end
	local used = math.max(0, 100 - remaining)
	return string.format("剩余 %.1f%%（已用 %.1f%%）", remaining, used)
end

local function trimNumber(n: number): string
	local s = string.format("%.2f", n)
	s = string.gsub(s, "%.?0+$", "")
	if s == "" or s == "-" then
		return "0"
	end
	return s
end

local function withCommas(s: string): string
	local sign = ""
	if string.sub(s, 1, 1) == "-" then
		sign = "-"
		s = string.sub(s, 2)
	end
	local int, frac = string.match(s, "^(%d+)(.*)$")
	if int == nil then
		return sign .. s
	end
	local out = ""
	while #int > 3 do
		out = "," .. string.sub(int, -3) .. out
		int = string.sub(int, 1, -4)
	end
	return sign .. int .. out .. (frac or "")
end

-- "15,930.18 / 20,000 Credits" when the console reports absolute amounts.
local function creditsText(w: any): string?
	if type(w) ~= "table" or type(w.totalCredits) ~= "number" or type(w.usedCredits) ~= "number" then
		return nil
	end
	local left = math.max(0, w.totalCredits - w.usedCredits)
	return withCommas(trimNumber(left)) .. " / " .. withCommas(trimNumber(w.totalCredits)) .. " Credits"
end

local function durationText(mins: number): string
	if mins <= 0 then
		return "即将"
	end
	if mins < 60 then
		return tostring(mins) .. " 分钟"
	end
	local h = math.floor(mins / 60)
	if h < 24 then
		local m = mins % 60
		if m > 0 then
			return tostring(h) .. " 小时 " .. tostring(m) .. " 分"
		end
		return tostring(h) .. " 小时"
	end
	local d = math.floor(h / 24)
	local dh = h % 24
	if dh > 0 then
		return tostring(d) .. " 天 " .. tostring(dh) .. " 小时"
	end
	return tostring(d) .. " 天"
end

local function resetText(endMs: number?): string
	if endMs == nil then
		return "—"
	end
	local remainMs = endMs - os.time() * 1000
	if remainMs > 0 then
		return os.date("%m-%d %H:%M", math.floor(endMs / 1000)) .. "（" .. durationText(math.ceil(remainMs / 60000)) .. "后）"
	end
	return os.date("%m-%d %H:%M", math.floor(endMs / 1000))
end

-- Window ids in the order the console shows them; a plan reports only the
-- windows it limits.
local ORDER = { "5h", "7d", "monthly" }

local function sortWindows(windows: { any })
	local rank: { [string]: number } = {}
	for i, id in ipairs(ORDER) do
		rank[id] = i
	end
	table.sort(windows, function(a, b)
		return (rank[tostring(a.id)] or 99) < (rank[tostring(b.id)] or 99)
	end)
end

local LABELS: { [string]: string } = {
	["5h"] = "5 小时",
	["7d"] = "7 天",
	["monthly"] = "本月",
}

function M.build(snap: any): any
	if type(snap) ~= "table" then
		return nil
	end
	local windows = if type(snap.windows) == "table" then snap.windows else {}
	local primary = nil
	-- The bar shows the widest window: the monthly pool is what a plan
	-- blocks on first when it has no shorter ones.
	for _, id in ipairs({ "monthly", "7d", "5h" }) do
		for _, w in ipairs(windows) do
			if type(w) == "table" and w.id == id then
				primary = w
			end
		end
		if primary ~= nil then
			break
		end
	end

	local parts: { string } = {}
	if primary ~= nil then
		table.insert(parts, "百炼 " .. pct(primary.remaining))
		for _, w in ipairs(windows) do
			if type(w) == "table" and w.id ~= primary.id then
				table.insert(parts, LABELS[tostring(w.id)] .. " " .. pct(w.remaining))
			end
		end
	else
		table.insert(parts, "百炼 额度—")
	end
	if snap.plan ~= nil then
		table.insert(parts, tostring(snap.plan))
	end
	local barText = table.concat(parts, " · ")

	local rows: { any } = {}
	if snap.error ~= nil then
		rows[#rows + 1] = { label = "错误", text = clip(tostring(snap.error), 200), tone = "error" }
	end
	if primary ~= nil then
		rows[#rows + 1] = { heading = true, text = "Token Plan 额度" }
		for _, w in ipairs(windows) do
			if type(w) == "table" then
				local label = LABELS[tostring(w.id)] or tostring(w.id)
				local text = remainingText(w.remaining)
				local credits = creditsText(w)
				if credits ~= nil then
					text = text .. " · " .. credits
				end
				rows[#rows + 1] = {
					label = label,
					text = text,
					meter = fraction(w.remaining),
					tone = tone(w.remaining),
				}
				if w.resetAt ~= nil then
					rows[#rows + 1] = { label = label .. "重置", text = resetText(w.resetAt) }
				end
			end
		end
		if snap.plan ~= nil then
			rows[#rows + 1] = { label = "当前套餐", text = tostring(snap.plan) }
		end
	end
	if snap.needsCookie then
		rows[#rows + 1] = { heading = true, text = "开启额度查询" }
		rows[#rows + 1] = {
			label = "千问平台授权",
			text = "运行 plugins/bailian-usage/login.py，在浏览器确认授权；令牌写入 ~/.omp/agent/.env 的 QWEN_MANAGEMENT_TOKEN",
		}
		rows[#rows + 1] = {
			label = "或控制台 Cookie",
			text = "百炼复制 /tokenplan/personal/api/v2/usage 请求的完整 Cookie 设为 BAILIAN_CONSOLE_COOKIE；千问平台设为 QWEN_CONSOLE_COOKIE",
		}
		rows[#rows + 1] = {
			id = "login",
			label = "打开千问控制台",
			text = "platform.qianwenai.com",
			href = "https://platform.qianwenai.com/home/analytics/token-plan/individual?region=cn-beijing",
		}
	end
	rows[#rows + 1] = { heading = true, text = "数据" }
	local updated = if snap.updatedAt ~= nil then os.date("%H:%M:%S", snap.updatedAt) else "—"
	rows[#rows + 1] = { label = "更新时间", text = updated .. " · 每 60 秒刷新" }
	rows[#rows + 1] = {
		label = "来源",
		text = tostring(snap.source or "bailian-cs.console.aliyun.com"),
	}
	rows[#rows + 1] = {
		id = "refresh",
		label = "刷新",
		text = "立即重新读取额度",
		actions = { { id = "refresh", label = "刷新" } },
	}

	local view: any = { text = barText, card = rows }
	if snap.error ~= nil then
		view.tone = "warn"
	elseif primary ~= nil then
		local barTone = tone(primary.remaining)
		if barTone == "warn" or barTone == "error" then
			view.tone = barTone
		end
	end
	return view
end

return M
