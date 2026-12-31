--!nonstrict
-- Host half: runs `lark-cli event consume im.message.receive_v1 --as bot`
-- (unbounded; closes stdin on reload so lark-cli exits gracefully), enqueues
-- messages from the bound chat for the window half, replies to messages via
-- `lark-cli im +messages-reply`, and stores binding/status/queue in this
-- plugin's kv.

local EVENTS = "im.message.receive_v1"
local CARD_EVENTS = "card.action.trigger"
local HEARTBEAT_MS = 10000
local BOT_REFRESH_MS = 60000
local MAX_PENDING = 30
local MAX_SEEN = 100
local INFLIGHT_TTL_MS = 600000
local REPLY_TIMEOUT_MS = 30000
local REPLY_MAX_CHARS = 10000

local consumer: any = nil
local consumer_pid: number? = nil
local stopping = false
local restart_timer: any = nil
local restarting_pid: number? = nil
local last_stderr_error = ""
local card_consumer: any = nil
local card_consumer_pid: number? = nil
local card_restart_timer: any = nil
local card_restarting_pid: number? = nil
local card_last_stderr = ""
local restart_card_consumer: any

local function now_ms(): number
	return os.time() * 1000
end

local function trim(s: any): string
	local text = tostring(s or "")
	text = string.gsub(text, "^%s+", "")
	text = string.gsub(text, "%s+$", "")
	return text
end

-- 按字节上限截断并回退到 UTF-8 字符边界（Tern 1.0.8 起卡片文本要求合法 UTF-8）。
local function clip(s: any, max: number): string
	local text = tostring(s or "")
	if #text <= max then
		return text
	end
	local cut = max - 3
	while cut > 0 do
		local b = string.byte(text, cut + 1)
		if b == nil or b < 0x80 or b >= 0xC0 then
			break
		end
		cut -= 1
	end
	if cut <= 0 then
		return "…"
	end
	return string.sub(text, 1, cut) .. "…"
end

local function copy_table(value: any): any
	local out: any = {}
	if type(value) == "table" then
		for k, v in pairs(value) do
			out[k] = v
		end
	end
	return out
end

local function read_table(key: string): any
	local v = tern.kv.get(key)
	if type(v) == "table" then
		return copy_table(v)
	end
	return {}
end

local function write_table(key: string, value: any)
	tern.kv.set(key, value)
end

local function get_stats(): any
	local st = read_table("stats")
	st.inboundCount = tonumber(st.inboundCount) or 0
	st.replyCount = tonumber(st.replyCount) or 0
	st.ignoredCount = tonumber(st.ignoredCount) or 0
	st.droppedCount = tonumber(st.droppedCount) or 0
	return st
end

local function get_status(): any
	local st = read_table("status")
	return st
end

local function get_mode(): string
	local m = tern.kv.get("mode")
	if m == "bound" then
		return "bound"
	end
	return "auto"
end

local function is_paused(): boolean
	return tern.kv.get("paused") == true
end

local function get_sessions(): any
	local s = tern.kv.get("sessions")
	if type(s) ~= "table" then
		return {}
	end
	return s
end

local function touch_status(patch: any?): any
	local st = get_status()
	if type(patch) == "table" then
		for k, v in pairs(patch) do
			if v == "__nil__" then
				st[k] = nil
			else
				st[k] = v
			end
		end
	end
	st.updatedAt = now_ms()
	write_table("status", st)
	return st
end

-- lark-cli only accepts local upload paths inside its working directory (absolute paths outside
-- cwd are rejected: "cannot open file"). Split a path so the upload can run with cwd = dirname
-- and pass the bare file name.
local function split_dir_base(path: string): (string, string)
	local dir, base = string.match(path, "^(.*)/([^/]+)$")
	if dir == nil then
		return "", path
	end
	if dir == "" then
		dir = "/"
	end
	return dir, base
end

