--!nonstrict
-- UI entry for the left-docked thinking panel. Receives serializable models
-- from window.luau: a header with live state and up to four recent thinking
-- steps of the focused omp chat's current turn, newest first with start time
-- and duration.

local MAX_STEPS = 4

local function build(ui)
	ui.el("hud", "", "div")
	ui.classes("hud", "thk hidden")

	ui.el("head", "hud", "div")
	ui.classes("head", "thk-head")
	ui.bind("head", "click")
	ui.el("title", "head", "span")
	ui.classes("title", "thk-title")
	ui.text("title", "思考")
	ui.el("state", "head", "span")
	ui.classes("state", "thk-state")
	ui.el("toggle", "head", "span")
	ui.classes("toggle", "thk-toggle")

	ui.el("grip", "hud", "div")
	ui.classes("grip", "thk-grip")
	ui.attr("grip", "title", "拖动调整高度，双击恢复默认")
	for _, name in ipairs({ "pointerdown", "pointermove", "pointerup", "pointercancel", "dblclick" }) do
		ui.bind("grip", name)
	end

	ui.el("body", "hud", "div")
	ui.classes("body", "thk-body")
	for i = 1, MAX_STEPS do
		local row = "s" .. i
		ui.el(row, "body", "div")
		ui.classes(row, "thk-step hidden")
		ui.el(row .. "-head", row, "div")
		ui.classes(row .. "-head", "thk-step-head")
		ui.el(row .. "-dot", row .. "-head", "span")
		ui.classes(row .. "-dot", "thk-dot")
		ui.el(row .. "-at", row .. "-head", "span")
		ui.classes(row .. "-at", "thk-at")
		ui.el(row .. "-label", row .. "-head", "span")
		ui.classes(row .. "-label", "thk-label")
		ui.el(row .. "-took", row .. "-head", "span")
		ui.classes(row .. "-took", "thk-took")
		ui.el(row .. "-text", row, "div")
		ui.classes(row .. "-text", "thk-step-text")
	end
end

local function apply(ui, model)
	local visible = type(model) == "table" and model.visible == true
	if not visible then
		ui.classes("hud", "thk hidden")
		return
	end
	local collapsed = model.collapsed == true
	ui.classes("hud", if collapsed then "thk collapsed" else "thk")
	ui.text("state", tostring(model.status or ""))
	ui.text("toggle", if collapsed then "▸" else "▾")
	ui.attr("head", "title", if collapsed then "展开思考面板" else "收起思考面板")

	local steps = if type(model.steps) == "table" then model.steps else {}
	for i = 1, MAX_STEPS do
		local key = "s" .. i
		local step = steps[i]
		if type(step) == "table" then
			local live = step.live == true
			ui.classes(key, if live then "thk-step live" else "thk-step")
			ui.text(key .. "-at", tostring(step.at or ""))
			ui.text(key .. "-label", tostring(step.label or ""))
			ui.text(key .. "-took", tostring(step.took or ""))
			ui.text(key .. "-text", tostring(step.text or ""))
		else
			ui.classes(key, "thk-step hidden")
			ui.text(key .. "-at", "")
			ui.text(key .. "-label", "")
			ui.text(key .. "-took", "")
			ui.text(key .. "-text", "")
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
