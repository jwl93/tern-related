--!nonstrict
-- Bailian (Alibaba Cloud Model Studio) Token Plan Credits usage from the
-- console gateway `bailian-cs.console.aliyun.com`.
--
-- The plan's `sk-sp-` key only authorizes model calls: every usage path on
-- the model host answers 404 or falls through to chat, and the gateway
-- answers `BailianGateway.Login.NotLogined` to it. Usage is read with the
-- browser's console login Cookie instead, the same credential omp's own
-- `/login alibaba-token-plan` optionally asks for ("quota reporting"), so
-- the plugin only ever reads what omp already stores (`omp token
-- alibaba-token-plan --raw` returns `{ token, baseUrl, cookie? }`).

local widget = require("./widget")

local REFRESH_MS = 60000
local FETCH_TIMEOUT_MS = 15000
local TOKEN_TIMEOUT_MS = 15000
local HOME = tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""

-- omp provider ids that carry a Token Plan key, in the order they are tried.
local TOKEN_PROVIDERS = { "alibaba-token-plan", "alibaba-token-plan-cn" }
-- Environment names for the console Cookie, tried after omp's credential.
local ENV_COOKIE = { "BAILIAN_CONSOLE_COOKIE", "ALIBABA_TOKEN_PLAN_COOKIE" }
local ENV_FILES = { "/.omp/agent/.env", "/.omp/.env", "/.env", "/.zshrc" }

local SESSION_URL = "https://bailian.console.aliyun.com/cn-beijing?tab=plan"
local USAGE_URL = "https://bailian-cs.console.aliyun.com/data/api.json?action=BroadScopeAspnGateway&product=sfm_bailian&api=zeldaHttp.apikeyMgr.%2Ftokenplan%2Fpersonal%2Fapi%2Fv2%2Fusage"
local USAGE_API = "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage"
local CORNERSTONE = {
	feURL = "https://bailian.console.aliyun.com/cn-beijing?tab=plan#/efm/subscription/token-plan/personal",
	protocol = "V2",
	console = "ONE_CONSOLE",
	productCode = "p_efm",
	switchUserType = 3,
	domain = "bailian.console.aliyun.com",
	consoleSite = "BAILIAN_ALIYUN",
	userNickName = "",
	userPrincipalName = "",
	xsp_lang = "zh-CN",
}

type Window = { id: string, remaining: number?, resetAt: number? }
type Snapshot = {
	windows: { Window }?,
	plan: string?,
	needsCookie: boolean?,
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

-- Percent-encode a query value: everything but unreserved characters goes.
local function url_encode(s: string): string
	return (string.gsub(s, "[^%w%-%._~]", function(c)
		return string.format("%%%02X", string.byte(c))
	end))
end

local function refresh()
	tern.chrome.refresh()
end

local function save()
	tern.kv.set("snapshot", snap)
end

-- Candidates, in order: omp's stored credential (its cookie when the login
-- supplied one), then a Cookie from the environment or the usual omp `.env`
-- files. The plan key itself is never used for the gateway.
local function candidates(): { any }
	local list: { any } = {}
	for _, provider in ipairs(TOKEN_PROVIDERS) do
		table.insert(list, { kind = "omp", provider = provider })
	end
	local values = env_file_values()
	for _, name in ipairs(ENV_COOKIE) do
		local value = tern.getenv(name)
		local source = "env:" .. name
		if value == nil or value == "" then
			value = values[name]
			source = ".env:" .. name
		end
		if type(value) == "string" and value ~= "" then
			table.insert(list, { kind = "cookie", cookie = value, source = source })
		end
	end
	return list
end

-- Unwrap the gateway's envelopes down to the usage payload: `data.DataV2.data.data`
-- in the documented shape, `data.data` or a JSON `data.Data` string in others.
local function unwrap(data: any): any?
	local node = data
	for _ = 1, 4 do
		if type(node) ~= "table" then
			return nil
		end
		if type(node.Data) == "string" then
			local ok, parsed = pcall(tern.json.decode, node.Data)
			if ok and type(parsed) == "table" then
				node = parsed
			else
				return nil
			end
		elseif type(node.DataV2) == "table" and type(node.DataV2.data) == "table" then
			node = node.DataV2.data
		elseif type(node.data) == "table" then
			node = node.data
		else
			return node
		end
	end
	return nil
end

