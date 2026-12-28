--!nonstrict
-- MiniMax Token Plan (subscription) quota from `/v1/token_plan/remains`.
--
-- The key is the credential omp already stores for the Token Plan providers
-- (`omp token minimax-code-cn` for China, `minimax-code` for the global
-- endpoint), so nothing has to be pasted into the plugin. Environment
-- variables and the usual omp `.env` files are tried afterwards.

local widget = require("./widget")

local REFRESH_MS = 60000
local FETCH_TIMEOUT_MS = 15000
local TOKEN_TIMEOUT_MS = 15000
local HOME = tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""
local CN_BASE = "https://api.minimaxi.com"
local GLOBAL_BASE = "https://api.minimax.io"

-- omp provider ids that carry a Token Plan key, in the order they are tried.
local TOKEN_PROVIDERS = {
	{ provider = "minimax-code-cn", base = CN_BASE },
	{ provider = "minimax-code", base = GLOBAL_BASE },
}
local ENV_KEYS = {
	{ name = "MINIMAX_CODE_CN_API_KEY", base = CN_BASE },
	{ name = "MINIMAX_CN_API_KEY", base = CN_BASE },
	{ name = "MINIMAX_CODE_API_KEY", base = GLOBAL_BASE },
	{ name = "MINIMAX_API_KEY", base = GLOBAL_BASE },
}
local ENV_FILES = { "/.omp/agent/.env", "/.omp/.env", "/.env", "/.zshrc" }

type Snapshot = {
	models: any?,
	unavailable: any?,
	base: string?,
	source: string?,
	error: string?,
	updatedAt: number?,
}

local snap: Snapshot = tern.kv.get("snapshot") or {}
local polling = false
local pending = false
local scheduled = false
local poll: () -> ()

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

-- Earlier files win, so the agent-level `.env` beats the wider fallbacks.
local function env_file_values(): { [string]: string }
	local values: { [string]: string } = {}
	if HOME == "" then
		return values
	end
	for _, rel in ipairs(ENV_FILES) do
		local ok, text = pcall(tern.fs.read, HOME .. rel, 512 * 1024)
		if ok and type(text) == "string" then
			for name, value in pairs(parseAssignments(text)) do
				if values[name] == nil then
					values[name] = value
				end
			end
		end
	end
	return values
end

local function omp_bin(): string
	local explicit = tern.getenv("OMP_BIN")
	if explicit and explicit ~= "" then
		return explicit
	end
	local candidates: { string } = {}
	if tern.runtime.os == "macos" then
		table.insert(candidates, HOME .. "/Library/Application Support/Tern/omp/bin/omp")
	elseif tern.runtime.os == "windows" then
		local appdata = tern.getenv("APPDATA")
		if appdata and appdata ~= "" then
			table.insert(candidates, appdata .. "/Tern/omp/bin/omp.exe")
		end
	else
		local xdg = tern.getenv("XDG_CONFIG_HOME")
		if xdg and xdg ~= "" then
			table.insert(candidates, xdg .. "/tern/omp/bin/omp")
		end
		table.insert(candidates, HOME .. "/.config/tern/omp/bin/omp")
	end
	for _, path in ipairs(candidates) do
		if tern.fs.exists(path) then
			return path
		end
	end
	return "omp"
end

local function first_line(text: string): string
	for line in string.gmatch(text, "[^\r\n]+") do
		local t = trim(line)
		if t ~= "" then
			return t
		end
	end
	return ""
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

local function candidates(): { any }
	local list: { any } = {}
	for _, p in ipairs(TOKEN_PROVIDERS) do
		table.insert(list, { kind = "token", provider = p.provider, base = p.base })
	end
	local values = env_file_values()
	local seen: { [string]: boolean } = {}
	for _, k in ipairs(ENV_KEYS) do
		local value = tern.getenv(k.name)
		local source = "env:" .. k.name
		if value == nil or value == "" then
			value = values[k.name]
			source = ".env:" .. k.name
		end
		if type(value) == "string" and value ~= "" and not seen[value] then
			seen[value] = true
			table.insert(list, { kind = "key", key = value, base = k.base, source = source })
		end
	end
	return list
end

-- Status codes as omp reads them: 2 = window used up, 3 = model not in plan.
local function parse(data: any): any?
	local rows = data.model_remains
	if type(rows) ~= "table" then
		return nil
	end
	local models: { any } = {}
	local unavailable: { string } = {}
	for _, row in ipairs(rows) do
		if type(row) == "table" then
			local name = tostring(row.model_name or "")
			if name ~= "" then
				local entry = {
					name = name,
					intervalRemaining = num(row.current_interval_remaining_percent),
					intervalStatus = num(row.current_interval_status),
					intervalUsage = num(row.current_interval_usage_count),
					intervalTotal = num(row.current_interval_total_count),
					intervalStart = num(row.start_time),
					intervalEnd = num(row.end_time),
					intervalRemainsMs = num(row.remains_time),
					weeklyRemaining = num(row.current_weekly_remaining_percent),
					weeklyStatus = num(row.current_weekly_status),
					weeklyUsage = num(row.current_weekly_usage_count),
					weeklyTotal = num(row.current_weekly_total_count),
					weeklyStart = num(row.weekly_start_time),
					weeklyEnd = num(row.weekly_end_time),
					weeklyRemainsMs = num(row.weekly_remains_time),
					boostPermille = num(row.weekly_boost_permille),
				}
				local zero = (entry.intervalTotal or 0) == 0 and (entry.weeklyTotal or 0) == 0
				if zero and entry.intervalStatus == 3 and entry.weeklyStatus == 3 then
					table.insert(unavailable, name)
				else
					table.insert(models, entry)
				end
			end
		end
	end
	if #models == 0 then
		return nil
	end
	return { models = models, unavailable = unavailable }
