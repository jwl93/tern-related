--!nonstrict
-- Shared helpers for the remote-servers plugin: inventory access, address
-- parsing, SSH command construction, text helpers and SSH-config import.

local M = {}

M.BLOCK_KIND = "remote-servers.servers"
M.BLOCK_TITLE = "远程服务器"

local DEFAULT_SERVER = {
	id = "s1",
	name = "203.0.113.10",
	user = "root",
	host = "203.0.113.10",
	port = 22,
	identityFile = "",
	note = "示例服务器 · 免密 SSH",
	createdAt = 1798086000,
}

local PROBE_SCRIPT = "printf '%s\\n%s\\n' \"$(hostname 2>/dev/null || echo unknown)\" \"$(uname -sr 2>/dev/null || echo unknown)\"\n"

local DIAG_SCRIPT = [[
export LC_ALL=C
printf '== 系统 ==\n'
hostname 2>/dev/null || true
uname -srm 2>/dev/null || true
if [ -r /etc/os-release ]; then . /etc/os-release 2>/dev/null; printf '%s\n' "${PRETTY_NAME:-$NAME}" 2>/dev/null || true; fi
printf '\n== 运行时间与负载 ==\n'
uptime 2>/dev/null || true
cat /proc/loadavg 2>/dev/null || true
printf '\n== CPU 与内存 ==\n'
printf 'CPU 核心: '; nproc 2>/dev/null || echo unknown
free -h 2>/dev/null || true
printf '\n== 磁盘 ==\n'
df -hT -x tmpfs -x devtmpfs 2>/dev/null || df -h 2>/dev/null || true
printf '\n== 进程 Top 10 ==\n'
ps -eo pid,pcpu,pmem,rss,etime,comm,args --sort=-pcpu 2>/dev/null | head -11 || ps aux 2>/dev/null | sort -nrk 3 | head -11 || true
printf '\n== systemd 失败单元 ==\n'
if command -v systemctl >/dev/null 2>&1; then systemctl --failed --no-legend 2>/dev/null || true; fi
printf '\n== Docker ==\n'
if command -v docker >/dev/null 2>&1; then docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}\t{{.Ports}}' 2>&1 || true; else echo 'docker 未安装'; fi
printf '\n== 监听端口 ==\n'
if command -v ss >/dev/null 2>&1; then ss -lntup 2>/dev/null | head -30 || true; elif command -v netstat >/dev/null 2>&1; then netstat -lntup 2>/dev/null | head -30 || true; fi
]]

M.PROBE_SCRIPT = PROBE_SCRIPT
M.DIAG_SCRIPT = DIAG_SCRIPT

function M.trim(s: any): string
	return (string.gsub(string.gsub(tostring(s or ""), "^%s+", ""), "%s+$", ""))
end

function M.unquote(s: string): string
	local v = M.trim(s)
	if #v >= 2 then
		local first, last = string.sub(v, 1, 1), string.sub(v, -1)
		if (first == '"' and last == '"') or (first == "'" and last == "'") then
			return string.sub(v, 2, -2)
		end
	end
	return v
end

function M.drop_last(s: string): string
	local i = #s
	while i > 0 do
		local b = string.byte(s, i) or 0
		if b < 0x80 or b >= 0xC0 then
			break
		end
		i -= 1
	end
	if i <= 1 then
		return ""
	end
	return string.sub(s, 1, i - 1)
end

function M.utf16_len(s: string): number
	local i, n = 1, 0
	local len = #s
	while i <= len do
		local b = string.byte(s, i) or 0
		if b < 0x80 then
			i += 1
		elseif b < 0xE0 then
			i += 2
		elseif b < 0xF0 then
			i += 3
		else
			i += 4
			n += 2
		end
		n += 1
	end
	return n
end

function M.tail(text: string, max: number): string
	if #text <= max then
		return text
	end
	local start = #text - max + 1
	local b = string.byte(text, start) or 0
	while start < #text and b >= 0x80 and b < 0xC0 do
		start += 1
		b = string.byte(text, start) or 0
	end
	return "…" .. string.sub(text, start)
