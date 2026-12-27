--!nonstrict
-- The skill marketplace block: search SkillHub, inspect skills, and
-- install/update/remove them under ~/.agents/skills.

local catalog = require("./catalog")
local store = require("./store")
local ui = tern.ui

local PAGE_URL = "https://skillhub.cn"
local SELF_ID = tern.plugin.id
local OP_TIMEOUT_MS = 180000
local LIST_ID = "main.content.results-pane.results"
local LIST_PREFIX = LIST_ID .. "."
local QUERY_ID = "main.query"
local FILTER_ORDER = { "all", "installed", "verified", "community" }
local CATEGORY_ALL = "全部"
local SOURCE_ALL = "全部"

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

local function category_value(state): string
	local v = state.category
	if type(v) ~= "string" or v == "" or v == "all" then
		return CATEGORY_ALL
	end
	return v
end

local function source_value(state): string
	local v = state.source
	if type(v) ~= "string" or v == "" or v == "all" then
		return SOURCE_ALL
	end
	return v
end

local function category_matches(entry, value: string): boolean
	if value == CATEGORY_ALL then
		return true
	end
	local cat = entry.category or ""
	if string.sub(value, 1, 4) == "top:" then
		return catalog.top_category(cat) == string.sub(value, 5)
	elseif string.sub(value, 1, 4) == "cat:" then
		return cat == string.sub(value, 5)
	end
	return true
end

local function source_matches(entry, value: string): boolean
	if value == SOURCE_ALL then
		return true
	end
	return entry.sourceKey == value
end

local function type_matches(entry, filter: string, inst: any): boolean
	if filter == "installed" then
		return inst ~= nil
	elseif filter == "verified" then
		return entry.verified == true
	elseif filter == "community" then
		return entry.sourceKey == "src:community"
	end
	return true
end

-- Entries matching every filter except `ignore` ("category" or "source"),
-- used to compute facet counts for the filter menus.
local function pool_entries(state, ignore: string?): { any }
	local tokens = catalog.tokens(state.query)
	local filter = state.filter or "all"
	local category = category_value(state)
	local source = source_value(state)
	local out: { any } = {}
	local function keep(entry, inst)
		if not type_matches(entry, filter, inst) then
			return false
		end
		if ignore ~= "category" and not category_matches(entry, category) then
			return false
		end
		if ignore ~= "source" and not source_matches(entry, source) then
			return false
		end
		return catalog.matches(entry, tokens, inst)
	end
	for _, e in ipairs(store.catalog_entries()) do
		local inst = store.installed_for(e)
		if keep(e, inst) then
			table.insert(out, e)
		end
	end
	if filter == "installed" then
		for _, orphan in ipairs(store.orphan_entries()) do
			if keep(orphan, orphan.orphan) then
				table.insert(out, orphan)
			end
		end
	end
	return out
end

-- All entries that can contribute filter labels, kept stable across type
-- switches so a selected value always has a readable label.
local function option_entries(_state): { any }
	local out: { any } = {}
	for _, e in ipairs(store.catalog_entries()) do
		table.insert(out, e)
	end
	for _, orphan in ipairs(store.orphan_entries()) do
		table.insert(out, orphan)
	end
	return out
end

local function split_category(cat: string?): (string, string?)
	local top, rest = string.match(cat or "", "^([^·]+)·%s*(.*)$")
	if top then
		return catalog.trim(top), catalog.trim(rest)
	end
	return catalog.top_category(cat), nil
end

