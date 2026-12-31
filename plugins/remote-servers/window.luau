--!nonstrict
-- Window half: palette commands and the private tern-remote-servers: link
-- scheme that the host block and widget use to open SSH tabs on this window.

local servers = require("./servers")
local BLOCK_KIND = servers.BLOCK_KIND
local TITLE_PREFIX = "远程服务器"
local TERMINAL_RATIO = 0.62
local BAR_RATIO = 0.34
local RATIO_ANCHOR_KEY = "layout:manager_ratio"
local RATIO_TERMINAL_KEY = "layout:terminal_ratio"

local ssh_panes: { [string]: number } = {}
local find_lca_split: any
local capture_layout_ratios: any
local set_pane_share: any
local set_ai_layout_ratios: any
local set_omp_layout_ratio: any

local function valid_ratio(value: any): number?
	local n = tonumber(value)
	if n and n > 0 and n < 1 then
		return n
	end
	return nil
end

local function toast_error(cx, text: string, sub: string?)
	pcall(function()
		cx:toast("error", text, sub)
	end)
end

-- Tern 1.0.8+：tern.fs.write/remove 返回 awaitable，在后台线程执行，错误经 :next 回调；
-- 1.0.7 及以前同步执行。on_done(ok, err, cx2) 在 1.0.7 同步调用，在 1.0.8+ 写入完成后调用。
local function write_file(file: string, text: string, on_done: (boolean, string?, any?) -> ())
	local ok, res = pcall(tern.fs.write, file, text)
	if not ok then
		local err = tostring(res)
		on_done(false, err)
		return
	end
	if type(res) == "userdata" and type(res.next) == "function" then
		res:next(function(_, err, cx2)
			on_done(err == nil, err and tostring(err) or nil, cx2)
		end)
		return
	end
	on_done(true, nil)
end

local function remove_file(file: string)
	local ok, res = pcall(tern.fs.remove, file)
	if ok and type(res) == "userdata" and type(res.next) == "function" then
		res:next(function(_, err)
			if err ~= nil then
				pcall(tern.log.warn, "remote-servers: 删除文件失败: " .. tostring(err))
			end
		end)
	end
end

