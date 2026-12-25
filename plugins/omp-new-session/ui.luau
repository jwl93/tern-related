--!nonstrict
-- UI entry for the omp composer "new session" button. The window half places
-- it beside omp's send button and reports whether it is shown and enabled.

local function apply(ui, model)
	model = if type(model) == "table" then model else {}
	local visible = model.visible == true
	local enabled = model.enabled == true
	local classes = "ons-btn"
	if enabled then
		classes = classes .. " ready"
	else
		classes = classes .. " disabled"
	end
	if not visible then
		classes = classes .. " hidden"
	end
	ui.classes("btn", classes)
	ui.attr("btn", "title", if enabled then "在新会话发送当前输入（继承当前会话上下文，不影响当前会话）" else "没有可发送的内容")
	ui.attr("btn", "aria-label", "在新会话发送当前输入")
end

return {
	mount = function(ui, model)
		ui.el("btn", "", "div")
		ui.classes("btn", "ons-btn hidden")
		ui.attr("btn", "role", "button")
		ui.text("btn", "新会话")
		ui.bind("btn", "click")
		apply(ui, model)
	end,
	update = function(ui, model)
		apply(ui, model)
	end,
}
