-- Ratings in Looking for Group: a mark on every listing in the browse list whose leader or
-- members have notes, and the notes themselves beside the listing's tooltip on hover.
-- Blizzard's group finder can differ between clients, so everything here checks first and
-- quietly does nothing when a piece it looks for is not there.

local _, ns = ...
local NotSecret = ns.NotSecret

local ROLES = { TANK = true, HEALER = true, DAMAGER = true, NONE = true }

-- A member's name from the search result, whichever shape this client's API has.
local function MemberName(resultID, i)
	if C_LFGList.GetSearchResultPlayerInfo then
		local ok, info = pcall(C_LFGList.GetSearchResultPlayerInfo, resultID, i)
		info = ok and NotSecret(info)
		if type(info) == "table" and type(NotSecret(info.name)) == "string" then return info.name end
	end
	if C_LFGList.GetSearchResultMemberInfo then
		local values = { pcall(C_LFGList.GetSearchResultMemberInfo, resultID, i) }
		if values[1] then
			for k = 2, #values do
				local v = NotSecret(values[k])
				-- a name has lower-case letters; roles and class tokens do not
				if type(v) == "string" and not ROLES[v] and v:find("%l") then return v end
			end
		end
	end
end

-- Everyone in a listing that has notes: { { name = full, notes = {...} }, ... }, leader first.
local function RatedPeople(resultID)
	if type(resultID) ~= "number" or not C_LFGList or not C_LFGList.GetSearchResultInfo then return {} end
	local ok, info = pcall(C_LFGList.GetSearchResultInfo, resultID)
	info = ok and NotSecret(info)
	if type(info) ~= "table" then return {} end
	local names = { info.leaderName }
	for i = 1, tonumber(NotSecret(info.numMembers)) or 0 do
		table.insert(names, MemberName(resultID, i) or false)
	end
	local people, seen = {}, {}
	for _, name in ipairs(names) do
		local full, notes = ns.NotesFor(name)
		if full and not seen[full:lower()] then
			seen[full:lower()] = true
			if #notes > 0 then table.insert(people, { name = full, notes = notes }) end
		end
	end
	return people
end

local function ResultIDOf(frame, elementData)
	local id = frame and frame.resultID
	if type(id) ~= "number" then
		id = type(elementData) == "number" and elementData or (type(elementData) == "table" and elementData.resultID)
	end
	return type(id) == "number" and id or nil
end

-- ** The notes beside the hovered listing **

local tip = CreateFrame("GameTooltip", "RatCatcherNotesLFGTooltip", UIParent, "GameTooltipTemplate")

