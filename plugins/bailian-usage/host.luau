--!nonstrict
-- Bailian / Qianwen AI platform Token Plan Credits usage.
--
-- The plan's `sk-sp-` key only authorizes model calls: every quota path on
-- the model host answers 404 or falls through to chat, and the gateways
-- answer `BailianGateway.Login.NotLogined` to it. Usage lives behind a
-- console login:
--
--  * Bailian console (`bailian.console.aliyun.com`): browser Cookie, the
--    same credential omp's `/login alibaba-token-plan` optionally asks for
--    ("quota reporting"). Read from omp's credential or the environment.
--  * Qianwen AI platform (`platform.qianwenai.com`): either a console
--    Cookie, or the official CLI management token from the device flow
--    (`login.py` stores `QWEN_MANAGEMENT_TOKEN` in `~/.omp/agent/.env`),
--    exchanged for a short-lived CLI access token on each refresh.
--
-- Sources are tried in order; the first one that answers applies.

local widget = require("./widget")

local REFRESH_MS = 60000
local FETCH_TIMEOUT_MS = 15000
local TOKEN_TIMEOUT_MS = 15000
local HOME = tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""

-- omp provider ids that carry a Token Plan key, in the order they are tried.
local TOKEN_PROVIDERS = { "alibaba-token-plan", "alibaba-token-plan-cn" }
local ENV_FILES = { "/.omp/agent/.env", "/.omp/.env", "/.env", "/.zshrc" }

local USAGE_API = "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage"
local SUBSCRIPTION_API = "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/subscription"
local USAGE_API_ENC = "zeldaHttp.apikeyMgr.%2Ftokenplan%2Fpersonal%2Fapi%2Fv2%2Fusage"
local SUBSCRIPTION_API_ENC = "zeldaHttp.apikeyMgr.%2Ftokenplan%2Fpersonal%2Fapi%2Fv2%2Fsubscription"

-- Alibaba Cloud Bailian console (`bailian.console.aliyun.com`).
local BAILIAN = {
	origin = "https://bailian.console.aliyun.com",
	sessionUrl = "https://bailian.console.aliyun.com/cn-beijing?tab=plan",
	referer = "https://bailian.console.aliyun.com/cn-beijing?tab=plan",
	usageUrl = "https://bailian-cs.console.aliyun.com/data/api.json?action=BroadScopeAspnGateway&product=sfm_bailian&api=" .. USAGE_API_ENC,
	cornerstone = {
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
	},
	cookieEnv = { "BAILIAN_CONSOLE_COOKIE", "ALIBABA_TOKEN_PLAN_COOKIE" },
}

-- Qianwen AI platform (`platform.qianwenai.com`).
local QWEN = {
	origin = "https://platform.qianwenai.com",
	dashboard = "https://platform.qianwenai.com/home/analytics/token-plan/individual?region=cn-beijing",
	infoUrl = "https://platform-home.qianwenai.com/tool/user/info.json",
	usageUrl = "https://cs-data.qianwenai.com/data/api.json?product=sfm_bailian&action=BroadScopeAspnGateway&api=" .. USAGE_API_ENC,
	cliTokenUrl = "https://cli.qianwenai.com/data/v2/api.json",
	cliUsageUrl = "https://cs-data.qianwenai.com/cli/api.json?action=BroadScopeAspnGateway&product=sfm_bailian&api=" .. USAGE_API_ENC,
	cliSubscriptionUrl = "https://cs-data.qianwenai.com/cli/api.json?action=BroadScopeAspnGateway&product=sfm_bailian&api=" .. SUBSCRIPTION_API_ENC,
	cornerstone = {
		domain = "platform.qianwenai.com",
		consoleSite = "QIANWENAI",
		console = "ONE_CONSOLE",
		xsp_lang = "zh-CN",
		protocol = "V2",
		productCode = "p_efm",
		switchUserType = 3,
	},
	cookieEnv = { "QWEN_CONSOLE_COOKIE", "QIANWEN_CONSOLE_COOKIE" },
}

