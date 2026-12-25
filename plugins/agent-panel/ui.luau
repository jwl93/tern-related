--!nonstrict
-- UI entry for the multi-agent panel. Renders a compact left-side panel from
-- the window's model and reports clicks, field input and confirms back.

local rows: { [number]: string } = {}
local current: { [string]: string } = {}
local field_epoch: number = 0
local focused_row: number? = nil

local function build_new(ui)
	ui.el("new", "body", "div")
	ui.classes("new", "ap-new")
	ui.el("new-input", "new", "input")
	ui.classes("new-input", "ap-input")
	ui.attr("new-input", "placeholder", "描述任务，启动新智能体…")
	ui.attr("new-input", "aria-label", "描述任务，启动新智能体")
	ui.bind("new-input", "input")
	ui.bind("new-input", "submit")
	ui.el("new-send", "new", "div")
	ui.classes("new-send", "ap-btn ap-send")
	ui.text("new-send", "启动")
	ui.bind("new-send", "click")
end

local function build(ui)
	ui.el("root", "", "div")
	ui.classes("root", "ap-panel")

	ui.el("head", "root", "div")
	ui.classes("head", "ap-head")
	ui.bind("head", "click")
	ui.el("head-dot", "head", "span")
	ui.classes("head-dot", "ap-dot")
	ui.el("head-title", "head", "span")
	ui.classes("head-title", "ap-title")
	ui.el("head-count", "head", "span")
	ui.classes("head-count", "ap-count")
	ui.el("head-toggle", "head", "div")
	ui.classes("head-toggle", "ap-toggle")

	ui.el("body", "root", "div")
	ui.classes("body", "ap-body")

	ui.el("path", "body", "div")
	ui.classes("path", "ap-path")

	ui.el("list", "body", "div")
	ui.classes("list", "ap-list")

	ui.el("empty", "body", "div")
	ui.classes("empty", "ap-empty")
	ui.text("empty", "此标签暂无智能体")

	build_new(ui)

	ui.el("grip", "root", "div")
	ui.classes("grip", "ap-grip")
	ui.attr("grip", "title", "拖动调整高度，双击恢复默认")
	for _, name in ipairs({ "pointerdown", "pointermove", "pointerup", "pointercancel", "dblclick" }) do
		ui.bind("grip", name)
	end

	ui.el("wgrip", "", "div")
	ui.classes("wgrip", "ap-wgrip")
	ui.attr("wgrip", "title", "拖动调整左侧栏与聊天区宽度，双击恢复默认")
	for _, name in ipairs({ "pointerdown", "pointermove", "pointerup", "pointercancel", "dblclick" }) do
		ui.bind("wgrip", name)
	end

	ui.el("fgrip", "", "div")
	ui.classes("fgrip", "ap-fgrip")
	ui.attr("fgrip", "title", "左右拖动调整文件列表宽度，双击恢复默认")
	for _, name in ipairs({ "pointerdown", "pointermove", "pointerup", "pointercancel", "dblclick" }) do
		ui.bind("fgrip", name)
	end
end

