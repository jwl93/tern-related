--!nonstrict
-- Default file opens open in a new tab so they never replace the tab you are
-- looking at. Explicit placements (--tab, --split, --below, --preview,
-- in-place replaces and explicit "over" opens) keep their meaning.

tern.route.open(function(req, _cx)
	local how = req.how
	if how == "tab" or how == "below" or how == "split" or how == "replace" or how == "over" or how == "preview" then
		return nil
	end
	-- default, beside, glimpse: open the real file block in a new tab
	return { path = req.path, how = "tab" }
end)
