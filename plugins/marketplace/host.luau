--!nonstrict
-- The marketplace block: browse Awesome Tern, inspect entries and run
-- `tern plugin install` / `remove` / `unlink` through the CLI.

local catalog = require("./catalog")
local store = require("./store")
local ui = tern.ui

local PAGE_URL = "https://github.com/theblazehen/awesome-tern"
local SELF_ID = tern.plugin.id
local OP_TIMEOUT_MS = 180000
local LIST_PREFIX = "main.results."
local QUERY_ID = "main.query"
local FILTER_ORDER = { "all", "plugin", "installed", "app", "other" }

local blocks: { [number]: any } = {}
local children: { [number]: any } = {}
local pending_exits: { [number]: any } = {}
local pending_order: { number } = {}

store.load_cache()
store.ensure_catalog(false)
store.refresh_installed()

local function remember_exit(ev)
	pending_exits[ev.pid] = ev
	table.insert(pending_order, ev.pid)
	if #pending_order > 32 then
		local old = table.remove(pending_order, 1)
		pending_exits[old] = nil
	end
end

local function alive(state): boolean
	if state.retired then
		return false
	end
	local ok, panes = pcall(tern.pane.list)
	if not ok or type(panes) ~= "table" then
		return false
	end
	for _, p in ipairs(panes) do
		if p.pane == state.cx.pane then
			return true
		end
	end
	return false
end

local function set_key(node, key)
	local p = node.p or {}
	p.key = key
	node.p = p
	return node
end

local function status_label(inst): string
	local s = tostring(inst.status or "")
	if s == "ready" then
		return "就绪"
	elseif s == "disabled" then
		return "已禁用"
	elseif string.find(s, "failed", 1, true) then
		return "加载失败"
	end
	return if s ~= "" then s else "已安装"
end

local function current_entries(state)
	local tokens = catalog.tokens(state.query)
	local vis: { any } = {}
	local filter = state.filter or "all"
	if filter == "installed" then
		for _, e in ipairs(store.catalog_entries()) do
			local inst = store.installed_for(e)
			if inst and catalog.matches(e, tokens, inst) then
				table.insert(vis, e)
			end
		end
		for _, orphan in ipairs(store.orphan_entries()) do
			if catalog.matches(orphan, tokens, orphan.orphan) then
				table.insert(vis, orphan)
			end
		end
		return vis
	end
	for _, e in ipairs(store.catalog_entries()) do
		local ok_kind = filter == "all"
			or (filter == "plugin" and e.kind == "plugin")
			or (filter == "app" and e.kind == "app")
			or (filter == "other" and e.kind ~= "plugin" and e.kind ~= "app")
		if ok_kind then
			local inst = store.installed_for(e)
			if catalog.matches(e, tokens, inst) then
				table.insert(vis, e)
			end
		end
	end
	return vis
end

local function select_default(state, vis): any
	for _, e in ipairs(vis) do
		if e.id == state.selectedId then
			return e
		end
	end
	if vis[1] then
		state.selectedId = vis[1].id
		return vis[1]
	end
	state.selectedId = nil
	return nil
end

