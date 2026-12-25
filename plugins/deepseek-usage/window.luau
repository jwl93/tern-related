--!nonstrict
-- Show the DeepSeek widget only while the focused pane is an agent using a
-- DeepSeek model. The host half polls the balance and local omp usage into
-- `tern.kv`; this half overrides the host's widget view in this window and
-- refreshes it when the snapshot or the focused agent's model changes.

local widget = require("./widget")

local REFRESH_CHECK_MS = 1000
local MODEL_MATCH = "deepseek"

local snapshot: any = tern.kv.get("snapshot")
local show = false

local function snapshotKey(s): string
	if type(s) ~= "table" then
		return ""
	end
	local p = if type(s.pricing) == "table" then s.pricing else {}
	return table.concat({
		tostring(s.updatedAt or ""),
		tostring(s.balance or ""),
		tostring(s.requests or ""),
		tostring(s.input or ""),
		tostring(s.output or ""),
		tostring(s.cacheRead or ""),
		tostring(s.cost or ""),
		tostring(s.balanceError or ""),
		tostring(s.usageError or ""),
		tostring(p.period or ""),
		tostring(p.nextAt or ""),
		tostring(p.nextInMinutes or ""),
	}, "|")
end

local snapshotKeyNow = snapshotKey(snapshot)

local function isDeepSeek(model: any): boolean
	return type(model) == "string"
		and string.find(string.lower(model), MODEL_MATCH, 1, true) ~= nil
end

local function focusedIsDeepSeek(cx): boolean
	local pane = cx.session:focused()
	if pane == nil then
		return false
	end
	local ok, agents = pcall(function()
		return cx.agents:list()
	end)
	if not ok or type(agents) ~= "table" then
		return false
	end
	for _, agent in ipairs(agents) do
		if type(agent) == "table" and agent.pane == pane then
			return isDeepSeek(agent.model)
		end
	end
	return false
end

local function update(cx)
	local okSnap, snap = pcall(tern.kv.get, "snapshot")
	if okSnap and type(snap) == "table" then
		snapshot = snap
	end
	local key = snapshotKey(snapshot)
	local nowShow = focusedIsDeepSeek(cx)
	if nowShow ~= show or key ~= snapshotKeyNow then
		show = nowShow
		snapshotKeyNow = key
		tern.chrome.refresh()
	end
end

local function tick(cx)
	update(cx)
	tern.timer(REFRESH_CHECK_MS, tick)
end

tern.chrome.widget("balance", {
	name = "DeepSeek 额度",
	description = "使用 DeepSeek 模型时显示 API 余额、今日用量与计费时段",
	icon = "provider:deepseek",
	styles = { "text" },
	render = function()
		if not show then
			return nil
		end
		return widget.build(snapshot)
	end,
})

tern.on("window_start", function(cx)
	update(cx)
end)
tern.on("focus", function(_ev, cx)
	update(cx)
end)
tern.on("agent_state", function(_ev, cx)
	update(cx)
end)
tern.on("agent_finished", function(_ev, cx)
	update(cx)
end)
tern.on("title", function(_ev, cx)
	update(cx)
end)
tern.on("pane_created", function(_ev, cx)
	update(cx)
end)
tern.on("pane_closed", function(_ev, cx)
	update(cx)
end)

-- A zero-delay timer bootstraps `update` with a window cx at load; a reload
-- does not re-fire window_start for this plugin.
tern.timer(0, tick)