type Window = {
	id: string,
	remaining: number?,
	resetAt: number?,
	usedCredits: number?,
	totalCredits: number?,
}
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
			if string.match(name, "^[%w_]+$") and value ~= "" then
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
-- supplied one), then a Cookie for either console from the environment or
-- the usual omp `.env` files, then the Qianwen CLI management token.
local function candidates(): { any }
	local list: { any } = {}
	for _, provider in ipairs(TOKEN_PROVIDERS) do
		table.insert(list, { kind = "omp", provider = provider })
	end
	local values = env_file_values()
	local function env_val(name: string): (string?, string?)
		local value = tern.getenv(name)
		if type(value) == "string" and value ~= "" then
			return value, "env:" .. name
		end
		value = values[name]
		if type(value) == "string" and value ~= "" then
			return value, ".env:" .. name
		end
		return nil, nil
	end
	for _, name in ipairs(BAILIAN.cookieEnv) do
		local value, source = env_val(name)
		if value ~= nil then
			table.insert(list, { kind = "cookie", site = "bailian", cookie = value, source = source })
		end
	end
	for _, name in ipairs(QWEN.cookieEnv) do
		local value, source = env_val(name)
		if value ~= nil then
			table.insert(list, { kind = "cookie", site = "qianwen", cookie = value, source = source })
		end
	end
	local token, tokenSource = env_val("QWEN_MANAGEMENT_TOKEN")
	if token ~= nil then
		table.insert(list, { kind = "qwen_token", token = token, source = tokenSource })
	end
	return list
end

-- Unwrap the gateway's envelopes down to the payload: `data.DataV2.data.data`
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
		elseif type(node.DataV2) == "table" and node.DataV2.data ~= nil then
			local inner = node.DataV2.data
			if type(inner) == "string" then
				local ok, parsed = pcall(tern.json.decode, inner)
				if ok and type(parsed) == "table" then
					node = parsed
				else
					return nil
				end
			elseif type(inner) == "table" then
				node = inner
			else
				return nil
			end
		elseif type(node.data) == "table" then
			node = node.data
		else
			return node
		end
	end
	return nil
end

-- The console names windows by period (`1Month`, `1Week`, `5Hour`); the
-- widget uses the short ids `monthly`, `7d`, `5h`.
local function normalize_id(raw: string): string
	local count, unit = string.match(raw, "^(%d+)([A-Za-z]+)$")
	if count == nil then
		return raw
	end
	local n = tonumber(count) or 0
	if unit == "Hour" or unit == "Hours" then
		return tostring(n) .. "h"
	elseif unit == "Day" or unit == "Days" then
		return tostring(n) .. "d"
	elseif unit == "Week" or unit == "Weeks" then
		return tostring(n * 7) .. "d"
	elseif unit == "Month" or unit == "Months" then
		if n == 1 then
			return "monthly"
		end
		return tostring(n) .. "mo"
	end
	return raw
end