local function ShowNotes(entry)
	local people = RatedPeople(ResultIDOf(entry))
	if #people == 0 or not entry:IsMouseOver() then return end
	local owner = entry
	for _, other in ipairs({ _G.LFGBrowseSearchEntryTooltip, GameTooltip }) do
		if other and other:IsShown() and not other:IsForbidden() then owner = other break end
	end
	tip:SetOwner(owner, "ANCHOR_NONE")
	tip:ClearAllPoints()
	tip:SetPoint("TOPLEFT", owner, "TOPRIGHT", 4, 0)
	tip:AddLine("|TInterface\\AddOns\\RatCatcherNotes\\Icon.png:0|t RatCatcher Notes", 1, 0.5, 0)
	for _, person in ipairs(people) do
		local summary = ns.RatingSummary(person.notes)
		tip:AddLine(" ")
		tip:AddLine(ns.Short(person.name) .. (summary ~= "" and "   " .. summary or ""), 1, 1, 1)
		for i = 1, math.min(#person.notes, 3) do
			local n = person.notes[i]
			local icon = ns.RATING_ICON[n.rating]
			tip:AddLine(string.format("%s|cffffd100%s:|r %s", icon and icon .. " " or "", ns.Short(n.author),
				ns.FirstLine(n.text, 70)), 0.9, 0.9, 0.9, true)
		end
	end
	tip:Show()
end

-- ** The mark on each listing **

local function Mark(entry, elementData)
	if not entry.rcnMark then
		entry.rcnMark = entry:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		entry:HookScript("OnEnter", function(self) C_Timer.After(0, function() ShowNotes(self) end) end)
		entry:HookScript("OnLeave", function() tip:Hide() end)
	end
	if elementData ~= nil then entry.rcnElement = elementData end
	local mark = entry.rcnMark
	local people = RatedPeople(ResultIDOf(entry, entry.rcnElement))
	local all = {}
	for _, person in ipairs(people) do
		for _, n in ipairs(person.notes) do table.insert(all, n) end
	end
	local summary = ns.RatingSummary(all)
	if #people > 0 and summary == "" then summary = "|TInterface\\AddOns\\RatCatcherNotes\\Icon.png:0|t" end
	mark:SetText(summary)
	mark:ClearAllPoints()
	-- right after the listing's name when it has one, else in the top right corner
	local name = entry.Name
	if name and name.GetStringWidth and name:IsShown() and name:GetText() then
		local width, max = name:GetStringWidth(), name:GetWidth()
		if max and max > 0 then width = math.min(width, max) end
		mark:SetPoint("LEFT", name, "LEFT", width + 4, 0)
	else
		mark:SetPoint("TOPRIGHT", -6, -3)
	end
	mark:SetShown(summary ~= "")
end

local scrollBox

local function MarkAll()
	if scrollBox and scrollBox.ForEachFrame then
		scrollBox:ForEachFrame(function(entry, elementData) Mark(entry, elementData) end)
	end
end

local function Hook()
	local browse = _G.LFGBrowseFrame
	if scrollBox or not browse then return end
	scrollBox = browse.ScrollBox or (browse.SearchResults and browse.SearchResults.ScrollBox)
	if not scrollBox then return end
	if ScrollUtil and ScrollUtil.AddAcquiredFrameCallback then
		ScrollUtil.AddAcquiredFrameCallback(scrollBox, function(_, entry, elementData)
			-- after Blizzard has filled in the row
			C_Timer.After(0, function() Mark(entry, elementData) end)
		end, tip, true)
	end
	browse:HookScript("OnShow", function() C_Timer.After(0, MarkAll) end)
	if scrollBox.RegisterCallback and ScrollBoxListMixin and ScrollBoxListMixin.Event then
		scrollBox:RegisterCallback(ScrollBoxListMixin.Event.OnDataRangeChanged, function()
			C_Timer.After(0, MarkAll)
		end, tip)
	end
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("ADDON_LOADED")	-- the group finder may load on demand
events:RegisterEvent("LFG_LIST_SEARCH_RESULTS_RECEIVED")
events:RegisterEvent("LFG_LIST_SEARCH_RESULT_UPDATED")
events:SetScript("OnEvent", function(_, event)
	Hook()
	if event:find("^LFG_LIST") then C_Timer.After(0.1, MarkAll) end
end)

-- /rcn lfg: what this client's group finder looks like, for when the marks do not show up
function ns.DebugLFG()
	local browse = _G.LFGBrowseFrame
	print("|cffff8000RatCatcher Notes LFG:|r", "LFGBrowseFrame:", browse and "yes" or "no",
		"ScrollBox:", scrollBox and "yes" or "no",
		"AcquiredFrameCallback:", (ScrollUtil and ScrollUtil.AddAcquiredFrameCallback) and "yes" or "no",
		"MemberInfo:", (C_LFGList and C_LFGList.GetSearchResultMemberInfo) and "yes" or "no")
	local shown = 0
	MarkAll()
	if scrollBox and scrollBox.ForEachFrame then
		scrollBox:ForEachFrame(function(entry, elementData)
			shown = shown + 1
			if shown <= 3 then
				local id = ResultIDOf(entry, elementData)
				local ok, info = pcall(C_LFGList.GetSearchResultInfo, id or 0)
				print(string.format("  row %d: resultID %s, leader %s, members %s, rated %d", shown, tostring(id),
					tostring(ok and type(info) == "table" and info.leaderName),
					tostring(ok and type(info) == "table" and info.numMembers), #RatedPeople(id)))
			end
		end)
	end
	print("  rows:", shown)
end