local function open_manager(cx)
	pcall(capture_layout_ratios, cx)
	for _, pane in cx.session:panes() do
		if type(pane) == "table" and type(pane.title) == "string"
			and string.sub(pane.title, 1, #TITLE_PREFIX) == TITLE_PREFIX then
			pcall(function()
				cx.layout:focus(pane.pane)
			end)
			return
		end
	end
	local pane = cx:new_block(BLOCK_KIND, nil, "tab")
	if pane == nil then
		toast_error(cx, "远程服务器不可用", "请确认 remote-servers 插件已加载")
	end
end

local function remember_ssh_pane(server: any, pane: number?)
	if pane and type(server) == "table" and server.id then
		ssh_panes[tostring(server.id)] = pane
		tern.kv.set("ssh_terminal:" .. tostring(server.id), pane)
		tern.kv.set("ssh_terminal_rev:" .. tostring(pane), tostring(server.id))
	end
end

local function build_bound_prompt(server: any, terminalPane: number): string
	local address = servers.address(server)
	local name = tostring(server.name or server.host or "服务器")
	local pid = tostring(terminalPane)
	local lines = {
		"你已绑定到当前 Tern 窗口里的 SSH 终端，是这台机器的常驻 AI 助手。",
		"",
		"服务器：" .. address .. "（" .. name .. "）",
		"Tern 终端 pane ID：" .. pid,
		"我会直接在这个 omp 对话框里提问，后续问题都在当前会话继续，不需要新建会话。",
		"",
		"你可以直接操作这个现有 SSH 终端：",
		"- 读取终端输出：`tern capture " .. pid .. " --scrollback`",
		"- 在该终端执行命令：`tern run " .. pid .. " '<命令>'`（输入到当前登录会话并回车）",
		"- 发送按键或文本：`tern send " .. pid .. " text '<文本>'`",
		"优先在这个已有终端中操作，保留当前目录、环境变量和登录状态；不要另起 ssh，除非需要并行或该终端不可用。执行命令后可用 capture 确认结果。",
		"",
		"规则：只读检查可直接执行；写入、删除、重启、服务/权限/防火墙变更前，先说明影响与回滚方案。如果我已明确要求执行某个变更，可直接执行并报告结果；否则等待我确认。需要生成复杂命令时解释参数、风险和回滚方法。",
		"",
		"现在请只回复「AI 已就绪，可随时提问」，不要调用任何工具；然后等待我的问题。",
	}
	return table.concat(lines, "\n")
end

local function find_tab_omp(cx, terminalPane: number?): number?
	if not terminalPane then
		return nil
	end
	local tab = cx.session:tab_of(terminalPane)
	if not tab then
		return nil
	end
	local ok, list = pcall(function()
		return cx.agents:list()
	end)
	if not ok or type(list) ~= "table" then
		return nil
	end
	for _, row in ipairs(list) do
		if type(row) == "table" and type(row.pane) == "number" and row.pane ~= terminalPane then
			local cmd = tostring(row.command or row.agent_command or "")
			if string.find(cmd, "omp", 1, true) and cx.session:tab_of(row.pane) == tab then
				local bound = tern.kv.get("ai_omp_rev:" .. tostring(row.pane))
				local boundTerminal = type(bound) == "table" and tonumber(bound.terminal) or nil
				if not (boundTerminal and boundTerminal ~= terminalPane and cx.session:pane(boundTerminal)) then
					return row.pane
				end
			end
		end
	end
	return nil
end

local function attach_omp_pane(cx, server: any, terminalPane: number?, terminalRatio: number?): number?
	if not terminalPane or not cx.session:pane(terminalPane) then
		return nil
	end
	local key = "ai_omp:" .. tostring(terminalPane)
	local existing = tonumber(tern.kv.get(key))
	if existing and cx.session:pane(existing) then
		local okGet = pcall(function()
			cx.agents:get(existing)
		end)
		if okGet then
			return existing
		end
		tern.kv.set(key, nil)
	end
	local adopted = find_tab_omp(cx, terminalPane)
	if adopted then
		tern.kv.set(key, adopted)
		tern.kv.set("ai_omp_rev:" .. tostring(adopted), { terminal = terminalPane })
		return adopted
	end
	local prompt = build_bound_prompt(server, terminalPane)
	local ok, agent = pcall(function()
		return cx.agents:start({
			prompt = prompt,
			cwd = tern.plugin.data,
			how = "split",
		})
	end)
	if not ok or not agent then
		toast_error(cx, "无法打开绑定 AI 会话", tostring(agent))
		return nil
	end
	tern.kv.set(key, agent)
	tern.kv.set("ai_omp_rev:" .. tostring(agent), { terminal = terminalPane })
	pcall(function()
		cx.layout:move(agent, terminalPane, "down", { focus = false })
	end)
	pcall(function()
		set_omp_layout_ratio(cx, terminalPane, agent, terminalRatio)
	end)
	pcall(function()
		cx.layout:focus(terminalPane)
	end)
	return agent
end

local function launch_tab(cx, server: any)
	local okRatios, ratios = pcall(capture_layout_ratios, cx)
	if not okRatios then
		ratios = nil
	end
	local pane = cx.layout:new_tab({
		command = servers.ssh_command(server),
	}, { focus = true })
	if pane == nil then
		toast_error(cx, "无法打开 SSH 终端", servers.address(server))
		return nil
	end
	remember_ssh_pane(server, pane)
	attach_omp_pane(cx, server, pane, ratios and ratios.terminal)
	local okTab, tab = pcall(function()
		return cx.session:tab_of(pane)
	end)
	if okTab and tab then
		pcall(function()
			cx.layout:name_tab(tab, server.name or server.host or "SSH")
		end)
	end
	return pane
end

local function launch_split(cx, server: any, target: number?)
	local anchor = target or cx.session:focused()
	local launch = {
		command = servers.ssh_command(server),
	}
	if anchor and cx.session:pane(anchor) then
		local okRatios, ratios = pcall(capture_layout_ratios, cx, cx.session:tab_of(anchor))
		if not okRatios then
			ratios = nil
		end
		local pane = cx.layout:split(anchor, "right", launch)
		if pane then
			remember_ssh_pane(server, pane)
			if ratios and ratios.anchor then
				pcall(set_pane_share, cx, anchor, pane, "right", anchor, ratios.anchor)
			end
			attach_omp_pane(cx, server, pane, ratios and ratios.terminal)
			if ratios and ratios.anchor then
				pcall(set_pane_share, cx, anchor, pane, "right", anchor, ratios.anchor)
			end
			return pane
		end
	end
	return launch_tab(cx, server)
end

-- AI context sharing --------------------------------------------------------

local function is_context_file(path: any): boolean
	if type(path) ~= "string" or path == "" then
		return false
	end
	local prefix = tern.plugin.data .. "/ai/"
	return string.sub(path, 1, #prefix) == prefix and string.sub(path, -3) == ".md"
end

local function find_ssh_pane(cx, server: any): number?
	local tracked = ssh_panes[tostring(server.id)] or tonumber(tern.kv.get("ssh_terminal:" .. tostring(server.id)))
	if tracked and cx.session:pane(tracked) then
		return tracked
	end
	local host = tostring(server.host or "")
	local target = servers.target(server)
	local fallback: number? = nil
	local count = 0
	for _, p in ipairs(cx.session:panes()) do
		if type(p) == "table" and type(p.pane) == "number" then
			local title = tostring(p.title or "")
			if title ~= "" and ((host ~= "" and string.find(title, host, 1, true)) or string.find(title, target, 1, true)) then
				return p.pane
			end
			if p.program == "ssh" then
				count += 1
				fallback = p.pane
			end
		end
	end
	if count == 1 then
		return fallback
	end
	local okList, agents = pcall(function()
		return cx.agents:list()
	end)
	if okList and type(agents) == "table" then
		for _, row in ipairs(agents) do
			if type(row) == "table" and type(row.pane) == "number" then
				local cmd = tostring(row.command or row.agent_command or "")
				if string.find(cmd, "ssh", 1, true) and host ~= "" and string.find(cmd, host, 1, true) then
					ssh_panes[tostring(server.id)] = row.pane
					tern.kv.set("ssh_terminal:" .. tostring(server.id), row.pane)
					tern.kv.set("ssh_terminal_rev:" .. tostring(row.pane), tostring(server.id))
					return row.pane
				end
			end
		end
	end
	return nil
end

local function read_terminal_context(cx, server: any, paneOverride: number?): (string?, number?, string?)
	local pane = paneOverride
	if not (pane and cx.session:pane(pane)) then
		pane = find_ssh_pane(cx, server)
	end
	if not pane then
		return nil, nil, nil
	end
	local okSel, sel = pcall(function()
		return cx.session:selection(pane, { max_chars = 8000 })
	end)
	if okSel and type(sel) == "table" and type(sel.text) == "string" and sel.text ~= "" then
		return sel.text, pane, "选中的终端文本"
	end
	local okRead, res = pcall(function()
		return cx.session:read(pane, {
			as = "text",
			lines = 120,
			scrollback = true,
			max_chars = 12000,
		})
	end)
	if not okRead or res == nil then
		return nil, pane, nil
	end
	local text: string? = nil
	if type(res) == "string" then
		text = res
	elseif type(res) == "table" then
		if type(res.text) == "string" then
			text = res.text
		elseif type(res.lines) == "table" then
			text = table.concat(res.lines, "\n")
		end
	end
	if type(text) ~= "string" or text == "" then
		return nil, pane, nil
	end
	return text, pane, "最近 120 行（含 scrollback）"
end

-- on_done(ok, cx2)：写入完成后继续；1.0.7 同步、1.0.8+ 异步。
local function append_context(cx, server: any, file: string, goal: string?, paneOverride: number?, goalLabel: string?, on_done: (boolean, any?) -> ())
	local ok, existing = pcall(tern.fs.read, file, 512 * 1024)
	if not ok then
		toast_error(cx, "无法读取 AI 上下文", tostring(existing))
		on_done(false)
		return
	end
	local text = existing
	local excerpt, pane, desc = read_terminal_context(cx, server, paneOverride)
	if excerpt then
		text = text
			.. "\n## SSH 终端摘录\n\n"
			.. "- 来源：Tern pane " .. tostring(pane) .. "（" .. tostring(desc) .. "）\n"
			.. "- 终端输出可能包含敏感信息，仅用于本次排查。\n\n"
			.. servers.fence(excerpt, "text") .. "\n"
	else
		text = text
			.. "\n## SSH 终端摘录\n\n"
			.. "未获取到当前 SSH 终端输出（可能尚未从本插件打开连接、连接已关闭，或存在多个 SSH 会话无法确定）。\n"
	end
	if goal and goal ~= "" then
		text = text .. "\n## " .. (goalLabel or "用户目标") .. "\n\n" .. goal .. "\n"
	end
	write_file(file, text, function(wok, werr, cx2)
		if not wok then
			toast_error(cx2 or cx, "无法写入 AI 上下文", tostring(werr))
			on_done(false, cx2)
			return
		end
		on_done(true, cx2)
	end)
end

-- on_done(file, cx2)：写入完成后回调；extra 追加在上下文末尾（如「用户问题」章节）。
local function new_context_file(cx, server: any, kind: string, extra: string?, on_done: (string?, any?) -> ())
	local dir = tern.plugin.data .. "/ai"
	pcall(tern.fs.mkdir, dir)
	local file = dir .. "/" .. tostring(server.id) .. "-w-" .. tostring(math.floor(tern.now())) .. ".md"
	local text = servers.ai_context(server, servers.health()[server.id], servers.diag()[server.id], kind)
	if extra and extra ~= "" then
		text = text .. extra
	end
	write_file(file, text, function(ok, err, cx2)
		if not ok then
			toast_error(cx2 or cx, "无法写入 AI 上下文", tostring(err))
			on_done(nil, cx2)
			return
		end
		on_done(file, cx2)
	end)
end

local function build_ai_prompt(server: any, kind: string, file: string, goal: string?, terminalPane: number?): string
	local address = servers.address(server)
	local name = tostring(server.name or server.host or "服务器")
	if kind == "terminal" then
		local lines: { string } = {
			"请根据当前 SSH 终端上下文回答我的问题。",
			"",
			"服务器：" .. address .. "（" .. name .. "）",
			"上下文文件（包含服务器信息、诊断摘要、SSH 终端摘录和「用户问题」章节）：" .. file,
			"请先用 read 工具读取该文件，重点结合「SSH 终端摘录」回答「用户问题」章节中的问题。",
			"",
		}
		if terminalPane then
			local pid = tostring(terminalPane)
			table.insert(lines, "你已连接到这个正在使用的 SSH 终端（Tern pane ID：" .. pid .. "），可直接操作它：")
			table.insert(lines, "- 读取终端输出：`tern capture " .. pid .. " --scrollback`")
			table.insert(lines, "- 在该终端执行命令：`tern run " .. pid .. " '<命令>'`（输入到当前登录会话并回车）")
			table.insert(lines, "- 发送按键或文本：`tern send " .. pid .. " text '<文本>'`")
			table.insert(lines, "优先在这个已有终端中操作，以保留当前目录、环境变量和登录状态；不要另起 ssh，除非需要并行或该终端不可用。执行命令后可用 capture 或附带上下文确认结果。")
			table.insert(lines, "")
		end
		table.insert(lines, "要求：")
		table.insert(lines, "1. 先直接回答问题或给出最可能的结论，再说明依据。")
		table.insert(lines, "2. 你可以直接操作该终端：只读检查可直接执行；写入、删除、重启、服务/权限/防火墙变更前，先说明影响和回滚方案。如果我已明确要求执行该变更，可直接执行并报告结果；否则等待我确认。")
		table.insert(lines, "3. 如果我要求生成复杂命令，请解释关键参数、风险和回滚方法；也请给出可直接复制执行的命令。")
		table.insert(lines, "4. 用中文回答。")
		return table.concat(lines, "\n")
	elseif kind == "command" then
		return "请帮我为这台远程服务器设计并生成执行方案与命令。\n\n"
			.. "服务器：" .. address .. "（" .. name .. "）\n"
			.. "我的目标：" .. tostring(goal or "") .. "\n"
			.. "上下文文件（包含服务器信息、健康检查、诊断输出和 SSH 终端摘录）：" .. file .. "\n"
			.. "请先用 read 工具读取该文件。\n\n"
			.. "要求：\n"
			.. "1. 先说明思路、关键参数、风险和更安全的替代方案。\n"
			.. "2. 给出可直接复制执行的命令（标明在本地执行还是登录服务器后执行）；危险操作提供回滚方法。\n"
			.. "3. 如需确认环境，可用本机 Bash 执行只读的 ssh 命令；本机已配置免密 SSH。\n"
			.. "4. 只允许执行只读检查；任何修改、重启、删除、权限或防火墙变更都不要直接执行，先让我确认。\n"
			.. "5. 用中文回答。"
	end
	return "请帮我远程排查这台服务器的问题。\n\n"
		.. "服务器：" .. address .. "（" .. name .. "）\n"
		.. "上下文文件（包含健康检查、诊断输出和 SSH 终端摘录）：" .. file .. "\n"
		.. "请先用 read 工具读取该文件，再开始分析。\n\n"
		.. "要求：\n"
		.. "1. 先给出最可能的根因、证据和置信度，不要只复述日志。\n"
		.. "2. 如需进一步确认，可用本机 Bash 执行只读的 ssh 命令；本机已配置免密 SSH。\n"
		.. "3. 本会话可能继承全局 yolo 权限：请严格自律，只执行只读命令（查看状态、日志、配置、进程、端口）；任何写入、删除、重启、服务/权限/防火墙变更前，先说明影响和回滚方案并等待我明确确认，不要直接执行。\n"
		.. "4. 最后给出优先级排序的下一步检查/修复清单；需要执行的命令用单独代码块给出。\n"
		.. "5. 用中文回答。"
end

local function launch_ai(cx, server: any, kind: string, file: string, mode: string, goal: string?, anchorPane: number?): number?
	if not is_context_file(file) or not tern.fs.exists(file) then
		toast_error(cx, "AI 上下文已失效", "请重新运行诊断或重试")
		return nil
	end
	local address = servers.address(server)
	local prompt = build_ai_prompt(server, kind, file, goal, anchorPane)
	if mode == "split" and anchorPane and cx.session:pane(anchorPane) then
		pcall(function()
			cx.layout:focus(anchorPane)
		end)
	end
	local ok, res = pcall(function()
		return cx.agents:start({
			prompt = prompt,
			cwd = tern.plugin.data,
			how = if mode == "split" then "split" else "tab",
		})
	end)
	if not ok or not res then
		toast_error(cx, "无法启动 AI 会话", tostring(res))
		return nil
	end
	pcall(function()
		cx.layout:focus(res)
	end)
	if mode ~= "split" then
		local tab = cx.session:tab_of(res)
		if tab then
			local prefix = if kind == "command" then "AI 命令 · " else "AI 排查 · "
			pcall(function()
				cx.layout:name_tab(tab, prefix .. tostring(server.name or server.host or "远程"))
			end)
		end
	end
	cx:toast("success", if kind == "command" then "已打开 AI 命令助手" else "已打开 AI 排查", address)
	return res
end

local function tree_contains(node: any, paneId: number?): boolean
	if not paneId or type(node) ~= "table" then
		return false
	end
	if node.pane == paneId then
		return true
	end
	return tree_contains(node[1], paneId) or tree_contains(node[2], paneId)
end

function find_lca_split(node: any, a: number?, b: number?, dir: string): any
	if not (a and b and type(node) == "table") then
		return nil
	end
	if not (tree_contains(node, a) and tree_contains(node, b)) then
		return nil
	end
	local inner = find_lca_split(node[1], a, b, dir)
	if inner then
		return inner
	end
	inner = find_lca_split(node[2], a, b, dir)
	if inner then
		return inner
	end
	if node.split == dir then
		return node
	end
	return nil
end

local function pane_share(split: any, paneId: number?): number?
	if type(split) ~= "table" then
		return nil
	end
	local ratio = valid_ratio(split.ratio)
	if not ratio then
		return nil
	end
	if tree_contains(split[1], paneId) then
		return ratio
	end
	if tree_contains(split[2], paneId) then
		return 1 - ratio
	end
	return nil
end

local function is_manager_pane(pane: any): boolean
	return type(pane) == "table"
		and type(pane.title) == "string"
		and string.sub(pane.title, 1, #TITLE_PREFIX) == TITLE_PREFIX
end

local function is_remote_terminal_pane(cx, pane: any): boolean
	if type(pane) ~= "table" or not pane.pane then
		return false
	end
	if tern.kv.get("ssh_terminal_rev:" .. tostring(pane.pane)) ~= nil then
		return true
	end
	return pane.program == "ssh"
end

local function bound_omp_in_tab(cx, tab: number, terminalPane: number): number?
	local agent = tonumber(tern.kv.get("ai_omp:" .. tostring(terminalPane)))
	if agent and cx.session:pane(agent) and cx.session:tab_of(agent) == tab then
		return agent
	end
	local found = find_tab_omp(cx, terminalPane)
	if found and cx.session:tab_of(found) == tab then
		return found
	end
	return nil
end

local function tab_ratios(cx, tab: number?): (number?, number?)
	if not tab then
		return nil, nil
	end
	local okLayout, layout = pcall(function()
		return cx.session:layout(tab)
	end)
	if not okLayout or type(layout) ~= "table" or type(layout.root) ~= "table" then
		return nil, nil
	end
	local manager: number? = nil
	local terminals: { any } = {}
	local okPanes, panes = pcall(function()
		return cx.session:panes()
	end)
	if not okPanes or type(panes) ~= "table" then
		return nil, nil
	end
	for _, p in ipairs(panes) do
		if type(p) == "table" and p.pane and cx.session:tab_of(p.pane) == tab then
			if is_manager_pane(p) then
				manager = p.pane
			elseif is_remote_terminal_pane(cx, p) then
				table.insert(terminals, {
					pane = p.pane,
					omp = bound_omp_in_tab(cx, tab, p.pane),
				})
			end
		end
	end
	local anchorRatio: number? = nil
	local terminalRatio: number? = nil
	for _, term in ipairs(terminals) do
		if manager and not anchorRatio then
			local right = find_lca_split(layout.root, manager, term.pane, "right")
			if right then
				anchorRatio = pane_share(right, manager)
			end
		end
		if term.omp and not terminalRatio then
			local down = find_lca_split(layout.root, term.pane, term.omp, "down")
			if down then
				terminalRatio = pane_share(down, term.pane)
			end
		end
		if anchorRatio and terminalRatio then
			break
		end
	end
	return anchorRatio, terminalRatio
end

function capture_layout_ratios(cx, preferredTab: number?)
	local anchorRatio: number? = nil
	local terminalRatio: number? = nil
	local seen: { [number]: boolean } = {}
	local function take(tab: number?): boolean
		if not tab or seen[tab] then
			return anchorRatio ~= nil and terminalRatio ~= nil
		end
		seen[tab] = true
		local a, t = tab_ratios(cx, tab)
		if not anchorRatio and a then
			anchorRatio = a
		end
		if not terminalRatio and t then
			terminalRatio = t
		end
		return anchorRatio ~= nil and terminalRatio ~= nil
	end
	local focused = cx.session:focused()
	local preferred = tonumber(preferredTab) or (focused and cx.session:tab_of(focused))
	if not take(preferred) then
		local okPanes, panes = pcall(function()
			return cx.session:panes()
		end)
		if okPanes and type(panes) == "table" then
			for _, p in ipairs(panes) do
				local tab = type(p) == "table" and p.pane and cx.session:tab_of(p.pane)
				if tab and take(tab) then
					break
				end
			end
		end
	end
	if anchorRatio then
		tern.kv.set(RATIO_ANCHOR_KEY, anchorRatio)
	end
	if terminalRatio then
		tern.kv.set(RATIO_TERMINAL_KEY, terminalRatio)
	end
	return {
		anchor = valid_ratio(tern.kv.get(RATIO_ANCHOR_KEY)) or anchorRatio,
		terminal = valid_ratio(tern.kv.get(RATIO_TERMINAL_KEY)) or terminalRatio,
	}
end

function set_pane_share(cx, a: number?, b: number?, dir: string, paneId: number?, share: number?): boolean
	local target = valid_ratio(share)
	if not (a and b and paneId and target) then
		return false
	end
	local tab = cx.session:tab_of(a)
	if not tab or cx.session:tab_of(b) ~= tab then
		return false
	end
	local okLayout, layout = pcall(function()
		return cx.session:layout(tab)
	end)
	if not okLayout or type(layout) ~= "table" or type(layout.root) ~= "table" then
		return false
	end
	local split = find_lca_split(layout.root, a, b, dir)
	if not split or not split.id then
		return false
	end
	local firstShare: number? = nil
	if tree_contains(split[1], paneId) then
		firstShare = target
	elseif tree_contains(split[2], paneId) then
		firstShare = 1 - target
	else
		return false
	end
	return pcall(function()
		cx.layout:set_ratio(tab, split.id, firstShare)
	end)
end

function set_omp_layout_ratio(cx, terminalPane: number?, agentPane: number?, ratio: number?): boolean
	if not (terminalPane and agentPane) then
		return false
	end
	local target = valid_ratio(ratio)
		or valid_ratio(tern.kv.get(RATIO_TERMINAL_KEY))
		or TERMINAL_RATIO
	return set_pane_share(cx, terminalPane, agentPane, "down", terminalPane, target)
end

function set_ai_layout_ratios(cx, terminalPane: number?, barPane: number?, agentPane: number?): boolean
	if not (terminalPane and barPane and agentPane) then
		return false
	end
	local tab = cx.session:tab_of(barPane)
	if not tab then
		return false
	end
	local okLayout, layout = pcall(function()
		return cx.session:layout(tab)
	end)
	if not okLayout or type(layout) ~= "table" or type(layout.root) ~= "table" then
		return false
	end
	local down = find_lca_split(layout.root, terminalPane, barPane, "down")
	local right = find_lca_split(layout.root, barPane, agentPane, "right")
	if not down or not right or not down.id or not right.id then
		return false
	end
	local okDown = pcall(function()
		cx.layout:set_ratio(tab, down.id, TERMINAL_RATIO)
	end)
	local okRight = pcall(function()
		cx.layout:set_ratio(tab, right.id, BAR_RATIO)
	end)
	return okDown and okRight
end

local function restore_ai_bar_ratio(cx, terminal: number?, bar: number?, ratio: number?): boolean
	if not (terminal and bar) then
		return false
	end
	local tab = cx.session:tab_of(bar)
	if not tab then
		return false
	end
	local okLayout, layout = pcall(function()
		return cx.session:layout(tab)
	end)
	if not okLayout or type(layout) ~= "table" or type(layout.root) ~= "table" then
		return false
	end
	local down = find_lca_split(layout.root, terminal, bar, "down")
	if not down or not down.id then
		return false
	end
	return pcall(function()
		cx.layout:set_ratio(tab, down.id, ratio or 0.85)
	end)
end

local function launch_ai_beside_bar(cx, server: any, file: string, terminalPane: number?, barPane: number?): number?
	if not is_context_file(file) or not tern.fs.exists(file) then
		toast_error(cx, "AI 上下文已失效", "请重新运行诊断或重试")
		return nil
	end
	local terminal = terminalPane and cx.session:pane(terminalPane) and terminalPane or nil
	local bar = barPane and cx.session:pane(barPane) and barPane or nil
	local anchor = bar or terminal
	if not anchor then
		toast_error(cx, "找不到问答栏或终端", "请重新连接或刷新")
		return nil
	end
	local prompt = build_ai_prompt(server, "terminal", file, nil, terminal)
	local key = "ai_answer:" .. tostring(barPane or terminalPane or anchor)
	local existing = tonumber(tern.kv.get(key))
	if existing and cx.session:pane(existing) then
		local okGet = pcall(function()
			cx.agents:get(existing)
		end)
		if okGet then
			local okAsk, ask = pcall(function()
				return cx.agents:try_ask(existing, prompt)
			end)
			if okAsk and type(ask) == "table" then
				if ask.status == "accepted" or ask.status == "queued" then
					pcall(function()
						cx.layout:focus(existing)
					end)
					return existing
				elseif ask.status == "busy" then
					pcall(function()
						cx.layout:focus(existing)
					end)
					cx:toast("info", "AI 正在回答上一个问题", "请稍候再问，右侧面板已聚焦")
					return existing
				end
			end
		end
		tern.kv.set(key, nil)
	end
	local original_ratio = 0.85
	if terminal and bar then
		pcall(function()
			local tab = cx.session:tab_of(bar)
			local layout = tab and cx.session:layout(tab)
			if type(layout) == "table" and type(layout.root) == "table" then
				local down = find_lca_split(layout.root, terminal, bar, "down")
				if down and type(down.ratio) == "number" then
					original_ratio = down.ratio
				end
			end
		end)
	end
	pcall(function()
		cx.layout:focus(anchor)
	end)
	local ok, res = pcall(function()
		return cx.agents:start({
			prompt = prompt,
			cwd = tern.plugin.data,
			how = "split",
		})
	end)
	if not ok or not res then
		toast_error(cx, "无法启动 AI 回答", tostring(res))
		return nil
	end
	tern.kv.set(key, res)
	tern.kv.set("ai_answer_rev:" .. tostring(res), {
		bar = bar,
		terminal = terminal,
		orig = original_ratio,
	})
	if bar and cx.session:pane(bar) then
		pcall(function()
			cx.layout:move(res, bar, "right", { focus = true })
		end)
	end
	pcall(function()
		cx.layout:focus(res)
	end)
	if terminal and bar and cx.session:pane(bar) then
		pcall(set_ai_layout_ratios, cx, terminal, bar, res)
	end
	cx:toast("success", "AI 回答已在右侧开始", servers.address(server))
	return res
end

local function find_bound_omp(cx, server: any): number?
	local terminal = ssh_panes[tostring(server.id)] or tonumber(tern.kv.get("ssh_terminal:" .. tostring(server.id)))
	if not (terminal and cx.session:pane(terminal)) then
		return nil
	end
	local agent = tonumber(tern.kv.get("ai_omp:" .. tostring(terminal)))
	if agent and cx.session:pane(agent) then
		local okGet = pcall(function()
			cx.agents:get(agent)
		end)
		if okGet then
			return agent
		end
		tern.kv.set("ai_omp:" .. tostring(terminal), nil)
	end
	local adopted = find_tab_omp(cx, terminal)
	if adopted then
		tern.kv.set("ai_omp:" .. tostring(terminal), adopted)
		tern.kv.set("ai_omp_rev:" .. tostring(adopted), { terminal = terminal })
		return adopted
	end
	return nil
end

local function ask_bound_omp(cx, server: any, prompt: string): boolean
	local agent = find_bound_omp(cx, server)
	if not agent then
		return false
	end
	local okAsk, ask = pcall(function()
		return cx.agents:try_ask(agent, prompt)
	end)
	if okAsk and type(ask) == "table" then
		if ask.status == "accepted" or ask.status == "queued" then
			pcall(function()
				cx.layout:focus(agent)
			end)
			return true
		elseif ask.status == "busy" then
			pcall(function()
				cx.layout:focus(agent)
			end)
			cx:toast("info", "AI 正在回答上一个问题", "请稍候再问，已聚焦该机器窗口的 omp")
			return true
		end
	end
	return false
end

local function start_ai_command(cx, server: any, file: string, mode: string)
	cx:prompt({
		placeholder = "描述目标，例如：排查磁盘占用、配置 nginx",
		icon = "sparkle",
		action = "生成命令",
	}):next(function(goal, _err, cx2)
		if not cx2 then
			return
		end
		if not goal then
			remove_file(file)
			return
		end
		local clean = servers.trim(goal)
		if clean == "" then
			remove_file(file)
			toast_error(cx2, "请输入要在服务器上做什么", "例如：清理日志并保留最近 7 天")
			return
		end
		append_context(cx2, server, file, clean, nil, nil, function(ok, cx3)
			if not ok then
				return
			end
			local c = cx3 or cx2
			local prompt = build_ai_prompt(server, "command", file, clean, nil)
			if not ask_bound_omp(c, server, prompt) then
				launch_ai(c, server, "command", file, mode, clean)
			end
		end)
	end)
end


tern.command({
	id = "open",
	title = "打开远程服务器",
	description = "管理多台服务器，快速连接、分屏、诊断与检测",
	group = "远程服务器",
	icon = "server",
	run = open_manager,
})

tern.command({
	id = "ai-command",
	title = "让 AI 生成远程命令…",
	description = "选择服务器并描述目标，由 AI 生成可执行命令、解释风险和回滚方法",
	group = "远程服务器",
	icon = "sparkle",
	run = function(cx)
		local list = servers.all()
		if #list == 0 then
			toast_error(cx, "还没有服务器", "先打开远程服务器管理并添加一台")
			return
		end
		local items: { any } = {}
		for _, s in ipairs(list) do
			table.insert(items, {
				label = s.name or s.host,
				detail = servers.address(s),
				group = "远程服务器",
				icon = "sparkle",
				id = s.id,
			})
		end
		cx:pick({
			placeholder = "选择要执行命令的服务器…",
			icon = "sparkle",
			action = "下一步",
			items = items,
		}):next(function(choice, _err, cx2)
			if not choice or not cx2 then
				return
			end
			local server = servers.by_id(choice.id)
			if not server then
				toast_error(cx2, "服务器不存在", tostring(choice.label))
				return
			end
			new_context_file(cx2, server, "command", nil, function(file, cx3)
				if not file then
					return
				end
				start_ai_command(cx3 or cx2, server, file, "tab")
			end)
		end)
	end,
})

tern.command({
	id = "quick",
	title = "快速连接远程服务器…",
	description = "从服务器列表中选择一台并打开 SSH 终端",
	group = "远程服务器",
	icon = "terminal",
	run = function(cx)
		local list = servers.all()
		if #list == 0 then
			toast_error(cx, "还没有服务器", "先打开远程服务器管理并添加一台")
			return
		end
		local health = servers.health()
		local items: { any } = {}
		for _, s in ipairs(list) do
			local h = health[s.id]
			local status = "未检测"
			if type(h) == "table" then
				if h.state == "online" then
					status = "在线"
					if type(h.latencyMs) == "number" then
						status = status .. " · " .. tostring(math.floor(h.latencyMs)) .. "ms"
					end
				elseif h.state == "offline" then
					status = "离线"
				elseif h.state == "checking" then
					status = "检测中"
				end
			end
			table.insert(items, {
				label = s.name or s.host,
				detail = servers.address(s) .. " · " .. status,
				group = "远程服务器",
				icon = "server",
				id = s.id,
			})
		end
		cx:pick({
			placeholder = "选择要连接的服务器…",
			icon = "server",
			action = "连接",
			items = items,
		}):next(function(choice, _err, cx2)
			if not choice or not cx2 then
				return
			end
			local server = servers.by_id(choice.id)
			if server then
				launch_tab(cx2, server)
			else
				toast_error(cx2, "服务器不存在", tostring(choice.label))
			end
		end)
	end,
})

-- Private link scheme: tern-remote-servers://open
--                    tern-remote-servers://connect/<id>?mode=tab|split
local function parse_link(url: string)
	if type(url) ~= "string" then
		return nil
	end
	local rest = string.match(url, "^[Tt][Ee][Rr][Nn]%-[Rr][Ee][Mm][Oo][Tt][Ee]%-[Ss][Ee][Rr][Vv][Ee][Rr][Ss]://(.+)$")
	if not rest then
		return nil
	end
	local path, query = string.match(rest, "^([^?#]*)%??([^#]*)")
	if not path then
		return nil
	end
	path = string.gsub(path, "/+$", "")
	local action, raw_id = string.match(path, "^([^/]+)/(.*)$")
	if not action then
		action = path
		raw_id = ""
	end
	local params: { [string]: string } = {}
	if query and query ~= "" then
		for k, v in string.gmatch(query, "([^&=]+)=([^&]*)") do
			params[string.lower(servers.url_decode(k))] = servers.url_decode(v)
		end
	end
	return {
		action = string.lower(action),
		id = servers.url_decode(raw_id or ""),
		mode = if params.mode then string.lower(params.mode) else "tab",
		kind = if params.kind then string.lower(params.kind) else "diagnostic",
		file = params.file,
		pane = params.pane and tonumber(params.pane) or nil,
		bar = params.bar and tonumber(params.bar) or nil,
		q = params.q,
	}
end

tern.route.link(function(link, cx)
	local target = type(link) == "table" and link.url or nil
	local parsed = parse_link(target)
	if not parsed then
		return nil
	end
	if parsed.action == "open" then
		open_manager(cx)
		return { handled = true }
	end
	if parsed.action == "connect" then
		local server = servers.by_id(parsed.id)
		if not server then
			toast_error(cx, "找不到这台服务器", "可能已被删除，请重新打开列表")
			return { handled = true }
		end
		if parsed.mode == "split" then
			launch_split(cx, server, if type(link) == "table" then link.pane else nil)
		else
			launch_tab(cx, server)
		end
		return { handled = true }
	end
	if parsed.action == "ai" then
		local server = servers.by_id(parsed.id)
		if not server then
			toast_error(cx, "找不到这台服务器", "可能已被删除，请重新打开列表")
			return { handled = true }
		end
		local function continue_with_file(file: string, c: any)
			if parsed.kind == "command" then
				start_ai_command(c, server, file, parsed.mode)
			elseif parsed.kind == "terminal" then
				append_context(c, server, file, nil, parsed.pane, nil, function(ok, cx2)
					if not ok then
						return
					end
					local c2 = cx2 or c
					launch_ai_beside_bar(c2, server, file, parsed.pane, parsed.bar)
				end)
			else
				append_context(c, server, file, nil, nil, nil, function(ok, cx2)
					if not ok then
						return
					end
					local c2 = cx2 or c
					local prompt = build_ai_prompt(server, "diagnostic", file, nil, nil)
					if not ask_bound_omp(c2, server, prompt) then
						launch_ai(c2, server, "diagnostic", file, parsed.mode, nil)
					end
				end)
			end
		end
		local file = parsed.file
		if is_context_file(file) and tern.fs.exists(file) then
			continue_with_file(file, cx)
			return { handled = true }
		end
		if type(parsed.file) == "string" and parsed.file ~= "" then
			toast_error(cx, "AI 上下文已失效", "请重新运行诊断或重试")
			return { handled = true }
		end
		-- 表单/按钮直接发起的 AI 请求（host 半段只生成链接）：由窗口半段写上下文文件后继续。
		local extra = nil
		if parsed.kind == "terminal" and type(parsed.q) == "string" and parsed.q ~= "" then
			extra = "\n## 用户问题\n\n" .. parsed.q .. "\n"
		end
		new_context_file(cx, server, parsed.kind, extra, function(path, cx2)
			if not path then
				return
			end
			continue_with_file(path, cx2 or cx)
		end)
		return { handled = true }
	end
	return nil
end)

tern.on("window_start", function(cx)
	pcall(capture_layout_ratios, cx)
end)

tern.on("focus", function(ev, cx)
	if valid_ratio(tern.kv.get(RATIO_ANCHOR_KEY)) and valid_ratio(tern.kv.get(RATIO_TERMINAL_KEY)) then
		return
	end
	pcall(capture_layout_ratios, cx, tonumber(ev and ev.tab))
end)

tern.on("split_resized", function(ev, cx)
	pcall(capture_layout_ratios, cx, tonumber(ev and ev.tab))
end)

tern.on("pane_closed", function(ev, cx)
	local id = tostring(ev.pane or "")
	local serverId = tern.kv.get("ssh_terminal_rev:" .. id)
	if serverId ~= nil then
		tern.kv.set("ssh_terminal_rev:" .. id, nil)
		tern.kv.set("ssh_terminal:" .. tostring(serverId), nil)
	end
	local ompInfo = tern.kv.get("ai_omp_rev:" .. id)
	if type(ompInfo) == "table" then
		tern.kv.set("ai_omp_rev:" .. id, nil)
		local terminal = tonumber(ompInfo.terminal)
		if terminal then
			tern.kv.set("ai_omp:" .. tostring(terminal), nil)
		end
	end
	local boundAgent = tonumber(tern.kv.get("ai_omp:" .. id))
	if boundAgent then
		tern.kv.set("ai_omp:" .. id, nil)
		if cx.session:pane(boundAgent) then
			pcall(function()
				cx.layout:close(boundAgent)
			end)
		end
	end
	local info = tern.kv.get("ai_answer_rev:" .. id)
	if type(info) ~= "table" then
		return
	end
	tern.kv.set("ai_answer_rev:" .. id, nil)
	local bar = tonumber(info.bar)
	local terminal = tonumber(info.terminal)
	if bar then
		tern.kv.set("ai_answer:" .. tostring(bar), nil)
	end
	if terminal and bar and cx.session:pane(bar) and cx.session:pane(terminal) then
		pcall(restore_ai_bar_ratio, cx, terminal, bar, tonumber(info.orig) or 0.85)
	end
end)
