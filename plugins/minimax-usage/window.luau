--!nonstrict
-- Show the MiniMax widget only while the focused pane is an agent using a
-- MiniMax model. The host half polls the quota into `tern.kv`; this half
-- overrides the host's widget view in this window and refreshes it when the
-- snapshot or the focused agent's model changes.

local widget = require("./widget")

local REFRESH_CHECK_MS = 1000
local MODEL_MATCH = "minimax"

local snapshot: any = tern.kv.get("snapshot")
local show = false

local function snapshotKey(s): string
	if type(s) ~= "table" then
		return ""
	end
	local models = if type(s.models) == "table" then s.models else {}
	local parts = {
		tostring(s.updatedAt or ""),
		tostring(s.base or ""),
		tostring(s.source or ""),
		tostring(s.error or ""),
		tostring(#models),
	}
	for _, m in ipairs(models) do
		if type(m) == "table" then
			table.insert(parts, table.concat({
				tostring(m.name or ""),
				tostring(m.intervalRemaining or ""),
				tostring(m.weeklyRemaining or ""),
				tostring(m.intervalStatus or ""),
				tostring(m.weeklyStatus or ""),
			}, ":"))
		end
	end
	return table.concat(parts, "|")
end

local snapshotKeyNow = snapshotKey(snapshot)

local function isMiniMax(model: any): boolean
	return type(model) == "string"
		and string.find(string.lower(model), MODEL_MATCH, 1, true) ~= nil
end

local function focusedIsMiniMax(cx): boolean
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
			return isMiniMax(agent.model)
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
	local nowShow = focusedIsMiniMax(cx)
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

tern.chrome.widget("quota", {
	name = "MiniMax 额度",
	description = "使用 MiniMax 模型时显示 Token Plan 订阅额度：本期与本周剩余百分比、重置时间",
	icon = "chart",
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