local function move_selection(state, delta: number)
	local vis = current_entries(state)
	if #vis == 0 then
		return false
	end
	local idx = 1
	for i, e in ipairs(vis) do
		if e.id == state.selectedId then
			idx = i
			break
		end
	end
	idx = math.clamp(idx + delta, 1, #vis)
	state.selectedId = vis[idx].id
	state.pendingRemoval = nil
	return true
end

local function finish_operation(state, ev)
	local busy = state.busy
	if not busy or busy.pid ~= ev.pid then
		return
	end
	state.busy = nil
	if state.timer then
		pcall(function()
			state.timer:cancel()
		end)
		state.timer = nil
	end
	children[ev.pid] = nil
	pending_exits[ev.pid] = nil

	local delivered = ev.stdout or ""
	local errt = ev.stderr or ""
	if errt ~= "" then
		delivered = delivered .. (if delivered ~= "" and string.sub(delivered, -1) ~= "\n" then "\n" else "") .. errt
	end
	local streamed = state.log or ""
	if #delivered > 0 and #delivered >= #streamed then
		streamed = delivered
	end
	state.log = catalog.tail(catalog.clean_log(streamed), 8000)

	local ok = ev.status == 0 and not ev.timed_out
	local label = busy.label or busy.target or "操作"
	if ok then
		local verb = "已安装"
		if busy.action == "update" then
			verb = "已更新"
		elseif busy.action == "remove" then
			verb = "已卸载"
		elseif busy.action == "unlink" then
			verb = "已取消链接"
		end
		state.message = { tone = "success", text = verb .. " " .. label }
	else
		local reason = if ev.timed_out then "超时" else "退出码 " .. tostring(ev.status)
		state.message = { tone = "error", text = label .. "失败（" .. reason .. "）" }
		state.show_log = true
	end

	store.refresh_installed()
	if state.cx and alive(state) then
		pcall(function()
			state.cx:status(nil)
		end)
		pcall(function()
			state.cx:render()
		end)
		local sub = if ok then nil else catalog.tail(catalog.clean_log(state.log or ""), 240)
		pcall(function()
			state.cx:toast(if ok then "success" else "error", state.message.text, sub)
		end)
	end
end

tern.on("process_exit", function(ev, _cx)
	local matched = false
	for _, state in pairs(blocks) do
		if state.busy and state.busy.pid == ev.pid then
			finish_operation(state, ev)
			matched = true
		end
	end
	if not matched then
		remember_exit(ev)
	end
end)

local function on_line(state, line)
	state.log = catalog.tail((state.log or "") .. tostring(line or "") .. "\n", 8000)
	if alive(state) then
		pcall(function()
			state.cx:render()
		end)
	end
end

local function start_operation(state, cx, action: string, target: string, label: string, entryId: string?)
	state.cx = cx
	if state.busy then
		return
	end
	if tern.runtime.os == "ios" then
		state.message = { tone = "error", text = "iOS 上无法运行 Tern CLI" }
		return
	end
	local child, err = store.start_operation(
		action,
		target,
		function(line)
			on_line(state, line)
		end,
		function(ev)
			finish_operation(state, ev)
		end
	)
	if not child then
		state.message = { tone = "error", text = "无法运行 tern：" .. tostring(err) }
		return
	end
	state.busy = {
		action = action,
		target = target,
		label = label,
		pid = child.pid,
		startedAt = os.time(),
		entryId = entryId,
	}
	state.message = nil
	state.log = ""
	state.pendingRemoval = nil
	state.show_log = false
	children[child.pid] = child
	if state.timer then
		pcall(function()
			state.timer:cancel()
		end)
	end
	state.timer = tern.timer(OP_TIMEOUT_MS, function()
		if state.busy and state.busy.pid == child.pid then
			local c = children[child.pid]
			if c then
				pcall(function()
					c:kill()
				end)
			end
		end
	end)
	pcall(function()
		cx:status("working", { msg = label })
	end)
	cx:render()
end

local function open_target(cx, entry, inst)
	local target = nil
	if entry and entry.url and entry.url ~= "" then
		target = entry.url
	elseif inst then
		if inst.origin and inst.origin.url then
			target = inst.origin.url
		elseif inst.linked then
			target = inst.linked
		else
			target = store.plugins_dir() .. "/" .. inst.id
		end
	end
	if target then
		pcall(function()
			cx:open(target)
		end)
	end
end

local function request_remove(state, inst)
	if not inst then
		return false
	end
	if inst.id == SELF_ID then
		state.message = { tone = "warning", text = "不能卸载正在运行的插件市场" }
		return true
	end
	state.pendingRemoval = inst.id
	return true
end

local function start_remove(state, cx, entry, inst)
	if not inst or inst.id == SELF_ID or state.busy then
		return
	end
	local action = if inst.linked then "unlink" else "remove"
	local label = inst.name or inst.id
	start_operation(state, cx, action, inst.id, label, entry.id)
end

local function install_selected(state, cx): boolean
	if state.busy then
		return false
	end
	local entry = select_default(state, current_entries(state))
	if not entry then
		return false
	end
	local inst = store.installed_for(entry)
	if entry.kind ~= "plugin" or not entry.installSrc then
		return false
	end
	local action = if inst then "update" else "install"
	start_operation(state, cx, action, entry.installSrc, entry.name, entry.id)
	return true
end

local function focus_search(state, cx)
	state.searchFocused = true
	pcall(function()
		cx:frame({ { "focus", QUERY_ID } })
	end)
end

local function blur_search(state, cx)
	state.searchFocused = false
	pcall(function()
		cx:frame({ { "focus", tern.json.null } })
	end)
end

local function list_lines(cx, has_warning: boolean): number
	local reserved = if has_warning then 20 else 17
	return math.max(5, math.floor((cx.rows - reserved) * 0.64))
end

local function detail_view(state, entry, inst, cx)
	local info = catalog.kind_info(entry.kind)
	local body: { any } = {}
	if entry.description and entry.description ~= "" then
		table.insert(body, ui.text(entry.description))
	end

	local rows: { any } = {
		{ "类型", info.label },
		{ "分类", entry.category or "—" },
	}
	if entry.url and entry.url ~= "" then
		table.insert(rows, { "来源", ui.link(catalog.pretty_url(entry.url), entry.url, "link") })
	elseif inst and inst.linked then
		table.insert(rows, { "本地目录", { ui.span(inst.linked, "path") } })
	end
	if entry.installSrc then
		table.insert(rows, { "安装源", { ui.span(entry.installSrc, "code") } })
	end

	if inst then
		local text = string.format("已安装 · %s %s · %s", inst.id, inst.version or "", status_label(inst))
		if inst.linked then
			text = text .. " · 链接"
		end
		table.insert(rows, { "状态", { ui.span(text, "success") } })
	elseif entry.kind == "plugin" and entry.installSrc then
		table.insert(rows, { "状态", { ui.span("未安装", "muted") } })
	else
		table.insert(rows, { "状态", { ui.span("仅提供源码与说明", "muted") } })
	end
	table.insert(body, ui.kv(rows))

	if state.busy then
		table.insert(body, ui.node("spinner", {
			style = "dots",
			label = { ui.span(state.busy.label or "操作中…", "muted") },
		}))
	elseif state.message then
		local tone = if state.message.tone == "error" then "error"
			elseif state.message.tone == "success" then "success"
			elseif state.message.tone == "warning" then "warning"
			else "muted"
		table.insert(body, ui.text({ ui.span(state.message.text or "", tone) }))
	end

	local actions: { any } = {}
	local busy = state.busy ~= nil
	local confirming = inst ~= nil and state.pendingRemoval == inst.id and inst.id ~= SELF_ID
	local can_install = entry.kind == "plugin" and entry.installSrc ~= nil and entry.orphan == nil
	local self_plugin = inst ~= nil and inst.id == SELF_ID

	if confirming then
		table.insert(body, ui.text({
			ui.span(if inst.linked then "确定要取消链接 " else "确定要卸载 ", "warning"),
			ui.span(inst.name or inst.id, "strong"),
			ui.span(" 吗？", "warning"),
		}))
		table.insert(actions, ui.button(if inst.linked then "确认取消链接" else "确认卸载", {
			icon = if inst.linked then "link" else "trash",
			variant = "danger",
			actions = { click = "confirm-remove" },
		}))
		table.insert(actions, ui.button("取消", {
			variant = "quiet",
			keys = { "esc" },
			actions = { click = "cancel" },
		}))
	else
		if can_install then
			if inst then
				table.insert(actions, ui.button("更新", {
					icon = "repeat",
					variant = "primary",
					keys = { "i" },
					disabled = busy and "有操作正在进行" or false,
					actions = { click = "update" },
				}))
				if not self_plugin then
					table.insert(actions, ui.button("卸载", {
						icon = "trash",
						variant = "danger",
						keys = { "d" },
						disabled = busy and "有操作正在进行" or false,
						actions = { click = "remove" },
					}))
				end
			else
				table.insert(actions, ui.button("安装", {
					icon = "download",
					variant = "primary",
					keys = { "i" },
					disabled = busy and "有操作正在进行" or false,
					actions = { click = "install" },
				}))
			end
		elseif inst and not self_plugin then
			table.insert(actions, ui.button(if inst.linked then "取消链接" else "卸载", {
				icon = if inst.linked then "link" else "trash",
				variant = "danger",
				keys = { "d" },
				disabled = busy and "有操作正在进行" or false,
				actions = { click = "remove" },
			}))
		end

		local openable = (entry.url and entry.url ~= "") or (inst ~= nil)
		if openable then
			local has_url = entry.url and entry.url ~= ""
			table.insert(actions, ui.button(if has_url then "源码" else "目录", {
				icon = if has_url then "globe" else "folder-open",
				variant = if #actions == 0 then "primary" else "default",
				keys = { "o" },
				actions = { click = "open" },
			}))
		end
		if entry.installSrc then
			table.insert(actions, ui.button("复制命令", {
				icon = "copy",
				variant = "quiet",
				actions = { click = "copy-cmd" },
			}))
		end
		if state.log and state.log ~= "" then
			table.insert(actions, ui.button(if state.show_log then "隐藏输出" else "输出", {
				icon = "terminal",
				size = "sm",
				variant = "quiet",
				actions = { click = "toggle-log" },
			}))
		end
	end

	if #actions > 0 then
		table.insert(body, ui.row(actions))
	end

	if state.log and state.log ~= "" and (state.show_log or (state.message and state.message.tone == "error")) then
		table.insert(body, ui.code(catalog.tail(catalog.clean_log(state.log), 2400)))
	end

	local meta = info.label
	if inst then
		meta = "已安装 · " .. inst.id
	end
	local card = ui.card({ ui.span(entry.name, "strong") }, body)
	local p = card.p or {}
	p.key = "detail"
	p.icon = info.icon
	p.meta = meta
	card.p = p
	return card
end

local function empty_error_view(state, cx)
	local err = store.catalog_error() or "未知错误"
	if state.message and state.message.tone == "error" then
		err = state.message.text .. "（" .. err .. "）"
	end
	return ui.node("empty", {
		key = "empty",
		icon = "globe",
		title = "无法加载 Awesome Tern 目录",
		text = err,
		tone = "error",
	}, {
		ui.button("重试", {
			icon = "repeat",
			variant = "primary",
			keys = { "r" },
			actions = { click = "retry" },
		}),
		ui.button("打开 Awesome Tern", {
			icon = "globe",
			actions = { click = "open-catalog" },
		}),
	})
end

local function main_view(state, cx): any
	local counts = store.counts()
	local entries_list = store.catalog_entries()
	local loading = store.catalog_loading()
	local cat_err = store.catalog_error()
	local inst_err = store.installed_error()

	local head_spans: { any } = {
		ui.span("插件市场", "strong"),
	}
	if counts.total > 0 then
		table.insert(head_spans, ui.span(
			string.format("  Awesome Tern · %d 条 · 已安装 %d", counts.total, counts.installed),
			"muted"
		))
	end
	if loading then
		table.insert(head_spans, ui.span("  · 刷新中…", "pending"))
	end

	local header = set_key(ui.row({
		ui.node("icon", { name = "cart", tone = "accent" }),
		ui.text(head_spans),
		ui.node("row", { grow = 1 }),
		ui.button("刷新", {
			icon = "repeat",
			size = "sm",
			variant = "quiet",
			keys = { "r" },
			actions = { click = "refresh" },
			busy = loading,
		}),
		ui.button("Awesome Tern", {
			icon = "globe",
			size = "sm",
			variant = "quiet",
			actions = { click = "open-catalog" },
		}),
	}), "header")

	if #entries_list == 0 then
		local list_children: { any } = { header }
		if loading then
			table.insert(list_children, ui.progress(nil, "正在获取 Awesome Tern 目录…"))
		else
			table.insert(list_children, empty_error_view(state, cx))
		end
		return ui.col(list_children)
	end

	local visible = current_entries(state)
	local selected = select_default(state, visible)
	local has_warning = cat_err ~= nil or inst_err ~= nil

	local filters = {
		{ id = "all", label = "全部" },
		{ id = "plugin", label = "插件" },
		{ id = "installed", label = "已安装" },
		{ id = "app", label = "应用" },
		{ id = "other", label = "其他" },
	}

	local input = ui.node("input", {
		key = "query",
		text = state.query,
		cursor = catalog.utf16_len(state.query),
		placeholder = "搜索名称、描述、分类…",
		icon = "search",
		keys = { "cmd", "f" },
		clear = true,
	})
	local tabs = ui.node("tabs", {
		key = "filters",
		variant = "segmented",
		active = state.filter,
		items = filters,
	})

	local items: { any } = {}
	for _, e in ipairs(visible) do
		local inst = store.installed_for(e)
		local info = catalog.kind_info(e.kind)
		local value: any
		if state.busy and state.busy.entryId == e.id then
			value = { ui.span("进行中…", "warning") }
		elseif inst then
			if e.kind == "installed" then
				value = { ui.span("已安装", "success") }
			else
				value = { ui.span(info.label .. " · ", "muted"), ui.span("已安装", "success") }
			end
		else
			value = { ui.span(info.label, "muted") }
		end
		table.insert(items, {
			label = e.name,
			detail = e.description or "",
			value = value,
			icon = info.icon,
			tone = if inst then "success" else nil,
		})
	end
	local list = ui.list(items)
	local lp = list.p or {}
	lp.key = "results"
	lp.selected = if selected then LIST_PREFIX .. selected.key else nil
	lp.filter = state.query
	lp.empty = { ui.span(if state.query ~= "" then "没有匹配的条目" else "目录为空", "muted") }
	lp.max = { lines = list_lines(cx, has_warning) }
	lp.virtual = true
	list.p = lp
	if list.c then
		for i, e in ipairs(visible) do
			if list.c[i] then
				list.c[i].p = list.c[i].p or {}
				list.c[i].p.key = e.key
			end
		end
	end

	local root_children: { any } = { header, input, tabs }
	if cat_err ~= nil then
		table.insert(root_children, set_key(ui.text({
			ui.span("目录刷新失败：" .. cat_err .. "，当前显示缓存目录。", "warning"),
		}), "warning"))
	end
	if inst_err ~= nil then
		table.insert(root_children, set_key(ui.text({
			ui.span("已安装列表刷新失败：" .. inst_err, "warning"),
		}), "warning-inst"))
	end
	table.insert(root_children, list)
	if selected then
		table.insert(root_children, detail_view(state, selected, store.installed_for(selected), cx))
	else
		table.insert(root_children, set_key(ui.text({
			ui.span("没有匹配的条目。按 / 搜索，Tab 切换筛选，r 刷新目录。", "muted"),
		}), "hint"))
	end
	return ui.col(root_children)
end

local function cycle_filter(state, delta: number)
	local cur = 1
	for i, f in ipairs(FILTER_ORDER) do
		if f == state.filter then
			cur = i
			break
		end
	end
	local idx = ((cur - 1 + delta) % #FILTER_ORDER) + 1
	state.filter = FILTER_ORDER[idx]
	state.pendingRemoval = nil
end

tern.block.define("market", {
	init = function(cx, _args, saved)
		local st: any = {
			cx = cx,
			query = "",
			filter = "all",
			selectedId = nil,
			searchFocused = false,
			show_log = false,
			message = nil,
			log = nil,
			busy = nil,
			pendingRemoval = nil,
			timer = nil,
			retired = false,
		}
		if type(saved) == "table" then
			if type(saved.query) == "string" then
				st.query = saved.query
			end
			if type(saved.filter) == "string" then
				for _, f in ipairs(FILTER_ORDER) do
					if f == saved.filter then
						st.filter = saved.filter
						break
					end
				end
			end
			if type(saved.selectedId) == "string" then
				st.selectedId = saved.selectedId
			end
			if type(saved.show_log) == "boolean" then
				st.show_log = saved.show_log
			end
			if type(saved.message) == "table" and type(saved.message.text) == "string" then
				st.message = saved.message
			end
			if type(saved.log) == "string" then
				st.log = saved.log
			end
			if type(saved.busy) == "table" and type(saved.busy.pid) == "number" then
				st.busy = saved.busy
			end
		end
		blocks[cx.pane] = st
		store.register(cx)
		store.refresh_installed()
		store.ensure_catalog(false)

		if st.busy then
			pcall(function()
				cx:status("working", { msg = st.busy.label or "操作中" })
			end)
			local function check_busy()
				if st.retired or not st.busy then
					return
				end
				local ev = pending_exits[st.busy.pid]
				if ev then
					finish_operation(st, ev)
					return
				end
				if os.time() - (tonumber(st.busy.startedAt) or os.time()) > 240 then
					finish_operation(st, {
						pid = st.busy.pid,
						status = -1,
						stdout = "",
						stderr = "操作超时",
						timed_out = true,
					})
					return
				end
				tern.timer(5000, check_busy)
			end
			local ev = pending_exits[st.busy.pid]
			if ev then
				finish_operation(st, ev)
			else
				tern.timer(1000, check_busy)
			end
		end
		return st
	end,

	unmount = function(state, cx)
		state.retired = true
		if blocks[cx.pane] == state then
			blocks[cx.pane] = nil
		end
		store.unregister(cx)
		if state.timer then
			pcall(function()
				state.timer:cancel()
			end)
			state.timer = nil
		end
	end,

	title = function(state): string?
		local n = #store.catalog_entries()
		if n > 0 then
			return "插件市场 (" .. n .. ")"
		end
		return "插件市场"
	end,

	view = function(state, cx): BlockView
		state.cx = cx
		return { main = main_view(state, cx) }
	end,

	key = function(state, key, cx): boolean?
		state.cx = cx
		local name = key.name or ""
		local text = key.text
		local ctrl, alt, meta = key.ctrl, key.alt, key.meta
		local modded = ctrl or alt or meta

		if name == "up" then
			return move_selection(state, -1)
		elseif name == "down" then
			return move_selection(state, 1)
		elseif name == "page_up" then
			return move_selection(state, -10)
		elseif name == "page_down" then
			return move_selection(state, 10)
		elseif name == "home" then
			return move_selection(state, -100000)
		elseif name == "end" then
			return move_selection(state, 100000)
		end

		if state.searchFocused then
			if name == "escape" then
				state.query = ""
				blur_search(state, cx)
				return true
			elseif name == "enter" then
				blur_search(state, cx)
				return true
			elseif name == "backspace" then
				if ctrl or meta then
					state.query = ""
				else
					state.query = catalog.drop_last(state.query)
				end
				return true
			elseif name == "paste" then
				local pasted = string.gsub(text or "", "[\r\n]+", " ")
				if pasted ~= "" then
					state.query = catalog.tail(state.query .. pasted, 200)
				end
				return true
			elseif not modded and type(text) == "string" and text ~= "" then
				local typed = string.gsub(text, "[\r\n]+", " ")
				state.query = catalog.tail(state.query .. typed, 200)
				return true
			end
			return false
		end

		if state.pendingRemoval then
			if name == "escape" or (name == "n" and not modded) then
				state.pendingRemoval = nil
				return true
			elseif name == "y" and not modded then
				local selected = select_default(state, current_entries(state))
				if selected then
					start_remove(state, cx, selected, store.installed_for(selected))
				end
				return true
			end
		end

		if modded then
			if (meta or ctrl) and name == "f" then
				focus_search(state, cx)
				return true
			end
			return false
		end

		local k = text or name
		if name == "/" or k == "/" then
			focus_search(state, cx)
			return true
		elseif name == "enter" or k == "o" then
			local selected = select_default(state, current_entries(state))
			if selected then
				open_target(cx, selected, store.installed_for(selected))
				return true
			end
			return false
		elseif k == "r" then
			store.ensure_catalog(true)
			store.refresh_installed()
			return true
		elseif k == "i" then
			return install_selected(state, cx)
		elseif k == "d" or k == "x" then
			local selected = select_default(state, current_entries(state))
			if selected then
				return request_remove(state, store.installed_for(selected))
			end
			return false
		elseif k == "l" then
			if state.log and state.log ~= "" then
				state.show_log = not state.show_log
				return true
			end
			return false
		elseif name == "tab" then
			cycle_filter(state, if key.shift then -1 else 1)
			return true
		elseif k == "j" then
			return move_selection(state, 1)
		elseif k == "k" then
			return move_selection(state, -1)
		elseif k == "g" then
			return move_selection(state, -100000)
		elseif k == "G" then
			return move_selection(state, 100000)
		elseif name == "escape" then
			if state.pendingRemoval then
				state.pendingRemoval = nil
				return true
			end
			return false
		end
		return false
	end,

	event = function(state, ev, cx)
		state.cx = cx
		local selected = select_default(state, current_entries(state))
		local inst = if selected then store.installed_for(selected) else nil

		if ev.ev == "select" then
			if ev.id == "main.filters" then
				for _, f in ipairs(FILTER_ORDER) do
					if f == ev.item then
						state.filter = f
						break
					end
				end
				state.pendingRemoval = nil
				if state.searchFocused then
					blur_search(state, cx)
				end
				return
			elseif ev.id == "main.results" and type(ev.item) == "string" then
				local key = string.sub(ev.item, #LIST_PREFIX + 1)
				for _, e in ipairs(current_entries(state)) do
					if e.key == key then
						state.selectedId = e.id
						state.pendingRemoval = nil
						break
					end
				end
				if state.searchFocused then
					blur_search(state, cx)
				end
				return
			end
		elseif ev.ev == "activate" and ev.id == "main.results" and type(ev.item) == "string" then
			local key = string.sub(ev.item, #LIST_PREFIX + 1)
			for _, e in ipairs(current_entries(state)) do
				if e.key == key then
					state.selectedId = e.id
					open_target(cx, e, store.installed_for(e))
					break
				end
			end
			return
		elseif ev.ev == "focus" and ev.id == QUERY_ID then
			focus_search(state, cx)
			return
		end

		if ev.ev ~= "action" then
			return
		end
		local act = ev.act
		if act == "clear" then
			state.query = ""
		elseif act == "refresh" or act == "retry" then
			if act == "retry" then
				state.message = nil
			end
			store.ensure_catalog(true)
			store.refresh_installed()
		elseif act == "open-catalog" then
			pcall(function()
				cx:open(PAGE_URL)
			end)
		elseif act == "install" or act == "update" then
			install_selected(state, cx)
		elseif act == "remove" then
			request_remove(state, inst)
		elseif act == "confirm-remove" then
			start_remove(state, cx, selected, inst)
		elseif act == "cancel" then
			state.pendingRemoval = nil
		elseif act == "open" then
			open_target(cx, selected, inst)
		elseif act == "copy-cmd" then
			if selected and selected.installSrc then
				local cmd = "tern plugin install " .. (if inst then "--force " else "") .. selected.installSrc
				pcall(function()
					cx:copy(cmd)
				end)
			end
		elseif act == "toggle-log" then
			state.show_log = not state.show_log
		elseif act == "focus-search" then
			focus_search(state, cx)
		end
	end,

	save = function(state): any
		return {
			query = state.query,
			filter = state.filter,
			selectedId = state.selectedId,
			show_log = state.show_log,
			message = state.message,
			log = state.log,
			busy = state.busy,
		}
	end,

	font = "sans",
})
