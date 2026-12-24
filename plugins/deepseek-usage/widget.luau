--!nonstrict
-- Widget view shared by the host half (which polls) and the window half
-- (which shows it only while a DeepSeek agent is focused).

local M = {}

local function clip(s: string, max: number): string
	if #s <= max then
		return s
	end
	return string.sub(s, 1, max - 1) .. "…"
end

local function fmtInt(n: number): string
	return tostring(math.floor(n))
end

local function fmtTokens(n: number?): string
	if n == nil then
		return "—"
	end
	if n >= 1000000 then
		local m = n / 1000000
		return (if m >= 100 then string.format("%.0fM", m) else string.format("%.1fM", m))
	end
	if n >= 1000 then
		return string.format("%.0fK", n / 1000)
	end
	return fmtInt(n)
end

local function money(amount: string?, currency: string?): string
	if amount == nil then
		return "—"
	end
	local sym = if currency == "CNY" then "¥" elseif currency == "USD" then "$" else (currency or "") .. " "
	return sym .. amount
end

local function balanceTone(snap): string?
	local n = tonumber(snap.balance or "")
	if n == nil then
		return if snap.balanceError ~= nil then "error" else nil
	end
	if n <= 1 then
		return "error"
	end
	if n <= 10 then
		return "warn"
	end
	return "ok"
end

function M.build(snap): any
	if type(snap) ~= "table" then
		return nil
	end
	local parts: { string } = {}
	if snap.balance ~= nil then
		table.insert(parts, money(snap.balance, snap.currency))
	elseif snap.balanceError ~= nil then
		table.insert(parts, "余额—")
	end
	if snap.input ~= nil or snap.output ~= nil then
		table.insert(parts, fmtTokens((snap.input or 0) + (snap.output or 0)))
	end
	if #parts == 0 then
		return nil
	end

	local rows: { any } = {}
	if snap.balanceError ~= nil then
		table.insert(rows, { label = "余额错误", text = clip(tostring(snap.balanceError), 180), tone = "error" })
	end
	if snap.usageError ~= nil then
		table.insert(rows, { label = "用量错误", text = clip(tostring(snap.usageError), 180), tone = "error" })
	end
	table.insert(rows, { heading = true, text = "余额（官方）" })
	table.insert(rows, {
		label = "可用余额",
		text = money(snap.balance, snap.currency),
		tone = balanceTone(snap),
	})
	if snap.available ~= nil and snap.available == false then
		table.insert(rows, { label = "账户状态", text = "余额不足，API 不可用", tone = "error" })
	end
	if snap.toppedUp ~= nil or snap.granted ~= nil then
		table.insert(rows, {
			label = "充值 / 赠金",
			text = money(snap.toppedUp, snap.currency) .. " / " .. money(snap.granted, snap.currency),
		})
	end

	table.insert(rows, { heading = true, text = "今日用量（本机估算）" })
	if snap.input ~= nil then
		local cacheRead = snap.cacheRead or 0
		local fresh = (snap.input or 0) + cacheRead
		local rate = if fresh > 0 then cacheRead / fresh * 100 else 0
		table.insert(rows, {
			label = "Token",
			text = fmtTokens((snap.input or 0) + (snap.output or 0)) .. "（输入 " .. fmtTokens(snap.input) .. " · 输出 " .. fmtTokens(snap.output) .. "）",
		})
		table.insert(rows, { label = "请求", text = fmtInt(snap.requests or 0) .. " 次" })
		table.insert(rows, {
			label = "缓存命中",
			text = fmtTokens(cacheRead) .. "（" .. string.format("%.1f", rate) .. "%）",
		})
		table.insert(rows, {
			label = "预估费用",
			text = "$" .. string.format("%.2f", snap.cost or 0) .. "（USD，按 omp 价目）",
		})
	else
		table.insert(rows, { label = "Token", text = "暂无数据" })
	end

	table.insert(rows, { heading = true, text = "数据" })
	table.insert(rows, {
		label = "更新时间",
		text = (if snap.updatedAt then os.date("%H:%M:%S", snap.updatedAt) else "—") .. " · 每 60 秒刷新",
	})
	table.insert(rows, {
		label = "来源",
		text = "余额 api.deepseek.com · 用量 omp 日志",
	})

	local view: any = { text = table.concat(parts, " · "), card = rows }
	if snap.balanceError ~= nil or snap.usageError ~= nil then
		view.tone = "warn"
	else
		local tone = balanceTone(snap)
		if tone == "warn" or tone == "error" then
			view.tone = tone
		end
	end
	return view
end

return M
