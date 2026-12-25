--!nonstrict
-- UI entry for the tab-bar history entry. The window half places it left of
-- the tab strip and reports whether it is visible and whether the list is open.

local function apply(ui, model)
	model = if type(model) == "table" then model else {}
	local visible = model.visible == true
	local open = model.open == true
	local classes = "os-btn"
	if open then
		classes = classes .. " open"
	end
	if not visible then
		classes = classes .. " hidden"
	end
	ui.classes("root", classes)
	ui.attr("root", "title", "最近 omp 会话：恢复已关闭的标签页")
	ui.attr("root", "aria-label", "最近 omp 会话")
end

return {
	mount = function(ui, model)
		ui.el("root", "", "div")
		ui.classes("root", "os-btn hidden")
		ui.attr("root", "role", "button")
		ui.bind("root", "click")
		ui.el("icon", "root", "span")
		ui.classes("icon", "os-ico")
		ui.text("icon", "↺")
		ui.el("label", "root", "span")
		ui.classes("label", "os-label")
		ui.text("label", "历史")
		apply(ui, model)
	end,
	update = function(ui, model)
		apply(ui, model)
	end,
}