local function create_row(ui, pane)
	local r = "a" .. tostring(pane)
	rows[pane] = r

	ui.el(r, "list", "div")
	ui.classes(r, "ap-agent")

	ui.el(r .. "-head", r, "div")
	ui.classes(r .. "-head", "ap-a-head")

	ui.el(r .. "-main", r .. "-head", "div")
	ui.classes(r .. "-main", "ap-a-main")
	ui.bind(r .. "-main", "click")

	ui.el(r .. "-dot", r .. "-main", "span")
	ui.classes(r .. "-dot", "ap-dot")

	ui.el(r .. "-name", r .. "-main", "span")
	ui.classes(r .. "-name", "ap-a-name")
	ui.bind(r .. "-name", "dblclick")

	ui.el(r .. "-state", r .. "-main", "span")
	ui.classes(r .. "-state", "ap-a-state")

	ui.el(r .. "-edit-input", r .. "-head", "input")
	ui.classes(r .. "-edit-input", "ap-input ap-a-input hidden")
	ui.attr(r .. "-edit-input", "placeholder", "智能体名称")
	ui.attr(r .. "-edit-input", "aria-label", "智能体名称")
	ui.bind(r .. "-edit-input", "input")
	ui.bind(r .. "-edit-input", "submit")
	ui.bind(r .. "-edit-input", "blur")
	ui.shortcut(r .. "-edit-input", "escape", "cancel_edit", { label = "取消重命名", category = "智能体面板" })

	ui.el(r .. "-edit", r .. "-head", "div")
	ui.classes(r .. "-edit", "ap-mini ap-edit")
	ui.text(r .. "-edit", "✎")
	ui.attr(r .. "-edit", "title", "重命名智能体")
	ui.attr(r .. "-edit", "aria-label", "重命名智能体")
	ui.bind(r .. "-edit", "click")

	ui.el(r .. "-interrupt", r .. "-head", "div")
	ui.classes(r .. "-interrupt", "ap-mini ap-interrupt hidden")
	ui.text(r .. "-interrupt", "中断")
	ui.attr(r .. "-interrupt", "title", "中断当前回合")
	ui.bind(r .. "-interrupt", "click")

	ui.el(r .. "-close", r .. "-head", "div")
	ui.classes(r .. "-close", "ap-mini ap-close")
	ui.text(r .. "-close", "×")
	ui.attr(r .. "-close", "title", "关闭智能体")
	ui.attr(r .. "-close", "aria-label", "关闭智能体")
	ui.bind(r .. "-close", "click")

	ui.el(r .. "-preview", r, "div")
	ui.classes(r .. "-preview", "ap-a-preview")
	ui.bind(r .. "-preview", "click")
	return r
end

local function sync_field(ui, key, value, force)
	if force or current[key] ~= value then
		current[key] = value
		ui.field(key, value)
	end
end