local function lark_bin(): string
	local candidates = {
		"/opt/homebrew/bin/lark-cli",
		"/usr/local/bin/lark-cli",
		"/usr/bin/lark-cli",
	}
	for _, path in ipairs(candidates) do
		local ok, exists = pcall(tern.fs.exists, path)
		if ok and exists then
			return path
		end
	end
	-- lark-cli is often installed through nvm; GUI launches may not see its bin
	-- directory in PATH, so look under ~/.nvm/versions/node/*/bin.
	local home = tern.getenv("HOME") or ""
	if home ~= "" then
		local nvm_dir = home .. "/.nvm/versions/node"
		local ok_list, versions = pcall(tern.fs.list, nvm_dir)
		if ok_list and type(versions) == "table" then
			for _, ver in ipairs(versions) do
				local path = nvm_dir .. "/" .. tostring(ver) .. "/bin/lark-cli"
				local ok_exists, exists = pcall(tern.fs.exists, path)
				if ok_exists and exists then
					return path
				end
			end
		end
	end
	return "lark-cli"
end

local function parse_json_line(line: string): any
	local text = trim(line)
	if text == "" then
		return nil
	end
	if string.sub(text, 1, 1) ~= "{" and string.sub(text, 1, 1) ~= "[" then
		return nil
	end
	local ok, value = pcall(tern.json.decode, text)
	if ok and type(value) == "table" then
		return value
	end
	return nil
end

local function envelope_error(value: any): string
	if type(value) ~= "table" then
		return ""
	end
	local err = value.error
	if type(err) == "table" then
		local parts: { string } = {}
		local msg = tostring(err.message or "")
		if msg ~= "" then
			table.insert(parts, msg)
		end
		local hint = tostring(err.hint or "")
		if hint ~= "" then
			table.insert(parts, hint)
		end
		local missing = err.missing_scopes
		if type(missing) == "table" and #missing > 0 then
			local scopes: { string } = {}
			for _, s in ipairs(missing) do
				table.insert(scopes, tostring(s))
			end
			if #scopes > 0 then
				table.insert(parts, "缺少权限：" .. table.concat(scopes, ", "))
			end
		end
		if #parts > 0 then
			return table.concat(parts, " · ")
		end
		local typ = tostring(err.type or "")
		local sub = tostring(err.subtype or "")
		if typ ~= "" or sub ~= "" then
			return trim(typ .. " " .. sub)
		end
	end
	local top = tostring(value.message or "")
	if top ~= "" then
		return top
	end
	return ""
end

local function record_error(message: any, also_stats: boolean?)
	local msg = clip(trim(message), 400)
	if msg == "" then
		return
	end
	touch_status({ lastError = msg })
	if also_stats ~= false then
		local stats = get_stats()
		stats.lastError = msg
		stats.lastErrorAt = now_ms()
		write_table("stats", stats)
	end
end

local function mark_ready()
	local st = get_status()
	local was_ready = st.ready == true and st.running == true
	st.ready = true
	st.running = true
	st.starting = false
	st.lastError = nil
	st.updatedAt = now_ms()
	if st.lastReadyAt == nil then
		st.lastReadyAt = now_ms()
	end
	if consumer_pid ~= nil then
		st.pid = consumer_pid
	end
	write_table("status", st)
	if not was_ready then
		tern.log.info("lark-bridge: event consumer ready")
		pcall(function()
			tern.chrome.refresh()
		end)
	end
end

-- Extraction ---------------------------------------------------------------

local function extract_message(ev: any): any
	if type(ev) ~= "table" then
		return nil
	end
	local messageId = ""
	local chatId = ""
	local chatType = ""
	local messageType = ""
	local senderId = ""
	local senderType = ""
	local text = ""
	if type(ev.message) == "table" then
		-- Raw V2 envelope fallback: { header, event = { message, sender } }
		local event = ev.event
		if type(event) == "table" then
			local msg = event.message
			if type(msg) == "table" then
				messageId = tostring(msg.message_id or "")
				chatId = tostring(msg.chat_id or "")
				chatType = tostring(msg.chat_type or "")
				messageType = tostring(msg.message_type or "")
				local content = msg.content
				if type(content) == "string" then
					local ok, decoded = pcall(tern.json.decode, content)
					if ok and type(decoded) == "table" and type(decoded.text) == "string" then
						text = decoded.text
					else
						text = content
					end
				elseif type(content) == "table" and type(content.text) == "string" then
					text = content.text
				end
				local sender = event.sender
				if type(sender) == "table" then
					senderType = tostring(sender.sender_type or "")
					if type(sender.sender_id) == "table" then
						senderId = tostring(sender.sender_id.open_id or sender.sender_id.user_id or "")
					elseif sender.sender_id ~= nil then
						senderId = tostring(sender.sender_id)
					elseif sender.sender_id_open_id ~= nil then
						senderId = tostring(sender.sender_id_open_id)
					end
				end
			end
		end
	else
		-- Flattened consume output (jq_root_path ".").
		messageId = tostring(ev.message_id or ev.id or "")
		chatId = tostring(ev.chat_id or "")
		chatType = tostring(ev.chat_type or "")
		messageType = tostring(ev.message_type or "")
		senderId = tostring(ev.sender_id or "")
		senderType = tostring(ev.sender_type or "")
		if type(ev.content) == "string" then
			text = ev.content
		end
	end
	if messageId == "" and chatId == "" and text == "" then
		return nil
	end
	if messageType == "" then
		messageType = "text"
	end
	return {
		messageId = messageId,
		chatId = chatId,
		chatType = chatType,
		messageType = messageType,
		senderId = senderId,
		senderType = senderType,
		text = text,
	}
end

local function enqueue_event(ev: any): any
	local msg = extract_message(ev)
	if msg == nil then
		return { ok = true, ignored = true, reason = "unrecognized" }
	end
	if msg.senderType == "app" or msg.senderType == "bot" then
		return { ok = true, ignored = true, reason = "bot" }
	end
	local stats = get_stats()
	stats.inboundCount = stats.inboundCount + 1
	stats.lastInboundAt = now_ms()
	-- Feishu renders @mentions as @_user_1 placeholders in text content.
	local text = trim(string.gsub(tostring(msg.text or ""), "@_user_%d+", ""))
	local supported = msg.messageType == "text" or msg.messageType == "post"
	if text == "" or not supported then
		stats.ignoredCount = stats.ignoredCount + 1
		write_table("stats", stats)
		return { ok = true, ignored = true, reason = "unsupported" }
	end
	if is_paused() then
		stats.ignoredCount = stats.ignoredCount + 1
		write_table("stats", stats)
		return { ok = true, ignored = true, reason = "paused" }
	end
	local now = now_ms()
	if msg.chatId ~= "" then
		write_table("lastChat", {
			chatId = msg.chatId,
			chatType = msg.chatType,
			senderId = msg.senderId,
			messageId = msg.messageId,
			text = clip(text, 300),
			at = now,
		})
	end
	local seen = tern.kv.get("seen")
	if type(seen) ~= "table" then
		seen = {}
	end
	if msg.messageId ~= "" then
		for _, sid in ipairs(seen) do
			if tostring(sid) == msg.messageId then
				stats.ignoredCount = stats.ignoredCount + 1
				write_table("stats", stats)
				return { ok = true, ignored = true, reason = "duplicate" }
			end
		end
	end
	local mode = get_mode()
	if mode == "bound" then
		local bind = tern.kv.get("bind")
		local chat = tern.kv.get("chat")
		local bound_chat = type(chat) == "table" and msg.chatId ~= "" and tostring(chat.chatId or "") == msg.chatId
		local active = type(bind) == "table" and bind.enabled == true and bind.missing ~= true
		if not bound_chat or not active then
			stats.ignoredCount = stats.ignoredCount + 1
			write_table("stats", stats)
			return { ok = true, ignored = true, reason = "unbound" }
		end
	end
	local pending = tern.kv.get("pending")
	if type(pending) ~= "table" then
		pending = {}
	end
	if msg.messageId ~= "" then
		for _, item in ipairs(pending) do
			if type(item) == "table" and tostring(item.messageId or "") == msg.messageId then
				stats.ignoredCount = stats.ignoredCount + 1
				write_table("stats", stats)
				return { ok = true, ignored = true, reason = "duplicate" }
			end
		end
	end
	local item = {
		messageId = msg.messageId,
		chatId = msg.chatId,
		chatType = msg.chatType,
		senderId = msg.senderId,
		text = clip(text, 6000),
		receivedAt = now,
	}
	table.insert(pending, item)
	while #pending > MAX_PENDING do
		table.remove(pending, 1)
		stats.droppedCount = stats.droppedCount + 1
	end
	write_table("pending", pending)
	if msg.messageId ~= "" then
		table.insert(seen, msg.messageId)
		while #seen > MAX_SEEN do
			table.remove(seen, 1)
		end
		write_table("seen", seen)
	end
	stats.queuedCount = #pending
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, queued = true, pending = #pending }
end

-- Consumer lifecycle --------------------------------------------------------

local function handle_stdout_line(line: string)
	local text = trim(line)
	if text == "" then
		return
	end
	local parsed = parse_json_line(text)
	if parsed == nil then
		mark_ready()
		return
	end
	if parsed.ok == false then
		local err = envelope_error(parsed)
		if err == "" then
			err = clip(text, 300)
		end
		record_error(err)
		return
	end
	mark_ready()
	enqueue_event(parsed)
end

local function handle_stderr_line(line: string)
	local text = trim(line)
	if text == "" then
		return
	end
	if string.find(text, "[event] ready", 1, true) ~= nil then
		last_stderr_error = ""
		mark_ready()
		return
	end
	if string.find(text, "[event] exited", 1, true) ~= nil then
		tern.log.info("lark-bridge: " .. clip(text, 200))
		return
	end
	local parsed = parse_json_line(text)
	if parsed ~= nil and parsed.ok == false then
		local err = envelope_error(parsed)
		if err == "" then
			err = clip(text, 300)
		end
		last_stderr_error = err
		record_error(err)
		return
	end
	if string.find(text, "error", 1, true) ~= nil
		or string.find(text, "failed", 1, true) ~= nil
		or string.find(text, "denied", 1, true) ~= nil then
		last_stderr_error = clip(text, 300)
		record_error(text)
	end
end

local function schedule_restart(delay: number)
	if stopping then
		return
	end
	if restart_timer ~= nil then
		return
	end
	restart_timer = tern.timer(delay, function()
		restart_timer = nil
		if not stopping then
			start_consumer()
		end
	end)
end

local function handle_exit(result: any)
	local pid = tonumber(result.pid)
	if consumer ~= nil and consumer_pid ~= nil and pid == consumer_pid then
		consumer = nil
		consumer_pid = nil
	end
	if restarting_pid ~= nil and pid == restarting_pid then
		restarting_pid = nil
		return
	end
	local st = get_status()
	if st.pid ~= nil and pid ~= nil and tonumber(st.pid) ~= pid then
		-- Exit of a superseded consumer; do not clobber the current status.
		return
	end
	local status_code = tonumber(result.status) or -1
	local patch: any = {
		running = false,
		ready = false,
		starting = false,
		pid = "__nil__",
	}
	if not stopping then
		if status_code == 0 then
			patch.lastError = "__nil__"
		else
			local err = last_stderr_error
			if err == nil or err == "" then
				err = "lark-cli 已退出（" .. tostring(status_code) .. "）"
			end
			patch.lastError = err
		end
	end
	touch_status(patch)
	pcall(function()
		tern.chrome.refresh()
	end)
	if stopping then
		return
	end
	local retain = status_code == 0
	if retain then
		last_stderr_error = ""
		schedule_restart(500)
	else
		local delay = 10000
		if status_code == 3 then
			delay = 30000
		end
		schedule_restart(delay)
	end
end

local function start_consumer()
	if stopping or consumer ~= nil then
		return
	end
	local st = touch_status({
		running = false,
		ready = false,
		starting = true,
		lastError = "__nil__",
		pid = "__nil__",
		startedAt = now_ms(),
	})
	last_stderr_error = ""
	-- Unbounded on purpose: lark-cli exits gracefully when stdin closes
	-- (plugin reload or child:close_stdin), while a bounded --timeout run
	-- ignores stdin EOF and would survive reloads as an orphan consumer.
	local argv = {
		lark_bin(),
		"event",
		"consume",
		EVENTS,
		"--as",
		"bot",
	}
	local ok, child_or_err = pcall(tern.process.spawn, argv, {
		split = "lines",
		stdout = function(line)
			local okLine, err = pcall(handle_stdout_line, line)
			if not okLine then
				tern.log.warn("lark-bridge stdout handler: " .. tostring(err))
			end
		end,
		stderr = function(line)
			local okLine, err = pcall(handle_stderr_line, line)
			if not okLine then
				tern.log.warn("lark-bridge stderr handler: " .. tostring(err))
			end
		end,
		exit = function(result)
			local okExit, err = pcall(handle_exit, result)
			if not okExit then
				tern.log.warn("lark-bridge exit handler: " .. tostring(err))
			end
		end,
	})
	if not ok then
		record_error("无法启动 lark-cli：" .. tostring(child_or_err))
		touch_status({ starting = false, running = false, ready = false })
		schedule_restart(10000)
		return
	end
	consumer = child_or_err
	consumer_pid = tonumber(consumer.pid)
	touch_status({
		running = true,
		starting = false,
		pid = consumer_pid,
		startedAt = now_ms(),
	})
	tern.log.info("lark-bridge: started lark-cli event consumer pid=" .. tostring(consumer_pid))
end

local function restart_consumer(delay: number)
	if stopping then
		return
	end
	local pid = consumer_pid
	if consumer ~= nil then
		restarting_pid = pid
		pcall(function()
			consumer:close_stdin()
		end)
		consumer = nil
		consumer_pid = nil
	end
	touch_status({
		running = false,
		ready = false,
		starting = true,
		pid = "__nil__",
	})
	last_stderr_error = ""
	if restart_timer ~= nil then
		pcall(function()
			restart_timer:cancel()
		end)
		restart_timer = nil
	end
	schedule_restart(delay)
end

-- Processing reactions ------------------------------------------------------
-- Acknowledge an inbound message with an emoji while it is being handled and
-- remove it once the reply is sent (or the message is released/timed out).
-- Toggle via kv `reactionEnabled` (default true) and `reactionEmoji`
-- (default "OnIt").

local DEFAULT_REACTION_EMOJI = "OnIt"
local REACTION_CANCEL_TTL_MS = 30000

local function reaction_enabled(): boolean
	return tern.kv.get("reactionEnabled") ~= false
end

local function reaction_emoji(): string
	local emoji = trim(tostring(tern.kv.get("reactionEmoji") or ""))
	if emoji == "" then
		return DEFAULT_REACTION_EMOJI
	end
	return emoji
end

local function get_reactions(): any
	local reactions = tern.kv.get("reactions")
	if type(reactions) ~= "table" then
		return {}
	end
	return reactions
end

local function encode_json(value: any): string
	local ok, encoded = pcall(tern.json.encode, value)
	if ok and type(encoded) == "string" then
		return encoded
	end
	return ""
end

local function delete_reaction(messageId: string, reactionId: string)
	if messageId == "" or reactionId == "" then
		return
	end
	local params = encode_json({ message_id = messageId, reaction_id = reactionId })
	if params == "" then
		return
	end
	local argv = { lark_bin(), "im", "reactions", "delete", "--params", params, "--as", "bot" }
	local ok, result = pcall(tern.process.run, argv, { timeout_ms = 15000 }, function(r)
		local failed = true
		if type(r) == "table" and tonumber(r.status) == 0 then
			failed = false
		end
		if failed then
			tern.log.warn("lark-bridge: 删除处理中表情失败 message=" .. messageId)
		end
	end)
	if not ok then
		tern.log.warn("lark-bridge: 无法执行删除表情命令: " .. tostring(result))
	end
end

local function remove_processing_reaction(messageId: string)
	if messageId == "" then
		return
	end
	local reactions = get_reactions()
	local rec = reactions[messageId]
	if type(rec) ~= "table" then
		return
	end
	local reactionId = tostring(rec.id or "")
	if reactionId == "" then
		if rec.cancelled == true then
			-- 取消占位已过时（create 回调不会再来了）：直接清除
			reactions[messageId] = nil
			write_table("reactions", reactions)
			return
		end
		-- create 还在进行中：标记取消，等回调拿到 reaction_id 后立即删除
		reactions[messageId] = { cancelled = true, at = now_ms() }
		write_table("reactions", reactions)
		return
	end
	reactions[messageId] = nil
	write_table("reactions", reactions)
	delete_reaction(messageId, reactionId)
end

local function add_processing_reaction(messageId: string)
	if messageId == "" or string.sub(messageId, 1, 3) ~= "om_" or not reaction_enabled() then
		return
	end
	local reactions = get_reactions()
	local existing = reactions[messageId]
	if type(existing) == "table" then
		if tostring(existing.id or "") ~= "" or existing.pending == true then
			return
		end
		if existing.cancelled == true and now_ms() - (tonumber(existing.at) or 0) < REACTION_CANCEL_TTL_MS then
			return
		end
	end
	local emoji = reaction_emoji()
	reactions[messageId] = { pending = true, at = now_ms(), emoji = emoji }
	write_table("reactions", reactions)
	local params = encode_json({ message_id = messageId })
	local body = encode_json({ reaction_type = { emoji_type = emoji } })
	if params == "" or body == "" then
		local current = get_reactions()
		if type(current[messageId]) == "table" and current[messageId].pending == true then
			current[messageId] = nil
			write_table("reactions", current)
		end
		return
	end
	local argv = { lark_bin(), "im", "reactions", "create", "--params", params, "--data", body, "--as", "bot" }
	local started, start_result = pcall(tern.process.run, argv, { timeout_ms = 15000 }, function(r)
		local parsed = nil
		if type(r) == "table" then
			parsed = parse_json_line(r.stdout or "")
			if parsed == nil then
				parsed = parse_json_line(r.stderr or "")
			end
		end
		local reactionId = ""
		if type(parsed) == "table" then
			if type(parsed.data) == "table" then
				reactionId = tostring(parsed.data.reaction_id or "")
			end
			if reactionId == "" then
				reactionId = tostring(parsed.reaction_id or "")
			end
		end
		local current = get_reactions()
		local rec = current[messageId]
		if reactionId == "" then
			if type(rec) == "table" and rec.pending == true then
				current[messageId] = nil
				write_table("reactions", current)
			end
			tern.log.warn("lark-bridge: 添加处理中表情失败 message=" .. messageId)
			return
		end
		if type(rec) == "table" and rec.pending == true then
			current[messageId] = { id = reactionId, at = rec.at or now_ms(), emoji = rec.emoji or emoji }
			write_table("reactions", current)
			return
		end
		-- 处理已结束（取消/已删除）：直接删掉刚加上的表情
		if type(rec) == "table" then
			current[messageId] = nil
			write_table("reactions", current)
		end
		delete_reaction(messageId, reactionId)
	end)
	if not started then
		local current = get_reactions()
		if type(current[messageId]) == "table" and current[messageId].pending == true then
			current[messageId] = nil
			write_table("reactions", current)
		end
		tern.log.warn("lark-bridge: 无法执行添加表情命令: " .. tostring(start_result))
	end
end

local function cleanup_reactions()
	local inflight = tern.kv.get("inflight")
	local has_inflight = type(inflight) == "table" and inflight.messageId ~= nil
	local reactions = get_reactions()
	local now = now_ms()
	for messageId, rec in pairs(reactions) do
		if type(rec) == "table" then
			if rec.cancelled == true then
				-- create 回调可能已丢失（如插件重载）：过期后清除取消占位
				if now - (tonumber(rec.at) or 0) > REACTION_CANCEL_TTL_MS then
					local current = get_reactions()
					local latest = current[messageId]
					if type(latest) == "table" and latest.cancelled == true then
						current[messageId] = nil
						write_table("reactions", current)
					end
				end
			elseif (not has_inflight and rec.pending ~= true) or now - (tonumber(rec.at) or 0) > INFLIGHT_TTL_MS then
				remove_processing_reaction(tostring(messageId))
			end
		end
	end
end

-- Inbox: other plugins (e.g. github-activity) drop JSON files into
-- <plugin data>/inbox/<id>.json = { chatId, text, kind?, senderId? }.
-- Picked up here, queued like an inbound message for that chat and delivered
-- with `+messages-send --chat-id` (there is no source message to reply to).
local INBOX_POLL_MS = 3000

local function inbox_dir(): string
	if type(tern.plugin) == "table" and type(tern.plugin.data) == "string" and tern.plugin.data ~= "" then
		return tern.plugin.data .. "/inbox"
	end
	return ""
end

local function process_inbox()
	if is_paused() then
		return
	end
	local dir = inbox_dir()
	if dir == "" then
		return
	end
	local ok, names = pcall(tern.fs.list, dir)
	if not ok or type(names) ~= "table" then
		return
	end
	local changed = false
	for _, name in ipairs(names) do
		local fname = tostring(name)
		if string.sub(fname, -5) == ".json" then
			local path = dir .. "/" .. fname
			local rok, text = pcall(tern.fs.read, path, 65536)
			-- Tern 1.0.8+ 删除返回 awaitable（后台执行，错误在 :next）；1.0.7 同步删除。
			local rm_ok, rm_res = pcall(tern.fs.remove, path)
			if rm_ok and type(rm_res) == "userdata" and type(rm_res.next) == "function" then
				rm_res:next(function(_, err)
					if err ~= nil then
						pcall(tern.log.warn, "lark-bridge: 删除 inbox 文件失败: " .. tostring(err))
					end
				end)
			end
			if rok and type(text) == "string" then
				local dok, obj = pcall(tern.json.decode, text)
				if dok and type(obj) == "table" then
					local chatId = tostring(obj.chatId or "")
					local body = trim(tostring(obj.text or ""))
					if chatId ~= "" and body ~= "" then
						local accept = true
						if get_mode() == "bound" then
							local chat = tern.kv.get("chat")
							accept = type(chat) == "table" and tostring(chat.chatId or "") == chatId
						end
						if accept then
							local pending = tern.kv.get("pending")
							if type(pending) ~= "table" then
								pending = {}
							end
							table.insert(pending, {
								messageId = "inbox:" .. clip(tostring(obj.id or string.gsub(fname, "%.json$", "")), 80),
								chatId = chatId,
								chatType = tostring(obj.chatType or "p2p"),
								senderId = tostring(obj.senderId or "plugin"),
								text = clip(body, 6000),
								receivedAt = now_ms(),
								kind = tostring(obj.kind or "inbox"),
							})
							local stats = get_stats()
							while #pending > MAX_PENDING do
								table.remove(pending, 1)
								stats.droppedCount = stats.droppedCount + 1
							end
							write_table("pending", pending)
							stats.inboundCount = stats.inboundCount + 1
							stats.queuedCount = #pending
							write_table("stats", stats)
							changed = true
						end
					end
				end
			end
		end
	end
	if changed then
		pcall(function()
			tern.chrome.refresh()
		end)
	end
end

local function inbox_tick()
	if stopping then
		return
	end
	local ok, err = pcall(process_inbox)
	if not ok then
		tern.log.warn("lark-bridge: inbox poll failed: " .. tostring(err))
	end
	tern.timer(INBOX_POLL_MS, inbox_tick)
end

local function heartbeat()
	if stopping then
		return
	end
	local st = get_status()
	if consumer ~= nil then
		st.running = true
		if consumer_pid ~= nil then
			st.pid = consumer_pid
		end
	end
	st.updatedAt = now_ms()
	write_table("status", st)
	cleanup_reactions()
	tern.timer(HEARTBEAT_MS, heartbeat)
end

-- Bot configuration ---------------------------------------------------------
-- lark-cli owns the credentials (config.json / keychain). The plugin only asks
-- `whoami` for non-sensitive status, passes a newly entered App Secret to
-- `config init` through stdin (never argv, logs or kv), and clears old chat
-- bindings when the configured app changes.

local function parse_json_output(text: any): any
	local out = trim(text)
	if out == "" then
		return nil
	end
	local ok, parsed = pcall(tern.json.decode, out)
	if ok and type(parsed) == "table" then
		return parsed
	end
	local last: any = nil
	for line in string.gmatch(out, "[^\r\n]+") do
		local value = parse_json_line(line)
		if value ~= nil then
			last = value
		end
	end
	return last
end

local function bot_from_whoami(parsed: any): any
	if type(parsed) ~= "table" then
		return {
			configured = false,
			error = "无法解析 lark-cli whoami 输出",
			checkedAt = now_ms(),
		}
	end
	if parsed.ok == false then
		local err = envelope_error(parsed)
		if err == "" then
			err = "lark-cli 尚未配置机器人"
		end
		return {
			configured = false,
			error = clip(err, 300),
			checkedAt = now_ms(),
		}
	end
	local appId = tostring(parsed.appId or "")
	local available = parsed.available == true
	local message = trim(parsed.message or "")
	local err = ""
	if appId == "" then
		err = "lark-cli 配置中缺少 App ID"
	elseif available ~= true then
		if message == "" then
			message = "机器人身份不可用"
		end
		err = message
	end
	return {
		configured = appId ~= "",
		appId = appId,
		profile = tostring(parsed.profile or ""),
		brand = tostring(parsed.brand or ""),
		identity = tostring(parsed.identity or ""),
		defaultAs = tostring(parsed.defaultAs or ""),
		tokenStatus = tostring(parsed.tokenStatus or ""),
		available = available,
		message = clip(message, 240),
		error = clip(err, 300),
		checkedAt = now_ms(),
	}
end

local function clear_chat_state()
	write_table("chat", nil)
	write_table("lastChat", nil)
	write_table("sessions", nil)
	write_table("pending", {})
	write_table("inflight", {})
	local stats = get_stats()
	stats.queuedCount = 0
	write_table("stats", stats)
end

local function refresh_bot(restart_on_change: boolean?, cb: any?)
	local argv = { lark_bin(), "whoami" }
	local done = false
	local function finish(result: any, spawn_err: any)
		if done then
			return
		end
		done = true
		local bot: any
		if spawn_err ~= nil then
			bot = {
				configured = false,
				error = clip("无法运行 lark-cli：" .. tostring(spawn_err), 300),
				checkedAt = now_ms(),
			}
		elseif type(result) ~= "table" then
			bot = {
				configured = false,
				error = "lark-cli whoami 没有返回结果",
				checkedAt = now_ms(),
			}
		else
			local parsed = parse_json_output(result.stdout or "")
			if parsed == nil then
				parsed = parse_json_output(result.stderr or "")
			end
			if parsed == nil then
				local err = trim(result.stderr or result.stdout or "")
				if err == "" then
					err = "lark-cli whoami 失败（" .. tostring(result.status) .. "）"
				end
				bot = {
					configured = false,
					error = clip(err, 300),
					checkedAt = now_ms(),
				}
			else
				bot = bot_from_whoami(parsed)
			end
		end
		local prev = tern.kv.get("bot")
		local prev_ready = type(prev) == "table" and prev.configured == true and prev.available == true
		local prev_app = ""
		if type(prev) == "table" then
			prev_app = tostring(prev.appId or "")
		end
		write_table("bot", bot)
		local app_changed = prev_app ~= "" and tostring(bot.appId or "") ~= "" and prev_app ~= tostring(bot.appId or "")
		if app_changed then
			clear_chat_state()
		end
		local now_ready = bot.configured == true and bot.available == true
		if restart_on_change and (prev_ready ~= now_ready or app_changed) then
			restart_consumer(600)
			if restart_card_consumer ~= nil then
				restart_card_consumer(600)
			end
		end
		pcall(function()
			tern.chrome.refresh()
		end)
		if cb ~= nil then
			cb(bot)
		end
	end
	local ok, err = pcall(tern.process.run, argv, { timeout_ms = 10000 }, function(result)
		finish(result, nil)
	end)
	if not ok then
		finish(nil, err)
	end
end

local function strip_turn_footer(t: string): string
	local cut = t:find("\n·\n", 1, true)
	while cut ~= nil do
		local tail = string.sub(t, cut + 1)
		if string.find(tail, "tok this turn", 1, true) ~= nil then
			return string.sub(t, 1, cut - 1)
		end
		cut = t:find("\n·\n", cut + 1, true)
	end
	return t
end

local function parse_session_tail(tail: string): string
	local lines: { string } = {}
	for ln in string.gmatch(tail, "[^\n]+") do
		table.insert(lines, ln)
	end
	for i = #lines, 1, -1 do
		local ok, rec = pcall(tern.json.decode, lines[i])
		if ok and type(rec) == "table" then
			local msg = rec.message
			if type(msg) == "table" and tostring(msg.role or "") == "assistant" and type(msg.content) == "table" then
				local parts: { string } = {}
				for _, b in ipairs(msg.content) do
					if type(b) == "table" and tostring(b.type or "") == "text" then
						local s = tostring(b.text or "")
						if s ~= "" then
							table.insert(parts, s)
						end
					end
				end
				if #parts > 0 then
					return strip_turn_footer(table.concat(parts, "\n\n"))
				end
			end
		end
	end
	return ""
end

-- The full reply text comes from the tail of the omp session jsonl: Tern's
-- agents:wait text is truncated (~1.4 KB) and transcript assistant rows carry
-- text = "". Runs in the host half — tern.process does not call back in the
-- window half (the reply stalled there).
local function handle_reply_text(ev: any, data: any)
	local path = trim(data.path or "")
	if path == "" then
		ev:reply({ text = "" })
		return
	end
	local done = false
	local function finish(text: string)
		if done then
			return
		end
		done = true
		tern.log.warn("lark-bridge: reply_text bytes=" .. tostring(#text) .. " path=" .. clip(path, 90))
		ev:reply({ text = text })
	end
	local ok, err = pcall(tern.process.run, { "tail", "-c", "1048576", path }, { timeout_ms = 2000 }, function(res)
		local text = ""
		if type(res) == "table" and tostring(res.status) == "0" then
			text = parse_session_tail(tostring(res.stdout or ""))
		end
		finish(text)
	end)
	if not ok then
		tern.log.warn("lark-bridge: reply_text tail failed: " .. tostring(err))
		finish("")
	end
end

local function handle_refresh_bot(ev: any)
	refresh_bot(false, function(bot)
		ev:reply({ ok = true, bot = bot })
	end)
end

local function handle_configure_bot(ev: any, data: any)
	local appId = trim(data.appId or "")
	local appSecret = tostring(data.appSecret or "")
	local brand = trim(data.brand or "feishu")
	if brand ~= "feishu" and brand ~= "lark" then
		brand = "feishu"
	end
	if appId == "" then
		ev:reply({ ok = false, error = "请填写 App ID" })
		return
	end
	if appSecret == "" then
		ev:reply({ ok = false, error = "请填写 App Secret" })
		return
	end
	local prev = tern.kv.get("bot")
	local prev_app = ""
	if type(prev) == "table" then
		prev_app = tostring(prev.appId or "")
	end
	local argv = {
		lark_bin(),
		"config",
		"init",
		"--app-id",
		appId,
		"--app-secret-stdin",
		"--brand",
		brand,
		"--force-init",
	}
	local done = false
	local function finish(result: any, spawn_err: any)
		if done then
			return
		end
		done = true
		if spawn_err ~= nil then
			ev:reply({ ok = false, error = clip("无法运行 lark-cli：" .. tostring(spawn_err), 400) })
			return
		end
		local parsed = parse_json_output(result.stdout or "")
		if parsed == nil then
			parsed = parse_json_output(result.stderr or "")
		end
		local ok = tonumber(result.status) == 0
		local err = ""
		if parsed ~= nil and parsed.ok == false then
			ok = false
			err = envelope_error(parsed)
		end
		if not ok then
			if err == "" then
				err = trim(result.stderr or result.stdout or "")
			end
			if err == "" then
				err = "lark-cli config init 失败（" .. tostring(result.status) .. "）"
			end
			ev:reply({ ok = false, error = clip(err, 400) })
			return
		end
		local app_changed = prev_app ~= "" and prev_app ~= appId
		if app_changed then
			clear_chat_state()
		end
		write_table("bot", {
			configured = true,
			appId = appId,
			brand = brand,
			available = false,
			tokenStatus = "checking",
			checkedAt = now_ms(),
		})
		pcall(function()
			tern.chrome.refresh()
		end)
		restart_consumer(300)
		if restart_card_consumer ~= nil then
			restart_card_consumer(300)
		end
		refresh_bot(false, function(bot)
			ev:reply({
				ok = true,
				appId = appId,
				brand = brand,
				appChanged = app_changed,
				bot = bot,
			})
		end)
	end
	-- The secret travels only through stdin; it never reaches argv, kv or logs.
	local ok, err = pcall(tern.process.run, argv, { stdin = appSecret, timeout_ms = 45000 }, function(result)
		finish(result, nil)
	end)
	if not ok then
		finish(nil, err)
	end
end

local function handle_remove_bot(ev: any)
	local argv = { lark_bin(), "config", "remove" }
	local done = false
	local function finish(result: any, spawn_err: any)
		if done then
			return
		end
		done = true
		if spawn_err ~= nil then
			ev:reply({ ok = false, error = clip("无法运行 lark-cli：" .. tostring(spawn_err), 400) })
			return
		end
		local parsed = parse_json_output(result.stdout or "")
		if parsed == nil then
			parsed = parse_json_output(result.stderr or "")
		end
		local ok = tonumber(result.status) == 0
		local err = ""
		if parsed ~= nil and parsed.ok == false then
			ok = false
			err = envelope_error(parsed)
		end
		if not ok then
			if err == "" then
				err = trim(result.stderr or result.stdout or "")
			end
			if err == "" then
				err = "lark-cli config remove 失败（" .. tostring(result.status) .. "）"
			end
			ev:reply({ ok = false, error = clip(err, 400) })
			return
		end
		write_table("bot", { configured = false, checkedAt = now_ms() })
		clear_chat_state()
		pcall(function()
			tern.chrome.refresh()
		end)
		restart_consumer(500)
		if restart_card_consumer ~= nil then
			restart_card_consumer(500)
		end
		ev:reply({ ok = true })
	end
	local ok, err = pcall(tern.process.run, argv, { timeout_ms = 30000 }, function(result)
		finish(result, nil)
	end)
	if not ok then
		finish(nil, err)
	end
end

-- Reply ---------------------------------------------------------------------

local function run_reply(ev: any, data: any)
	local messageId = tostring(data.messageId or "")
	local chatId = tostring(data.chatId or "")
	local direct_chat = chatId ~= "" and string.sub(messageId, 1, 6) == "inbox:"
	local text = trim(data.text or "")
	local card = data.card
	local file_ref = trim(data.file or "")
	local step_key = trim(data.stepKey or "")
	local no_text_fallback = data.noTextFallback == true
	local combined = data.combined == true
	-- New window protocol: one op carries the whole reply (text + images) so
	-- the window's call resolves once after every message went out. Old window
	-- versions send one media per op (`image`/`file`/`card` with text + noTextFallback).
	local image_refs: { string } = {}
	if type(data.imagesJson) == "string" and data.imagesJson ~= "" then
		local ok_dec, decoded = pcall(tern.json.decode, data.imagesJson)
		if ok_dec and type(decoded) == "table" then
			for _, v in ipairs(decoded) do
				local s = trim(v)
				if s ~= "" then
					table.insert(image_refs, s)
				end
			end
		end
	end
	if #image_refs == 0 and type(data.images) == "table" then
		for _, v in ipairs(data.images) do
			local s = trim(v)
			if s ~= "" then
				table.insert(image_refs, s)
			end
		end
		-- Some bridges hand arrays over as keyed objects (`{"1": path}`): fall back
		-- to a sorted key walk when ipairs finds nothing.
		if #image_refs == 0 then
			local keys: { any } = {}
			for k in pairs(data.images) do
				table.insert(keys, k)
			end
			table.sort(keys, function(a, b)
				return tostring(a) < tostring(b)
			end)
			for _, k in ipairs(keys) do
				local s = trim(data.images[k])
				if s ~= "" then
					table.insert(image_refs, s)
				end
			end
		end
	end
	tern.log.warn("lark-bridge: reply op combined=" .. tostring(combined) .. " images_n=" .. tostring(#image_refs)
		.. " images_type=" .. type(data.images) .. " imagesJson=" .. tostring(type(data.imagesJson) == "string") .. " text_len=" .. tostring(#text)
		.. " card=" .. tostring(data.card ~= nil) .. " file=" .. tostring(data.file ~= nil))
	local single_image = trim(data.image or "")
	if single_image ~= "" then
		table.insert(image_refs, single_image)
	end
	local card_json = ""
	if card ~= nil then
		if type(card) == "string" then
			card_json = trim(card)
		elseif type(card) == "table" then
			local encoded_ok, encoded = pcall(tern.json.encode, card)
			if encoded_ok and type(encoded) == "string" then
				card_json = trim(encoded)
			end
		end
	end
	if messageId == "" or (text == "" and card_json == "" and file_ref == "" and #image_refs == 0) then
		ev:reply({ ok = false, error = "缺少 messageId 或回复内容" })
		return
	end
	local content = clip(text, REPLY_MAX_CHARS)

	local function build_argv(extra: { string }, key_suffix: string): { string }
		local argv: { string }
		if direct_chat then
			argv = {
				lark_bin(),
				"im",
				"+messages-send",
				"--chat-id",
				chatId,
			}
		else
			argv = {
				lark_bin(),
				"im",
				"+messages-reply",
				"--message-id",
				messageId,
			}
		end
		for _, v in ipairs(extra) do
			table.insert(argv, v)
		end
		-- Feishu-side dedupe per stage and attempt: retries never post twice and a
		-- fallback format uses its own key, so dedupe cannot swallow the fallback.
		if step_key ~= "" then
			local key = string.gsub(step_key, "[^%w_%-:%.]", "_") .. tostring(key_suffix or "")
			if #key > 50 then
				key = string.sub(key, 1, 50)
			end
			if key ~= "" then
				table.insert(argv, "--idempotency-key")
				table.insert(argv, key)
			end
		end
		table.insert(argv, "--as")
		table.insert(argv, "bot")
		return argv
	end

	-- Stages run one after another; a stage is one Feishu message (Markdown text,
	-- card, file, or image) with its own ordered attempts. The whole reply is one
	-- host op: the window hears back only after the last stage finished.
	local stages: { any } = {}
	local function add_text_stage(body_text: string)
		local sfx = "-s" .. tostring(#stages + 1)
		table.insert(stages, {
			kind = "markdown",
			attempts = {
				{ kind = "markdown", argv = build_argv({ "--markdown", "-" }, sfx), stdin = body_text },
				{ kind = "text", argv = build_argv({ "--text", body_text }, sfx .. "f") },
			},
		})
	end
	local function add_notice_stage(notice: string)
		local sfx = "-s" .. tostring(#stages + 1)
		table.insert(stages, {
			kind = "text",
			attempts = {
				{ kind = "text", argv = build_argv({ "--text", notice }, sfx) },
			},
		})
	end
	local function add_card_stage()
		local sfx = "-s" .. tostring(#stages + 1)
		table.insert(stages, {
			kind = "card",
			attempts = {
				{ kind = "card", argv = build_argv({ "--msg-type", "interactive", "--content", "-" }, sfx), stdin = card_json },
				{ kind = "text", argv = build_argv({ "--text", "（卡片消息发送失败）" }, sfx .. "f") },
			},
		})
	end
	local function upload_media(kind: string, ref: string, data_json: string, cb: (string) -> ())
		local is_image = kind == "images"
		if (is_image and (string.sub(ref, 1, 4) == "img_" or string.sub(ref, 1, 4) == "http")) or (not is_image and string.sub(ref, 1, 5) == "file_") then
			cb(ref)
			return
		end
		local dir, base = split_dir_base(ref)
		local argv = {
			lark_bin(),
			"im",
			kind,
			"create",
			"--data",
			data_json,
			"--file",
			base,
			"--as",
			"bot",
		}
		local opts: any = { timeout_ms = 60000 }
		if dir ~= "" then
			opts.cwd = dir
		end
		local started, started_err = pcall(tern.process.run, argv, opts, function(result)
			local parsed = nil
			if type(result) == "table" then
				parsed = parse_json_line(result.stdout or "")
				if parsed == nil then
					parsed = parse_json_line(result.stderr or "")
				end
			end
			local key = ""
			if type(parsed) == "table" and type(parsed.data) == "table" then
				key = tostring((is_image and parsed.data.image_key) or parsed.data.file_key or "")
			end
			if key == "" then
				tern.log.warn("lark-bridge: " .. (is_image and "image" or "file") .. " upload failed: " .. clip(tostring(result and result.stdout or "") .. tostring(result and result.stderr or ""), 300))
				cb("")
				return
			end
			cb(key)
		end)
		if not started then
			tern.log.warn("lark-bridge: media upload spawn failed: " .. tostring(started_err))
			cb("")
		end
	end
	local function add_image_stage(ref: string, n: number?)
		local sfx = "-s" .. tostring(#stages + 1)
		table.insert(stages, {
			kind = "image",
			prepare = function(cb: (any) -> ())
				upload_media("images", ref, '{"image_type":"message"}', function(key: string)
					tern.log.warn("lark-bridge: image stage " .. tostring(n or 0) .. " " .. clip(ref, 120) .. " -> " .. (key == "" and "FAIL" or clip(key, 80)))
					if key == "" then
						cb({ { kind = "text", argv = build_argv({ "--text", "（图片上传失败：" .. clip(ref, 120) .. "）" }, sfx) } })
						return
					end
					cb({
						{ kind = "image", argv = build_argv({ "--image", key }, sfx) },
						{ kind = "text", argv = build_argv({ "--text", "（图片消息发送失败）" }, sfx .. "f") },
					})
				end)
			end,
		})
	end
	local function add_file_stage(ref: string)
		local sfx = "-s" .. tostring(#stages + 1)
		local name = ref
		local base = string.match(ref, "([^/\\]+)$")
		if base ~= nil and base ~= "" then
			name = base
		end
		local encoded_ok, encoded = pcall(tern.json.encode, { file_type = "stream", file_name = name })
		local upload_body = '{"file_type":"stream"}'
		if encoded_ok and type(encoded) == "string" then
			upload_body = encoded
		end
		table.insert(stages, {
			kind = "file",
			prepare = function(cb: (any) -> ())
				upload_media("files", ref, upload_body, function(key: string)
					if key == "" then
						cb({ { kind = "text", argv = build_argv({ "--text", "（文件上传失败：" .. clip(ref, 120) .. "）" }, sfx) } })
						return
					end
					cb({
						{ kind = "file", argv = build_argv({ "--file", key }, sfx) },
						{ kind = "text", argv = build_argv({ "--text", "（文件消息发送失败）" }, sfx .. "f") },
					})
				end)
			end,
		})
	end

	local media_kind = ""
	if card_json ~= "" then
		media_kind = "card"
	elseif file_ref ~= "" then
		media_kind = "file"
	elseif #image_refs > 0 then
		media_kind = "image"
	end
	if media_kind == "" then
		if content == "" then
			content = "（omp 会话已处理，但没有返回文本内容。）"
		end
		add_text_stage(content)
	else
		-- Send the body first when this op carries it: always for the combined
		-- protocol, and for legacy ops only when the window did not already send
		-- the body in a text step (noTextFallback=false).
		if content ~= "" and (combined or not no_text_fallback) then
			add_text_stage(content)
		end
		if media_kind == "card" then
			add_card_stage()
		elseif media_kind == "file" then
			add_file_stage(file_ref)
		else
			for i, ref in ipairs(image_refs) do
				add_image_stage(ref, i)
			end
		end
	end

	local overall_ok = true
	local overall_err = ""
	local stage_index = 0
	local attempt_index = 1
	local current_attempts: { any } = {}
	local run_stage: any
	local try_attempt: any

	local function finish_reply()
		if data.interim ~= true then
			local now = now_ms()
			local stats = get_stats()
			if overall_ok then
				stats.replyCount = stats.replyCount + 1
				stats.lastReplyAt = now
				stats.lastError = nil
				local label = content
				if label == "" then
					if file_ref ~= "" then
						label = file_ref
					elseif #image_refs > 0 then
						label = image_refs[1]
					else
						label = card_json
					end
				end
				stats.lastReply = {
					ok = true,
					at = now,
					messageId = messageId,
					text = clip(label, 200),
					format = tostring(stages[1] and stages[1].kind or "text"),
				}
			else
				stats.lastError = clip(overall_err, 300)
				stats.lastErrorAt = now
				stats.lastReply = {
					ok = false,
					at = now,
					messageId = messageId,
					error = clip(overall_err, 200),
				}
			end
			write_table("stats", stats)
		end
		pcall(function()
			tern.chrome.refresh()
		end)
		ev:reply({ ok = overall_ok, error = overall_err, replyMessageId = nil })
	end

	try_attempt = function()
		local spec = current_attempts[attempt_index]
		if spec == nil then
			run_stage()
			return
		end
		local opts: any = { timeout_ms = REPLY_TIMEOUT_MS }
		if spec.stdin ~= nil then
			opts.stdin = spec.stdin
		end
		local settled = false
		local function done(result: any, spawn_err: any)
			if settled then
				return
			end
			settled = true
			local ok = false
			local err = ""
			if spawn_err ~= nil then
				err = tostring(spawn_err)
			elseif type(result) == "table" then
				if tonumber(result.status) == 0 then
					ok = true
					local parsed = parse_json_line(result.stdout or "")
					if type(parsed) == "table" and parsed.ok == false then
						ok = false
						err = envelope_error(parsed)
					end
				else
					local parsed = parse_json_line(result.stderr or "")
					if parsed == nil then
						parsed = parse_json_line(result.stdout or "")
					end
					err = envelope_error(parsed)
					if err == "" then
						err = trim(result.stderr or "")
					end
					if err == "" then
						err = "lark-cli 回复失败（" .. tostring(result.status) .. "）"
					end
				end
			else
				err = "lark-cli 回复没有返回结果"
			end
			if not ok and err == "" then
				err = "lark-cli 回复失败"
			end
			if not ok then
				tern.log.warn("lark-bridge: reply attempt " .. tostring(spec.kind) .. " failed: " .. clip(err, 300))
			end
			if ok then
				run_stage()
			elseif spawn_err == nil and attempt_index < #current_attempts then
				attempt_index += 1
				try_attempt()
			else
				overall_ok = false
				if overall_err == "" then
					overall_err = err
				end
				run_stage()
			end
		end
		local started, started_err = pcall(tern.process.run, spec.argv, opts, function(r)
			done(r, nil)
		end)
		if not started then
			done(nil, started_err)
		end
	end

	run_stage = function()
		stage_index += 1
		local stage = stages[stage_index]
		if stage == nil then
			finish_reply()
			return
		end
		attempt_index = 1
		if stage.prepare ~= nil then
			local prepared = false
			stage.prepare(function(attempts_list: any)
				if prepared then
					return
				end
				prepared = true
				current_attempts = type(attempts_list) == "table" and attempts_list or {}
				try_attempt()
			end)
			return
		end
		current_attempts = type(stage.attempts) == "table" and stage.attempts or {}
		try_attempt()
	end
	run_stage()
end

-- Card action callbacks -----------------------------------------------------
-- Second consumer: `lark-cli event consume card.action.trigger --as bot`.
-- Form submits / input events are answered by echoing the submitted value
-- back as a reply to the card message.

local function touch_card_status(patch: any?): any
	local st = read_table("cardStatus")
	st.running = st.running == true
	st.ready = st.ready == true
	if type(patch) == "table" then
		for k, v in pairs(patch) do
			if v == "__nil__" then
				st[k] = nil
			else
				st[k] = v
			end
		end
	end
	st.updatedAt = now_ms()
	write_table("cardStatus", st)
	return st
end

local function card_scalar(v: any): string
	if v == nil then
		return ""
	end
	if type(v) == "table" then
		local items = {}
		for _, it in ipairs(v) do
			local s = card_scalar(it)
			if s ~= "" then
				table.insert(items, s)
			end
		end
		return table.concat(items, ", ")
	end
	if type(v) == "boolean" then
		return v and "true" or "false"
	end
	return trim(tostring(v))
end

local function card_form_summary(form_value: any): string
	if type(form_value) ~= "string" or trim(form_value) == "" then
		return ""
	end
	local ok, decoded = pcall(tern.json.decode, form_value)
	if not ok or type(decoded) ~= "table" then
		return ""
	end
	local keys = {}
	for k in pairs(decoded) do
		table.insert(keys, tostring(k))
	end
	table.sort(keys)
	local parts = {}
	for _, k in ipairs(keys) do
		local s = card_scalar(decoded[k])
		if s ~= "" then
			table.insert(parts, k .. "=" .. s)
		end
	end
	if #parts == 1 then
		-- 单字段表单（常见 echo 场景）：直接回显值
		for _, v in pairs(decoded) do
			local one = card_scalar(v)
			if one ~= "" then
				return one
			end
		end
	end
	return table.concat(parts, " · ")
end

local function card_input_value(ev: any): string
	local form = card_form_summary(ev.form_value)
	if form ~= "" then
		return form
	end
	if ev.input_value ~= nil then
		local s = card_scalar(ev.input_value)
		if s ~= "" then
			return s
		end
	end
	if ev.option ~= nil then
		local s = card_scalar(ev.option)
		if s ~= "" then
			return s
		end
	end
	if ev.options ~= nil then
		local s = card_scalar(ev.options)
		if s ~= "" then
			return s
		end
	end
	if type(ev.checked) == "boolean" then
		return ev.checked and "已勾选" or "取消勾选"
	end
	if ev.action_value ~= nil then
		local raw = trim(tostring(ev.action_value))
		if raw ~= "" then
			local ok, decoded = pcall(tern.json.decode, raw)
			if ok and type(decoded) == "table" then
				for _, key in ipairs({ "number", "num", "value", "input", "text", "option", "action" }) do
					local v = decoded[key]
					if v ~= nil then
						local s = card_scalar(v)
						if s ~= "" then
							return s
						end
					end
				end
				for _, v in pairs(decoded) do
					local s = card_scalar(v)
					if s ~= "" then
						return s
					end
				end
			elseif raw ~= "{}" then
				return raw
			end
		end
	end
	return ""
end

-- An interactive card callback can continue the chat: enqueue a normal pending
-- item so the omp session sees it as a user message ("[卡片交互] <value>").
local function enqueue_card_action(ev: any, text: string): any
	local stats = get_stats()
	local chat_id = tostring(ev.chat_id or "")
	local message_id = tostring(ev.message_id or "")
	if chat_id == "" or message_id == "" or text == "" then
		return { ok = true, ignored = true, reason = "incomplete" }
	end
	if is_paused() then
		stats.ignoredCount = stats.ignoredCount + 1
		write_table("stats", stats)
		return { ok = true, ignored = true, reason = "paused" }
	end
	local mode = get_mode()
	if mode == "bound" then
		local bind = tern.kv.get("bind")
		local chat = tern.kv.get("chat")
		local bound_chat = type(chat) == "table" and tostring(chat.chatId or "") == chat_id
		local active = type(bind) == "table" and bind.enabled == true and bind.missing ~= true
		if not bound_chat or not active then
			stats.ignoredCount = stats.ignoredCount + 1
			write_table("stats", stats)
			return { ok = true, ignored = true, reason = "unbound" }
		end
	end
	local pending = tern.kv.get("pending")
	if type(pending) ~= "table" then
		pending = {}
	end
	local chat_type = "p2p"
	local chat = tern.kv.get("chat")
	if type(chat) == "table" and tostring(chat.chatId or "") == chat_id then
		chat_type = tostring(chat.chatType or "p2p")
	end
	local item = {
		messageId = message_id,
		chatId = chat_id,
		chatType = chat_type,
		senderId = tostring(ev.operator_id or ""),
		text = clip(text, 6000),
		receivedAt = now_ms(),
		kind = "card_action",
		eventId = tostring(ev.event_id or ""),
	}
	table.insert(pending, item)
	while #pending > MAX_PENDING do
		table.remove(pending, 1)
		stats.droppedCount = stats.droppedCount + 1
	end
	write_table("pending", pending)
	stats.inboundCount = stats.inboundCount + 1
	stats.queuedCount = #pending
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, queued = true, pending = #pending }
end

local function handle_card_action(ev: any)
	local event_id = tostring(ev.event_id or "")
	if event_id ~= "" then
		local seen = tern.kv.get("cardSeen")
		if type(seen) ~= "table" then
			seen = {}
		end
		for _, id in ipairs(seen) do
			if tostring(id) == event_id then
				return
			end
		end
		table.insert(seen, event_id)
		while #seen > 50 do
			table.remove(seen, 1)
		end
		write_table("cardSeen", seen)
	end
	local message_id = tostring(ev.message_id or "")
	local value = card_input_value(ev)
	local action_tag = tostring(ev.action_tag or "")
	local reply_text = value ~= "" and ("收到：" .. clip(value, 500))
		or ("已收到卡片交互（" .. (action_tag ~= "" and action_tag or "未读取到输入值") .. "）")
	touch_card_status({
		lastEventAt = now_ms(),
		lastEventId = event_id,
		lastActionTag = tostring(ev.action_tag or ""),
		lastValue = clip(value, 200),
		lastMessageId = message_id,
		lastReplyOk = "__nil__",
		lastReplyError = "__nil__",
	})
	local card_text = value ~= "" and value or action_tag
	if card_text ~= "" then
		local enq = enqueue_card_action(ev, "[卡片交互] " .. card_text)
		local state = "ignored"
		if type(enq) == "table" then
			if enq.queued then
				state = "queued"
			elseif enq.reason ~= nil then
				state = tostring(enq.reason)
			end
		end
		touch_card_status({ lastEnqueue = state })
	end
	if message_id == "" then
		touch_card_status({ lastReplyOk = false, lastReplyError = "卡片回调缺少 message_id" })
		return
	end
	local content = clip(reply_text, 2000)
	local argv = {
		lark_bin(),
		"im",
		"+messages-reply",
		"--message-id",
		message_id,
		"--markdown",
		"-",
		"--as",
		"bot",
	}
	local finished = false
	local function finish(result: any, spawn_err: any)
		if finished then
			return
		end
		finished = true
		local ok = false
		local err = ""
		if spawn_err ~= nil then
			err = tostring(spawn_err)
		elseif type(result) == "table" then
			if tonumber(result.status) == 0 then
				ok = true
				local parsed = parse_json_line(result.stdout or "")
				if type(parsed) == "table" and parsed.ok == false then
					ok = false
					err = envelope_error(parsed)
				end
			else
				local parsed = parse_json_line(result.stderr or "")
				if parsed == nil then
					parsed = parse_json_line(result.stdout or "")
				end
				err = envelope_error(parsed)
				if err == "" then
					err = trim(result.stderr or "")
				end
				if err == "" then
					err = "lark-cli 回复失败（" .. tostring(result.status) .. "）"
				end
			end
		else
			err = "lark-cli 回复没有返回结果"
		end
		if not ok and err == "" then
			err = "lark-cli 回复失败"
		end
		if ok then
			touch_card_status({
				lastReplyOk = true,
				lastReplyAt = now_ms(),
				lastReplyText = clip(content, 200),
				lastReplyError = "__nil__",
			})
		else
			touch_card_status({
				lastReplyOk = false,
				lastReplyAt = now_ms(),
				lastReplyError = clip(err, 300),
			})
		end
		pcall(function()
			tern.chrome.refresh()
		end)
	end
	local ok, result = pcall(tern.process.run, argv, { stdin = content, timeout_ms = REPLY_TIMEOUT_MS }, function(r)
		finish(r, nil)
	end)
	if not ok then
		finish(nil, result)
	end
end

local start_card_consumer: any

local function card_schedule_restart(delay: number)
	if stopping then
		return
	end
	if card_restart_timer ~= nil then
		return
	end
	card_restart_timer = tern.timer(delay, function()
		card_restart_timer = nil
		if not stopping then
			start_card_consumer()
		end
	end)
end

local function card_handle_exit(result: any)
	local pid = tonumber(result.pid)
	if card_consumer ~= nil and card_consumer_pid ~= nil and pid == card_consumer_pid then
		card_consumer = nil
		card_consumer_pid = nil
	end
	if card_restarting_pid ~= nil and pid == card_restarting_pid then
		card_restarting_pid = nil
		return
	end
	if stopping then
		return
	end
	local status_code = tonumber(result.status) or -1
	local err = card_last_stderr
	if err == nil or err == "" then
		err = "lark-cli 卡片回调监听已退出（" .. tostring(status_code) .. "）"
	end
	touch_card_status({
		running = false,
		ready = false,
		starting = false,
		pid = "__nil__",
		lastError = clip(err, 300),
	})
	pcall(function()
		tern.chrome.refresh()
	end)
	local delay = 10000
	if status_code == 3 then
		delay = 30000
	end
	card_schedule_restart(delay)
end

start_card_consumer = function()
	if stopping or card_consumer ~= nil then
		return
	end
	touch_card_status({
		running = false,
		ready = false,
		starting = true,
		pid = "__nil__",
		startedAt = now_ms(),
		lastError = "__nil__",
	})
	card_last_stderr = ""
	local argv = {
		lark_bin(),
		"event",
		"consume",
		CARD_EVENTS,
		"--as",
		"bot",
	}
	local ok, child_or_err = pcall(tern.process.spawn, argv, {
		split = "lines",
		stdout = function(line)
			local okLine, err = pcall(function()
				local parsed = parse_json_line(line)
				if type(parsed) == "table" then
					handle_card_action(parsed)
				end
			end)
			if not okLine then
				tern.log.warn("lark-bridge card stdout handler: " .. tostring(err))
			end
		end,
		stderr = function(line)
			local okLine, err = pcall(function()
				local text = trim(line)
				if text == "" then
					return
				end
				if string.find(text, "ready event_key=", 1, true) ~= nil then
					touch_card_status({
						running = true,
						ready = true,
						starting = false,
						pid = card_consumer_pid,
						lastReadyAt = now_ms(),
						lastError = "__nil__",
					})
					pcall(function()
						tern.chrome.refresh()
					end)
					return
				end
				card_last_stderr = clip(text, 300)
			end)
			if not okLine then
				tern.log.warn("lark-bridge card stderr handler: " .. tostring(err))
			end
		end,
		exit = function(result)
			local okExit, err = pcall(card_handle_exit, result)
			if not okExit then
				tern.log.warn("lark-bridge card exit handler: " .. tostring(err))
			end
		end,
	})
	if not ok then
		touch_card_status({
			starting = false,
			running = false,
			ready = false,
			lastError = clip("无法启动卡片回调监听：" .. tostring(child_or_err), 300),
		})
		card_schedule_restart(15000)
		return
	end
	card_consumer = child_or_err
	card_consumer_pid = tonumber(card_consumer.pid)
	touch_card_status({
		running = true,
		starting = false,
		pid = card_consumer_pid,
		startedAt = now_ms(),
	})
	tern.log.info("lark-bridge: started lark-cli card consumer pid=" .. tostring(card_consumer_pid))
end

restart_card_consumer = function(delay: number)
	if stopping then
		return
	end
	if card_consumer ~= nil then
		card_restarting_pid = card_consumer_pid
		pcall(function()
			card_consumer:close_stdin()
		end)
		card_consumer = nil
		card_consumer_pid = nil
	end
	touch_card_status({
		running = false,
		ready = false,
		starting = true,
		pid = "__nil__",
	})
	card_last_stderr = ""
	if card_restart_timer ~= nil then
		pcall(function()
			card_restart_timer:cancel()
		end)
		card_restart_timer = nil
	end
	card_schedule_restart(delay)
end

-- Sync ops ------------------------------------------------------------------

local function handle_claim(data: any): any
	local worker = tostring(data.worker or "")
	local pending = tern.kv.get("pending")
	if type(pending) ~= "table" then
		pending = {}
	end
	local inflight = tern.kv.get("inflight")
	if type(inflight) ~= "table" then
		inflight = {}
	end
	local now = now_ms()
	local inflight_at = tonumber(inflight.at) or 0
	if inflight.messageId ~= nil and now - inflight_at > INFLIGHT_TTL_MS then
		remove_processing_reaction(tostring(inflight.messageId or ""))
		inflight = {}
		write_table("inflight", inflight)
	end
	if #pending == 0 then
		if inflight.messageId ~= nil then
			return { ok = true, wait = true }
		end
		return { ok = true }
	end
	local item = pending[1]
	if type(item) ~= "table" then
		table.remove(pending, 1)
		write_table("pending", pending)
		return { ok = true }
	end
	if inflight.messageId ~= nil then
		local same = tostring(inflight.messageId) == tostring(item.messageId)
		if same then
			-- Same message still queued: the previous worker may have died with a
			-- window/plugin reload. Always hand it to the current worker so a
			-- reloaded window resumes waiting instead of idling until the TTL.
			inflight.worker = worker
			inflight.at = now
			write_table("inflight", inflight)
			return { ok = true, item = item }
		end
		return { ok = true, wait = true }
	end
	inflight = {
		messageId = item.messageId,
		worker = worker,
		at = now,
	}
	write_table("inflight", inflight)
	add_processing_reaction(tostring(item.messageId or ""))
	return { ok = true, item = item }
end

local function handle_ack(data: any): any
	local messageId = tostring(data.messageId or "")
	local pending = tern.kv.get("pending")
	if type(pending) ~= "table" then
		pending = {}
	end
	local out: { any } = {}
	local removed = false
	for _, item in ipairs(pending) do
		if type(item) == "table" and tostring(item.messageId or "") == messageId then
			removed = true
		else
			table.insert(out, item)
		end
	end
	if removed then
		write_table("pending", out)
	end
	local inflight = tern.kv.get("inflight")
	if type(inflight) == "table" and tostring(inflight.messageId or "") == messageId then
		write_table("inflight", {})
	end
	remove_processing_reaction(messageId)
	local stats = get_stats()
	stats.queuedCount = #out
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, removed = removed, pending = #out }
end

local function handle_release(data: any): any
	local worker = tostring(data.worker or "")
	local inflight = tern.kv.get("inflight")
	if type(inflight) ~= "table" then
		return { ok = true }
	end
	if worker ~= "" and tostring(inflight.worker or "") ~= worker then
		return { ok = true }
	end
	write_table("inflight", {})
	remove_processing_reaction(tostring(inflight.messageId or ""))
	return { ok = true }
end

local function handle_bind_session(data: any): any
	local pane = tonumber(data.pane)
	if pane == nil then
		return { ok = false, error = "缺少目标会话 pane" }
	end
	local bind = {
		enabled = data.enabled ~= false,
		targetPane = pane,
		label = tostring(data.label or ("pane " .. tostring(pane))),
		cwd = tostring(data.cwd or ""),
		ompSessionFile = tostring(data.ompSessionFile or ""),
		boundAt = now_ms(),
	}
	write_table("bind", bind)
	write_table("pending", {})
	write_table("inflight", {})
	local stats = get_stats()
	stats.queuedCount = 0
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true }
end

local function handle_unbind_session(): any
	local had = tern.kv.get("bind") ~= nil
	write_table("bind", nil)
	write_table("pending", {})
	write_table("inflight", {})
	local stats = get_stats()
	stats.queuedCount = 0
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, had = had }
end

local function handle_toggle_session(): any
	if get_mode() == "auto" then
		local paused = not is_paused()
		write_table("paused", paused)
		pcall(function()
			tern.chrome.refresh()
		end)
		return { ok = true, enabled = not paused, paused = paused, mode = "auto" }
	end
	local bind = tern.kv.get("bind")
	if type(bind) ~= "table" then
		return { ok = false, error = "没有可切换的飞书绑定" }
	end
	local enable = bind.enabled ~= true
	bind.enabled = enable
	if enable then
		bind.missing = nil
	end
	write_table("bind", bind)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, enabled = enable, label = tostring(bind.label or "") }
end

local function handle_set_mode(data: any): any
	local mode = tostring(data.mode or "")
	if mode ~= "auto" and mode ~= "bound" then
		return { ok = false, error = "无效模式" }
	end
	write_table("mode", mode)
	write_table("pending", {})
	write_table("inflight", {})
	local stats = get_stats()
	stats.queuedCount = 0
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, mode = mode }
end

local function handle_set_paused(data: any): any
	local paused = data.paused == true
	write_table("paused", paused)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, paused = paused }
end

local function handle_set_cwd(data: any): any
	local cwd = trim(tostring(data.cwd or ""))
	write_table("defaultCwd", cwd)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, cwd = cwd }
end

local function handle_map_session(data: any): any
	local chatId = tostring(data.chatId or "")
	if chatId == "" then
		return { ok = false, error = "缺少聊天 ID" }
	end
	local sessions = get_sessions()
	local prev = sessions[chatId]
	if type(prev) ~= "table" then
		prev = {}
	end
	local now = now_ms()
	local online = prev.online == true
	if data.online ~= nil then
		online = data.online == true
	end
	local state = tostring(data.state or prev.state or "")
	local rec = {
		chatId = chatId,
		chatType = tostring(data.chatType or prev.chatType or ""),
		pane = tonumber(data.pane) or tonumber(prev.pane),
		ompSessionFile = tostring(data.ompSessionFile or prev.ompSessionFile or ""),
		cwd = tostring(data.cwd or prev.cwd or ""),
		label = tostring(data.label or prev.label or ""),
		online = online,
		state = state,
		createdAt = tonumber(prev.createdAt) or now,
		lastUsedAt = now,
	}
	sessions[chatId] = rec
	write_table("sessions", sessions)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, session = rec }
end

local function handle_unmap_session(data: any): any
	local chatId = tostring(data.chatId or "")
	local sessions = get_sessions()
	local had = sessions[chatId] ~= nil
	if chatId ~= "" then
		sessions[chatId] = nil
		write_table("sessions", sessions)
	end
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, had = had }
end

local function handle_clear_sessions(): any
	local sessions = get_sessions()
	local count = 0
	for _ in pairs(sessions) do
		count = count + 1
	end
	write_table("sessions", nil)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, cleared = count }
end

local function handle_bind_chat(data: any): any
	local chatId = tostring(data.chatId or "")
	if chatId == "" then
		return { ok = false, error = "缺少飞书聊天 ID" }
	end
	local chatType = tostring(data.chatType or "")
	if chatType == "" then
		local last = tern.kv.get("lastChat")
		if type(last) == "table" and tostring(last.chatId or "") == chatId then
			chatType = tostring(last.chatType or "")
		end
	end
	write_table("chat", {
		chatId = chatId,
		chatType = chatType,
		boundAt = now_ms(),
	})
	write_table("pending", {})
	write_table("inflight", {})
	local stats = get_stats()
	stats.queuedCount = 0
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, chatId = chatId }
end

local function handle_unbind_chat(): any
	local had = tern.kv.get("chat") ~= nil
	write_table("chat", nil)
	write_table("pending", {})
	write_table("inflight", {})
	local stats = get_stats()
	stats.queuedCount = 0
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, had = had }
end

local function handle_mark_missing(data: any): any
	local bind = tern.kv.get("bind")
	if type(bind) ~= "table" then
		return { ok = true }
	end
	local pane = tonumber(data.pane)
	local file = tostring(data.ompSessionFile or "")
	local matches = false
	if pane ~= nil and tonumber(bind.targetPane) == pane then
		matches = true
	end
	if file ~= "" and tostring(bind.ompSessionFile or "") == file then
		matches = true
	end
	if not matches then
		return { ok = true }
	end
	bind.missing = true
	bind.enabled = false
	write_table("bind", bind)
	write_table("pending", {})
	write_table("inflight", {})
	local stats = get_stats()
	stats.queuedCount = 0
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true }
end

local function handle_clear_error(): any
	touch_status({ lastError = "__nil__" })
	local stats = get_stats()
	stats.lastError = nil
	stats.lastErrorAt = nil
	if type(stats.lastReply) == "table" and stats.lastReply.ok == false then
		stats.lastReply = nil
	end
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true }
end

local function handle_clear_queue(): any
	local pending = tern.kv.get("pending")
	local count = 0
	if type(pending) == "table" then
		count = #pending
	end
	write_table("pending", {})
	write_table("inflight", {})
	local stats = get_stats()
	stats.queuedCount = 0
	write_table("stats", stats)
	pcall(function()
		tern.chrome.refresh()
	end)
	return { ok = true, cleared = count }
end

tern.on("message", function(ev, _cx)
	local data = ev.data
	if type(data) ~= "table" then
		return { ok = false, error = "bad request" }
	end
	local op = tostring(data.op or "")
	if op == "claim" then
		return handle_claim(data)
	end
	if op == "ack" then
		return handle_ack(data)
	end
	if op == "release" then
		return handle_release(data)
	end
	if op == "enqueue" then
		return enqueue_event(data.event)
	end
	if op == "bind_session" then
		return handle_bind_session(data)
	end
	if op == "unbind_session" then
		return handle_unbind_session()
	end
	if op == "toggle_session" then
		return handle_toggle_session()
	end
	if op == "set_mode" then
		return handle_set_mode(data)
	end
	if op == "set_paused" then
		return handle_set_paused(data)
	end
	if op == "set_cwd" then
		return handle_set_cwd(data)
	end
	if op == "map_session" then
		return handle_map_session(data)
	end
	if op == "unmap_session" then
		return handle_unmap_session(data)
	end
	if op == "clear_sessions" then
		return handle_clear_sessions()
	end
	if op == "bind_chat" then
		return handle_bind_chat(data)
	end
	if op == "unbind_chat" then
		return handle_unbind_chat()
	end
	if op == "mark_missing" then
		return handle_mark_missing(data)
	end
	if op == "clear_error" then
		return handle_clear_error()
	end
	if op == "clear_queue" then
		return handle_clear_queue()
	end
	if op == "restart" then
		restart_consumer(800)
		return { ok = true }
	end
	if op == "refresh_bot" then
		handle_refresh_bot(ev)
		return nil
	end
	if op == "configure_bot" then
		handle_configure_bot(ev, data)
		return nil
	end
	if op == "remove_bot" then
		handle_remove_bot(ev)
		return nil
	end
	if op == "reply_text" then
		handle_reply_text(ev, data)
		return nil
	end
	if op == "reply" then
		run_reply(ev, data)
		return nil
	end
	if op == "notice" then
		run_reply(ev, {
			messageId = tostring(data.messageId or ""),
			chatId = tostring(data.chatId or ""),
			text = tostring(data.text or ""),
			interim = true,
		})
		return nil
	end
	return { ok = false, error = "unknown op: " .. op }
end)

tern.on("unload", function(_ev, _cx)
	stopping = true
	if restart_timer ~= nil then
		pcall(function()
			restart_timer:cancel()
		end)
		restart_timer = nil
	end
	if card_restart_timer ~= nil then
		pcall(function()
			card_restart_timer:cancel()
		end)
		card_restart_timer = nil
	end
	if consumer ~= nil then
		local pid = consumer_pid
		restarting_pid = pid
		pcall(function()
			consumer:close_stdin()
		end)
		consumer = nil
		consumer_pid = nil
	end
	if card_consumer ~= nil then
		card_restarting_pid = card_consumer_pid
		pcall(function()
			card_consumer:close_stdin()
		end)
		card_consumer = nil
		card_consumer_pid = nil
	end
	-- 重载后旧的 create 回调不会再执行：清掉占位，带 id 的顺手尝试删除
	local reactions = get_reactions()
	for messageId, rec in pairs(reactions) do
		if type(rec) == "table" and tostring(rec.id or "") ~= "" then
			delete_reaction(tostring(messageId), tostring(rec.id))
		end
	end
	write_table("reactions", {})
	touch_status({
		running = false,
		ready = false,
		starting = false,
		pid = "__nil__",
	})
	touch_card_status({
		running = false,
		ready = false,
		starting = false,
		pid = "__nil__",
	})
end)

touch_status({
	running = false,
	ready = false,
	starting = true,
	pid = "__nil__",
	lastError = "__nil__",
	lastReadyAt = "__nil__",
	startedAt = now_ms(),
})
local function bot_tick()
	if stopping then
		return
	end
	refresh_bot(false)
	tern.timer(BOT_REFRESH_MS, bot_tick)
end

start_consumer()
start_card_consumer()
tern.timer(HEARTBEAT_MS, heartbeat)
tern.timer(INBOX_POLL_MS, inbox_tick)
refresh_bot(false)
tern.timer(BOT_REFRESH_MS, bot_tick)
