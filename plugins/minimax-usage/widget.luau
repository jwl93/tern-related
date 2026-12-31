--!nonstrict
-- Pure view builder: turns the host's snapshot into a Tern widget view
-- (bar text + tone) and the hover card rows (meters, reset times, refresh).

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

local function fmtInt(v: number?): string
	return tostring(math.floor((v or 0) + 0.5))
end

local function pct(v: number?): string
	if v == nil then
		return "—"
	end
	return tostring(math.floor(v + 0.5)) .. "%"
end

local function fraction(v: number?): number?
	if v == nil then
		return nil
	end
	return math.min(1, math.max(0, v / 100))
end

-- Tern's card tones: error for an exhausted window, warn when nearly spent.
local function tone(remaining: number?, status: number?): string?
	if status == 2 then
		return "error"
	end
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

local function remainingText(v: number?, status: number?): string
	if status == 2 then
		return "已用尽"
	end
	if v == nil then
		return "—"
	end
	local used = math.max(0, 100 - v)
	return string.format("剩余 %d%%（已用 %d%%）", math.floor(v + 0.5), math.floor(used + 0.5))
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

local function resetText(endMs: number?, remainsMs: number?): string
	local parts: { string } = {}
	if endMs ~= nil then
		table.insert(parts, os.date("%m-%d %H:%M", math.floor(endMs / 1000)))
	end
	if remainsMs ~= nil then
		table.insert(parts, "（" .. durationText(math.ceil(remainsMs / 60000)) .. "后）")
	end
	if #parts == 0 then
		return "—"
	end
	return table.concat(parts, " ")
end

local function windowText(startMs: number?, endMs: number?, fallback: string): string
	if startMs == nil or endMs == nil or endMs <= startMs then
		return fallback
	end
	local mins = math.floor((endMs - startMs) / 60000)
	if mins % 1440 == 0 then
		return tostring(mins / 1440) .. " 天"
	end
	if mins % 60 == 0 then
		return tostring(mins / 60) .. " 小时"
	end
	return tostring(mins) .. " 分钟"
end

local function displayName(name: string): string
	if name == "general" then
		return "通用（general）"
	end
	return name
end

function M.build(snap: any): any
	if type(snap) ~= "table" then
		return nil
	end
	local models = if type(snap.models) == "table" then snap.models else {}
	local unavailable = if type(snap.unavailable) == "table" then snap.unavailable else {}
	local primary = nil
	for _, m in ipairs(models) do
		if type(m) == "table" and m.name == "general" then
			primary = m
		end
	end
	if primary == nil then
		primary = models[1]
	end

	local barText = "MiniMax 额度—"
	if type(primary) == "table" then
		barText = "MiniMax " .. pct(primary.intervalRemaining) .. " · 周 " .. pct(primary.weeklyRemaining)
	end

	local rows: { any } = {}
	if snap.error ~= nil then
		rows[#rows + 1] = { label = "错误", text = clip(tostring(snap.error), 180), tone = "error" }
	end
	rows[#rows + 1] = { heading = true, text = "Token Plan 额度（官方）" }
	for _, m in ipairs(models) do
		if type(m) == "table" then
			-- A single model (general) needs no name on every row; several get
			-- their own heading so the short labels never truncate.
			if #models > 1 then
				rows[#rows + 1] = { heading = true, text = displayName(tostring(m.name or "")) }
			end
			local intervalWindow = windowText(m.intervalStart, m.intervalEnd, "当前窗口")
			rows[#rows + 1] = {
				label = "本期（" .. intervalWindow .. "）",
				text = remainingText(m.intervalRemaining, m.intervalStatus),
				meter = fraction(m.intervalRemaining),
				tone = tone(m.intervalRemaining, m.intervalStatus),
			}
			rows[#rows + 1] = { label = "本期重置", text = resetText(m.intervalEnd, m.intervalRemainsMs) }
			local weeklyWindow = windowText(m.weeklyStart, m.weeklyEnd, "7 天")
			rows[#rows + 1] = {
				label = "本周（" .. weeklyWindow .. "）",
				text = remainingText(m.weeklyRemaining, m.weeklyStatus),
				meter = fraction(m.weeklyRemaining),
				tone = tone(m.weeklyRemaining, m.weeklyStatus),
			}
			rows[#rows + 1] = { label = "本周重置", text = resetText(m.weeklyEnd, m.weeklyRemainsMs) }
			if (tonumber(m.intervalTotal) or 0) > 0 then
				rows[#rows + 1] = {
					label = "本期请求",
					text = fmtInt(m.intervalUsage) .. " / " .. fmtInt(m.intervalTotal),
				}
			end
			if (tonumber(m.weeklyTotal) or 0) > 0 then
				rows[#rows + 1] = {
					label = "本周请求",
					text = fmtInt(m.weeklyUsage) .. " / " .. fmtInt(m.weeklyTotal),
				}
			end
			local boost = tonumber(m.boostPermille)
			if boost ~= nil and boost > 1000 then
				rows[#rows + 1] = { label = "周额度加成", text = string.format("%.1f×", boost / 1000) }
			end
		end
	end
	if #unavailable > 0 then
		local names: { string } = {}
		for _, n in ipairs(unavailable) do
			names[#names + 1] = tostring(n)
		end
		rows[#rows + 1] = { label = "套餐未包含", text = table.concat(names, "、") }
	end
	rows[#rows + 1] = { heading = true, text = "数据" }
	local updated = if snap.updatedAt ~= nil then os.date("%H:%M:%S", snap.updatedAt) else "—"
	rows[#rows + 1] = { label = "更新时间", text = updated .. " · 每 60 秒刷新" }
	rows[#rows + 1] = {
		label = "来源",
		text = tostring(snap.base or "api.minimaxi.com") .. " · " .. tostring(snap.source or "omp"),
	}
	rows[#rows + 1] = {
		id = "refresh",
		label = "刷新",
		text = "立即重新读取额度",
		actions = { { id = "refresh", label = "刷新" } },
	}

	local view: any = { text = barText, card = rows }
	local barTone = if type(primary) == "table" then tone(primary.intervalRemaining, primary.intervalStatus) else nil
	if snap.error ~= nil then
		view.tone = if barTone == "error" then "error" else "warn"
	elseif barTone == "warn" or barTone == "error" then
		view.tone = barTone
	end
	return view
end

return M
