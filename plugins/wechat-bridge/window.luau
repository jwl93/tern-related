--!nonstrict
-- Offers the WeChat ClawBot bridge widget. The bridge project writes binding
-- and heartbeat JSON under its .state directory; this half polls those files
-- locally and refreshes the widget when the snapshot changes. It never reads
-- account.json, which contains the WeChat login token.

local widget = require("./widget")

local REFRESH_CHECK_MS = 1000
local HEARTBEAT_STALE_MS = 15000
local MAX_JSON_BYTES = 256 * 1024

local STATE_DIR = (function()
	local ok, value = pcall(tern.getenv, "WECHAT_BRIDGE_STATE_DIR")
	if ok and type(value) == "string" and value ~= "" then
		return value
	end
	local home = tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""
	if home ~= "" then
		return home .. "/.wechat-clawbot-bridge/.state"
	end
	if tern.plugin and type(tern.plugin.data) == "string" and tern.plugin.data ~= "" then
		return tern.plugin.data .. "/state"
	end
	return ".state"
end)()

local snapshot: any = {}
local snapshotKeyNow = ""

local function readJson(name: string): any
	local ok, text = pcall(tern.fs.read, STATE_DIR .. "/" .. name, MAX_JSON_BYTES)
	if not ok or type(text) ~= "string" or text == "" then
		return nil
	end
	local okDecode, data = pcall(tern.json.decode, text)
	if not okDecode or type(data) ~= "table" then
		return nil
	end
	return data
end

local function loadSnapshot(): any
	local nowMs = os.time() * 1000
	local rawConfig = readJson("bridge.json")
	local rawState = readJson("bridge-state.json")
	local rawHeartbeat = readJson("heartbeat.json")

	-- heartbeat.json carries botId/userId and never contains the login token.
	local account = nil
	if type(rawHeartbeat) == "table" and (rawHeartbeat.botId ~= nil or rawHeartbeat.userId ~= nil) then
		account = {
			botId = tostring(rawHeartbeat.botId or ""),
			userId = tostring(rawHeartbeat.userId or ""),
		}
	end

	local config = nil
	if type(rawConfig) == "table" then
		config = {
			sessionId = if rawConfig.sessionId ~= nil then tostring(rawConfig.sessionId) else nil,
			pane = rawConfig.pane,
		}
	end

	local state = nil
	if type(rawState) == "table" then
		local seen = if type(rawState.seenIds) == "table" then #rawState.seenIds else 0
		local contexts = if type(rawState.contexts) == "table" then next(rawState.contexts) and (function()
			local count = 0
			for _ in pairs(rawState.contexts) do
				count += 1
			end
			return count
		end)() or 0 else 0
		state = { seen = seen, contexts = contexts }
	end

	local heartbeat = nil
	if type(rawHeartbeat) == "table" then
		heartbeat = {
			pid = rawHeartbeat.pid,
			running = rawHeartbeat.running,
			startedAt = rawHeartbeat.startedAt,
			updatedAt = rawHeartbeat.updatedAt,
			sessionId = if rawHeartbeat.sessionId ~= nil then tostring(rawHeartbeat.sessionId) else nil,
			pane = rawHeartbeat.pane,
			sessionTitle = if rawHeartbeat.sessionTitle ~= nil then tostring(rawHeartbeat.sessionTitle) else "",
			cwd = if rawHeartbeat.cwd ~= nil then tostring(rawHeartbeat.cwd) else "",
			sessionIdle = rawHeartbeat.sessionIdle == true,
			queueLength = rawHeartbeat.queueLength or 0,
			pending = rawHeartbeat.pending,
			inboundCount = rawHeartbeat.inboundCount or 0,
			replyCount = rawHeartbeat.replyCount or 0,
			lastInboundAt = rawHeartbeat.lastInboundAt or 0,
			lastInboundChars = rawHeartbeat.lastInboundChars or 0,
			lastInjectedAt = rawHeartbeat.lastInjectedAt or 0,
			lastReplyAt = rawHeartbeat.lastReplyAt or 0,
			lastPollAt = rawHeartbeat.lastPollAt or 0,
			lastPollError = if rawHeartbeat.lastPollError ~= nil then tostring(rawHeartbeat.lastPollError) else "",
			lastError = if rawHeartbeat.lastError ~= nil then tostring(rawHeartbeat.lastError) else "",
		}
	end

	local updatedAt = if heartbeat ~= nil then tonumber(heartbeat.updatedAt) or 0 else 0
	local online = heartbeat ~= nil and heartbeat.running ~= false and (nowMs - updatedAt) < HEARTBEAT_STALE_MS
	local bound = account ~= nil and account.botId ~= ""

	return {
		now = nowMs,
		account = account,
		config = config,
		state = state,
		heartbeat = heartbeat,
		bound = bound,
		online = online,
	}
end

local function snapshotKey(s: any): string
	if type(s) ~= "table" then
		return ""
	end
	local hb = if type(s.heartbeat) == "table" then s.heartbeat else {}
	local pending = if type(hb.pending) == "table" then hb.pending else {}
	local acct = if type(s.account) == "table" then s.account else {}
	local cfg = if type(s.config) == "table" then s.config else {}
	local st = if type(s.state) == "table" then s.state else {}
	return table.concat({
		tostring(s.bound),
		tostring(s.online),
		tostring(acct.botId or ""),
		tostring(acct.userId or ""),
		tostring(cfg.sessionId or ""),
		tostring(cfg.pane or ""),
		tostring(hb.pid or ""),
		tostring(hb.running),
		tostring(hb.startedAt or ""),
		tostring(hb.sessionIdle),
		tostring(hb.queueLength or 0),
		tostring(pending.chars or 0),
		tostring(pending.userSeen),
		tostring(pending.replyReady),
		tostring(hb.inboundCount or 0),
		tostring(hb.replyCount or 0),
		tostring(hb.lastInboundAt or 0),
		tostring(hb.lastInjectedAt or 0),
		tostring(hb.lastReplyAt or 0),
		tostring(hb.lastPollAt or 0),
		tostring(hb.lastPollError or ""),
		tostring(hb.sessionTitle or ""),
		tostring(st.seen or 0),
		tostring(st.contexts or 0),
	}, "|")
end

local function update()
	snapshot = loadSnapshot()
	local key = snapshotKey(snapshot)
	if key ~= snapshotKeyNow then
		snapshotKeyNow = key
		tern.chrome.refresh()
	end
end

local function tick()
	update()
	tern.timer(REFRESH_CHECK_MS, tick)
end

tern.chrome.widget("binding", {
	name = "微信 ClawBot",
	description = "微信 ClawBot ↔ 当前 omp 会话的绑定关系与桥接状态",
	icon = "message",
	styles = { "text" },
	render = function()
		return widget.build(snapshot)
	end,
})

tern.timer(0, tick)