local function build_category_options(state): { any }
	local pool = pool_entries(state, "category")
	local counts: { [string]: number } = {}
	local top_counts: { [string]: number } = {}
	for _, e in ipairs(pool) do
		local cat = e.category or "未分类"
		counts[cat] = (counts[cat] or 0) + 1
		local top = catalog.top_category(cat)
		top_counts[top] = (top_counts[top] or 0) + 1
	end
	local groups: { [string]: any } = {}
	local order: { string } = {}
	for _, e in ipairs(option_entries(state)) do
		local cat = e.category or "未分类"
		local top, sub = split_category(cat)
		local grp = groups[top]
		if not grp then
			grp = { subs = {}, seen = {} }
			groups[top] = grp
			table.insert(order, top)
		end
		if sub and sub ~= "" and not grp.seen[cat] then
			grp.seen[cat] = true
			table.insert(grp.subs, cat)
		end
	end
	table.sort(order, function(a, b)
		local ca, cb = top_counts[a] or 0, top_counts[b] or 0
		if ca ~= cb then
			return ca > cb
		end
		return string.lower(a) < string.lower(b)
	end)
	local options: { any } = {
		{ value = CATEGORY_ALL, label = "全部", detail = tostring(#pool) },
	}
	for _, top in ipairs(order) do
		local grp = groups[top]
		table.sort(grp.subs, function(a, b)
			local ca, cb = counts[a] or 0, counts[b] or 0
			if ca ~= cb then
				return ca > cb
			end
			return string.lower(a) < string.lower(b)
		end)
		table.insert(options, {
			value = "top:" .. top,
			label = "全部 " .. top,
			detail = tostring(top_counts[top] or 0),
			group = top,
		})
		for _, cat in ipairs(grp.subs) do
			table.insert(options, {
				value = "cat:" .. cat,
				label = cat,
				detail = tostring(counts[cat] or 0),
				group = top,
			})
		end
	end
	return options
end

local function build_source_options(state): { any }
	local pool = pool_entries(state, "source")
	local counts: { [string]: number } = {}
	for _, e in ipairs(pool) do
		local key = e.sourceKey or "local"
		counts[key] = (counts[key] or 0) + 1
	end
	local labels: { [string]: string } = {}
	local keys: { string } = {}
	for _, e in ipairs(option_entries(state)) do
		local key = e.sourceKey or "local"
		if labels[key] == nil then
			labels[key] = e.source or "本地"
			table.insert(keys, key)
		end
	end
	table.sort(keys, function(a, b)
		local ca, cb = counts[a] or 0, counts[b] or 0
		if ca ~= cb then
			return ca > cb
		end
		return string.lower(labels[a]) < string.lower(labels[b])
	end)
	local options: { any } = {
		{ value = SOURCE_ALL, label = "全部", detail = tostring(#pool) },
	}
	for _, key in ipairs(keys) do
		table.insert(options, {
			value = key,
			label = labels[key],
			detail = tostring(counts[key] or 0),
		})
	end
	return options
end

local function select_options(state, kind: string): { any }
	if kind == "category" then
		return build_category_options(state)
	end
	return build_source_options(state)
end

local function filter_select_options(options: { any }, query: string): { any }
	local tokens = catalog.tokens(query)
	if #tokens == 0 then
		return options
	end
	local out: { any } = {}
	for _, opt in ipairs(options) do
		local hay = string.lower(
			tostring(opt.label or "") .. " " .. tostring(opt.group or "") .. " " .. tostring(opt.value or "")
		)
		local ok = true
		for _, tok in ipairs(tokens) do
			if string.find(hay, tok, 1, true) == nil then
				ok = false
				break
			end
		end
		if ok then
			table.insert(out, opt)
		end
	end
	return out
end

local function shown_select(state, kind: string)
	local all = select_options(state, kind)
	local shown = if state.selectOpen == kind
		then filter_select_options(all, state.selectQuery or "")
		else all
	local active: string? = nil
	if state.selectOpen == kind then
		active = state.selectActive
		local found = false
		for _, opt in ipairs(shown) do
			if opt.value == active then
				found = true
				break
			end
		end
		if not found then
			active = if shown[1] then shown[1].value else nil
		end
	end
	return all, shown, active
end

local function set_filter_value(state, kind: string, value: any)
	local v = if type(value) == "string" and value ~= "" then value else CATEGORY_ALL
	if kind == "category" then
		state.category = v
	elseif kind == "source" then
		state.source = v
	end
	state.selectOpen = nil
	state.selectQuery = ""
	state.selectActive = ""
	state.pendingRemoval = nil
end

local function reset_select_active(state, kind: string)
	local all = select_options(state, kind)
	local shown = filter_select_options(all, state.selectQuery or "")
	state.selectActive = if shown[1] then shown[1].value else ""
end

local function select_move(state, kind: string, delta: number)
	local _, shown, active = shown_select(state, kind)
	if #shown == 0 then
		return
	end
	local idx = 0
	for i, opt in ipairs(shown) do
		if opt.value == active then
			idx = i
			break
		end
	end
	if idx == 0 then
		idx = if delta > 0 then 1 else #shown
	else
		idx = math.clamp(idx + delta, 1, #shown)
	end
	state.selectActive = shown[idx].value
end

local function select_commit(state, kind: string): boolean
	local _, shown, active = shown_select(state, kind)
	local value = active
	if value == nil and shown[1] then
		value = shown[1].value
	end
	if value ~= nil then
		set_filter_value(state, kind, value)
		return true
	end
	return false
end

local function select_option_label(options: { any }, value: string): string?
	for _, opt in ipairs(options) do
		if opt.value == value then
			return opt.label
		end
	end
	return nil
end

-- Counts on the type tabs, facet-counted against the active search,
-- category and source filters but ignoring the current type tab.
local function query_tokens(state): { string }
	if state.query ~= "" and store.catalog_query() == state.query then
		return {}
	end
	return catalog.tokens(state.query)
end

local function tab_counts(state)
	local tokens = query_tokens(state)
	local category = category_value(state)
	local source = source_value(state)
	local counts = { all = 0, installed = 0, verified = 0, community = 0 }
	local function matches(entry, inst)
		return category_matches(entry, category)
			and source_matches(entry, source)
			and catalog.matches(entry, tokens, inst)
	end
	for _, e in ipairs(store.catalog_entries()) do
		local inst = store.installed_for(e)
		if matches(e, inst) then
			counts.all += 1
			if e.verified == true then
				counts.verified += 1
			end
			if e.sourceKey == "src:community" then
				counts.community += 1
			end
			if inst then
				counts.installed += 1
			end
		end
	end
	for _, orphan in ipairs(store.orphan_entries()) do
		if matches(orphan, orphan.orphan) then
			counts.installed += 1
		end
	end
	return counts
end

local function has_active_filters(state): boolean
	return state.query ~= ""
		or (state.filter or "all") ~= "all"
		or category_value(state) ~= CATEGORY_ALL
		or source_value(state) ~= SOURCE_ALL
end

local function current_entries(state)
	local tokens = query_tokens(state)
	local filter = state.filter or "all"
	local category = category_value(state)
	local source = source_value(state)
	local vis: { any } = {}
	local function keep(entry, inst)
		return type_matches(entry, filter, inst)
			and category_matches(entry, category)
			and source_matches(entry, source)
			and catalog.matches(entry, tokens, inst)
	end
	for _, e in ipairs(store.catalog_entries()) do
		local inst = store.installed_for(e)
		if keep(e, inst) then
			table.insert(vis, e)
		end
	end
	if filter == "installed" then
		for _, orphan in ipairs(store.orphan_entries()) do
			if keep(orphan, orphan.orphan) then
				table.insert(vis, orphan)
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
		elseif busy.action == "remove" or busy.action == "unlink" then
			verb = "已卸载"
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

local function start_operation(state, cx, action: string, target: string, label: string, entryId: string?, pluginId: string?)
	state.cx = cx
	if state.busy then
		return
	end
	if tern.runtime.os == "ios" then
		state.message = { tone = "error", text = "iOS 上无法运行技能安装脚本" }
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
		end,
		pluginId
	)
	if not child then
		state.message = { tone = "error", text = "无法启动技能操作：" .. tostring(err) }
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
		if inst.dir then
			target = inst.dir
		elseif inst.origin and inst.origin.url then
			target = inst.origin.url
		else
			target = store.skills_dir() .. "/" .. inst.id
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
		state.message = { tone = "warning", text = "不能卸载正在运行的技能市场" }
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
	if entry.kind ~= "skill" or not entry.installSrc then
		return false
	end
	local action = if inst then "update" else "install"
	start_operation(state, cx, action, entry.installSrc, entry.name, entry.id, inst and inst.id or nil)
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
	state.source = SOURCE_ALL
	state.selectOpen = nil
	state.selectQuery = ""
	state.selectActive = ""
	state.pendingRemoval = nil
	if state.searchFocused then
		blur_search(state, cx)
	end
end

local function list_lines(cx, has_warning: boolean): number
	local reserved = if has_warning then 13 else 10
	return math.max(6, math.floor((cx.rows - reserved) * 0.62))
end

local function fmt_count(n: any): string
	local v = tonumber(n) or 0
	if v >= 10000 then
		local w = v / 10000
		if w >= 100 then
			return string.format("%.0f万", w)
		end
		return string.format("%.1f万", w)
	end
	return tostring(math.floor(v))
end

local function detail_view(state, entry, inst, cx)
	local info = catalog.kind_info(entry.kind)
	local body: { any } = {}
	if entry.description and entry.description ~= "" then
		table.insert(body, ui.text(catalog.excerpt(entry.description, 300)))
	end

	local rows: { any } = {
		{ "类型", info.label },
		{ "分类", entry.category or "—" },
	}
	if entry.source and entry.source ~= "" then
		local source_text = entry.source
		if entry.verified == true then
			source_text = source_text .. " · 已认证"
		end
		table.insert(rows, { "来源", source_text })
	end
	if entry.owner and entry.owner ~= "" then
		table.insert(rows, { "作者", entry.owner })
	end
	if entry.version and entry.version ~= "" then
		table.insert(rows, { "版本", entry.version })
	end
	if entry.kind == "skill" then
		table.insert(rows, {
			"统计",
			string.format("下载 %s · 收藏 %s · 安装 %s", fmt_count(entry.downloads), fmt_count(entry.stars), fmt_count(entry.installs)),
		})
		if entry.namespace and entry.namespace ~= "" and entry.slug and entry.slug ~= "" then
			table.insert(rows, { "标识", { ui.span(entry.namespace .. "/" .. entry.slug, "code") } })
		end
		if entry.tags and entry.tags ~= "" then
			table.insert(rows, { "标签", catalog.excerpt(entry.tags, 96) })
		end
	end
	if entry.url and entry.url ~= "" then
		table.insert(rows, { "链接", ui.link(catalog.pretty_url(entry.url), entry.url, "link") })
	elseif inst and inst.dir then
		table.insert(rows, { "本地目录", { ui.span(inst.dir, "path") } })
	end

	if inst then
		local text = string.format("已安装 · %s %s", inst.id, inst.version or "")
		if inst.localSkill then
			text = text .. " · 本机手工安装"
		end
		table.insert(rows, { "状态", { ui.span(text, "success") } })
	elseif entry.kind == "skill" and entry.installSrc then
		table.insert(rows, { "状态", { ui.span("未安装", "muted") } })
	else
		table.insert(rows, { "状态", { ui.span("仅可查看", "muted") } })
	end
	table.insert(body, ui.kv(rows))

	table.insert(body, ui.text({
		ui.span("第三方技能可能包含可执行脚本；安装后请先查看文件，再确认运行。", "muted"),
	}))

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
	local can_install = entry.kind == "skill" and entry.installSrc ~= nil and entry.orphan == nil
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

		local has_url = entry.url and entry.url ~= ""
		if has_url or inst then
			table.insert(actions, ui.button(if has_url then "SkillHub" else "目录", {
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
			gap = "sm",
			wrap = true,
			align = "center",
		}, actions))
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
		icon = "sparkle",
		title = "无法加载 SkillHub 技能目录",
		text = err,
		tone = "error",
	}, {
		ui.button("重试", {
			icon = "repeat",
			variant = "primary",
			keys = { "r" },
			actions = { click = "retry" },
		}),
		ui.button("打开 SkillHub", {
			icon = "globe",
			actions = { click = "open-catalog" },
		}),
	})
end

local function main_view(state, cx): any
	local counts = store.counts()
	local tc = tab_counts(state)
	local entries_list = store.catalog_entries()
	local loading = store.catalog_loading()
	local cat_err = store.catalog_error()
	local inst_err = store.installed_error()

	local head_spans: { any } = {
		ui.span("技能市场", "strong"),
	}
	local loaded_count = #entries_list
	local total_count = store.catalog_total()
	if total_count > 0 then
		local count_text = if loaded_count < total_count
			then string.format("已加载 %d / 共 %d 条", loaded_count, total_count)
			else string.format("共 %d 条", total_count)
		table.insert(head_spans, ui.span(
			string.format("  SkillHub · %s · 已安装 %d", count_text, counts.installed),
			"muted"
		))
	end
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
		ui.button("SkillHub", {
			icon = "globe",
			size = "sm",
			variant = "quiet",
			actions = { click = "open-catalog" },
		}),
	}), "header")

	if #entries_list == 0 then
		local list_children: { any } = { header }
		if loading then
			table.insert(list_children, ui.progress(nil, "正在获取 SkillHub 技能目录…"))
		elseif cat_err ~= nil then
			table.insert(list_children, empty_error_view(state, cx))
		else
			table.insert(list_children, ui.node("empty", {
				key = "empty",
				icon = "sparkle",
				title = "没有找到技能",
				text = if state.query ~= ""
					then "换个关键词试试，或清除搜索条件查看全部技能。"
					else "SkillHub 当前没有返回可用技能。",
			}, {
				ui.button("清除搜索", {
					icon = "funnel-x",
					actions = { click = "clear" },
				}),
				ui.button("打开 SkillHub", {
					icon = "globe",
					actions = { click = "open-catalog" },
				}),
			}))
		end
		return ui.col(list_children)
	end

	local visible = current_entries(state)
	local selected = select_default(state, visible)
	local has_warning = cat_err ~= nil or inst_err ~= nil

	local filters = {
		{ id = "all", label = "全部 " .. tostring(tc.all) },
		{ id = "installed", label = "已安装 " .. tostring(tc.installed) },
		{ id = "verified", label = "已认证 " .. tostring(tc.verified) },
		{ id = "community", label = "社区 " .. tostring(tc.community) },
	}

	local input = ui.node("input", {
		key = "query",
		text = state.query,
		cursor = catalog.utf16_len(state.query),
		placeholder = "搜索 SkillHub 技能名称、描述或标签…",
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

	local cat_all, cat_shown, cat_active = shown_select(state, "category")
	local src_all, src_shown, src_active = shown_select(state, "source")
	local category_open = state.selectOpen == "category"
	local source_open = state.selectOpen == "source"
	local category_select = ui.node("select", {
		key = "category",
		variant = "quiet",
		label = "分类",
		value = category_value(state),
		options = cat_shown,
		search = true,
		open = category_open,
		query = if category_open then state.selectQuery else "",
		cursor = if category_open then catalog.utf16_len(state.selectQuery) else nil,
		active = cat_active,
		total = #cat_all,
		empty = "没有匹配的分类",
		placeholder = "搜索分类…",
		title = "按分类筛选",
	})
	local source_select = ui.node("select", {
		key = "source",
		variant = "quiet",
		label = "来源",
		value = source_value(state),
		options = src_shown,
		search = true,
		open = source_open,
		query = if source_open then state.selectQuery else "",
		cursor = if source_open then catalog.utf16_len(state.selectQuery) else nil,
		active = src_active,
		total = #src_all,
		empty = "没有匹配的来源",
		placeholder = "搜索来源…",
		title = "按来源筛选",
	})
	local toolbar = ui.node("row", {
		key = "toolbar",
		gap = "sm",
		wrap = true,
		align = "center",
	}, {
		tabs,
		ui.node("row", { grow = 1 }),
		category_select,
		source_select,
	})

	local filters_active = has_active_filters(state)
	local summary: any = nil
	if filters_active then
		local spans: { any } = {
			ui.span(string.format("显示 %d 条", #visible), "muted"),
		}
		if category_value(state) ~= CATEGORY_ALL then
			local label = select_option_label(cat_all, category_value(state)) or category_value(state)
			table.insert(spans, ui.span(" · 分类：" .. label, "muted"))
		end
		if source_value(state) ~= SOURCE_ALL then
			local label = select_option_label(src_all, source_value(state)) or source_value(state)
			table.insert(spans, ui.span(" · 来源：" .. label, "muted"))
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
		local info = catalog.kind_info(e.kind)
		local value: any
		if state.busy and state.busy.entryId == e.id then
			value = { ui.span("进行中…", "warning") }
		elseif inst then
			value = { ui.span("已安装", "success") }
		else
			local spans: { any } = {}
			if e.verified == true then
				table.insert(spans, ui.span("已认证", "accent"))
				table.insert(spans, ui.span(" · ", "muted"))
			end
			if e.kind == "skill" then
				table.insert(spans, ui.span(fmt_count(e.downloads) .. " 下载", "muted"))
			else
				table.insert(spans, ui.span(info.label, "muted"))
			end
			value = spans
		end
		local detail = catalog.excerpt(e.description or "", 76)
		if detail == "" and e.namespace and e.slug then
			detail = e.namespace .. "/" .. e.slug
		end
		table.insert(items, {
			label = e.name,
			detail = detail,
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
	lp.empty = { ui.span(if filters_active then "没有符合筛选条件的条目" else "目录为空", "muted") }
	lp.max = { lines = list_lines(cx, has_warning) }
	list.p = lp
	if list.c then
		for i, e in ipairs(visible) do
			if list.c[i] then
				list.c[i].p = list.c[i].p or {}
				list.c[i].p.key = e.key
			end
		end
	end

	local root_children: { any } = { header, input, toolbar }
	if summary ~= nil then
		table.insert(root_children, summary)
	end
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

	local list_col_children: { any } = { list }
	local more_error = store.catalog_more_error()
	if store.catalog_has_more() or store.catalog_loading_more() or more_error ~= nil then
		local footer_text = if more_error ~= nil
			then "加载更多失败：" .. more_error
			else string.format("已加载 %d / 共 %d 条", loaded_count, total_count)
		local footer = set_key(ui.node("row", {
			gap = "sm",
			align = "center",
			role = "market-more",
		}, {
			ui.text({ ui.span(footer_text, if more_error ~= nil then "warning" else "muted") }),
			ui.node("row", { grow = 1 }),
			ui.button(if store.catalog_loading_more() then "加载中…" else "加载更多", {
				size = "sm",
				variant = "quiet",
				keys = { "m" },
				actions = { click = "load-more" },
				busy = store.catalog_loading_more(),
				disabled = store.catalog_loading_more() and "正在加载更多" or false,
			}),
		}), "more")
		table.insert(list_col_children, footer)
	end
	local list_col = ui.node("col", {
		key = "results-pane",
		role = "market-list-pane",
		grow = 1,
		basis = 0,
		gap = "sm",
	}, list_col_children)
	local content_children: { any } = { list_col }
	if selected then
		table.insert(content_children, ui.node("col", {
			key = "detail-pane",
			role = "market-detail-pane",
			basis = "content",
			min = { w = "44ch" },
			max = { w = "64ch" },
		}, {
			detail_view(state, selected, store.installed_for(selected), cx),
		}))
	end
	table.insert(root_children, ui.node("row", {
		key = "content",
		role = "market-content",
		gap = "lg",
		align = "stretch",
	}, content_children))
	local root = ui.col(root_children)
	root.p = root.p or {}
	root.p.role = "market-page"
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
			source = SOURCE_ALL,
			selectOpen = nil,
			selectQuery = "",
			selectActive = "",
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
			if type(saved.category) == "string" and saved.category ~= "" and saved.category ~= "all" then
				st.category = saved.category
			end
			if type(saved.source) == "string" and saved.source ~= "" and saved.source ~= "all" then
				st.source = saved.source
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
		store.ensure_catalog(false, st.query)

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

		if state.selectOpen then
			local kind = state.selectOpen
			if name == "escape" then
				state.selectOpen = nil
				state.selectQuery = ""
				state.selectActive = ""
				return true
			elseif name == "enter" then
				return select_commit(state, kind)
			elseif name == "up" then
				select_move(state, kind, -1)
				return true
			elseif name == "down" then
				select_move(state, kind, 1)
				return true
			elseif name == "home" then
				local _, shown = shown_select(state, kind)
				if shown[1] then
					state.selectActive = shown[1].value
				end
				return true
			elseif name == "end" then
				local _, shown = shown_select(state, kind)
				if shown[#shown] then
					state.selectActive = shown[#shown].value
				end
				return true
			elseif name == "backspace" then
				if ctrl or meta then
					state.selectQuery = ""
				else
					state.selectQuery = catalog.drop_last(state.selectQuery or "")
				end
				reset_select_active(state, kind)
				return true
			elseif name == "paste" then
				local pasted = string.gsub(tostring(text or ""), "[\r\n]+", " ")
				if pasted ~= "" then
					state.selectQuery = catalog.tail((state.selectQuery or "") .. pasted, 80)
					reset_select_active(state, kind)
				end
				return true
			elseif name == "tab" then
				state.selectOpen = nil
				state.selectQuery = ""
				state.selectActive = ""
				return true
			elseif not modded and type(text) == "string" and text ~= "" then
				local typed = string.gsub(text, "[\r\n]+", " ")
				state.selectQuery = catalog.tail((state.selectQuery or "") .. typed, 80)
				reset_select_active(state, kind)
				return true
			end
			return true
		end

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
				store.schedule_query(state.query)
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
				store.schedule_query(state.query)
				return true
			elseif name == "paste" then
				local pasted = string.gsub(text or "", "[\r\n]+", " ")
				if pasted ~= "" then
					state.query = catalog.tail(state.query .. pasted, 200)
					store.schedule_query(state.query)
				end
				return true
			elseif not modded and type(text) == "string" and text ~= "" then
				local typed = string.gsub(text, "[\r\n]+", " ")
				state.query = catalog.tail(state.query .. typed, 200)
				store.schedule_query(state.query)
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
		elseif k == "m" then
			store.load_more()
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
			if ev.id == "main.toolbar.filters" then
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
			elseif ev.id == LIST_ID and type(ev.item) == "string" then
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
		elseif ev.ev == "activate" and ev.id == LIST_ID and type(ev.item) == "string" then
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
		elseif ev.ev == "toggle" and (ev.id == "main.toolbar.category" or ev.id == "main.toolbar.source") then
			local kind = if ev.id == "main.toolbar.category" then "category" else "source"
			if ev.open then
				state.selectOpen = kind
				state.selectQuery = ""
				state.selectActive = if kind == "category" then category_value(state) else source_value(state)
			elseif state.selectOpen == kind then
				state.selectOpen = nil
				state.selectQuery = ""
				state.selectActive = ""
			end
			if state.searchFocused then
				blur_search(state, cx)
			end
			return
		elseif ev.ev == "change" and (ev.id == "main.toolbar.category" or ev.id == "main.toolbar.source") then
			local kind = if ev.id == "main.toolbar.category" then "category" else "source"
			set_filter_value(state, kind, ev.value)
			if state.searchFocused then
				blur_search(state, cx)
			end
			return
		end

		if ev.ev ~= "action" then
			return
		end
		local act = ev.act
		if act == "clear" then
			state.query = ""
			store.schedule_query(state.query)
		elseif act == "clear-filters" then
			clear_filters(state, cx)
		elseif act == "refresh" or act == "retry" then
			if act == "retry" then
				state.message = nil
			end
			store.ensure_catalog(true)
			store.refresh_installed()
		elseif act == "load-more" then
			store.load_more()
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
		elseif act == "copy-link" then
			if selected and selected.url and selected.url ~= "" then
				pcall(function() cx:copy(selected.url) end)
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
			category = state.category,
			source = state.source,
			selectedId = state.selectedId,
			show_log = state.show_log,
			message = state.message,
			log = state.log,
			busy = state.busy,
		}
	end,

	font = "sans",
})
