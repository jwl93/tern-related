--!nonstrict
-- Window half: keep a browser preview docked on the right of the pane it
-- previews, at about 40% of the split (the chat keeps 60%). Tern opens a
-- `how = "beside"` browser at an even split; adjusting it here leaves a wide
-- enough right column for pages while the left-aligned chat still fits.

local CHAT_SHARE = 0.60
local RETRY_MS = 40

local function contains(node: any, target: number): boolean
	if type(node) ~= "table" then
		return false
	end
	if node.pane == target then
		return true
	end
	return contains(node[1], target) or contains(node[2], target)
end

-- The nearest right split whose right side holds the browser and whose left
-- side does not (so two browsers side by side are left alone).
local function find_right_split(node: any, target: number): any
	if type(node) ~= "table" or node.pane ~= nil then
		return nil
	end
	if node.split == "right" and contains(node[2], target) and not contains(node[1], target) then
		return node
	end
	local left = find_right_split(node[1], target)
	if left ~= nil then
		return left
	end
	return find_right_split(node[2], target)
end

local function adjust(cx, pane: number): boolean
	local info = cx.session:pane(pane)
	if type(info) ~= "table" or info.kind ~= "browser" then
		return false
	end
	local tab = cx.session:tab_of(pane)
	if tab == nil then
		return false
	end
	local layout = cx.session:layout(tab)
	if type(layout) ~= "table" or type(layout.root) ~= "table" then
		return false
	end
	local split = find_right_split(layout.root, pane)
	if split == nil then
		return false
	end
	local ratio = tonumber(split.ratio)
	if ratio == nil or math.abs(ratio - CHAT_SHARE) > 0.01 then
		cx.layout:set_ratio(tab, split.id, CHAT_SHARE)
	end
	return true
end

tern.on("pane_created", function(ev, cx)
	local pane = tonumber(ev.pane)
	if pane == nil then
		return
	end
	local info = cx.session:pane(pane)
	if type(info) ~= "table" or info.kind ~= "browser" then
		return
	end
	if adjust(cx, pane) then
		return
	end
	-- The split tree can arrive a frame after the pane event.
	tern.timer(RETRY_MS, function(tcx)
		adjust(tcx, pane)
	end)
end)
