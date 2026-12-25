--!nonstrict
-- UI entry for the floating executed-commands panel. Receives serializable
-- models from window.luau and keeps a keyed node tree: a header, an optional
-- todo checklist, and ten fixed command rows.

local MAX_ROWS = 10
local MAX_TODO_ROWS = 24

local GLYPH = {
	ok = "✓",
	run = "●",
	err = "✗",
	dim = "–",
}

local TODO_GLYPH = {
	pending = "○",
	active = "●",
	done = "✓",
	dropped = "–",
	blocked = "!",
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
	ui.text("hud-title", "执行命令")
	ui.el("hud-state", "head", "span")
	ui.classes("hud-state", "hud-state")
	ui.el("hud-toggle", "head", "span")
	ui.classes("hud-toggle", "hud-toggle")

	ui.el("todo", "hud", "div")
	ui.classes("todo", "hud-todo hidden")
	ui.el("todo-head", "todo", "div")
	ui.classes("todo-head", "hud-todo-head")
	ui.el("todo-title", "todo-head", "span")
	ui.classes("todo-title", "hud-todo-title")
	ui.text("todo-title", "任务")
	ui.el("todo-prog", "todo-head", "span")
	ui.classes("todo-prog", "hud-todo-prog")
	ui.el("todo-list", "todo", "div")
	ui.classes("todo-list", "hud-todo-list")
	for i = 1, MAX_TODO_ROWS do
		local row = "t" .. i
		ui.el(row, "todo-list", "div")
		ui.classes(row, "hud-trow hidden")
		ui.el(row .. "-g", row, "span")
		ui.classes(row .. "-g", "hud-tglyph")
		ui.el(row .. "-t", row, "span")
		ui.classes(row .. "-t", "hud-ttext")
		ui.el(row .. "-p", row, "span")
		ui.classes(row .. "-p", "hud-tprog")
	end

	ui.el("grip", "hud", "div")
	ui.classes("grip", "hud-grip")
	ui.attr("grip", "title", "拖动调整高度，双击恢复默认")
	for _, name in ipairs({ "pointerdown", "pointermove", "pointerup", "pointercancel", "dblclick" }) do
		ui.bind("grip", name)
	end

	ui.el("rows", "hud", "div")
	ui.classes("rows", "hud-rows")
	for i = 1, MAX_ROWS do
		local row = "r" .. i
		ui.el(row, "rows", "div")
		ui.classes(row, "hud-row hidden")
		ui.el(row .. "-head", row, "div")
		ui.classes(row .. "-head", "hud-row-head")
		ui.el(row .. "-st", row .. "-head", "span")
		ui.classes(row .. "-st", "hud-st")
		ui.el(row .. "-at", row .. "-head", "span")
		ui.classes(row .. "-at", "hud-at")
		ui.el(row .. "-task", row .. "-head", "span")
		ui.classes(row .. "-task", "hud-task hidden")
		ui.el(row .. "-took", row .. "-head", "span")
		ui.classes(row .. "-took", "hud-took")
		ui.el(row .. "-cmd", row, "div")
		ui.classes(row .. "-cmd", "hud-cmd")
	end
end

local function apply_todo(ui, model)
	local todo = if type(model.todo) == "table" then model.todo else nil
	local todo_rows = if todo ~= nil and type(todo.rows) == "table" then todo.rows else {}
	if todo == nil or #todo_rows == 0 then
		ui.classes("todo", "hud-todo hidden")
		ui.text("todo-prog", "")
		for i = 1, MAX_TODO_ROWS do
			ui.classes("t" .. i, "hud-trow hidden")
		end
		return
	end
	ui.classes("todo", "hud-todo")
	ui.text("todo-prog", tostring(tonumber(todo.done) or 0) .. "/" .. tostring(tonumber(todo.total) or 0))
	for i = 1, MAX_TODO_ROWS do
		local key = "t" .. i
		local item = todo_rows[i]
		if type(item) == "table" then
			local kind = tostring(item.kind or "item")
			local status = tostring(item.status or "")
			local glyph = TODO_GLYPH[status] or "○"
			if kind == "phase" then
				glyph = ""
			elseif kind == "more" then
				glyph = "…"
			end
			local classes = "hud-trow " .. kind
			if kind == "item" and status ~= "" then
				classes = classes .. " " .. status
			end
			ui.classes(key, classes)
			ui.text(key .. "-g", glyph)
			ui.text(key .. "-t", tostring(item.text or ""))
			ui.attr(key .. "-t", "title", tostring(item.text or ""))
			ui.text(key .. "-p", tostring(item.prog or ""))
		else
			ui.classes(key, "hud-trow hidden")
			ui.text(key .. "-g", "")
			ui.text(key .. "-t", "")
			ui.text(key .. "-p", "")
		end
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
	ui.attr("head", "title", if collapsed then "展开执行命令面板" else "收起执行命令面板")

	apply_todo(ui, model)

	local rows = if type(model.rows) == "table" then model.rows else {}
	for i = 1, MAX_ROWS do
		local key = "r" .. i
		local row = rows[i]
		if type(row) == "table" then
			local tone = if type(row.tone) == "string" then row.tone else "ok"
			ui.classes(key, "hud-row tone-" .. tone)
			ui.text(key .. "-st", GLYPH[tone] or "•")
			ui.text(key .. "-at", tostring(row.at or ""))
			local task = tostring(row.task or "")
			ui.text(key .. "-task", task)
			ui.attr(key .. "-task", "title", tostring(row.task_title or ""))
			local task_class = "hud-task hidden"
			if task ~= "" then
				task_class = "hud-task"
			end
			ui.classes(key .. "-task", task_class)
			ui.text(key .. "-cmd", tostring(row.text or ""))
			ui.text(key .. "-took", tostring(row.took or ""))
		else
			ui.classes(key, "hud-row hidden")
			ui.text(key .. "-st", "")
			ui.text(key .. "-at", "")
			ui.text(key .. "-task", "")
			ui.classes(key .. "-task", "hud-task hidden")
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