end

function M.clean_log(text: string): string
	local s = string.gsub(text or "", "\27%[[%d;?]*[%a]", "")
	s = string.gsub(s, "\r\n", "\n")
	s = string.gsub(s, "\r", "\n")
	s = string.gsub(s, "\n+$", "")
	return s
end

function M.fence(text: string, lang: string?): string
	local body = tostring(text or "")
	local fence = "```"
	while string.find(body, fence, 1, true) do
		fence = fence .. "`"
	end
	return fence .. tostring(lang or "") .. "\n" .. body .. "\n" .. fence
end

function M.single_line(s: string, max: number?): string
	local v = string.gsub(M.trim(s), "%s+", " ")
	if max and #v > max then
		-- 按字节上限截断并回退到 UTF-8 字符边界（Tern 1.0.8 起 UI 文本要求合法 UTF-8）。
		local cut = max - 3
		while cut > 0 do
			local b = string.byte(v, cut + 1)
			if b == nil or b < 0x80 or b >= 0xC0 then
				break
			end
			cut -= 1
		end
		v = string.sub(v, 1, math.max(0, cut)) .. "…"
	end
	return v
end

function M.home(): string
	local home = tern.getenv("HOME")
	if home and home ~= "" then
		return home
	end
	home = tern.getenv("USERPROFILE")
	if home and home ~= "" then
		return home
	end
	return ""
end

function M.shell_quote(s: string): string
	if tern.runtime.os == "windows" then
		-- Tern's Windows shell is PowerShell. Leave simple tokens bare so
		-- `ssh` stays the command; quote anything else with PowerShell's
		-- literal single quotes (an inner quote doubles), not C-style \"...
		if s ~= "" and string.find(s, "[%s\"'&|<>^%%!()%$`;]") == nil then
			return s
		end
		return "'" .. string.gsub(s, "'", "''") .. "'"
	end
	return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

function M.expand_home(path: string): string
	local p = M.trim(path or "")
	if p == "~" then
		local home = M.home()
		if home ~= "" then
			return home
		end
	elseif string.sub(p, 1, 2) == "~/" or string.sub(p, 1, 2) == "~\\" then
		local home = M.home()
		if home ~= "" then
			local sep = if tern.runtime.os == "windows" then "\\" else "/"
			return home .. sep .. string.sub(p, 3)
		end
	end
	return p
end

local function object_list(v: any)
	if type(v) ~= "table" then
		return nil
	end
	return v
end

-- Inventory -----------------------------------------------------------------

function M.all()
	local ok, v = pcall(tern.kv.get, "servers")
	local list = if ok then object_list(v) else nil
	if list == nil then
		return {}
	end
	-- Legacy / empty object decodes to {}. Normalise to a numeric list.
	local out: { any } = {}
	for i = 1, #list do
		local s = list[i]
		if type(s) == "table" and type(s.host) == "string" and s.host ~= "" then
			table.insert(out, s)
		end
	end
	return out
end

function M.exists(): boolean
	local ok, v = pcall(tern.kv.get, "servers")
	return ok and type(v) == "table"
end

function M.save_all(list)
	if #list == 0 then
		tern.kv.set("servers", tern.json.array())
	else
		tern.kv.set("servers", list)
	end
end

function M.seed_if_missing()
	if M.exists() then
		return
	end
	M.save_all({ DEFAULT_SERVER })
end

function M.health()
	local ok, v = pcall(tern.kv.get, "health")
	if ok and type(v) == "table" then
		return v
	end
	return {}
end

function M.save_health(map)
	tern.kv.set("health", map)
end

function M.diag()
	local ok, v = pcall(tern.kv.get, "diagnostics")
	if ok and type(v) == "table" then
		return v
	end
	return {}
end

function M.save_diag(map)
	tern.kv.set("diagnostics", map)
end

function M.find(list, id: string)
	for _, s in ipairs(list) do
		if s.id == id then
			return s
		end
	end
	return nil
end

function M.by_id(id: string)
	return M.find(M.all(), id)
end