-- Field names follow `per{N}{Hour|Day|Week|Month}{Percentage|ResetTime|UsedCredits|TotalCredits}`;
-- a percentage is the used ratio 0..1 (or 0..100), a reset time epoch ms.
local function parse(data: any): { Window }?
	local payload = unwrap(data)
	if type(payload) ~= "table" then
		return nil
	end
	local windows: { Window } = {}
	for key, value in pairs(payload) do
		-- Lua patterns have no alternation: peel the suffix off by hand.
		local id, kind = nil, nil
		for _, suffix in ipairs({ "Percentage", "ResetTime", "UsedCredits", "TotalCredits" }) do
			if string.sub(key, -#suffix) == suffix then
				local head = string.sub(key, 1, -(#suffix + 1))
				local foundId = string.match(head, "^per(%d+[A-Za-z]+)$")
				if foundId ~= nil then
					id = normalize_id(foundId)
					kind = suffix
					break
				end
			end
		end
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
			elseif kind == "ResetTime" then
				found.resetAt = value
			elseif kind == "UsedCredits" then
				found.usedCredits = value
			else
				found.totalCredits = value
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

local function plan_name(spec: any): string?
	if type(spec) ~= "string" or spec == "" then
		return nil
	end
	return string.upper(string.sub(spec, 1, 1)) .. string.sub(spec, 2) .. " 套餐"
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
	local lastError = "找不到百炼或千问平台凭据（可设置 QWEN_MANAGEMENT_TOKEN、QWEN_CONSOLE_COOKIE 或 BAILIAN_CONSOLE_COOKIE）"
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

	local function apply_result(windows: { Window }, plan: string?, source: string)
		snap = {
			windows = windows,
			plan = plan,
			needsCookie = false,
			source = source,
			error = nil,
			updatedAt = os.time(),
		}
		save()
		refresh()
		finish()
	end

	-- Gateway response envelope → windows, or nil plus the message to keep.
	local function parse_response(res: any): ({ Window }?, string?)
		if res.error then
			return nil, "额度请求失败: " .. tostring(res.error)
		end
		if res.status ~= 200 then
			return nil, "额度接口返回 HTTP " .. tostring(res.status)
		end
		local okd, data = pcall(tern.json.decode, tostring(res.body or ""))
		if not okd or type(data) ~= "table" then
			return nil, "额度响应不是有效 JSON"
		end
		if data.successResponse == false or type(data.data) ~= "table" then
			return nil, "额度响应格式异常"
		end
		if data.data.success == false then
			local code = tostring(data.data.errorCode or "unknown")
			if string.find(code, "NotLogined", 1, true) ~= nil then
				return nil, "控制台登录已过期，请重新授权或复制 Cookie"
			elseif string.find(code, "NotAuthorised", 1, true) ~= nil then
				return nil, "该账号未加入业务空间"
			end
			return nil, "接口返回错误: " .. code
		end
		local windows = parse(data.data)
		if windows == nil then
			return nil, "套餐未返回可用额度"
		end
		return windows, nil
	end

	-- Bailian console: fetch the page for SEC_TOKEN, then query the gateway
	-- with the Cookie.
	local function fetch_bailian_cookie(cookie: string, source: string, nextAttempt: () -> ())
		local settled = false
		local function next_step()
			if settled then
				return
			end
			settled = true
			nextAttempt()
		end
		local headers = {
			Cookie = cookie,
			Accept = "application/json, text/plain, */*",
			["Content-Type"] = "application/x-www-form-urlencoded",
			Origin = BAILIAN.origin,
			Referer = BAILIAN.referer,
			["X-Requested-With"] = "XMLHttpRequest",
		}
		local ok, err = pcall(tern.fetch, BAILIAN.sessionUrl, { headers = headers, timeout_ms = FETCH_TIMEOUT_MS }, function(res)
			if settled then
				return
			end
			if res.error then
				why("控制台请求失败: " .. tostring(res.error))
				next_step()
				return
			end
			if res.status ~= 200 then
				why("控制台返回 HTTP " .. tostring(res.status))
				next_step()
				return
			end
			local secToken = string.match(tostring(res.body or ""), '%f[%w]SEC_TOKEN%s*:%s*"([^"]+)"')
			if secToken == nil then
				why("控制台页面里没有 SEC_TOKEN，Cookie 可能已过期")
				next_step()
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
				Data = { cornerstoneParam = BAILIAN.cornerstone },
			})
			local body = "product=sfm_bailian&action=BroadScopeAspnGateway&region=cn-beijing&sec_token=" .. url_encode(secToken) .. "&params=" .. url_encode(params)
			local ok2, err2 = pcall(tern.fetch, BAILIAN.usageUrl, {
				method = "POST",
				headers = headers,
				body = body,
				timeout_ms = FETCH_TIMEOUT_MS,
			}, function(res2)
				if settled then
					return
				end
				local windows, perr = parse_response(res2)
				if windows == nil then
					why(perr)
					next_step()
					return
				end
				settled = true
				apply_result(windows, nil, source)
			end)
			if not ok2 and not settled then
				why("无法发起额度请求: " .. tostring(err2))
				next_step()
			end
		end)
		if not ok and not settled then
			why("无法发起控制台请求: " .. tostring(err))
			next_step()
		end
	end

	-- Qianwen console: user info returns secToken, then the gateway takes
	-- both the Cookie and sec_token.
	local function fetch_qwen_cookie(cookie: string, source: string, nextAttempt: () -> ())
		local settled = false
		local function next_step()
			if settled then
				return
			end
			settled = true
			nextAttempt()
		end
		local baseHeaders = {
			Cookie = cookie,
			Accept = "application/json, text/plain, */*",
			Origin = QWEN.origin,
			Referer = QWEN.dashboard,
		}
		local ok, err = pcall(tern.fetch, QWEN.infoUrl, { headers = baseHeaders, timeout_ms = FETCH_TIMEOUT_MS }, function(res)
			if settled then
				return
			end
			if res.error then
				why("千问平台请求失败: " .. tostring(res.error))
				next_step()
				return
			end
			if res.status ~= 200 then
				why("千问平台返回 HTTP " .. tostring(res.status))
				next_step()
				return
			end
			local okd, info = pcall(tern.json.decode, tostring(res.body or ""))
			local secToken = nil
			if okd and type(info) == "table" and type(info.data) == "table" then
				secToken = info.data.secToken
			end
			if type(secToken) ~= "string" or secToken == "" then
				why("千问平台没有返回 secToken，Cookie 可能已过期")
				next_step()
				return
			end
			local params = tern.json.encode({
				Api = USAGE_API,
				V = "1.0",
				Data = { cornerstoneParam = QWEN.cornerstone },
			})
			local body = "product=sfm_bailian&action=BroadScopeAspnGateway&region=cn-beijing&sec_token=" .. url_encode(secToken) .. "&params=" .. url_encode(params)
			local headers = {
				Cookie = cookie,
				Accept = "application/json, text/plain, */*",
				["Content-Type"] = "application/x-www-form-urlencoded",
				Origin = QWEN.origin,
				Referer = QWEN.dashboard,
				["X-Requested-With"] = "XMLHttpRequest",
			}
			local ok2, err2 = pcall(tern.fetch, QWEN.usageUrl, {
				method = "POST",
				headers = headers,
				body = body,
				timeout_ms = FETCH_TIMEOUT_MS,
			}, function(res2)
				if settled then
					return
				end
				local windows, perr = parse_response(res2)
				if windows == nil then
					why(perr)
					next_step()
					return
				end
				settled = true
				apply_result(windows, nil, source)
			end)
			if not ok2 and not settled then
				why("无法发起额度请求: " .. tostring(err2))
				next_step()
			end
		end)
		if not ok and not settled then
			why("无法发起千问平台请求: " .. tostring(err))
			next_step()
		end
	end

	-- Qianwen CLI: exchange the management token for a CLI access token, then
	-- query the CLI gateway (best-effort subscription lookup for the plan).
	local function fetch_qwen_token(token: string, source: string, nextAttempt: () -> ())
		local settled = false
		local function next_step()
			if settled then
				return
			end
			settled = true
			nextAttempt()
		end
		local tokenBody = '{"product":"ModelStudioRegional","action":"GenerateCLIAccessToken","region":"cn-beijing","params":{},"version":"2026-02-10"}'
		local ok, err = pcall(tern.fetch, QWEN.cliTokenUrl, {
			method = "POST",
			headers = {
				Authorization = "Bearer " .. token,
				Accept = "application/json",
				["Content-Type"] = "application/json",
			},
			body = tokenBody,
			timeout_ms = FETCH_TIMEOUT_MS,
		}, function(res)
			if settled then
				return
			end
			if res.error then
				why("换取 CLI 令牌失败: " .. tostring(res.error))
				next_step()
				return
			end
			if res.status ~= 200 then
				why("换取 CLI 令牌返回 HTTP " .. tostring(res.status))
				next_step()
				return
			end
			local okd, data = pcall(tern.json.decode, tostring(res.body or ""))
			local cliToken = nil
			if okd and type(data) == "table" and type(data.data) == "table" then
				cliToken = data.data.cliAccessToken
			end
			if type(cliToken) ~= "string" or cliToken == "" then
				why("管理令牌可能已过期，请重新运行 login.py 授权")
				next_step()
				return
			end
			local headers = {
				Authorization = "Bearer " .. cliToken,
				Accept = "application/json",
				["Content-Type"] = "application/x-www-form-urlencoded",
			}
			local params = tern.json.encode({
				Api = USAGE_API,
				V = "1.0",
				Data = { cornerstoneParam = QWEN.cornerstone },
			})
			local body = "region=cn-beijing&params=" .. url_encode(params)
			local ok2, err2 = pcall(tern.fetch, QWEN.cliUsageUrl, {
				method = "POST",
				headers = headers,
				body = body,
				timeout_ms = FETCH_TIMEOUT_MS,
			}, function(res2)
				if settled then
					return
				end
				local windows, perr = parse_response(res2)
				if windows == nil then
					why(perr)
					next_step()
					return
				end
				settled = true
				local function use_plan(plan: string?)
					apply_result(windows, plan, source)
				end
				local subParams = tern.json.encode({
					Api = SUBSCRIPTION_API,
					V = "1.0",
					Data = {
						commodityCode = "sfm_tokenplansolo_public_cn",
						cornerstoneParam = QWEN.cornerstone,
					},
				})
				local subBody = "region=cn-beijing&params=" .. url_encode(subParams)
				local subOk, _ = pcall(tern.fetch, QWEN.cliSubscriptionUrl, {
					method = "POST",
					headers = headers,
					body = subBody,
					timeout_ms = FETCH_TIMEOUT_MS,
				}, function(res3)
					local plan = nil
					if res3 and not res3.error and res3.status == 200 then
						local okd3, d3 = pcall(tern.json.decode, tostring(res3.body or ""))
						if okd3 and type(d3) == "table" and type(d3.data) == "table" then
							local sub = unwrap(d3.data)
							if type(sub) == "table" then
								plan = plan_name(sub.specCode)
							end
						end
					end
					use_plan(plan)
				end)
				if not subOk then
					use_plan(nil)
				end
			end)
			if not ok2 and not settled then
				why("无法发起额度请求: " .. tostring(err2))
				next_step()
			end
		end)
		if not ok and not settled then
			why("无法发起 CLI 令牌请求: " .. tostring(err))
			next_step()
		end
	end

	local function attempt(index: number)
		if index > #list then
			fail(lastError)
			return
		end
		local c = list[index]
		local function nextAttempt()
			attempt(index + 1)
		end
		if c.kind == "cookie" then
			if c.site == "qianwen" then
				fetch_qwen_cookie(c.cookie, c.source, nextAttempt)
			else
				fetch_bailian_cookie(c.cookie, c.source, nextAttempt)
			end
			return
		end
		if c.kind == "qwen_token" then
			fetch_qwen_token(c.token, c.source, nextAttempt)
			return
		end
		local settled = false
		local ok, err = pcall(tern.process.run, { omp_bin(), "token", c.provider, "--raw" }, {
			timeout_ms = TOKEN_TIMEOUT_MS,
		}, function(result)
			if settled then
				return
			end
			settled = true
			if result.status ~= 0 then
				if not reasonKept then
					lastError = "omp 未注册 " .. c.provider
				end
				nextAttempt()
				return
			end
			local okd, cred = pcall(tern.json.decode, tostring(result.stdout or ""))
			if not okd or type(cred) ~= "table" or type(cred.cookie) ~= "string" or trim(cred.cookie) == "" then
				why("omp 的 " .. c.provider .. " 凭据里没有控制台 Cookie")
				nextAttempt()
				return
			end
			fetch_bailian_cookie(cred.cookie, "omp:" .. c.provider, nextAttempt)
		end)
		if not ok and not settled then
			why("无法读取 omp 凭据: " .. tostring(err))
			nextAttempt()
		end
	end

	attempt(1)
end

tern.chrome.widget("quota", {
	name = "百炼额度",
	description = "阿里云百炼 / 千问平台 Token Plan 订阅额度：各窗口剩余百分比、额度与重置时间",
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
