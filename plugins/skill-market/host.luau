--!nonstrict
-- The skill library block: browse the curated catalog from jwl93/skills,
-- inspect skills, and install/update/remove them under ~/.agents/skills.

local catalog = require("./catalog")
local store = require("./store")
local ui = tern.ui

local PAGE_URL = "https://github.com/jwl93/skills"
local SELF_ID = tern.plugin.id
local OP_TIMEOUT_MS = 180000
local LIST_ID = "main.content.results-pane.results"
local LIST_PREFIX = LIST_ID .. "."
local QUERY_ID = "main.query"
local NAV_ID = "main.toolbar.categories"
local TABS_ID = "main.toolbar.filters"
local FILTER_ORDER = { "all", "installed", "official", "featured" }
local CATEGORY_ALL = "all"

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

local function entry_by_id(id: string): any
	for _, e in ipairs(store.entries()) do
		if e.id == id then
			return e
		end
	end
	return nil
end

local function category_matches(entry, value: string): boolean
	if value == CATEGORY_ALL then
		return true
	end
	return entry.categoryId == value
end

local function filter_matches(entry, inst, filter: string): boolean
	if filter == "installed" then
		return inst ~= nil
	elseif filter == "official" then
		return entry.official == true
	elseif filter == "featured" then
		return entry.featured == true
	end
	return true
end

local function current_entries(state)
	local tokens = catalog.tokens(state.query)
	local filter = state.filter or "all"
	local category = state.category or CATEGORY_ALL
	local vis: { any } = {}
	for _, e in ipairs(store.entries()) do
		local inst = store.installed_for(e)
		if category_matches(e, category) and filter_matches(e, inst, filter) and catalog.matches(e, tokens, inst) then
			table.insert(vis, e)
		end
	end
	if filter == "installed" then
		for _, orphan in ipairs(store.orphan_entries()) do
			local inst = orphan.orphan
			if (category == CATEGORY_ALL or category == "local") and catalog.matches(orphan, tokens, inst) then
				table.insert(vis, orphan)
			end
		end
	end
	return vis
end

local function tab_counts(state)
	local tokens = catalog.tokens(state.query)
	local category = state.category or CATEGORY_ALL
	local counts = { all = 0, installed = 0, official = 0, featured = 0 }
	for _, e in ipairs(store.entries()) do
		local inst = store.installed_for(e)
		if category_matches(e, category) and catalog.matches(e, tokens, inst) then
			counts.all += 1
			if inst then
				counts.installed += 1
			end
			if e.official then
				counts.official += 1
			end
			if e.featured then
				counts.featured += 1
			end
		end
	end
	if category == CATEGORY_ALL then
		for _, orphan in ipairs(store.orphan_entries()) do
			if catalog.matches(orphan, tokens, orphan.orphan) then
				counts.installed += 1
			end
		end
	end
	return counts
end

local function category_counts(state)
	local tokens = catalog.tokens(state.query)
	local filter = state.filter or "all"
	local out: { [string]: number } = { [CATEGORY_ALL] = 0 }
	for _, e in ipairs(store.entries()) do
		local inst = store.installed_for(e)
		if filter_matches(e, inst, filter) and catalog.matches(e, tokens, inst) then
			out[CATEGORY_ALL] += 1
			local cid = e.categoryId or "other"
			out[cid] = (out[cid] or 0) + 1
		end
	end
	return out
end

local function has_active_filters(state): boolean
	return state.query ~= ""
		or (state.filter or "all") ~= "all"
		or (state.category or CATEGORY_ALL) ~= CATEGORY_ALL
end

local function select_default(state, vis): any
	for _, e in ipairs(vis) do
		if e.key == state.selectedKey then
			return e
		end
	end
	if vis[1] then
		state.selectedKey = vis[1].key
		return vis[1]
	end
	state.selectedKey = nil
	return nil
end