end

local function schedule()
	if scheduled then
		return
	end
	scheduled = true
	tern.timer(REFRESH_MS, function()
		scheduled = false
		poll()
	end)
end

poll = function()
	if polling then
		pending = true
		return
	end
	polling = true
	local list = candidates()
	local lastError = "找不到 MiniMax Token Plan 凭据（omp 未注册 minimax-code-cn，也没有 MINIMAX_*_API_KEY）"

	local function finish()
		polling = false
		if pending then
			pending = false
			poll()
		else
			schedule()
		end
	end

	local function apply(parsed: any, base: string, source: string)
		snap = {
			models = parsed.models,
			unavailable = parsed.unavailable,
			base = base,
			source = source,
			error = nil,
			updatedAt = os.time(),
		}
		save()
		refresh()
		finish()
	end

	local function fetch_with(base: string, key: string, source: string, index: number, attempt: (number) -> ())
		local settled = false
		local function nextAttempt()
			if settled then
				return
			end
			settled = true
			attempt(index + 1)
		end
		local ok, err = pcall(tern.fetch, base .. "/v1/token_plan/remains", {
			headers = {
				Authorization = "Bearer " .. key,
				Accept = "application/json",
			},
			timeout_ms = FETCH_TIMEOUT_MS,
		}, function(res)
			if settled then
				return
			end
			if res.error then
				lastError = "额度请求失败: " .. tostring(res.error)
				nextAttempt()
				return
			end
			if res.status == 401 or res.status == 403 then
				lastError = "API key 无效或已过期 (HTTP " .. tostring(res.status) .. ")"
				nextAttempt()
				return
			end
			if res.status ~= 200 then
				lastError = "额度接口返回 HTTP " .. tostring(res.status)
				nextAttempt()
				return
			end
			local okDecode, data = pcall(tern.json.decode, res.body)
			if not okDecode or type(data) ~= "table" then
				lastError = "额度响应不是有效 JSON"
				nextAttempt()
				return
			end
			local base_resp = data.base_resp
			local code = if type(base_resp) == "table" then tonumber(base_resp.status_code) else nil
			if code ~= nil and code ~= 0 then
				lastError = "接口返回错误: " .. tostring(base_resp.status_msg or code)
				nextAttempt()
				return
			end
			local parsed = parse(data)
			if parsed == nil then
				lastError = "套餐未返回可用额度"
				nextAttempt()
				return
			end
			settled = true
			apply(parsed, base, source)
		end)
		if not ok and not settled then
			lastError = "无法发起额度请求: " .. tostring(err)
			nextAttempt()
		end
	end

	local function attempt(index: number)
		if index > #list then
			snap.error = lastError
			save()
			refresh()
			finish()
			return
		end
		local candidate = list[index]
		if candidate.kind == "key" then
			fetch_with(candidate.base, candidate.key, candidate.source, index, attempt)
			return
		end
		local settled = false
		local ok, err = pcall(tern.process.run, { omp_bin(), "token", candidate.provider, "--raw" }, {
			timeout_ms = TOKEN_TIMEOUT_MS,
		}, function(result)
			if settled then
				return
			end
			settled = true
			if result.status ~= 0 then
				lastError = "omp 未注册 " .. candidate.provider
				attempt(index + 1)
				return
			end
			local key = first_line(result.stdout or "")
			if key == "" then
				lastError = "omp 未返回 " .. candidate.provider .. " 凭据"
				attempt(index + 1)
				return
			end
			fetch_with(candidate.base, key, "omp:" .. candidate.provider, index, attempt)
		end)
		if not ok and not settled then
			lastError = "无法读取 omp 凭据: " .. tostring(err)
			attempt(index + 1)
		end
	end

	attempt(1)
end

tern.chrome.widget("quota", {
	name = "MiniMax 额度",
	description = "MiniMax Token Plan 订阅额度：本期与本周剩余百分比、重置时间",
	icon = "chart",
	styles = { "text" },
	render = function()
		return widget.build(snap)
	end,
})

tern.on("widget_action", function(ev)
	if ev.widget ~= "quota" then
		return nil
	end
	if tostring(ev.row or "") == "refresh" and tostring(ev.act or "") == "refresh" then
		poll()
		return true
	end
	return nil
end)

poll()