function M.next_id(list)
	local base = "s" .. tostring(math.floor(tern.now()))
	local id = base
	local n = 1
	while M.find(list, id) ~= nil do
		n += 1
		id = base .. "-" .. tostring(n)
	end
	return id
end

-- Address parsing and validation -------------------------------------------

local function valid_user(s: string): boolean
	return s ~= "" and #s <= 64 and string.match(s, "^[%w%._%-]+$") ~= nil
end

local function valid_host(s: string): boolean
	return s ~= "" and #s <= 255 and string.match(s, "^[%w%._:%-]+$") ~= nil and string.sub(s, 1, 1) ~= "-"
end

local function valid_port(p: any): number?
	local n = tonumber(p)
	if n == nil or n ~= math.floor(n) or n < 1 or n > 65535 then
		return nil
	end
	return n
end

function M.parse_address(input: string, default_user: string?)
	local raw = M.single_line(input or "", 300)
	if raw == "" then
		return nil, "请输入连接地址"
	end
	raw = string.gsub(raw, "^ssh://", "")
	local user = default_user or "root"
	local rest = raw
	local at = string.find(raw, "@", 1, true)
	if at then
		user = string.sub(raw, 1, at - 1)
		rest = string.sub(raw, at + 1)
	end
	if not valid_user(user) then
		return nil, "用户名无效：" .. user
	end
	local host, port = nil, 22
	if string.sub(rest, 1, 1) == "[" then
		local h, p = string.match(rest, "^%[([^%]]+)%]:(%d+)$")
		if not h then
			h = string.match(rest, "^%[([^%]]+)%]$")
		end
		if not h then
			return nil, "IPv6 地址格式应为 [地址]:端口"
		end
		host = h
		if p then
			port = valid_port(p) or 0
		end
	else
		local h, p = string.match(rest, "^(.-):(%d+)$")
		if h and p then
			host = h
			port = valid_port(p) or 0
		else
			host = rest
		end
	end
	if not host or not valid_host(host) then
		return nil, "主机地址无效：" .. tostring(host or rest)
	end
	if port == 0 then
		return nil, "端口必须是 1–65535"
	end
	return { user = user, host = host, port = port }
end

function M.target(server: any): string
	local host = tostring(server.host or "")
	if string.find(host, ":", 1, true) and string.sub(host, 1, 1) ~= "[" then
		host = "[" .. host .. "]"
	end
	return tostring(server.user or "root") .. "@" .. host
end

function M.address(server: any): string
	local port = tonumber(server.port) or 22
	local target = M.target(server)
	if port ~= 22 then
		return target .. ":" .. tostring(port)
	end
	return target
end

-- SSH invocation ------------------------------------------------------------

local function ssh_args(server: any, probe: boolean, timeout: number?)
	local args: { string } = { "ssh" }
	local identity = M.expand_home(tostring(server.identityFile or ""))
	if identity ~= "" then
		table.insert(args, "-i")
		table.insert(args, identity)
	end
	table.insert(args, "-p")
	table.insert(args, tostring(tonumber(server.port) or 22))
	table.insert(args, "-o")
	table.insert(args, "ConnectTimeout=" .. tostring(timeout or (if probe then 6 else 10)))
	table.insert(args, "-o")
	table.insert(args, "ServerAliveInterval=" .. tostring(if probe then 10 else 30))
	if probe then
		table.insert(args, "-T")
		table.insert(args, "-o")
		table.insert(args, "BatchMode=yes")
		table.insert(args, "-o")
		table.insert(args, "ServerAliveCountMax=2")
	end
	table.insert(args, M.target(server))
	return args
end

-- Command line for an interactive terminal tab.
function M.ssh_command(server: any): string
	local args = ssh_args(server, false, 10)
	local quoted: { string } = {}
	for _, a in ipairs(args) do
		table.insert(quoted, M.shell_quote(a))
	end
	return table.concat(quoted, " ")
end

-- argv for a non-interactive probe/diagnostic. Caller appends remote command.
function M.ssh_probe_argv(server: any): { string }
	return ssh_args(server, true, 6)