local function apply(ui, model)
	model = if type(model) == "table" then model else {}
	local collapsed = model.collapsed == true
	local classes = "ap-panel"
	if collapsed then
		classes = classes .. " collapsed"
	end
	if model.hidden == true then
		classes = classes .. " hidden"
	end
	ui.classes("root", classes)

	local project = tostring(model.project or "智能体")
	ui.text("head-title", project)
	local count = tonumber(model.count) or 0
	local active = tonumber(model.active_count) or 0
	local count_text = tostring(count)
	if active > 0 then
		count_text = tostring(active) .. "/" .. tostring(count)
	end
	ui.text("head-count", count_text)
	ui.text("head-toggle", if collapsed then "▸" else "▾")
	local path = tostring(model.path or "")
	ui.attr("head-title", "title", if path ~= "" then project .. " · " .. path else project)
	ui.attr("head-count", "title", "运行中的智能体 / 全部智能体")

	local overall = tostring(model.overall or "idle")
	ui.classes("head-dot", "ap-dot tone-" .. overall)

	ui.text("path", path)
	ui.attr("path", "title", path)

	local epoch = model.field_epoch
	if type(epoch) == "string" then
		epoch = tonumber(epoch)
	end
	local force_fields = type(epoch) == "number" and epoch ~= field_epoch
	if force_fields then
		field_epoch = epoch
	end

	if force_fields and tostring(model.new_draft or "") == "" then
		-- A field op sent while a submit handler is still running can be lost;
		-- rebuilding the cleared field guarantees it is empty on screen.
		ui.remove("new")
		current["new-input"] = nil
		build_new(ui)
	end

	local editing_num = tonumber(model.editing) or 0
	local editing = if editing_num > 0 then editing_num else nil
	local edit_value = tostring(model.edit_value or "")
	local focus_key: string? = nil

	local agents = if type(model.agents) == "table" then model.agents else {}
	local present: { [number]: boolean } = {}
	for _, a in ipairs(agents) do
		local pane = tonumber(a.pane)
		if pane ~= nil then
			present[pane] = true
			local r = rows[pane]
			if r == nil then
				r = create_row(ui, pane)
			end
			if editing == pane then
				focus_key = r .. "-edit-input"
			end
			local tone = tostring(a.tone or "idle")
			local classes = "ap-agent tone-" .. tone
			if a.unread then
				classes = classes .. " unread"
			end
			if a.active then
				classes = classes .. " active"
			end
			ui.classes(r, classes)
			ui.classes(r .. "-main", if editing == pane then "ap-a-main hidden" else "ap-a-main")
			ui.classes(
				r .. "-edit-input",
				if editing == pane then "ap-input ap-a-input" else "ap-input ap-a-input hidden"
			)
			ui.classes(r .. "-edit", if editing == pane then "ap-mini ap-edit hidden" else "ap-mini ap-edit")
			if editing == pane then
				sync_field(ui, r .. "-edit-input", edit_value, false)
			else
				current[r .. "-edit-input"] = nil
			end
			ui.text(r .. "-name", tostring(a.name or "agent"))
			ui.attr(r .. "-name", "title", tostring(a.meta or a.name or ""))
			ui.classes(r .. "-dot", "ap-dot tone-" .. tone)
			ui.text(r .. "-state", tostring(a.label or ""))
			ui.attr(r .. "-state", "title", tostring(a.label or ""))
			ui.text(r .. "-preview", tostring(a.preview or ""))
			ui.attr(r .. "-preview", "title", if a.has_preview then tostring(a.tooltip or a.preview or "") else "")

			ui.classes(
				r .. "-interrupt",
				if a.interruptible then "ap-mini ap-interrupt" else "ap-mini ap-interrupt hidden"
			)
		end
	end
	for pane, r in pairs(rows) do
		if not present[pane] then
			ui.remove(r)
			rows[pane] = nil
			current[r .. "-input"] = nil
			current[r .. "-edit-input"] = nil
		end
	end
	if focus_key ~= nil and focused_row ~= editing then
		focused_row = editing
		pcall(ui.focus, focus_key)
	elseif editing == nil then
		focused_row = nil
	end

	local has_agents = count > 0 and #agents > 0
	ui.classes("list", if has_agents then "ap-list" else "ap-list hidden")
	ui.classes("empty", if has_agents then "ap-empty hidden" else "ap-empty")

	local new_draft = tostring(model.new_draft or "")
	sync_field(ui, "new-input", new_draft, force_fields and new_draft == "")
	ui.classes("new-send", if model.can_start then "ap-btn ap-send" else "ap-btn ap-send disabled")
end

local function on_event(ui, ev)
	if type(ev) ~= "table" then
		return
	end
	local key = tostring(ev.key or "")
	local name = tostring(ev.ev or "")
	if name == "pointerdown" or name == "pointermove" or name == "pointerup" or name == "pointercancel" then
		ui.send(
			key,
			name,
			string.format("%.3f,%.3f,%s", tonumber(ev.clientX) or 0, tonumber(ev.clientY) or 0, tostring(ev.pointerId or ""))
		)
		return
	end
	if name == "input" then
		current[key] = tostring(ev.value or "")
		ui.send(key, name, current[key])
		return
	end
	if name == "click" and string.match(key, "^a%d+%-close$") then
		ui.confirm(key, {
			title = "关闭智能体？",
			message = "会结束该智能体并关闭它的对话块，未提交的内容会丢失。",
			confirm = "关闭",
			cancel = "取消",
			destructive = true,
		})
		return
	end
	ui.send(key, name, tostring(ev.value or ""))
end

return {
	mount = function(ui, model)
		build(ui)
		apply(ui, model)
	end,
	update = function(ui, model)
		apply(ui, model)
	end,
	event = on_event,
}
