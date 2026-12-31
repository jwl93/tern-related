--!nonstrict
-- Widget view for the WeChat ClawBot <-> omp bridge. Everything shown here is
-- built from the bridge's state files by window.luau; this module is pure.

local M = {}

-- 按字节上限截断并回退到 UTF-8 字符边界（Tern 1.0.8 起卡片文本要求合法 UTF-8）。
local function clip(s: any, max: number): string
	local text = tostring(if s == nil then "" else s)
	if #text <= max then
		return text
	end
	local cut = max - 3
	while cut > 0 do
		local b = string.byte(text, cut + 1)
		if b == nil or b < 0x80 or b >= 0xC0 then
			break
		end
		cut -= 1
	end
	if cut <= 0 then
		return "…"
	end
	return string.sub(text, 1, cut) .. "…"
end

local function shortId(s: any): string
	local text = tostring(if s == nil then "" else s)
	if text == "" then
		return "—"
	end
	if #text <= 30 then
		return text
	end
	return string.sub(text, 1, 14) .. "…" .. string.sub(text, -12)
end

local function fmtTime(ms: any): string
	local n = tonumber(ms)
	if n == nil or n <= 0 then
		return "—"
	end
	return os.date("%H:%M:%S", math.floor(n / 1000))
end

local function fmtUptime(startedAt: any, nowMs: any): string
	local start = tonumber(startedAt) or 0
	local now = tonumber(nowMs) or 0
	if start <= 0 or now < start then
		return "—"
	end
	local secs = math.floor((now - start) / 1000)
	if secs < 60 then
		return tostring(secs) .. " 秒"
	end
	if secs < 3600 then
		return tostring(math.floor(secs / 60)) .. " 分钟"
	end
	local hours = math.floor(secs / 3600)
	local mins = math.floor((secs % 3600) / 60)
	return tostring(hours) .. " 小时 " .. tostring(mins) .. " 分"
end

local function ompState(hb: any, pending: any): string
	if pending ~= nil then
		if pending.replyReady then
			return "回复待回传"
		end
		if pending.userSeen then
			return "处理中"
		end
		return "等待注入"
	end
	if hb ~= nil and hb.sessionIdle == true then
		return "空闲"
	end
	return "忙碌"
end

function M.build(snap: any): any
	if type(snap) ~= "table" then
		return nil
	end
	local account = snap.account
	local cfg = snap.config or {}
	local hb = snap.heartbeat
	local bound = snap.bound == true
	local online = snap.online == true
	local pending = if type(hb) == "table" and type(hb.pending) == "table" then hb.pending else nil
	local pollErr = if type(hb) == "table" and type(hb.lastPollError) == "string" then hb.lastPollError else ""
	local queue = if type(hb) == "table" then tonumber(hb.queueLength) or 0 else 0
	local inboundCount = if type(hb) == "table" then tonumber(hb.inboundCount) or 0 else 0

	local text = "微信未绑定"
	local tone = "muted"
	local value = 0
	if bound and not online then
		text = "ClawBot ↔ omp · 离线"
		tone = "warn"
	elseif bound and online and pollErr ~= "" then
		text = "ClawBot ↔ omp · 重试中"
		tone = "warn"
		value = 0.5
	elseif bound and online and pending ~= nil then
		text = "ClawBot ↔ omp · 处理中"
		tone = "accent"
		value = 1
	elseif bound and online and queue > 0 then
		text = "ClawBot ↔ omp · 排队 " .. tostring(queue)
		tone = "accent"
		value = 0.9
	elseif bound and online then
		text = "ClawBot ↔ omp · 在线"
		tone = "ok"
		value = 1
	end

	local rows: { any } = {}
	table.insert(rows, { heading = true, text = "绑定关系" })
	if not bound then
		table.insert(rows, { label = "微信 ClawBot", text = "未登录 / 未扫码", tone = "warn" })
		if cfg.sessionId then
			table.insert(rows, { label = "目标 omp 会话", text = shortId(cfg.sessionId) })
		end
		table.insert(rows, { label = "下一步", text = "在 wechat-clawbot-bridge 运行 npm run login" })
		return { text = text, tone = tone, value = value, card = rows }
	end

	local sessionId = cfg.sessionId or (if type(hb) == "table" then hb.sessionId else nil)
	local pane = cfg.pane or (if type(hb) == "table" then hb.pane else nil)
	local cwd = if type(hb) == "table" and type(hb.cwd) == "string" then hb.cwd else nil
	local title = if type(hb) == "table" and type(hb.sessionTitle) == "string" then hb.sessionTitle else ""

	table.insert(rows, { label = "关系", text = "微信 ClawBot ↔ 当前 omp 会话" })
	table.insert(rows, { label = "微信 ClawBot", text = shortId(account and account.botId), tone = if online then "ok" else nil })
	table.insert(rows, { label = "微信用户", text = shortId(account and account.userId) })
	if pane ~= nil then
		local paneText = "pane " .. tostring(pane)
		if cwd ~= nil and cwd ~= "" then
			paneText = paneText .. " · " .. clip(cwd, 48)
		end
		table.insert(rows, { label = "Tern 面板", text = paneText })
	end
	table.insert(rows, { label = "omp 会话", text = shortId(sessionId) })
	if title ~= "" then
		table.insert(rows, { label = "会话标题", text = clip(title, 80) })
	end

	table.insert(rows, { heading = true, text = "桥接状态" })
	local bridgeText = "未启动"
	local bridgeTone = "warn"
	if online then
		local pid = if hb ~= nil then tostring(hb.pid or "?") else "?"
		bridgeText = "在线 · PID " .. pid .. " · 运行 " .. fmtUptime(hb.startedAt, snap.now)
		bridgeTone = "ok"
	elseif type(hb) == "table" and hb.running == false then
		bridgeText = "已停止"
		bridgeTone = "error"
	elseif type(hb) == "table" then
		bridgeText = "心跳超时（离屏/已退出）"
		bridgeTone = "warn"
	end
	table.insert(rows, { label = "桥接进程", text = bridgeText, tone = bridgeTone })
	table.insert(rows, { label = "omp 状态", text = if online then ompState(hb, pending) else "—" })
	table.insert(rows, {
		label = "微信消息",
		text = string.format("已收 %d 条 · 待处理 %d", inboundCount, queue),
	})
	if online and pollErr ~= "" then
		table.insert(rows, { label = "长轮询", text = "错误：" .. clip(pollErr, 120), tone = "error" })
	else
		table.insert(rows, { label = "长轮询", text = if type(hb) == "table" then "正常 · " .. fmtTime(hb.lastPollAt) else "—" })
	end
	if type(hb) == "table" then
		local inbound = fmtTime(hb.lastInboundAt)
		if (tonumber(hb.lastInboundChars) or 0) > 0 then
			inbound = inbound .. " · " .. tostring(hb.lastInboundChars) .. " 字"
		end
		table.insert(rows, { label = "最近入站", text = inbound })
		table.insert(rows, { label = "最近注入", text = fmtTime(hb.lastInjectedAt) })
		table.insert(rows, { label = "最近回复", text = fmtTime(hb.lastReplyAt) })
		table.insert(rows, { label = "最近心跳", text = fmtTime(hb.updatedAt) })
	end

	return { text = text, tone = tone, value = value, card = rows }
end

return M