-- Field names follow `per{N}{Hour|Day|Week|Month}{Percentage|ResetTime}`; a
-- percentage is the used ratio 0..1 (or 0..100), a reset time epoch ms.
local function parse(data: any): { Window }?
	local payload = unwrap(data)
	if type(payload) ~= "table" then
		return nil
	end
	local windows: { Window } = {}
	for key, value in pairs(payload) do
		local id, kind = string.match(key, "^per(%d+[A-Za-z]+)(Percentage|ResetTime)$")
		if id ~= nil and type(value) == "number" then
			local found = nil
			for _, w in ipairs(windows) do
				if w.id == id then
					found = w
				end
			end
			if found == nil then
				found = { id = id }
				table.insert(windows, found)
			end
			if kind == "Percentage" then
				local used = value
				if used > 1 then
					used = used / 100
				end
				found.remaining = math.max(0, math.min(100, (1 - used) * 100))
			else
				found.resetAt = value
			end
		end
	end
	if #windows == 0 then
		return nil
	end
	-- A window without a percentage carries no quota information.
	local kept: { Window } = {}
	for _, w in ipairs(windows) do
		if w.remaining ~= nil then
			table.insert(kept, w)
		end
	end
	return kept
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
	local lastError = "找不到百炼控制台登录 Cookie（omp 凭据里没有 cookie，也没有 BAILIAN_CONSOLE_COOKIE）"
	-- The first candidate that got far enough to say why it failed keeps the
	-- message: a later, missing provider must not hide why the main one did.
	local reasonKept = false
	local function why(message: string)
		if not reasonKept then
			lastError = message
			reasonKept = true
		end
	end

	local function finish()
		polling = false
		if pending then
			pending = false
			poll()
		else
			schedule()
		end
	end

	local function fail(message: string)
		snap = { needsCookie = true, error = message, updatedAt = os.time() }
		save()
		refresh()
		finish()
	end

	local function apply(windows: { Window }, source: string)
		snap = {
			windows = windows,
			plan = nil,
			needsCookie = false,
			source = source,
			error = nil,
			updatedAt = os.time(),
		}
		save()
		refresh()
		finish()
	end

	local fetch_with: ((cookie: string, source: string, index: number, attempt: (number) -> ()) -> ())? = nil

	local function attempt(index: number)
		if index > #list then
			fail(lastError)
			return
		end
		local candidate = list[index]
		if candidate.kind == "cookie" then
			fetch_with(candidate.cookie, candidate.source, index, attempt)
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
				if not reasonKept then
					lastError = "omp 未注册 " .. candidate.provider
				end
				attempt(index + 1)
				return
			end
			local okd, cred = pcall(tern.json.decode, tostring(result.stdout or ""))
			if not okd or type(cred) ~= "table" or type(cred.cookie) ~= "string" or trim(cred.cookie) == "" then
				why("omp 的 " .. candidate.provider .. " 凭据里没有控制台 Cookie")
				attempt(index + 1)
				return
			end
			fetch_with(cred.cookie, "omp:" .. candidate.provider, index, attempt)
		end)
		if not ok and not settled then
			why("无法读取 omp 凭据: " .. tostring(err))
			attempt(index + 1)
		end
	end

	fetch_with = function(cookie: string, source: string, index: number, attempt: (number) -> ())
		local settled = false
		local function nextAttempt()
			if settled then
				return
			end
			settled = true
			attempt(index + 1)
		end
		local headers = {
			Cookie = cookie,
			Accept = "application/json, text/plain, */*",
			["Content-Type"] = "application/x-www-form-urlencoded",
			Origin = "https://bailian.console.aliyun.com",
			Referer = SESSION_URL,
			["X-Requested-With"] = "XMLHttpRequest",
		}
		local ok, err = pcall(tern.fetch, SESSION_URL, { headers = headers, timeout_ms = FETCH_TIMEOUT_MS }, function(res)
			if settled then
				return
			end
			if res.error then
				why("控制台请求失败: " .. tostring(res.error))
				nextAttempt()
				return
			end
			if res.status ~= 200 then
				why("控制台返回 HTTP " .. tostring(res.status))
				nextAttempt()
				return
			end
			local secToken = string.match(tostring(res.body or ""), '%f[%w]SEC_TOKEN%s*:%s*"([^"]+)"')
			if secToken == nil then
				why("控制台页面里没有 SEC_TOKEN，Cookie 可能已过期")
				nextAttempt()
				return
			end
			local xsrf = string.match(cookie, "login_aliyunid_csrf=([^;]+)") or string.match(cookie, "csrf=([^;]+)")
			if xsrf ~= nil then
				headers["x-xsrf-token"] = xsrf
				headers["x-csrf-token"] = xsrf
			end
			local params = tern.json.encode({
				Api = USAGE_API,
				V = "1.0",
				Data = { cornerstoneParam = CORNERSTONE },
			})
			local body = "product=sfm_bailian&action=BroadScopeAspnGateway&region=cn-beijing&sec_token=" .. secToken .. "&params=" .. url_encode(params)
			local ok2, err2 = pcall(tern.fetch, USAGE_URL, {
				method = "POST",
				headers = headers,
				body = body,
				timeout_ms = FETCH_TIMEOUT_MS,
			}, function(res2)
				if settled then
					return
				end
				if res2.error then
					why("额度请求失败: " .. tostring(res2.error))
					nextAttempt()
					return
				end
				if res2.status ~= 200 then
					why("额度接口返回 HTTP " .. tostring(res2.status))
					nextAttempt()
					return
				end
				local okd, data = pcall(tern.json.decode, res2.body)
				if not okd or type(data) ~= "table" then
					why("额度响应不是有效 JSON")
					nextAttempt()
					return
				end
				if data.successResponse == false or type(data.data) ~= "table" then
					why("额度响应格式异常")
					nextAttempt()
					return
				end
				if data.data.success == false then
					local code = tostring(data.data.errorCode or "unknown")
					if string.find(code, "NotLogined", 1, true) ~= nil then
						why("控制台登录已过期，请重新复制 Cookie")
					elseif string.find(code, "NotAuthorised", 1, true) ~= nil then
						why("该账号未加入百炼业务空间")
					else
						why("接口返回错误: " .. code)
					end
					nextAttempt()
					return
				end
				local windows = parse(data.data)
				if windows == nil then
					why("套餐未返回可用额度")
					nextAttempt()
					return
				end
				settled = true
				apply(windows, source)
			end)
			if not ok2 and not settled then
				why("无法发起额度请求: " .. tostring(err2))
				nextAttempt()
			end
		end)
		if not ok and not settled then
			why("无法发起控制台请求: " .. tostring(err))
			nextAttempt()
		end
	end

	attempt(1)
end

tern.chrome.widget("quota", {
	name = "百炼额度",
	description = "阿里云百炼 Token Plan 订阅额度：各窗口剩余百分比与重置时间",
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
