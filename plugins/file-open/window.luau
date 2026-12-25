--!nonstrict
-- Default file opens take the focused pane's slot ("over") so the editor fills
-- the tab area instead of splitting beside what you were looking at. The
-- previous pane is parked and comes back when the file closes.
--
-- Explicit placements keep their meaning: --tab, --split, --below and in-place
-- replaces (a link inside a file block) are left to Tern's built-in open.

tern.route.open(function(req, _cx)
	local how = req.how
	if how == "tab" or how == "below" or how == "split" or how == "replace" or how == "over" or how == "preview" then
		return nil
	end
	-- default, beside, glimpse: open the real file block full-pane
	return { path = req.path, how = "over" }
end)
