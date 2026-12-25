--!nonstrict
-- UI entry for the floating omp commands panel. Receives serializable models
-- from window.luau and keeps a keyed node tree: a header and ten fixed rows.

local MAX_ROWS = 10

local GLYPH = {
	ok = "✓",
	run = "●",
	err = "✗",
	dim = "–",
}

local STATE_LABEL = {
	working = "处理中",
	waiting_input = "等待输入",
	idle = "空闲",
	exited = "已结束",
}

local function build(ui)
	ui.el("hud", "", "div")
	ui.classes("hud", "hud hidden")

	ui.el("head", "hud", "div")
	ui.classes("head", "hud-head")
	ui.bind("head", "click")
	ui.el("hud-title", "head", "span")
	ui.classes("hud-title", "hud-title")
	ui.text("hud-title", "omp 命令")
	ui.el("hud-state", "head", "span")
	ui.classes("hud-state", "hud-state")
	ui.el("hud-toggle", "head", "span")
	ui.classes("hud-toggle", "hud-toggle")

	ui.el("rows", "hud", "div")
	ui.classes("rows", "hud-rows")
	for i = 1, MAX_ROWS do
		local row = "r" .. i
		ui.el(row, "rows", "div")
		ui.classes(row, "hud-row hidden")
		ui.el(row .. "-st", row, "span")
		ui.classes(row .. "-st", "hud-st")
		ui.el(row .. "-at", row, "span")
		ui.classes(row .. "-at", "hud-at")
		ui.el(row .. "-cmd", row, "span")
		ui.classes(row .. "-cmd", "hud-cmd")
		ui.el(row .. "-took", row, "span")
		ui.classes(row .. "-took", "hud-took")
	end
end

local function apply(ui, model)
	local visible = type(model) == "table" and model.visible == true
	if not visible then
		ui.classes("hud", "hud hidden")
		return
	end
	local collapsed = model.collapsed == true
	ui.classes("hud", if collapsed then "hud collapsed" else "hud")
	local state = if type(model.state) == "string" then model.state else ""
	local label = STATE_LABEL[state] or state
	local total = tonumber(model.total) or 0
	ui.text("hud-state", if label ~= "" then label .. " · " .. tostring(total) .. " 条" else tostring(total) .. " 条")
	ui.text("hud-toggle", if collapsed then "▸" else "▾")
	ui.attr("head", "title", if collapsed then "展开 omp 命令面板" else "收起 omp 命令面板")

	local rows = if type(model.rows) == "table" then model.rows else {}
	for i = 1, MAX_ROWS do
		local key = "r" .. i
		local row = rows[i]
		if type(row) == "table" then
			local tone = if type(row.tone) == "string" then row.tone else "ok"
			ui.classes(key, "hud-row tone-" .. tone)
			ui.text(key .. "-st", GLYPH[tone] or "•")
			ui.text(key .. "-at", tostring(row.at or ""))
			ui.text(key .. "-cmd", tostring(row.text or ""))
			ui.text(key .. "-took", tostring(row.took or ""))
		else
			ui.classes(key, "hud-row hidden")
			ui.text(key .. "-at", "")
			ui.text(key .. "-cmd", "")
			ui.text(key .. "-took", "")
		end
	end
end

return {
	mount = function(ui, model)
		build(ui)
		apply(ui, model)
	end,
	update = function(ui, model)
		apply(ui, model)
	end,
}
