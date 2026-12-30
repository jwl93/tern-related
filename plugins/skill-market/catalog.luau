--!nonstrict
-- Small text helpers for the skill library UI.

local M = {}

local function trim(s: string): string
	return (string.gsub(string.gsub(s or "", "^%s+", ""), "%s+$", ""))
end
M.trim = trim

function M.tokens(query: string): { string }
	local out: { string } = {}
	for tok in string.gmatch(string.lower(query or ""), "%S+") do
		table.insert(out, tok)
	end
	return out
end

function M.matches(entry: any, tokens: { string }, installed: any): boolean
	if #tokens == 0 then
		return true
	end
	local parts = {
		entry.name or "",
		entry.summary or "",
		entry.description or "",
		entry.categoryName or "",
		entry.source or "",
		entry.author or "",
		entry.slug or "",
		entry.tagsText or "",
		entry.searchText or "",
		if installed then (installed.name or "") .. " " .. (installed.id or "") else "",
	}
	local hay = string.lower(table.concat(parts, " "))
	for _, tok in ipairs(tokens) do
		if string.find(hay, tok, 1, true) == nil then
			return false
		end
	end
	return true
end

function M.pretty_url(url: string): string
	local u = string.gsub(url or "", "^https?://", "")
	u = string.gsub(u, "^www%.", "")
	if #u > 72 then
		u = string.sub(u, 1, 71) .. "…"
	end
	return u
end

-- Collapse whitespace and cut to roughly `max` UTF-8 characters, adding an ellipsis.
function M.excerpt(s: string, max: number): string
	local text = string.gsub(s or "", "%s+", " ")
	text = string.gsub(text, "^%s+", "")
	text = string.gsub(text, "%s+$", "")
	if max <= 1 or #text <= max then
		return text
	end
	local count, i, len = 0, 1, #text
	while i <= len do
		if count >= max - 1 then
			break
		end
		local b = string.byte(text, i) or 0
		local step = 1
		if b >= 0xF0 then
			step = 4
		elseif b >= 0xE0 then
			step = 3
		elseif b >= 0x80 then
			step = 2
		end
		count += 1
		i += step
	end
	return string.sub(text, 1, i - 1) .. "…"
end

-- UTF-8-aware last-character removal for the search field.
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

-- UTF-16 code units, what input cursors count.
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

return M
