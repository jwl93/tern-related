--!nonstrict
-- DeepSeek balance (api.deepseek.com/user/balance) plus today's estimated
-- token usage from this machine's omp session logs.
--
-- DeepSeek exposes no usage API: only the API-key balance endpoint is
-- official. The usage half is a local estimate from omp sessions, the same
-- data `omp stats --json` reports.

local widget = require("./widget")

local REFRESH_MS = 60000
local HOME = tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""
local ZSHRC = if HOME ~= "" then HOME .. "/.zshrc" else ""

type Snapshot = {
	balance: string?,
	granted: string?,
	toppedUp: string?,
	currency: string?,
	available: boolean?,
	balanceError: string?,
	usageDay: string?,
	requests: number?,
	input: number?,
	output: number?,
	cacheRead: number?,
	cost: number?,
	usageError: string?,
	pricing: any?,
	updatedAt: number?,
}

local snap: Snapshot = tern.kv.get("snapshot") or {}
local apiKey: string? = nil

local function trim(s: string): string
	return (string.gsub(s, "^%s+", ""):gsub("%s+$", ""))
end

local function unquote(s: string): string
	local q = string.sub(s, 1, 1)
	if (q == '"' or q == "'") and string.sub(s, -1) == q then
		return string.sub(s, 2, -2)
	end
	return s
end

local function parseAssignments(text: string)
	local values: { [string]: string } = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		local t = trim(line)
		local eq = string.find(t, "=", 1, true)
		if eq ~= nil then
			local name = trim(string.sub(t, 1, eq - 1))
			name = string.gsub(name, "^export%s+", "")
			local value = unquote(trim(string.sub(t, eq + 1)))
			if string.match(name, "^[%w_]+$") then
				values[name] = value
			end
		end
	end
	return values
end

local function loadKey(): string?
	for _, name in { "DEEPSEEK_API_KEY", "ANTHROPIC_AUTH_TOKEN" } do
		local v = tern.getenv(name)
		if v and v ~= "" then
			return v
		end
	end
	if ZSHRC == "" then
		return nil
	end
	local ok, text = pcall(tern.fs.read, ZSHRC, 512 * 1024)
	if ok and type(text) == "string" then
		local values = parseAssignments(text)
		return values.DEEPSEEK_API_KEY or values.ANTHROPIC_AUTH_TOKEN
	end
	return nil
end

local function num(v: any): number?
	if type(v) == "number" then
		return v
	end
	if type(v) == "string" then
		return tonumber(v)
	end
	return nil
end

local function refresh()
	tern.chrome.refresh()
end

local function save()
	tern.kv.set("snapshot", snap)
end

local function pollBalance()
	if apiKey == nil then
		apiKey = loadKey()
	end
	if apiKey == nil then
		snap.balanceError = "找不到 DeepSeek API key（DEEPSEEK_API_KEY / ANTHROPIC_AUTH_TOKEN）"
		refresh()
		return
	end
	local ok, err = pcall(tern.fetch, "https://api.deepseek.com/user/balance", {
		headers = {
			Authorization = "Bearer " .. apiKey,
			Accept = "application/json",
		},
		timeout_ms = 15000,
	}, function(res)
		if res.error then
			snap.balanceError = "余额请求失败: " .. res.error
		elseif res.status == 401 or res.status == 403 then
			snap.balanceError = "API key 无效或已过期 (HTTP " .. tostring(res.status) .. ")"
		elseif res.status ~= 200 then
			snap.balanceError = "余额接口返回 HTTP " .. tostring(res.status)
		else
			local okDecode, data = pcall(tern.json.decode, res.body)
			if not okDecode or type(data) ~= "table" then
				snap.balanceError = "余额响应不是有效 JSON"
			else
				local infos = data.balance_infos
				local info = nil
				if type(infos) == "table" then
					for _, row in ipairs(infos) do
						if type(row) == "table" and row.currency == "CNY" then
							info = row
							break
						end
					end
					info = info or infos[1]
				end
				if type(info) ~= "table" or info.total_balance == nil then
					snap.balanceError = "余额响应缺少 balance_infos"
				else
					snap.balance = tostring(info.total_balance)
					snap.granted = tostring(info.granted_balance or "0")
					snap.toppedUp = tostring(info.topped_up_balance or "0")
					snap.currency = tostring(info.currency or "CNY")
					snap.available = data.is_available == true
					snap.balanceError = nil
					snap.updatedAt = os.time()
					save()
				end
			end
		end
		refresh()
	end)
	if not ok then
		snap.balanceError = "无法发起余额请求: " .. tostring(err)
		refresh()
	end
end

local function python_bin(): string
	if tern.runtime.os == "windows" then
		return "python"
	end
	if tern.fs.exists("/usr/bin/python3") then
		return "/usr/bin/python3"
	end
	return "python3"
end

local function pollUsage()
	local script = (tern.plugin and tern.plugin.dir or ".") .. "/usage.py"
	local python = python_bin()
	local ok, err = pcall(tern.process.run, { python, script }, { timeout_ms = 20000 }, function(result)
		if result.status ~= 0 then
			local detail = trim(result.stderr or "")
			if #detail > 160 then
				local cut = 157
				while cut > 0 do
					local b = string.byte(detail, cut + 1)
					if b == nil or b < 0x80 or b >= 0xC0 then
						break
					end
					cut -= 1
				end
				detail = (cut > 0 and string.sub(detail, 1, cut) or "") .. "…"
			end
			snap.usageError = "用量统计失败" .. (if detail ~= "" then ": " .. detail else " (exit " .. tostring(result.status) .. ")")
		else
			local okDecode, data = pcall(tern.json.decode, result.stdout)
			if not okDecode or type(data) ~= "table" then
				snap.usageError = "用量脚本输出无效 JSON"
			else
				snap.usageDay = tostring(data.day or os.date("%Y-%m-%d"))
				snap.requests = num(data.requests) or 0
				snap.input = num(data.input) or 0
				snap.output = num(data.output) or 0
				snap.cacheRead = num(data.cacheRead) or 0
				snap.cost = num(data.cost) or 0
				if type(data.pricing) == "table" then
					snap.pricing = data.pricing
				end
				snap.usageError = nil
				snap.updatedAt = os.time()
				save()
			end
		end
		refresh()
	end)
	if not ok then
		snap.usageError = "无法启动用量统计: " .. tostring(err)
		refresh()
	end
end

local function poll()
	pollBalance()
	pollUsage()
	tern.timer(REFRESH_MS, poll)
end

tern.chrome.widget("balance", {
	name = "DeepSeek 额度",
	description = "使用 DeepSeek provider 时显示 API 余额、今日用量与计费时段",
	icon = "provider:deepseek",
	styles = { "text" },
	render = function()
		return widget.build(snap)
	end,
})

poll()
