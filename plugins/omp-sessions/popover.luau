--!nonstrict
-- UI entry for the recent omp sessions list, shown as a popover under the
-- history entry. Rows are keyed by session; a click reports the row key.

local rows: { [string]: string } = {}

local function create_row(ui, key)
	local r = "row-" .. key
	rows[key] = r
	ui.el(r, "list", "div")
	ui.classes(r, "os-row")
	ui.bind(r, "click")

	ui.el(r .. "-dot", r, "span")
	ui.classes(r .. "-dot", "os-dot")

	ui.el(r .. "-main", r, "div")
	ui.classes(r .. "-main", "os-row-main")

	ui.el(r .. "-title", r .. "-main", "div")
	ui.classes(r .. "-title", "os-title")

	ui.el(r .. "-sub", r .. "-main", "div")
	ui.classes(r .. "-sub", "os-sub")
	return r
end

local function apply(ui, model)
	model = if type(model) == "table" then model else {}
	local loading = model.loading == true
	local items = if type(model.items) == "table" then model.items else {}
	local has_items = #items > 0

	ui.classes("list", if has_items then "os-pop-list" else "os-pop-list hidden")
	ui.classes("loading", if loading and not has_items then "os-empty" else "os-empty hidden")
	ui.classes("empty", if (not has_items and not loading) then "os-empty" else "os-empty hidden")
	if not has_items and not loading then
		ui.text("empty", tostring(model.error or "没有最近会话"))
	end

	local present: { [string]: boolean } = {}
	for _, item in ipairs(items) do
		if type(item) == "table" then
			local key = tostring(item.key or "")
			if key ~= "" then
				present[key] = true
				local r = rows[key]
				if r == nil then
					r = create_row(ui, key)
				end
				ui.classes(r, if item.open == true then "os-row open" else "os-row")
				ui.text(r .. "-title", tostring(item.title or ""))
				ui.attr(r .. "-title", "title", tostring(item.title or ""))
				ui.text(r .. "-sub", tostring(item.sub or ""))
				ui.attr(r .. "-sub", "title", tostring(item.sub or ""))
			end
		end
	end

	for key, r in pairs(rows) do
		if not present[key] then
			ui.remove(r)
			rows[key] = nil
		end
	end
end

return {
	mount = function(ui, model)
		ui.el("root", "", "div")
		ui.classes("root", "os-pop")

		ui.el("head", "root", "div")
		ui.classes("head", "os-pop-head")
		ui.el("head-title", "head", "span")
		ui.classes("head-title", "os-pop-title")
		ui.text("head-title", "最近 omp 会话")
		ui.el("head-hint", "head", "span")
		ui.classes("head-hint", "os-pop-hint")
		ui.text("head-hint", "点击恢复")

		ui.el("loading", "root", "div")
		ui.classes("loading", "os-empty hidden")
		ui.text("loading", "正在读取最近会话…")

		ui.el("list", "root", "div")
		ui.classes("list", "os-pop-list hidden")

		ui.el("empty", "root", "div")
		ui.classes("empty", "os-empty hidden")

		apply(ui, model)
	end,
	update = function(ui, model)
		apply(ui, model)
	end,
}