end

-- A short copy-friendly form of the SSH invocation.
function M.ssh_probe_command(server: any): string
	local args = M.ssh_probe_argv(server)
	local quoted: { string } = {}
	for _, a in ipairs(args) do
		table.insert(quoted, M.shell_quote(a))
	end
	table.insert(quoted, M.shell_quote("sh -s"))
	return table.concat(quoted, " ")
end

-- Markdown context handed to an AI agent for a server.
function M.ai_context(server: any, health_info: any, diag: any, kind: string): string
	local lines: { string } = {}
	local name = tostring(server.name or server.host or "服务器")
	table.insert(lines, "# 远程服务器上下文")
	table.insert(lines, "")
	table.insert(lines, "- 服务器名称：" .. name)
	table.insert(lines, "- SSH 地址：" .. M.address(server))
	table.insert(lines, "- 用途：" .. (if kind == "command" then "让 AI 生成并解释复杂命令" elseif kind == "terminal" then "回答关于当前 SSH 终端的问题" else "排查诊断发现的问题"))
	if type(server.note) == "string" and server.note ~= "" then
		table.insert(lines, "- 备注：" .. server.note)
	end
	if type(server.identityFile) == "string" and server.identityFile ~= "" then
		table.insert(lines, "- 私钥文件：" .. server.identityFile)
	end
	table.insert(lines, "- 本机免密 SSH 命令示例：`" .. M.ssh_command(server) .. " " .. M.shell_quote("hostname") .. "`")
	table.insert(lines, "")

	table.insert(lines, "## 健康检查")
	table.insert(lines, "")
	if type(health_info) == "table" then
		local parts: { string } = { tostring(health_info.state or "unknown") }
		if type(health_info.latencyMs) == "number" then
			table.insert(parts, tostring(math.floor(health_info.latencyMs)) .. " ms")
		end
		if type(health_info.hostname) == "string" and health_info.hostname ~= "" then
			table.insert(parts, "hostname=" .. health_info.hostname)
		end
		if type(health_info.kernel) == "string" and health_info.kernel ~= "" then
			table.insert(parts, "kernel=" .. health_info.kernel)
		end
		if type(health_info.checkedAt) == "number" then
			table.insert(parts, "checked=" .. os.date("%Y-%m-%d %H:%M:%S", math.floor(health_info.checkedAt)))
		end
		if type(health_info.error) == "string" and health_info.error ~= "" then
			table.insert(parts, "error=" .. M.single_line(health_info.error, 300))
		end
		table.insert(lines, "- " .. table.concat(parts, " · "))
	else
		table.insert(lines, "- 尚未检测")
	end
	table.insert(lines, "")

	table.insert(lines, "## 诊断结果")
	table.insert(lines, "")
	local output = ""
	if type(diag) == "table" then
		local parts: { string } = { tostring(diag.state or "unknown") }
		if type(diag.ranAt) == "number" then
			table.insert(parts, "time=" .. os.date("%Y-%m-%d %H:%M:%S", math.floor(diag.ranAt)))
		end
		if type(diag.durationMs) == "number" then
			table.insert(parts, tostring(math.floor(diag.durationMs)) .. " ms")
		end
		if diag.exitStatus ~= nil then
			table.insert(parts, "exit=" .. tostring(diag.exitStatus))
		end
		if type(diag.error) == "string" and diag.error ~= "" then
			table.insert(parts, "error=" .. M.single_line(diag.error, 300))
		end
		table.insert(lines, "- " .. table.concat(parts, " · "))
		if type(diag.output) == "string" then
			output = diag.output
		end
	else
		table.insert(lines, "- 尚未运行诊断")
	end
	table.insert(lines, "")
	if output ~= "" then
		local clipped = output
		if #clipped > 60000 then
			clipped = string.sub(clipped, 1, 60000) .. "\n…（诊断输出已截断）"
		end
		table.insert(lines, M.fence(clipped, "text"))
	else
		table.insert(lines, "_没有诊断输出。_")
	end
	table.insert(lines, "")
	table.insert(lines, "## 说明")
	table.insert(lines, "")
	table.insert(lines, "- 本文件由 Tern remote-servers 插件生成；SSH 终端摘录会在启动 AI 时由本机追加。")
	table.insert(lines, "- 终端输出和诊断内容可能包含敏感信息；仅用于本次排查。")
	table.insert(lines, "")
	return table.concat(lines, "\n")