local function move_selection(state, delta: number)
	local vis = current_entries(state)
	if #vis == 0 then
		return false
	end
	local idx = 1
	for i, e in ipairs(vis) do
		if e.key == state.selectedKey then
			idx = i
			break
		end
	end
	idx = math.clamp(idx + delta, 1, #vis)
	state.selectedKey = vis[idx].key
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
	local name = busy.entryName or busy.label or "技能"
	if ok then
		local verb = "已安装"
		if busy.action == "update" then
			verb = "已更新"
		elseif busy.action == "remove" then
			verb = "已卸载"
		end
		local suffix = ""
		if busy.action ~= "remove" and (tonumber(busy.packageCount) or 1) > 1 then
			suffix = "（含依赖）"
		end
		state.message = { tone = "success", text = verb .. " " .. name .. suffix, entryKey = busy.entryKey }
	else
		local reason = if ev.timed_out then "超时" else "退出码 " .. tostring(ev.status)
		state.message = { tone = "error", text = name .. " 操作失败（" .. reason .. "）", entryKey = busy.entryKey }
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

local function start_operation(state, cx, action, packages, label, entryKey, entryName, packageCount)
	state.cx = cx
	if state.busy then
		return
	end
	if tern.runtime.os == "ios" then
		state.message = { tone = "error", text = "iOS 上无法运行技能安装脚本", entryKey = entryKey }
		return
	end
	local child, err = store.start_operation(
		action,
		packages,
		function(line)
			on_line(state, line)
		end,
		function(ev)
			finish_operation(state, ev)
		end
	)
	if not child then
		state.message = { tone = "error", text = "无法启动技能操作：" .. tostring(err), entryKey = entryKey }
		return
	end
	state.busy = {
		action = action,
		label = label,
		pid = child.pid,
		startedAt = os.time(),
		entryKey = entryKey,
		entryName = entryName,
		packageCount = packageCount or 1,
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
	if entry and entry.homepage and entry.homepage ~= "" then
		target = entry.homepage
	elseif inst and inst.dir then
		target = inst.dir
	elseif entry and entry.sourceUrl and entry.sourceUrl ~= "" then
		target = entry.sourceUrl
	end
	if target then
		pcall(function()
			cx:open(target)
		end)
	end
end

local function request_remove(state, inst, entry_key)
	if not inst then
		return false
	end
	if inst.id == SELF_ID then
		state.message = { tone = "warning", text = "不能卸载正在运行的技能市场", entryKey = entry_key }
		return true
	end
	state.pendingRemoval = inst.id
	return true
end

local function start_remove(state, cx, entry, inst)
	if not inst or inst.id == SELF_ID or state.busy then
		return
	end
	local name = inst.name or inst.id
	start_operation(
		state,
		cx,
		"remove",
		{ { id = inst.id, name = name } },
		"卸载 " .. name,
		if entry then entry.key else nil,
		name,
		1
	)
end

local function install_plan(entry: any): { any }
	local out: { any } = {}
	local seen: { [string]: boolean } = {}
	local function visit(e: any)
		if type(e) ~= "table" or seen[e.id] then
			return
		end
		seen[e.id] = true
		for _, dep_id in ipairs(e.dependsOn or {}) do
			local dep = entry_by_id(dep_id)
			if dep and store.installed_for(dep) == nil then
				visit(dep)
			end
		end
		table.insert(out, e)
	end
	visit(entry)
	return out
end

local function install_selected(state, cx): boolean
	if state.busy then
		return false
	end
	local entry = select_default(state, current_entries(state))
	if not entry or entry.orphan ~= nil then
		return false
	end
	if type(entry.installUrls) ~= "table" or #entry.installUrls == 0 then
		state.message = { tone = "error", text = "该技能没有可用的安装包", entryKey = entry.key }
		return true
	end
	local inst = store.installed_for(entry)
	local plan = install_plan(entry)
	local packages: { any } = {}
	for _, e in ipairs(plan) do
		if type(e.installUrls) ~= "table" or #e.installUrls == 0 then
			state.message = { tone = "error", text = e.name .. " 没有可用的安装包", entryKey = e.key }
			return true
		end
		table.insert(packages, {
			id = e.id,
			name = e.name,
			version = e.version,
			urls = e.installUrls,
			repo = e.repo or (store.meta().repo or ""),
			sourceId = e.sourceId,
		})
	end
	if #packages == 0 then
		return false
	end
	local action = if inst then "update" else "install"
	local label = if inst then ("更新 " .. entry.name) else ("安装 " .. entry.name)
	if #packages > 1 then
		label = label .. "（含 " .. tostring(#packages - 1) .. " 个依赖）"
	end
	start_operation(state, cx, action, packages, label, entry.key, entry.name, #packages)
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

local function clear_filters(state, cx)
	state.query = ""
	state.filter = "all"
	state.category = CATEGORY_ALL
	state.pendingRemoval = nil
	if state.searchFocused then
		blur_search(state, cx)
	end
end

local function list_lines(cx, has_warning: boolean): number
	local reserved = if has_warning then 22 else 19
	return math.max(6, math.floor((cx.rows - reserved) * 0.62))
end

local function detail_view(state, entry, inst, cx)
	local body: { any } = {}

	local badges: { any } = {}
	if entry.official then
		table.insert(badges, ui.badge("官方", "accent"))
	end
	if entry.featured then
		table.insert(badges, ui.badge("精选", "info"))
	end
	if inst then
		table.insert(badges, ui.badge("已安装", "success"))
	end
	if entry.categoryName and entry.categoryName ~= "" then
		table.insert(badges, ui.badge(entry.categoryName, "neutral"))
	end
	if #badges > 0 then
		table.insert(body, set_key(ui.node("row", {
			gap = "xs",
			wrap = true,
			align = "center",
		}, badges), "badges"))
	end

	if entry.summary and entry.summary ~= "" then
		table.insert(body, set_key(ui.text({ ui.span(entry.summary, "strong") }), "summary"))
	end
	if entry.description and entry.description ~= "" and entry.description ~= entry.summary then
		table.insert(body, set_key(ui.text({
			ui.span(catalog.excerpt(entry.description, 280), "muted"),
		}), "description"))
	end

	if type(entry.tags) == "table" and #entry.tags > 0 then
		local tag_nodes: { any } = {}
		for _, tag in ipairs(entry.tags) do
			table.insert(tag_nodes, ui.badge(tag, "muted"))
		end
		table.insert(body, set_key(ui.node("row", {
			gap = "xs",
			wrap = true,
			align = "center",
		}, tag_nodes), "tags"))
	end

	local rows: { any } = {}
	if entry.source and entry.source ~= "" then
		local source_node: any = entry.source
		if entry.sourceUrl and entry.sourceUrl ~= "" then
			source_node = ui.link(entry.source, entry.sourceUrl, "link")
		end
		table.insert(rows, { "来源", source_node })
	end
	if entry.author and entry.author ~= "" then
		table.insert(rows, { "作者", entry.author })
	end
	if entry.version and entry.version ~= "" then
		table.insert(rows, { "版本", entry.version })
	end
	if entry.license and entry.license ~= "" then
		table.insert(rows, { "许可", entry.license })
	end
	if type(entry.requiresBins) == "table" and #entry.requiresBins > 0 then
		table.insert(rows, { "需要命令", { ui.span(table.concat(entry.requiresBins, ", "), "code") } })
	end
	if type(entry.dependsOn) == "table" and #entry.dependsOn > 0 then
		local spans: { any } = {}
		for i, dep_id in ipairs(entry.dependsOn) do
			if i > 1 then
				table.insert(spans, ui.span(" · ", "muted"))
			end
			local dep = entry_by_id(dep_id)
			local dep_installed = dep ~= nil and store.installed_for(dep) ~= nil
			local text = dep_id
			if dep then
				text = dep.name .. "（" .. dep_id .. "）"
			end
			table.insert(spans, ui.span(text, if dep_installed then "success" else "warning"))
		end
		table.insert(rows, { "依赖", spans })
	end
	if entry.homepage and entry.homepage ~= "" then
		table.insert(rows, { "主页", ui.link(catalog.pretty_url(entry.homepage), entry.homepage, "link") })
	elseif inst and inst.dir then
		table.insert(rows, { "本地目录", { ui.span(inst.dir, "path") } })
	end
	if #rows > 0 then
		table.insert(body, ui.kv(rows))
	end

	if inst then
		local status_text = "已安装 " .. inst.id
		if inst.version and inst.version ~= "" then
			status_text = status_text .. " v" .. inst.version
		end
		if inst.localSkill then
			status_text = status_text .. " · 本机手工安装"
		end
		table.insert(body, ui.text({ ui.span(status_text, "muted") }))
	end

	table.insert(body, ui.text({
		ui.span("第三方技能可能包含可执行脚本；安装后请先查看文件，再确认运行。", "muted"),
	}))

	if state.busy then
		table.insert(body, ui.node("spinner", {
			style = "dots",
			label = { ui.span(state.busy.label or "操作中…", "muted") },
		}))
	elseif state.message and state.message.entryKey == entry.key then
		local tone = if state.message.tone == "error" then "error"
			elseif state.message.tone == "success" then "success"
			elseif state.message.tone == "warning" then "warning"
			else "muted"
		table.insert(body, ui.text({ ui.span(state.message.text or "", tone) }))
	end

	local actions: { any } = {}
	local busy = state.busy ~= nil
	local confirming = inst ~= nil and state.pendingRemoval == inst.id and inst.id ~= SELF_ID
	local can_install = entry.orphan == nil and type(entry.installUrls) == "table" and #entry.installUrls > 0
	local self_plugin = inst ~= nil and inst.id == SELF_ID

	if confirming then
		table.insert(body, ui.text({
			ui.span("确定要卸载 ", "warning"),
			ui.span(inst.name or inst.id, "strong"),
			ui.span(" 吗？技能目录会被删除。", "warning"),
		}))
		table.insert(actions, ui.button("确认卸载", {
			icon = "trash",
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
			table.insert(actions, ui.button("卸载", {
				icon = "trash",
				variant = "danger",
				keys = { "d" },
				disabled = busy and "有操作正在进行" or false,
				actions = { click = "remove" },
			}))
		end

		local has_url = entry.homepage and entry.homepage ~= ""
		if has_url or inst then
			table.insert(actions, ui.button(if has_url then "GitHub" else "目录", {
				icon = if has_url then "globe" else "folder-open",
				variant = if #actions == 0 then "primary" else "default",
				keys = { "o" },
				actions = { click = "open" },
			}))
		end
		if has_url then
			table.insert(actions, ui.button("复制链接", {
				icon = "copy",
				variant = "quiet",
				actions = { click = "copy-link" },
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
		table.insert(body, ui.node("row", {
			key = "actions",
			gap = "sm",
			wrap = true,
			align = "center",
		}, actions))
	end

	if state.log and state.log ~= "" and (state.show_log or (state.message and state.message.tone == "error" and state.message.entryKey == entry.key)) then
		table.insert(body, ui.code(catalog.tail(catalog.clean_log(state.log), 2400)))
	end

	local meta = if entry.version and entry.version ~= "" then "v" .. entry.version else "未标注版本"
	if entry.categoryName and entry.categoryName ~= "" then
		meta = meta .. " · " .. entry.categoryName
	end
	local card = ui.card({ ui.span(entry.name, "strong") }, body)
	local p = card.p or {}
	p.key = "detail"
	p.icon = entry.icon or "sparkle"
	p.meta = meta
	p.role = "skill-detail"
	card.p = p
	return card
end

local function empty_error_view(state, cx)
	local err = store.catalog_error() or "未知错误"
	if state.message and state.message.tone == "error" and state.message.entryKey == nil then
		err = state.message.text .. "（" .. err .. "）"
	end
	return ui.node("empty", {
		key = "empty",
		icon = "sparkle",
		title = "无法加载技能库",
		text = err,
		tone = "error",
	}, {
		ui.button("重试", {
			icon = "repeat",
			variant = "primary",
			keys = { "r" },
			actions = { click = "retry" },
		}),
		ui.button("打开技能库仓库", {
			icon = "globe",
			actions = { click = "open-repo" },
		}),
	})
end

local function main_view(state, cx): any
	local entries = store.entries()
	local loading = store.catalog_loading()
	local cat_err = store.catalog_error()
	local inst_err = store.installed_error()
	local meta = store.meta()
	local counts = store.counts()
	local repo = meta.repo or "jwl93/skills"

	local head_spans: { any } = {
		ui.span("技能库", "strong"),
		ui.span("  " .. repo, "muted"),
	}
	if loading then
		table.insert(head_spans, ui.span("  · 刷新中…", "pending"))
	end

	local header = set_key(ui.row({
		ui.node("icon", { name = "sparkle", tone = "accent" }),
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
		ui.button("GitHub", {
			icon = "globe",
			size = "sm",
			variant = "quiet",
			actions = { click = "open-repo" },
		}),
	}), "header")
	header.p.role = "skill-header"

	if #entries == 0 then
		local list_children: { any } = { header }
		if loading then
			table.insert(list_children, ui.progress(nil, "正在获取技能库目录…"))
		elseif cat_err ~= nil then
			table.insert(list_children, empty_error_view(state, cx))
		else
			table.insert(list_children, ui.node("empty", {
				key = "empty",
				icon = "sparkle",
				title = "技能库为空",
				text = "目录中还没有技能，或搜索条件过严。",
			}, {
				ui.button("清除搜索", {
					icon = "funnel-x",
					actions = { click = "clear" },
				}),
				ui.button("打开技能库仓库", {
					icon = "globe",
					actions = { click = "open-repo" },
				}),
			}))
		end
		return ui.col(list_children)
	end

	local visible = current_entries(state)
	local selected = select_default(state, visible)
	local has_warning = cat_err ~= nil or inst_err ~= nil
	local tc = tab_counts(state)

	local stats_items = {
		{ label = "技能", value = tostring(counts.total) },
		{ label = "已安装", value = tostring(counts.installed), tone = if counts.installed > 0 then "success" else nil },
		{ label = "官方", value = tostring(counts.official) },
		{ label = "分类", value = tostring(#store.categories()) },
	}
	local stats = ui.stats(stats_items)
	stats.p = stats.p or {}
	stats.p.key = "stats"
	stats.p.role = "skill-stats"

	local filters = {
		{ id = "all", label = "全部", badge = tostring(tc.all) },
		{ id = "installed", label = "已安装", badge = tostring(tc.installed) },
		{ id = "official", label = "官方", badge = tostring(tc.official) },
		{ id = "featured", label = "精选", badge = tostring(tc.featured) },
	}

	local input = ui.node("input", {
		key = "query",
		text = state.query,
		cursor = catalog.utf16_len(state.query),
		placeholder = "搜索技能名称、标签或说明…",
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

	local cc = category_counts(state)
	local cat_items: { any } = { { id = CATEGORY_ALL, label = "全部", count = cc[CATEGORY_ALL] or 0 } }
	for _, c in ipairs(store.categories()) do
		table.insert(cat_items, { id = c.id, label = c.name, count = cc[c.id] or 0 })
	end
	local nav = ui.node("nav", {
		key = "categories",
		variant = "pills",
		active = state.category,
		items = cat_items,
	})

	local toolbar = ui.node("row", {
		key = "toolbar",
		gap = "sm",
		wrap = true,
		align = "center",
	}, {
		tabs,
		ui.node("row", { grow = 1 }),
		nav,
	})

	local filters_active = has_active_filters(state)
	local summary: any = nil
	if filters_active then
		local spans: { any } = {
			ui.span(string.format("显示 %d 条", #visible), "muted"),
		}
		if state.filter ~= "all" then
			local names = { all = "全部", installed = "已安装", official = "官方", featured = "精选" }
			table.insert(spans, ui.span(" · 类型：" .. (names[state.filter] or state.filter), "muted"))
		end
		if state.category ~= CATEGORY_ALL then
			for _, c in ipairs(store.categories()) do
				if c.id == state.category then
					table.insert(spans, ui.span(" · 分类：" .. c.name, "muted"))
					break
				end
			end
		end
		if state.query ~= "" then
			table.insert(spans, ui.span(" · 搜索：" .. state.query, "muted"))
		end
		summary = set_key(ui.node("row", {
			gap = "sm",
			wrap = true,
			align = "center",
		}, {
			ui.text(spans),
			ui.node("row", { grow = 1 }),
			ui.button("清除筛选", {
				icon = "funnel-x",
				size = "sm",
				variant = "quiet",
				actions = { click = "clear-filters" },
			}),
		}), "summary")
	end

	local items: { any } = {}
	for _, e in ipairs(visible) do
		local inst = store.installed_for(e)
		local row_children: { any } = {
			ui.text({ ui.span(e.name, "strong") }),
		}
		if e.official then
			table.insert(row_children, ui.badge("官方", "accent"))
		end
		if e.featured then
			table.insert(row_children, ui.badge("精选", "info"))
		end
		if inst then
			table.insert(row_children, ui.badge("已安装", "success"))
		end
		local value_spans: { any } = {}
		if state.busy and state.busy.entryKey == e.key then
			value_spans = { ui.span("进行中…", "warning") }
		elseif e.version and e.version ~= "" then
			value_spans = { ui.span("v" .. e.version, "muted") }
		end
		local tone: string? = nil
		if inst then
			tone = "success"
		elseif e.official then
			tone = "accent"
		end
		table.insert(items, ui.node("item", {
			key = e.key,
			icon = e.icon or "sparkle",
			tone = tone,
			detail = e.summary or "",
			value = value_spans,
		}, {
			ui.node("row", { gap = "xs", align = "center" }, row_children),
		}))
	end

	local list = ui.node("list", {
		key = "results",
		selected = if selected then LIST_PREFIX .. selected.key else nil,
		filter = state.query,
		empty = { ui.span(if filters_active then "没有符合筛选条件的技能" else "技能库为空", "muted") },
		max = { lines = list_lines(cx, has_warning) },
	}, items)

	local root_children: { any } = { header, stats, input, toolbar }
	if summary ~= nil then
		table.insert(root_children, summary)
	end
	if cat_err ~= nil then
		table.insert(root_children, set_key(ui.text({
			ui.span("技能库刷新失败：" .. cat_err .. "，当前显示缓存目录。", "warning"),
		}), "warning"))
	end
	if inst_err ~= nil then
		table.insert(root_children, set_key(ui.text({
			ui.span("已安装列表刷新失败：" .. inst_err, "warning"),
		}), "warning-inst"))
	end

	local list_col = ui.node("col", {
		key = "results-pane",
		role = "skill-list-pane",
		grow = 1,
		basis = 0,
		gap = "sm",
	}, { list })

	local content_children: { any } = { list_col }
	if selected then
		table.insert(content_children, ui.node("col", {
			key = "detail-pane",
			role = "skill-detail-pane",
			basis = "content",
			min = { w = "44ch" },
			max = { w = "64ch" },
		}, {
			detail_view(state, selected, store.installed_for(selected), cx),
		}))
	else
		table.insert(content_children, ui.node("col", {
			key = "detail-pane",
			role = "skill-detail-pane",
			basis = "content",
			min = { w = "44ch" },
			max = { w = "64ch" },
		}, {
			ui.node("empty", {
				key = "no-match",
				icon = "search",
				title = "没有匹配的技能",
				text = "调整搜索词或清除筛选条件后重试。",
			}, {
				ui.button("清除筛选", {
					icon = "funnel-x",
					actions = { click = "clear-filters" },
				}),
			}),
		}))
	end
	table.insert(root_children, ui.node("row", {
		key = "content",
		role = "skill-content",
		gap = "lg",
		align = "stretch",
	}, content_children))

	local root = ui.col(root_children)
	root.p = root.p or {}
	root.p.role = "skill-page"
	return root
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
			category = CATEGORY_ALL,
			selectedKey = nil,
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
			if type(saved.category) == "string" and saved.category ~= "" then
				st.category = saved.category
			end
			if type(saved.selectedKey) == "string" then
				st.selectedKey = saved.selectedKey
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
		local n = #store.entries()
		if n > 0 then
			return "技能市场 (" .. n .. ")"
		end
		return "技能市场"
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
				return request_remove(state, store.installed_for(selected), selected.key)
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
			elseif has_active_filters(state) then
				clear_filters(state, cx)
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
			if ev.id == TABS_ID then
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
			elseif ev.id == NAV_ID and type(ev.item) == "string" then
				if ev.item == CATEGORY_ALL then
					state.category = CATEGORY_ALL
				else
					for _, c in ipairs(store.categories()) do
						if c.id == ev.item then
							state.category = ev.item
							break
						end
					end
				end
				state.pendingRemoval = nil
				if state.searchFocused then
					blur_search(state, cx)
				end
				return
			elseif ev.id == LIST_ID and type(ev.item) == "string" then
				local key = string.sub(ev.item, #LIST_PREFIX + 1)
				for _, e in ipairs(current_entries(state)) do
					if e.key == key then
						state.selectedKey = e.key
						state.pendingRemoval = nil
						break
					end
				end
				if state.searchFocused then
					blur_search(state, cx)
				end
				return
			end
		elseif ev.ev == "activate" and ev.id == LIST_ID and type(ev.item) == "string" then
			local key = string.sub(ev.item, #LIST_PREFIX + 1)
			for _, e in ipairs(current_entries(state)) do
				if e.key == key then
					state.selectedKey = e.key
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
		elseif act == "clear-filters" then
			clear_filters(state, cx)
		elseif act == "refresh" or act == "retry" then
			if act == "retry" then
				state.message = nil
			end
			store.ensure_catalog(true)
			store.refresh_installed()
		elseif act == "open-repo" then
			pcall(function()
				cx:open(PAGE_URL)
			end)
		elseif act == "install" or act == "update" then
			install_selected(state, cx)
		elseif act == "remove" then
			request_remove(state, inst, if selected then selected.key else nil)
		elseif act == "confirm-remove" then
			start_remove(state, cx, selected, inst)
		elseif act == "cancel" then
			state.pendingRemoval = nil
		elseif act == "open" then
			open_target(cx, selected, inst)
		elseif act == "copy-link" then
			if selected and selected.homepage and selected.homepage ~= "" then
				pcall(function()
					cx:copy(selected.homepage)
				end)
			end
		elseif act == "toggle-log" then
			state.show_log = not state.show_log
		end
	end,

	save = function(state): any
		return {
			query = state.query,
			filter = state.filter,
			category = state.category,
			selectedKey = state.selectedKey,
			show_log = state.show_log,
			message = state.message,
			log = state.log,
			busy = state.busy,
		}
	end,

	font = "sans",
})
