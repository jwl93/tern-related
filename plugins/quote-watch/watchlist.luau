--!nonstrict
-- Shared watchlist storage and symbol search, used by both plugin halves.

local M = {}

M.MAX = 24
M.DEFAULT_JSON = '["hk00700"]\n'

local function trim(s: string): string
	return (string.gsub(s, "^%s+", ""):gsub("%s+$", ""))
end

function M.path(): string
	local data = if tern.plugin and tern.plugin.data then tern.plugin.data else "."
	return data .. "/watchlist.json"
end

function M.market(id: string): string
	local lower = string.lower(id)
	for _, prefix in ipairs({ "hk", "sh", "sz", "us" }) do
		if string.sub(lower, 1, #prefix) == prefix then
			return prefix
		end
	end
	return ""
end

function M.market_tag(id: string): string
	local m = M.market(id)
	if m == "hk" then
		return "港股"
	end
	if m == "sh" or m == "sz" then
		return "A股"
	end
	if m == "us" then
		return "美股"
	end
	return ""
end

-- Accepts "sh600519", "sz000001", "hk00700", "usNVDA", bare codes
-- ("600519", "000001", "00700") and bare US tickers ("NVDA").
function M.normalize_symbol(raw: any): string?
	local s = trim(tostring(raw or ""))
	if s == "" then
		return nil
	end
	local lower = string.lower(s)
	if string.match(lower, "^hk%d+$") or string.match(lower, "^sh%d+$") or string.match(lower, "^sz%d+$") then
		return lower
	end
	if string.match(lower, "^us[%w%.]+$") then
		return "us" .. string.upper(string.sub(s, 3))
	end
	if string.match(s, "^%d+$") then
		if #s == 5 then
			return "hk" .. s
		end
		if #s == 6 then
			local head = string.sub(s, 1, 1)
			if head == "6" or head == "9" then
				return "sh" .. s
			end
			return "sz" .. s
		end
		return nil
	end
	if string.match(lower, "^[a-z][%w%.]*$") then
		return "us" .. string.upper(s)
	end
	return nil
end

local function is_array(t: any): boolean
	for k in pairs(t) do
		if type(k) ~= "number" then
			return false
		end
	end
	return true
end

-- Tern 1.0.8+：tern.fs.write 返回 awaitable 并在后台写入，错误经 :next 回调；1.0.7 及以前同步写入。两种版本都兼容。
local function write_file(path: string, text: string): (boolean, string?)
	local ok, res = pcall(tern.fs.write, path, text)
	if not ok then
		return false, tostring(res)
	end
	if type(res) == "userdata" and type(res.next) == "function" then
		res:next(function(_, err)
			if err ~= nil then
				pcall(tern.log.warn, "quote-watch: 写入 " .. tostring(path) .. " 失败: " .. tostring(err))
			end
		end)
	end
	return true, nil
end

-- Returns nil when the file exists but can't be parsed (callers keep the last good list).
function M.read(): { string }?
	local path = M.path()
	if not tern.fs.exists(path) then
		write_file(path, M.DEFAULT_JSON)
		return { "hk00700" }
	end
	local ok, text = pcall(tern.fs.read, path, 256 * 1024)
	if not ok or type(text) ~= "string" then
		return nil
	end
	local okd, data = pcall(tern.json.decode, text)
	if not okd or type(data) ~= "table" then
		return nil
	end
	local list = nil
	if type(data.symbols) == "table" then
		list = data.symbols
	elseif is_array(data) then
		list = data
	end
	if list == nil then
		return nil
	end

	local out = {}
	local seen = {}
	for _, raw in ipairs(list) do
		local id = M.normalize_symbol(raw)
		if id and not seen[id] then
			seen[id] = true
			out[#out + 1] = id
			if #out >= M.MAX then
				break
			end
		end
	end
	return out
end

function M.write(list: { string })
	local parts = {}
	for i, id in ipairs(list) do
		parts[i] = '"' .. tostring(id) .. '"'
	end
	write_file(M.path(), "[" .. table.concat(parts, ", ") .. "]\n")
end

-- Appends raw to watchlist.json. Returns (quoteID, added, error?).
function M.add(raw: any): (string?, boolean?, string?)
	local id = M.normalize_symbol(raw)
	if id == nil then
		return nil, false, "无法识别的股票名称或代码"
	end
	local list = M.read()
	if list == nil then
		return nil, false, "自选文件解析失败，请检查 watchlist.json"
	end
	for _, existing in ipairs(list) do
		if existing == id then
			return id, false, nil
		end
	end
	if #list >= M.MAX then
		return nil, false, "自选最多 " .. tostring(M.MAX) .. " 个"
	end
	list[#list + 1] = id
	M.write(list)
	return id, true, nil
end

-- Removes quoteID from watchlist.json. Returns (removed, error?).
function M.remove(id: string): (boolean?, string?)
	local list = M.read()
	if list == nil then
		return false, "自选文件解析失败，请检查 watchlist.json"
	end
	local out = {}
	local removed = false
	for _, existing in ipairs(list) do
		if existing == id then
			removed = true
		else
			out[#out + 1] = existing
		end
	end
	if not removed then
		return false, nil
	end
	M.write(out)
	return true, nil
end

-- MARK: - Search (Tencent smartbox)

local function url_encode(s: string): string
	local out = {}
	for i = 1, #s do
		local c = string.sub(s, i, i)
		if string.match(c, "[%w%-_%.~]") then
			out[#out + 1] = c
		else
			out[#out + 1] = string.format("%%%02X", string.byte(c))
		end
	end
	return table.concat(out)
end

local function utf8_char(cp: number): string
	if cp < 0x80 then
		return string.char(cp)
	end
	if cp < 0x800 then
		return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
	end
	if cp < 0x10000 then
		return string.char(
			0xE0 + math.floor(cp / 4096),
			0x80 + math.floor(cp / 64) % 64,
			0x80 + cp % 64
		)
	end
	return string.char(
		0xF0 + math.floor(cp / 262144),
		0x80 + math.floor(cp / 4096) % 64,
		0x80 + math.floor(cp / 64) % 64,
		0x80 + cp % 64
	)
end

local function decode_unicode(raw: string): string
	local out = {}
	local i = 1
	local n = #raw
	while i <= n do
		local c = string.sub(raw, i, i)
		if c == "\\" then
			local nxt = string.sub(raw, i + 1, i + 1)
			if nxt == "u" then
				local cp = tonumber(string.sub(raw, i + 2, i + 5), 16)
				if cp then
					if cp >= 0xD800 and cp <= 0xDBFF and string.sub(raw, i + 6, i + 7) == "\\u" then
						local low = tonumber(string.sub(raw, i + 8, i + 11), 16)
						if low and low >= 0xDC00 and low <= 0xDFFF then
							cp = 0x10000 + (cp - 0xD800) * 1024 + (low - 0xDC00)
							i = i + 6
						end
					end
					out[#out + 1] = utf8_char(cp)
					i = i + 6
				else
					out[#out + 1] = c
					i = i + 1
				end
			else
				out[#out + 1] = nxt
				i = i + 2
			end
		else
			out[#out + 1] = c
			i = i + 1
		end
	end
	return table.concat(out)
end

-- Resolves a name or code (optional hk/sh/sz/us prefix) to stock symbols via
-- smartbox.gtimg.cn. Calls callback(results, err?, cx?) with at most 8 items:
-- { quoteID, code, name, marketTag }.
function M.search(query: string, callback: (results: { any }, err: string?, cx: any) -> ())
	local q = trim(tostring(query or ""))
	local market_filter: string? = nil
	local lower = string.lower(q)
	for _, prefix in ipairs({ "hk", "sh", "sz" }) do
		if string.sub(lower, 1, 2) == prefix and #q > 2 then
			q = string.sub(q, 3)
			market_filter = prefix
			break
		end
	end
	if market_filter == nil and string.sub(lower, 1, 2) == "us" and #q > 2 then
		q = string.match(string.sub(q, 3), "^([^%.]+)") or string.sub(q, 3)
		market_filter = "us"
	end
	if q == "" then
		callback({}, nil, nil)
		return
	end

	local url = "https://smartbox.gtimg.cn/s3/?q=" .. url_encode(q) .. "&t=all"
	local ok, err = pcall(tern.fetch, url, {
		timeout_ms = 8000,
		headers = {
			["User-Agent"] = "Mozilla/5.0 (Macintosh; Intel Mac OS X) TernQuoteWatch",
		},
	}, function(res, cx)
		if res.error then
			callback({}, "搜索失败: " .. tostring(res.error), cx)
			return
		end
		if res.status ~= 200 then
			callback({}, "搜索失败: HTTP " .. tostring(res.status), cx)
			return
		end
		local text = tostring(res.body or "")
		local start = string.find(text, '"', 1, true)
		local last_quote = nil
		for i = #text, 1, -1 do
			if string.sub(text, i, i) == '"' then
				last_quote = i
				break
			end
		end
		if not start or not last_quote or last_quote <= start then
			callback({}, nil, cx)
			return
		end
		local payload = string.sub(text, start + 1, last_quote - 1)

		local results = {}
		local seen = {}
		for chunk in string.gmatch(payload, "[^%^]+") do
			local fields = {}
			for field in string.gmatch(chunk .. "~", "([^~]*)~") do
				fields[#fields + 1] = field
			end
			if #fields >= 5 then
				local market = string.lower(fields[1])
				local raw_code = fields[2]
				local sec_type = string.upper(fields[5])
				local is_stock = string.sub(sec_type, 1, 2) == "GP"
				local known = market == "hk" or market == "sh" or market == "sz" or market == "us"
				if known and is_stock then
					local code = string.upper(raw_code)
					local quote_id
					if market == "us" then
						local base = string.match(code, "^([^%.]+)") or code
						quote_id = "us" .. base
					else
						quote_id = market .. code
					end
					local matches = market_filter == nil or market == market_filter
					if matches and not seen[quote_id] then
						seen[quote_id] = true
						results[#results + 1] = {
							quoteID = quote_id,
							code = code,
							name = decode_unicode(fields[3]),
							marketTag = M.market_tag(quote_id),
						}
						if #results >= 8 then
							break
						end
					end
				end
			end
		end
		callback(results, nil, cx)
	end)
	if not ok then
		callback({}, "搜索失败: " .. tostring(err), nil)
	end
end

return M
