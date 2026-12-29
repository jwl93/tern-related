--!nonstrict
-- Show the Bailian widget only while the focused pane is an agent billing a
-- Bailian Token Plan provider (`alibaba-token-plan`, including GLM or DeepSeek
-- served through it). The host half polls the console gateway into `tern.kv`;
-- this half overrides the host's widget view in this window and refreshes it
-- when the snapshot or the focused agent's provider changes.

local widget = require("./widget")

local REFRESH_CHECK_MS = 1000
local MODEL_MATCH = "qwen"
local PROVIDER_MATCH = "alibaba"
local PROVIDER_CACHE_MS = 15000

local snapshot: any = tern.kv.get("snapshot")
local show = false
local provider_cache: { [string]: any } = {}
local provider_pending: { [string]: boolean } = {}
local refresh_now: (any) -> ()

local function python_bin(): string
	local env = tern.getenv("PYTHON_BIN")
	if type(env) == "string" and env ~= "" then
		return env
	end
	if tern.runtime and tostring(tern.runtime.os or "") == "windows" then
		return "python"
	end
	if tern.fs.exists("/usr/bin/python3") then
		return "/usr/bin/python3"
	end
	return "python3"
end

local function plugin_dir(): string
	if tern.plugin and type(tern.plugin.dir) == "string" then
		return tern.plugin.dir
	end
	return "."
end

local function snapshotKey(s): string
	if type(s) ~= "table" then
		return ""
	end
	local windows = if type(s.windows) == "table" then s.windows else {}
	local parts = {
		tostring(s.updatedAt or ""),
		tostring(s.error or ""),
		tostring(#windows),
	}
	for _, w in ipairs(windows) do
		if type(w) == "table" then
			table.insert(parts, table.concat({
				tostring(w.id or ""),
				tostring(w.remaining or ""),
				tostring(w.resetAt or ""),
			}, ":"))
		end
	end
	return table.concat(parts, "|")
end

local snapshotKeyNow = snapshotKey(snapshot)

local function isBailianName(model: any): boolean
	return type(model) == "string"
		and string.find(string.lower(model), MODEL_MATCH, 1, true) ~= nil
end

local function isBailianProvider(provider: any): boolean
	return type(provider) == "string"
		and string.find(string.lower(provider), PROVIDER_MATCH, 1, true) ~= nil
end

-- The agent row only carries the model's display label, which cannot tell
-- alibaba-token-plan/glm-5.4 apart from zai/glm-5.4. Read the omp session
-- file's newest provider in a helper process and cache it.
local function providerFor(agent, cx): any
	local file = agent.omp_session_file
	if type(file) ~= "string" or file == "" then
		return nil
	end
	local label = tostring(agent.model or "")
	local entry = provider_cache[file]
	local now = tern.now()
	local stale = entry == nil
		or entry.label ~= label
		or entry.stale == true
		or (now - entry.at) > PROVIDER_CACHE_MS
	if stale and not provider_pending[file] then
		if entry == nil then
			entry = { at = 0, provider = "", model = "", label = label, stale = true }
			provider_cache[file] = entry
		end
		provider_pending[file] = true
		local ok = pcall(tern.process.run, { python_bin(), plugin_dir() .. "/provider.py", file }, {
			timeout_ms = 3000,
		}, function(result, rcx)
			provider_pending[file] = nil
			local provider, model = "", ""
			if type(result) == "table" and result.status == 0 then
				local okd, data = pcall(tern.json.decode, tostring(result.stdout or ""))
				if okd and type(data) == "table" then
					provider = tostring(data.provider or "")
					model = tostring(data.model or "")
				end
			end
			provider_cache[file] = { at = tern.now(), provider = provider, model = model, label = label, stale = false }
			if refresh_now ~= nil then
				refresh_now(rcx or cx)
			end
		end)
		if not ok then
			provider_pending[file] = nil
		end
	end
	return entry
end

local function focusedIsBailian(cx): boolean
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
			local entry = providerFor(agent, cx)
			if entry ~= nil and type(entry.provider) == "string" and entry.provider ~= "" then
				return isBailianProvider(entry.provider)
			end
			return isBailianName(agent.model)
		end
	end
	return false
end

refresh_now = function(cx)
	if cx == nil then
		return
	end
	local okSnap, snap = pcall(tern.kv.get, "snapshot")
	if okSnap and type(snap) == "table" then
		snapshot = snap
	end
	local key = snapshotKey(snapshot)
	local nowShow = focusedIsBailian(cx)
	if nowShow ~= show or key ~= snapshotKeyNow then
		show = nowShow
		snapshotKeyNow = key
		tern.chrome.refresh()
	end
end

local function update(cx)
	refresh_now(cx)
end

local function mark_stale()
	for _, entry in pairs(provider_cache) do
		entry.stale = true
	end
end

local function tick(cx)
	update(cx)
	tern.timer(REFRESH_CHECK_MS, tick)
end

tern.chrome.widget("quota", {
	name = "百炼额度",
	description = "使用阿里云百炼 Token Plan 的模型（如 alibaba-token-plan 下的 Qwen、GLM、DeepSeek）时显示订阅额度：各窗口剩余百分比与重置时间",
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
	mark_stale()
	update(cx)
end)
tern.on("agent_state", function(_ev, cx)
	mark_stale()
	update(cx)
end)
tern.on("agent_finished", function(_ev, cx)
	mark_stale()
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