end

-- URL helpers ---------------------------------------------------------------

function M.url_encode(s: string): string
	return (string.gsub(s or "", "([^%w%-_%.~])", function(c)
		return string.format("%%%02X", string.byte(c))
	end))
end

function M.url_decode(s: string): string
	return (string.gsub(s or "", "%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16) or 0)
	end))
end

function M.link(action: string, id: string?, mode: string?): string
	local out = "tern-remote-servers://" .. action
	if id and id ~= "" then
		out = out .. "/" .. M.url_encode(id)
	end
	if mode and mode ~= "" then
		out = out .. "?mode=" .. M.url_encode(mode)
	end
	return out
end

function M.ai_link(id: string, mode: string?, kind: string?, file: string?, pane: number?, barPane: number?, question: string?): string
	local parts = {
		"mode=" .. M.url_encode(mode or "tab"),
		"kind=" .. M.url_encode(kind or "diagnostic"),
	}
	if file and file ~= "" then
		table.insert(parts, "file=" .. M.url_encode(file))
	end
	if pane then
		table.insert(parts, "pane=" .. tostring(pane))
	end
	if barPane then
		table.insert(parts, "bar=" .. tostring(barPane))
	end
	if question and question ~= "" then
		table.insert(parts, "q=" .. M.url_encode(question))
	end
	return "tern-remote-servers://ai/" .. M.url_encode(id) .. "?" .. table.concat(parts, "&")
end

-- SSH config import ---------------------------------------------------------

local function add_import_pattern(list, seen, patterns, cfg, default_user)
	if not patterns or patterns == "" then
		return
	end
	for alias in string.gmatch(patterns, "%S+") do
		if string.match(alias, "^[%*%?%!]") == nil and string.find(alias, "*", 1, true) == nil and string.find(alias, "?", 1, true) == nil then
			local host = cfg.hostName or alias
			local user = cfg.user or default_user or "root"
			local port = valid_port(cfg.port) or 22
			local key = user .. "@" .. host .. ":" .. tostring(port)
			if valid_user(user) and valid_host(host) and not seen[key] then
				seen[key] = true
				table.insert(list, {
					name = alias,
					user = user,
					host = host,
					port = port,
					identityFile = cfg.identityFile or "",
					note = "来自 ~/.ssh/config",
				})
			end
		end
	end
end

-- Parse the concrete Host entries of an OpenSSH client config.
function M.parse_ssh_config(text: string, default_user: string?)
	local out: { any } = {}
	local seen: { [string]: boolean } = {}
	local cfg = nil
	local function flush()
		if cfg and #cfg.patterns > 0 then
			add_import_pattern(out, seen, table.concat(cfg.patterns, " "), cfg, default_user)
		end
		cfg = nil
	end
	for line in string.gmatch(text or "", "[^\r\n]+") do
		local t = M.trim(line)
		if t ~= "" and string.sub(t, 1, 1) ~= "#" then
			local key, rest = string.match(t, "^([%w_%-]+)%s+(.*)$")
			if key and rest then
				local k = string.lower(key)
				if k == "host" then
					flush()
					cfg = { patterns = { M.unquote(rest) } }
				elseif cfg then
					local v = M.unquote(rest)
					if k == "hostname" then
						cfg.hostName = v
					elseif k == "user" then
						cfg.user = v
					elseif k == "port" then
						cfg.port = v
					elseif k == "identityfile" and not cfg.identityFile then
						cfg.identityFile = v
					end
				end
			elseif cfg then
				local only = string.match(t, "^([%w_%-]+)$")
				if only then
					local k = string.lower(only)
					if k == "host" then
						flush()
					end
				end
			end
		end
	end
	flush()
	return out
end

return M
