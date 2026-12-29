-- RatCatcher Notes: notes about players. Every note belongs to the character who wrote it,
-- so several people can have their own note on the same player. Notes are shared with the guild.

local _, ns = ...

local PREFIX = "RatCatchNotes"
local MAX_LEN = 1000			-- characters in one note
local CHUNK = 220				-- payload bytes per addon message (limit is 255 with the header)
local TOMBSTONE_DAYS = 90		-- how long a deleted note is remembered, so the deletion spreads
local TOOLTIP_NOTES = 3			-- notes shown in a unit tooltip

local db, me, myRealm
local Refresh					-- UI refresh, set further down

local function Now() return GetServerTime() end

-- In instances and in combat the game can hand addons secret values; looking into one raises an error.
local function NotSecret(value)
	if issecretvalue and issecretvalue(value) then return nil end
	return value
end

-- ** Names **
-- WoW Forever characters have a first name and a surname: "Alex Andersson". There UnitName gives
-- the surname as its second value (where other clients give the realm), chat and addon-message
-- senders read "Alex Andersson", and realms play no part. Elsewhere a character is "Name-Realm".

local SEP = " "
local surnames = false		-- this client uses "First Surname" names, found out at login

local function DetectSurnames()
	local c = Constants and Constants.CharacterNameSeparatorConsts
	if c and type(c.CHARACTERNAME_SURNAME_SEPARATOR) == "string" and c.CHARACTERNAME_SURNAME_SEPARATOR ~= "" then
		SEP = c.CHARACTERNAME_SURNAME_SEPARATOR
	end
	-- other clients never put a space in a name, nor give a realm for the player
	for _, fn in ipairs({ UnitNameUnmodified or false, UnitName }) do
		if fn then
			local name, second = fn("player")
			name, second = NotSecret(name), NotSecret(second)
			if type(second) == "string" and second ~= "" then return true end
			if type(name) == "string" and name:find(SEP, 1, true) then return true end
		end
	end
	return false
end

-- The name a character is stored and synced under: "Alex Andersson" on Forever, "Name-Realm"
-- elsewhere (realm without spaces or hyphens). Takes typed names, chat senders and unit names.
local function Canon(name, realm)
	if type(name) ~= "string" then return nil end
	name = strtrim(name)
	if surnames then
		name = strtrim(name:match("^([^%-]*)"))				-- a "-Realm" adds nothing here
		name = name:gsub("%s+", SEP):gsub("(%S)(%S*)", function(a, b) return a:upper() .. b end)
		return name ~= "" and name or nil
	end
	if name == "" then return nil end
	if not realm or realm == "" then
		local n, r = strsplit("-", name, 2)
		name, realm = n, r
	end
	realm = realm and realm:gsub("[%s%-]", "") or ""
	if realm == "" or realm:lower() == myRealm:lower() then realm = myRealm end
	name = name:gsub("^%l", string.upper)
	return name .. "-" .. realm
end

-- A unit's character name in Canon's form, or nil while unknown or secret.
local function UnitCharacter(unit)
	local full = GetUnitName and NotSecret(GetUnitName(unit, true))
	local name, second = UnitName(unit)
	name, second = NotSecret(name), NotSecret(second)
	if type(full) ~= "string" or full == "" then full = name end
	if type(full) ~= "string" or full == "" or full == UNKNOWNOBJECT then return nil end
	second = type(second) == "string" and second ~= "" and second or nil
	if surnames then
		if not full:find(SEP, 1, true) and second then full = full .. SEP .. second end
		return Canon(full)
	end
	return Canon(full, not full:find("-", 1, true) and second or nil)
end

local function Key(full) return full:lower() end

local function Short(full) return surnames and full or Ambiguate(full, "none") end

local function IsMe(sender)
	local name = Canon(Ambiguate(sender, "none"))
	return name ~= nil and Key(name) == Key(me)
end

-- ** Data **
-- db.players[key] = { name = Canon name, notes = { [author Canon name] = { text, rating, t, got } } }
-- rating is 1 (positive), -1 (negative) or 0/nil (neutral).
-- t is when the author wrote it (server time), got is when it reached this client.
-- A deleted note is kept with text "" and a neutral rating until it is old, so the deletion reaches everyone.

local RATING_ICON = {
	[1] = "|TInterface\\RaidFrame\\ReadyCheck-Ready:0|t",
	[-1] = "|TInterface\\RaidFrame\\ReadyCheck-NotReady:0|t",
}

local function IsLive(n) return n.text ~= "" or (n.rating or 0) ~= 0 end

-- e.g. "2 [+] 1 [-]" with icons, or "" when nobody has rated
local function RatingSummary(notes)
	local pos, neg = 0, 0
	for _, n in ipairs(notes) do
		if n.rating == 1 then pos = pos + 1 elseif n.rating == -1 then neg = neg + 1 end
	end
	local parts = {}
	if pos > 0 then table.insert(parts, "|cff20ff20" .. pos .. "|r " .. RATING_ICON[1]) end
	if neg > 0 then table.insert(parts, "|cffff2020" .. neg .. "|r " .. RATING_ICON[-1]) end
	return table.concat(parts, "  ")
end

local function GetPlayer(full, create)
	if not full then return nil end
	local p = db.players[Key(full)]
	if not p and create then
		p = { name = full, notes = {} }
		db.players[Key(full)] = p
	end
	return p
end

local function LiveNotes(p)
	local list = {}
	if p then
		for author, n in pairs(p.notes) do
			if IsLive(n) then
				table.insert(list, { author = author, text = n.text, rating = n.rating or 0, t = n.t })
			end
		end
		table.sort(list, function(a, b) return a.t > b.t end)
	end
	return list
end

local function Clean(text)
	text = (text or ""):gsub("|", ""):gsub("[%c]", function(c) return c == "\n" and c or "" end)
	text = strtrim(text)
	if #text > MAX_LEN then text = text:sub(1, MAX_LEN) end
	return text
end

-- Returns true if this changed what we know.
local function ApplyRecord(target, author, t, rating, text)
	if t > Now() + 300 then return false end
	local p = GetPlayer(target, true)
	local n = p.notes[author]
	if n and n.t >= t then return false end
	p.notes[author] = { text = text, rating = rating, t = t, got = Now() }
	return true
end

local function Prune()
	local old = Now() - TOMBSTONE_DAYS * 86400
	for key, p in pairs(db.players) do
		local any = false
		for author, n in pairs(p.notes) do
			if not IsLive(n) and (n.got or n.t) < old then
				p.notes[author] = nil
			else
				any = true
			end
		end
		if not any then db.players[key] = nil end
	end
end

-- ** Guild sync **
-- D^id^i^n^payload   part i of n of a note record (records are split to fit a message)
-- Q^since            "send me everything that reached you after since"
-- A record is target^author^t^rating^text, with ~ and newlines escaped in the text.

local queue, pumping = {}, false

local function Pump()
	local m = queue[1]
	if not m or not IsInGuild() then
		wipe(queue)
		pumping = false
		return
	end
	local result = C_ChatInfo.SendAddonMessage(PREFIX, m, "GUILD")
	local R = Enum and Enum.SendAddonMessageResult
	if R and type(result) == "number" and (result == R.AddonMessageThrottle or result == R.ChannelThrottle) then
		C_Timer.After(1, Pump)	-- try the same message again
		return
	end
	table.remove(queue, 1)
	C_Timer.After(0.3, Pump)
end

local function Send(msg)
	if not IsInGuild() then return end
	table.insert(queue, msg)
	if not pumping then
		pumping = true
		Pump()
	end
end

local function Escape(s) return (s:gsub("~", "~~"):gsub("\n", "~n")) end
local function Unescape(s) return (s:gsub("~(.)", function(c) return c == "n" and "\n" or c end)) end

local nextId = 0
local function SendRecord(target, author, n)
	local data = table.concat({ target, author, n.t, n.rating or 0, Escape(n.text) }, "^")
	nextId = nextId % 999 + 1
	local parts = math.max(1, math.ceil(#data / CHUNK))
	for i = 1, parts do
		Send(string.format("D^%d^%d^%d^%s", nextId, i, parts, data:sub((i - 1) * CHUNK + 1, i * CHUNK)))
	end
end

-- Answering a request: whoever starts first keeps going, the others wait and only
-- send what nobody else has sent meanwhile.
local pending, pendingOrder = {}, {}
local feeding, feedStarted = false, false
local lastForeignData, lastIncomingData = 0, 0

local function RecordId(target, author) return Key(target) .. "^" .. author end

local function Feed()
	if #queue > 0 or (not feedStarted and GetTime() - lastForeignData < 3) then
		C_Timer.After(1, Feed)
		return
	end
	local entry = table.remove(pendingOrder, 1)
	if not entry then
		feeding, feedStarted = false, false
		return
	end
	feedStarted = true
	local rid = RecordId(entry.p.name, entry.author)
	local n = entry.p.notes[entry.author]
	if pending[rid] and n then SendRecord(entry.p.name, entry.author, n) end
	pending[rid] = nil
	C_Timer.After(0.1, Feed)
end

-- Queue every record that reached us after since; delay = seconds before starting.
local function Offer(since, delay)
	for _, p in pairs(db.players) do
		for author, n in pairs(p.notes) do
			local rid = RecordId(p.name, author)
			if (n.got or n.t) > since and not pending[rid] then
				pending[rid] = n.t
				table.insert(pendingOrder, { p = p, author = author })
			end
		end
	end
	if not feeding and #pendingOrder > 0 then
		feeding = true
		C_Timer.After(delay, Feed)
	end
end

local function HandleRecord(data)
	local target, author, t, rating, text = data:match("^([^%^]+)%^([^%^]+)%^(%d+)%^(%-?%d)%^(.*)$")
	t, rating = tonumber(t), tonumber(rating)
	if not t or not rating then return end
	rating = math.max(-1, math.min(1, rating))
	target, author = Canon(target), Canon(author)
	if not target or not author then return end
	text = Clean(Unescape(text))
	local rid = RecordId(target, author)
	if pending[rid] and t >= pending[rid] then pending[rid] = nil end
	if ApplyRecord(target, author, t, rating, text) and Refresh then Refresh() end
end

local partial = {}
local function OnData(sender, id, i, n, payload)
	i, n = tonumber(i), tonumber(n)
	if not i or not n or n < 1 or n > 20 or i < 1 or i > n then return end
	local now = GetTime()
	for k, b in pairs(partial) do
		if now - b.at > 60 then partial[k] = nil end
	end
	local k = sender .. "#" .. id
	local b = partial[k]
	if not b or b.n ~= n then
		b = { n = n, count = 0, parts = {} }
		partial[k] = b
	end
	b.at = now
	if not b.parts[i] then
		b.parts[i] = payload
		b.count = b.count + 1
	end
	if b.count == n then
		partial[k] = nil
		HandleRecord(table.concat(b.parts))
	end
end

local function OnAddonMessage(text, sender)
	if IsMe(sender) then return end
	db.lastPeer = Now()
	local id, i, n, payload = text:match("^D%^(%d+)%^(%d+)%^(%d+)%^(.*)$")
	if id then
		lastForeignData, lastIncomingData = GetTime(), GetTime()
		OnData(sender, id, i, n, payload)
		return
	end
	local since = text:match("^Q%^(%d+)$")
	if since then
		Offer(tonumber(since), 2 + math.random() * 4)
	end
end

-- Writing your own note on a player. No text and a neutral rating deletes it.
local function SetMyNote(target, text, rating)
	text, rating = Clean(text), rating or 0
	local p = GetPlayer(target, true)
	local old = p.notes[me]
	if not old and text == "" and rating == 0 then return end
	if old and old.text == text and (old.rating or 0) == rating then return end
	local t = Now()
	if old and old.t >= t then t = old.t + 1 end
	local n = { text = text, rating = rating, t = t, got = t }
	p.notes[me] = n
	SendRecord(p.name, me, n)
	if Refresh then Refresh() end
end

-- ** Level, race, class and guild **
-- db.info[key] = { race, class, classFile, guild, level, t }, t being when it was last updated. Anything not known is nil (a player can be added
-- by hand without ever being seen); guild is "" for a player known to have no guild.
-- Each client looks this up for itself, it is not part of the guild sync.

local WHO_COOLDOWN = 5			-- the server ignores /who requests that come closer together
local lookupKey, lookupText		-- what the window says about the latest lookup, and for whom

local function Text(value)
	value = NotSecret(value)
	return type(value) == "string" and value ~= "" and value or nil
end

-- A level the game does not want to tell (a much higher enemy) is -1, an unloaded one 0.
local function Level(value)
	value = NotSecret(value)
	return type(value) == "number" and value > 0 and value or nil
end

local function GetInfo(full) return full and db.info[Key(full)] or nil end

-- Keeps what was known for every field that is nil here.
local function Learn(full, race, class, classFile, guild, level)
	if not (race or class or classFile or guild or level) then return end
	local info = db.info[Key(full)] or {}
	db.info[Key(full)] = info
	info.race = race or info.race
	info.class = class or info.class
	info.classFile = classFile or info.classFile
	info.guild = guild or info.guild
	info.level = level or info.level
	info.t = Now()
end

local function LearnUnit(unit, full)
	local class, classFile = UnitClass(unit)
	-- no guild name can also mean that it has not loaded, so that leaves the guild as it was
	Learn(full, Text((UnitRace(unit))), Text(class), Text(classFile), Text((GetGuildInfo(unit))),
		Level(UnitLevel(unit)))
end

local function FindUnit(full)
	local function Is(unit)
		if not NotSecret(UnitExists(unit)) or not NotSecret(UnitIsPlayer(unit)) then return false end
		local name = UnitCharacter(unit)
		return name ~= nil and Key(name) == Key(full)
	end
	for _, unit in ipairs({ "player", "target", "mouseover" }) do
		if Is(unit) then return unit end
	end
	for _, group in ipairs({ { "party", 4 }, { "raid", 40 }, { "nameplate", 40 } }) do
		for i = 1, group[2] do
			if Is(group[1] .. i) then return group[1] .. i end
		end
	end
end

-- Our own guild's roster knows offline members too. Returns true if the player is in it.
local function LearnFromRoster(full)
	if not IsInGuild() then return false end
	for i = 1, GetNumGuildMembers() or 0 do
		local values = { GetGuildRosterInfo(i) }
		local name = Canon(NotSecret(values[1]))
		if name and Key(name) == Key(full) then
			local race
			local guid = Text(values[17])
			if guid and GetPlayerInfoByGUID then race = select(3, GetPlayerInfoByGUID(guid)) end
			Learn(full, Text(race), Text(values[5]), Text(values[11]), Text((GetGuildInfo("player"))),
				Level(values[4]))
			return true
		end
	end
	return false
end

local WHO_TIMEOUT = 10
local whoFor					-- who the running /who is about
local lastWho = -WHO_COOLDOWN
local whoFirstName = {}			-- [key] = true: search for the first name alone next time

local function SetLookupText(full, text)
	lookupKey, lookupText = Key(full), text
	if Refresh then Refresh() end
end

-- The Who window opens itself when an answer comes in. While our own search runs, every other
-- frame that listens for answers is kept from hearing about it.
local whoEvents = CreateFrame("Frame")
local silenced = {}				-- [frame] = true
local windowWasOpen

local function SilenceWho()
	windowWasOpen = FriendsFrame ~= nil and FriendsFrame:IsShown()
	local frames = GetFramesRegisteredForEvent and { GetFramesRegisteredForEvent("WHO_LIST_UPDATE") } or { FriendsFrame, WhoFrame }
	for _, frame in pairs(frames) do
		if frame ~= whoEvents and not frame:IsForbidden() and frame:IsEventRegistered("WHO_LIST_UPDATE") then
			frame:UnregisterEvent("WHO_LIST_UPDATE")
			silenced[frame] = true
		end
	end
end

local function RestoreWho()
	if whoFor then return end	-- a new search has started; its end restores them
	C_FriendList.SetWhoToUi(WhoFrame ~= nil and WhoFrame:IsShown())
	for frame in pairs(silenced) do frame:RegisterEvent("WHO_LIST_UPDATE") end
	wipe(silenced)
end

local function FinishWho(text)
	local full = whoFor
	whoFor = nil
	-- a moment later, as the game can announce the same answer more than once
	C_Timer.After(1, RestoreWho)
	-- in case the window got to open some other way
	C_Timer.After(0, function()
		if not windowWasOpen and WhoFrame and WhoFrame:IsVisible() and not InCombatLockdown() then
			HideUIPanel(FriendsFrame)
		end
	end)
	SetLookupText(full, text)
end

local function OnWhoResult()
	if not whoFor then return end
	for i = 1, C_FriendList.GetNumWhoResults() or 0 do
		local who = C_FriendList.GetWhoInfo(i)
		local name = who and Canon(NotSecret(who.fullName))
		if name and Key(name) == Key(whoFor) then
			Learn(whoFor, Text(who.raceStr), Text(who.classStr), Text(who.filename), Text(who.fullGuildName) or "",
				Level(who.level))
			FinishWho("Updated")
			return
		end
	end
	-- offline, or this server does not match on the surname: try the first name on the next click
	whoFirstName[Key(whoFor)] = not whoFirstName[Key(whoFor)]
	FinishWho("Not found online")
end

whoEvents:RegisterEvent("WHO_LIST_UPDATE")
whoEvents:SetScript("OnEvent", OnWhoResult)

-- Only works straight from a click or key press; the game blocks it otherwise.
local function StartWho(full)
	if not C_FriendList or not C_FriendList.SendWho or not C_FriendList.SetWhoToUi then return end
	if whoFor or GetTime() - lastWho < WHO_COOLDOWN then
		SetLookupText(full, "Click again in a few seconds")
		return
	end
	lastWho = GetTime()
	whoFor = full
	SilenceWho()
	C_FriendList.SetWhoToUi(true)	-- an event with the answer, not lines in the chat
	SetLookupText(full, "Looking up...")

	local name = surnames and full or full:match("^[^%-]+")
	if surnames and whoFirstName[Key(full)] then name = strsplit(SEP, full, 2) end
	local query = 'n-"' .. name .. '"'
	local origin = Enum and Enum.SocialWhoOrigin and Enum.SocialWhoOrigin.Social
	if origin then C_FriendList.SendWho(query, origin) else C_FriendList.SendWho(query) end

	local started = lastWho
	C_Timer.After(WHO_TIMEOUT, function()
		if whoFor and lastWho == started then FinishWho("No answer, try again") end
	end)
end

-- Look for the player and update what we know: someone near or in the group, then the guild
-- roster, then /who for the rest.
local function LookUp(full)
	if not full then return end
	lookupKey, lookupText = nil, nil
	local unit = FindUnit(full)
	if unit then LearnUnit(unit, full) end
	local inRoster = LearnFromRoster(full)
	local info = GetInfo(full)
	if info and info.race and (inRoster or (unit and Text((GetGuildInfo(unit))))) then
		SetLookupText(full, "Updated")
	else
		StartWho(full)
	end
end

-- ** Tooltip **

local marked = false

local function FirstLine(text, max)
	local line = text:match("^[^\n]*")
	if #line > max then
		line = line:sub(1, max):gsub("[\128-\191]*$", ""):gsub("[\192-\255]$", "") .. "..."
	elseif #line < #text then
		line = line .. " ..."
	end
	return line
end

local function OnUnitTooltip(tooltip)
	if marked or not db or tooltip ~= GameTooltip or tooltip:IsForbidden() then return end
	local _, unit = tooltip:GetUnit()
	unit = NotSecret(unit)
	if type(unit) ~= "string" or not NotSecret(UnitIsPlayer(unit)) then return end
	local full = UnitCharacter(unit)
	if not full then return end
	if GetPlayer(full) then LearnUnit(unit, full) end
	local notes = LiveNotes(GetPlayer(full))
	if #notes == 0 then return end
	marked = true
	local summary = RatingSummary(notes)
	tooltip:AddLine(string.format("|TInterface\\AddOns\\RatCatcherNotes\\Icon.png:0|t RatCatcher Notes (%d)%s", #notes,
		summary ~= "" and "   " .. summary or ""), 1, 0.5, 0)
	local shown = 0
	local nonblank = 0
	for i = 1, #notes do
		local n = notes[i]
		local text = FirstLine(n.text, 80)
		if text and text:match("%S") then
			nonblank = nonblank + 1
			if shown < TOOLTIP_NOTES then
				tooltip:AddLine(string.format("%s|cffffd100%s:|r %s", RATING_ICON[n.rating] and RATING_ICON[n.rating] .. " " or "", Short(n.author), text), 0.9, 0.9, 0.9, true)
				shown = shown + 1
			end
		end
	end
	if nonblank > shown then
		tooltip:AddLine(string.format("+%d more, /rcn %s",
			nonblank - shown, Short(full)), 0.6, 0.6, 0.6)
	end
	tooltip:Show()
end

-- ** UI **

local selected		-- "Name-Realm" of the player shown on the right

local UI = CreateFrame("Frame", "RatCatcherNotesFrame", UIParent, "BasicFrameTemplateWithInset")
UI:SetSize(580, 430)
UI:SetPoint("CENTER")
UI:SetFrameStrata("HIGH")
UI:SetMovable(true)
UI:SetClampedToScreen(true)
UI:EnableMouse(true)
UI:RegisterForDrag("LeftButton")
UI:SetScript("OnDragStart", UI.StartMoving)
UI:SetScript("OnDragStop", function(self)
	self:StopMovingOrSizing()
	local point, _, relativePoint, x, y = self:GetPoint()
	db.point = { point, relativePoint, x, y }
end)
UI:Hide()
table.insert(UISpecialFrames, "RatCatcherNotesFrame")

local title = UI:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
title:SetPoint("TOP", 0, -5)
title:SetText("RatCatcher Notes")

local footer = UI:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
footer:SetPoint("BOTTOMLEFT", 14, 12)

-- Left: search and list of players with notes

local search = CreateFrame("EditBox", nil, UI, "InputBoxTemplate")
search:SetSize(168, 20)
search:SetPoint("TOPLEFT", 20, -32)
search:SetAutoFocus(false)
local searchHint = search:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
searchHint:SetPoint("LEFT", 2, 0)
searchHint:SetText("Search, or name + Enter")

local ROWS, ROW_H = 15, 20
local list = CreateFrame("ScrollFrame", "RatCatcherNotesList", UI, "FauxScrollFrameTemplate")
list:SetPoint("TOPLEFT", 12, -58)
list:SetSize(176, ROWS * ROW_H)

local shown = {}
local rows = {}
local UpdateList

for i = 1, ROWS do
	local row = CreateFrame("Button", nil, UI)
	row:SetSize(176, ROW_H)
	row:SetPoint("TOPLEFT", list, "TOPLEFT", 0, -(i - 1) * ROW_H)
	row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
	row.sel = row:CreateTexture(nil, "BACKGROUND")
	row.sel:SetAllPoints()
	row.sel:SetColorTexture(1, 0.82, 0, 0.18)
	row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	row.text:SetPoint("LEFT", 6, 0)
	row.text:SetPoint("RIGHT", -4, 0)
	row.text:SetJustifyH("LEFT")
	row:SetScript("OnClick", function(self)
		selected = self.full
		Refresh()
		LookUp(selected)
	end)
	rows[i] = row
end

local function ClassColored(full, text)
	local info = GetInfo(full)
	local color = info and info.classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[info.classFile]
	-- grey while the class is unknown: white would look like a priest
	return "|c" .. (color and color.colorStr or "ff9d9d9d") .. text .. "|r"
end

UpdateList = function()
	local total = #shown
	FauxScrollFrame_Update(list, total, ROWS, ROW_H)
	local offset = FauxScrollFrame_GetOffset(list)
	for i = 1, ROWS do
		local row, entry = rows[i], shown[i + offset]
		if entry then
			row.full = entry.name
			row.text:SetText(string.format("%s |cff808080(%d)|r%s %s", ClassColored(entry.name, Short(entry.name)), entry.count,
				entry.mine and " |cffff8000*|r" or "", entry.summary))
			row.sel:SetShown(selected ~= nil and Key(selected) == Key(entry.name))
			row:Show()
		else
			row:Hide()
		end
	end
end
list:SetScript("OnVerticalScroll", function(self, offset)
	FauxScrollFrame_OnVerticalScroll(self, offset, ROW_H, UpdateList)
end)

-- Right: the selected player's notes

local header = UI:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
header:SetPoint("TOPLEFT", 222, -32)
header:SetPoint("TOPRIGHT", -16, -32)
header:SetJustifyH("LEFT")

local infoText = UI:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
infoText:SetPoint("TOPLEFT", 222, -53)
infoText:SetPoint("TOPRIGHT", -16, -53)
infoText:SetJustifyH("LEFT")
infoText:SetWordWrap(false)

local syncedText = UI:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
syncedText:SetPoint("TOPRIGHT", -16, -67)

local guildText = UI:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
guildText:SetPoint("TOPLEFT", 222, -67)
guildText:SetPoint("TOPRIGHT", syncedText, "TOPLEFT", -8, 0)
guildText:SetJustifyH("LEFT")
guildText:SetWordWrap(false)

local othersLabel = UI:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
othersLabel:SetPoint("TOPLEFT", 222, -86)
othersLabel:SetText("Notes from others")

local lookupLabel = UI:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
lookupLabel:SetPoint("TOPRIGHT", -16, -86)

local readScroll = CreateFrame("ScrollFrame", nil, UI, "UIPanelScrollFrameTemplate")
readScroll:SetPoint("TOPLEFT", 222, -102)
readScroll:SetSize(322, 122)
local readChild = CreateFrame("Frame", nil, readScroll)
readChild:SetSize(322, 1)
readScroll:SetScrollChild(readChild)
local readText = readChild:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
readText:SetPoint("TOPLEFT")
readText:SetWidth(318)
readText:SetJustifyH("LEFT")
readText:SetJustifyV("TOP")
readText:SetSpacing(2)

local mineLabel = UI:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
mineLabel:SetPoint("TOPLEFT", 222, -236)
mineLabel:SetText("Your note")

-- Rating: positive / neutral / negative, picked like radio buttons
local editRating = 0
local ratingButtons = {}
local UpdateButtons
local x = 300
for _, choice in ipairs({
	{ value = 1, label = RATING_ICON[1] .. " |cff20ff20Positive|r" },
	{ value = 0, label = "Neutral" },
	{ value = -1, label = RATING_ICON[-1] .. " |cffff2020Negative|r" },
}) do
	local button = CreateFrame("CheckButton", nil, UI, "UIRadioButtonTemplate")
	button:SetSize(16, 16)
	button:SetPoint("LEFT", mineLabel, "LEFT", x - 222, 0)
	button.value = choice.value
	local label = UI:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	label:SetPoint("LEFT", button, "RIGHT", 2, 0)
	label:SetText(choice.label)
	button:SetHitRectInsets(0, -label:GetStringWidth() - 4, 0, 0)
	button:SetScript("OnClick", function(self)
		editRating = self.value
		UpdateButtons()
	end)
	table.insert(ratingButtons, button)
	x = x + 26 + label:GetStringWidth() + 14
end

local editBg = CreateFrame("Frame", nil, UI, "BackdropTemplate")
editBg:SetPoint("TOPLEFT", 216, -252)
editBg:SetSize(350, 120)
editBg:SetBackdrop({
	bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
	edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
	tile = true, tileSize = 16, edgeSize = 12,
	insets = { left = 3, right = 3, top = 3, bottom = 3 },
})
editBg:SetBackdropColor(0, 0, 0, 0.6)
editBg:SetBackdropBorderColor(0.6, 0.6, 0.6)

local editScroll = CreateFrame("ScrollFrame", nil, editBg, "UIPanelScrollFrameTemplate")
editScroll:SetPoint("TOPLEFT", 8, -8)
editScroll:SetPoint("BOTTOMRIGHT", -28, 8)
local editBox = CreateFrame("EditBox", nil, editScroll)
editBox:SetMultiLine(true)
editBox:SetAutoFocus(false)
editBox:SetFontObject(ChatFontNormal)
editBox:SetWidth(310)
editBox:SetMaxLetters(MAX_LEN)
editScroll:SetScrollChild(editBox)
editBg:SetScript("OnMouseDown", function() editBox:SetFocus() end)
editBox:SetScript("OnEscapePressed", editBox.ClearFocus)
editBox:SetScript("OnCursorChanged", function(self, ...)
	if ScrollingEdit_OnCursorChanged then ScrollingEdit_OnCursorChanged(self, ...) end
end)
editBox:SetScript("OnUpdate", function(self, elapsed)
	if ScrollingEdit_OnUpdate then ScrollingEdit_OnUpdate(self, elapsed, self:GetParent()) end
end)

local counter = UI:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
counter:SetPoint("TOPRIGHT", editBg, "BOTTOMRIGHT", -4, -8)

local saveButton = CreateFrame("Button", nil, UI, "UIPanelButtonTemplate")
saveButton:SetSize(90, 22)
saveButton:SetPoint("TOPLEFT", editBg, "BOTTOMLEFT", 4, -4)
saveButton:SetText("Save")

local deleteButton = CreateFrame("Button", nil, UI, "UIPanelButtonTemplate")
deleteButton:SetSize(90, 22)
deleteButton:SetPoint("LEFT", saveButton, "RIGHT", 6, 0)
deleteButton:SetText("Delete")

local function MyNote()
	local p = selected and GetPlayer(selected)
	return p and p.notes[me]
end
local function MyText() local n = MyNote() return n and n.text or "" end
local function MyRating() local n = MyNote() return n and n.rating or 0 end

-- The editor holds something that is not saved yet
local function Dirty()
	return Clean(editBox:GetText()) ~= MyText() or editRating ~= MyRating()
end

local function LoadEditor()
	editRating = MyRating()
	if editBox:GetText() ~= MyText() then editBox:SetText(MyText()) end
end

UpdateButtons = function()
	local n = MyNote()
	saveButton:SetEnabled(selected ~= nil and Dirty())
	deleteButton:SetEnabled(selected ~= nil and n ~= nil and IsLive(n))
	for _, button in ipairs(ratingButtons) do
		button:SetChecked(button.value == editRating)
		button:SetEnabled(selected ~= nil)
	end
	counter:SetText(string.format("%d / %d", strlenutf8(editBox:GetText()), MAX_LEN))
end
editBox:SetScript("OnTextChanged", function(self)
	if ScrollingEdit_OnTextChanged then ScrollingEdit_OnTextChanged(self, self:GetParent()) end
	UpdateButtons()
end)

saveButton:SetScript("OnClick", function()
	if not selected then return end
	local text = editBox:GetText()
	editBox:ClearFocus()
	SetMyNote(selected, text, editRating)
	LoadEditor()
	Refresh()
end)
deleteButton:SetScript("OnClick", function()
	if not selected then return end
	editBox:ClearFocus()
	SetMyNote(selected, "", 0)
	LoadEditor()
	Refresh()
end)

-- Level, race and class; the guild; when these were last updated.
local function InfoLines(full)
	local info = GetInfo(full) or {}
	local unknown = "|cff808080-|r"
	local guild = info.guild == "" and "|cff808080none|r" or info.guild or unknown
	return string.format("|cffffd100Level:|r %s   |cffffd100Race:|r %s   |cffffd100Class:|r %s", info.level or unknown,
		info.race or unknown, info.class and ClassColored(full, info.class) or unknown), "|cffffd100Guild:|r " .. guild,
		"|cffffd100Last synced:|r " .. (info.t and date("%Y-%m-%d %H:%M", info.t) or unknown)
end

local function ShowSelected(reloadEdit)
	local enabled = selected ~= nil
	local details, guild, synced = "", "", ""
	if enabled then details, guild, synced = InfoLines(selected) end
	infoText:SetText(details)
	guildText:SetText(guild)
	syncedText:SetText(synced)
	lookupLabel:SetText(enabled and lookupKey == Key(selected) and lookupText or "")
	header:SetText(enabled and Short(selected) or "|cff808080Pick a player on the left|r")
	editBox:EnableMouse(enabled)
	if not enabled then editBox:ClearFocus() end
	local lines = {}
	for _, n in ipairs(LiveNotes(selected and GetPlayer(selected))) do
		if n.author ~= me then
			local line = string.format("%s|cffffd100%s|r |cff808080%s|r", RATING_ICON[n.rating] and RATING_ICON[n.rating] .. " " or "",
				Short(n.author), date("%Y-%m-%d", n.t))
			if n.text ~= "" then line = line .. "\n" .. n.text end
			table.insert(lines, line)
		end
	end
	readText:SetText(#lines > 0 and table.concat(lines, "\n\n") or "|cff808080No notes from anyone else.|r")
	readChild:SetHeight(readText:GetStringHeight() + 4)
	-- keep what you are writing; load the stored note when switching player
	if reloadEdit or not Dirty() then LoadEditor() end
	UpdateButtons()
end

local lastSelected
Refresh = function()
	if not UI:IsShown() or not db then return end
	local filter = search:GetText():lower()
	wipe(shown)
	for _, p in pairs(db.players) do
		local notes = LiveNotes(p)
		if #notes > 0 and (filter == "" or p.name:lower():find(filter, 1, true)) then
			table.insert(shown, { name = p.name, count = #notes, summary = RatingSummary(notes),
				mine = p.notes[me] ~= nil and IsLive(p.notes[me]) })
		end
	end
	table.sort(shown, function(a, b) return a.name < b.name end)
	UpdateList()
	local switched = selected ~= lastSelected
	lastSelected = selected
	ShowSelected(switched)
	footer:SetText(IsInGuild() and "Shared with your guild.  * = you have a note" or "Not in a guild, notes stay on this computer.")
end

search:SetScript("OnTextChanged", function(self)
	searchHint:SetShown(self:GetText() == "" and not self:HasFocus())
	Refresh()
end)
search:SetScript("OnEditFocusGained", function() searchHint:Hide() end)
search:SetScript("OnEditFocusLost", function(self) searchHint:SetShown(self:GetText() == "") end)
search:SetScript("OnEscapePressed", search.ClearFocus)
search:SetScript("OnEnterPressed", function(self)
	local text = strtrim(self:GetText())
	if #shown == 1 then
		selected = shown[1].name
	elseif text ~= "" then
		if surnames and not text:find("%s") then
			-- a first name alone can belong to several characters
			print("|cffff8000RatCatcher Notes:|r write both first name and surname, e.g. Alex Andersson.")
			return
		end
		local full = Canon(text)
		local p = full and GetPlayer(full)
		selected = p and p.name or full
		editBox:SetFocus()
	end
	self:ClearFocus()
	Refresh()
	if text ~= "" then LookUp(selected) end
end)

UI:SetScript("OnShow", function() Refresh() end)

local function OpenFor(full)
	if not db or not full then return end
	local p = GetPlayer(full)
	selected = p and p.name or full
	search:SetText("")
	UI:Show()
	Refresh()
	editBox:SetFocus()
	LookUp(selected)
end

function RatCatcherNotes_Toggle()
	UI:SetShown(not UI:IsShown())
end

SLASH_RATCATCHERNOTES1 = "/rcn"
SLASH_RATCATCHERNOTES2 = "/ratnotes"
SlashCmdList.RATCATCHERNOTES = function(msg)
	msg = strtrim(msg or "")
	if msg == "" then
		RatCatcherNotes_Toggle()
	elseif msg:lower() == "target" then
		local full = UnitIsPlayer("target") and UnitCharacter("target")
		if full then
			OpenFor(full)
		else
			print("|cffff8000RatCatcher Notes:|r target a player first.")
		end
	elseif msg:lower() == "minimap" then
		if ns.ToggleMinimapButton then ns.ToggleMinimapButton() end
	elseif msg:lower() == "lfg" then
		if ns.DebugLFG then ns.DebugLFG() end
	elseif surnames and not msg:find("%s") then
		print("|cffff8000RatCatcher Notes:|r write both first name and surname, e.g. /rcn Alex Andersson.")
	else
		OpenFor(Canon(msg))
	end
end

-- "Player note" in the right-click menu of players (unit frames, chat names, guild roster)
local function AddMenuEntry(_, root, context)
	if not context or not db then return end
	local name, realm = NotSecret(context.name), NotSecret(context.server)
	local unit = NotSecret(context.unit)
	local full
	if unit then
		if not NotSecret(UnitIsPlayer(unit)) then return end
		full = UnitCharacter(unit)
	end
	if not full and type(name) == "string" then
		full = Canon(name, not surnames and type(realm) == "string" and realm or nil)
	end
	-- on Forever a first name alone (no surname) cannot say which character it is
	if not full or (surnames and not full:find(SEP, 1, true)) then return end
	root:CreateDivider()
	root:CreateButton("RatCatcher note", function() OpenFor(full) end)
end

if Menu and Menu.ModifyMenu then
	for _, tag in ipairs({
		"MENU_UNIT_PLAYER", "MENU_UNIT_TARGET", "MENU_UNIT_FOCUS", "MENU_UNIT_PARTY", "MENU_UNIT_RAID_PLAYER",
		"MENU_UNIT_FRIEND", "MENU_UNIT_GUILD", "MENU_UNIT_COMMUNITIES_GUILD_MEMBER", "MENU_UNIT_CHAT_ROSTER",
	}) do
		Menu.ModifyMenu(tag, AddMenuEntry)
	end
end

-- ** Minimap button **
-- Click opens the notes window; drag moves it around the minimap. /rcn minimap hides or shows it.

local ICON = "Interface\\AddOns\\RatCatcherNotes\\Icon.png"

local minimapButton = CreateFrame("Button", "RatCatcherNotesMinimapButton", Minimap)
minimapButton:SetSize(31, 31)
minimapButton:SetFrameStrata("MEDIUM")
minimapButton:SetFrameLevel(8)
minimapButton:RegisterForClicks("LeftButtonUp")
minimapButton:RegisterForDrag("LeftButton")
minimapButton:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
minimapButton:Hide()

local minimapIcon = minimapButton:CreateTexture(nil, "ARTWORK")
minimapIcon:SetSize(20, 20)
minimapIcon:SetPoint("TOPLEFT", 7, -5)
minimapIcon:SetTexture(ICON)
minimapIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

local minimapBorder = minimapButton:CreateTexture(nil, "OVERLAY")
minimapBorder:SetSize(53, 53)
minimapBorder:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
minimapBorder:SetPoint("TOPLEFT")

local function UpdateMinimapButton()
	local angle = math.rad(db.minimap.angle or 225)
	local radius = Minimap:GetWidth() / 2 + 10
	minimapButton:ClearAllPoints()
	minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
	minimapButton:SetShown(not db.minimap.hide)
end

local lastDrag = 0
minimapButton:SetScript("OnDragStart", function(self)
	self:SetScript("OnUpdate", function()
		local mx, my = Minimap:GetCenter()
		local scale = Minimap:GetEffectiveScale()
		local px, py = GetCursorPosition()
		db.minimap.angle = math.deg(math.atan2(py / scale - my, px / scale - mx)) % 360
		UpdateMinimapButton()
	end)
end)
minimapButton:SetScript("OnDragStop", function(self)
	self:SetScript("OnUpdate", nil)
	lastDrag = GetTime()
end)
minimapButton:SetScript("OnClick", function()
	if GetTime() - lastDrag > 0.2 then RatCatcherNotes_Toggle() end
end)
minimapButton:SetScript("OnEnter", function(self)
	GameTooltip:SetOwner(self, "ANCHOR_LEFT")
	GameTooltip:AddLine("RatCatcher Notes")
	GameTooltip:AddDoubleLine("Click", "Open notes", 1, 0.82, 0, 1, 1, 1)
	GameTooltip:AddDoubleLine("Drag", "Move button", 1, 0.82, 0, 1, 1, 1)
	GameTooltip:AddDoubleLine("/rcn minimap", "Hide button", 1, 0.82, 0, 1, 1, 1)
	GameTooltip:Show()
end)
minimapButton:SetScript("OnLeave", GameTooltip_Hide)

function ns.ToggleMinimapButton()
	db.minimap.hide = not db.minimap.hide
	UpdateMinimapButton()
	print("|cffff8000RatCatcher Notes:|r minimap button " .. (db.minimap.hide and "hidden, /rcn minimap brings it back." or "shown."))
end

-- ** Ignore **
-- Putting someone on your ignore list (/ignore, the right-click menu, the social window) gives
-- them a negative rating from you and a line in your note saying you ignored them.
-- db.ignored[me] holds who has been handled already, so each ignore is noted once; the first
-- time on a character, the people already on its ignore list are taken in without notes.

local IGNORE_LINE = "Ignored on %s."
local ignoreReady = false

local function IgnoreList()
	local list = {}
	local count = C_FriendList and C_FriendList.GetNumIgnores and C_FriendList.GetNumIgnores()
		or GetNumIgnores and GetNumIgnores() or 0
	for i = 1, count do
		local name = C_FriendList and C_FriendList.GetIgnoreName and C_FriendList.GetIgnoreName(i)
			or GetIgnoreName and GetIgnoreName(i)
		local full = Canon(NotSecret(name))
		-- on Forever a first name alone cannot say which character it is
		if full and full ~= UNKNOWNOBJECT and not (surnames and not full:find(SEP, 1, true)) then
			list[Key(full)] = full
		end
	end
	return list
end

local function NoteIgnored(full)
	local p = GetPlayer(full)
	local old = p and p.notes[me]
	local text = old and old.text or ""
	local line = string.format(IGNORE_LINE, date("%Y-%m-%d"))
	if not text:find("Ignored on %d+%-%d+%-%d+%.") then
		text = text ~= "" and (line .. "\n" .. text) or line
	end
	SetMyNote(full, text, -1)
	print(string.format("|cffff8000RatCatcher Notes:|r %s gets a negative rating from you for being ignored.", Short(full)))
end

local function CheckIgnores()
	if not ignoreReady or not me then return end
	db.ignored = db.ignored or {}
	local handled = db.ignored[me]
	local list = IgnoreList()
	if not handled then
		-- first time on this character: what is on the list already is not news
		db.ignored[me] = list
		return
	end
	for key, full in pairs(list) do
		if not handled[key] then
			handled[key] = full
			NoteIgnored(full)
		end
	end
	-- taken off the list: forget it, so ignoring them again is noted again
	for key in pairs(handled) do
		if not list[key] then handled[key] = nil end
	end
end

-- ** Events **

-- "Last time we were in sync": only moves on when no sync data has come in for a while,
-- so logging out in the middle of a big first sync asks for it all again next time.
local queriedAt
local function MarkOnline()
	if queriedAt and GetTime() - queriedAt > 40 and GetTime() - lastIncomingData > 30 then
		db.lastOnline = Now()
	end
end

-- Version 1.0.0 stored every name as "Name-Realm". On Forever that turned "Alex Andersson" into
-- "Alex-Andersson", and you as author into "Alex-Realm". Move those over to "Alex Andersson".
local function MigrateNames(oldMe)
	if (db.version or 1) >= 2 then return end
	db.version = 2
	if not surnames then return end
	local function Fix(name)
		if Key(name) == Key(oldMe) then return me end
		local first, second = name:match("^(.-)%-(.+)$")
		if first and second:lower() ~= myRealm:lower() then return Canon(first .. SEP .. second) end
		return Canon(first or name)
	end
	local old = db.players
	db.players = {}
	for _, p in pairs(old) do
		local target = GetPlayer(Fix(p.name), true)
		for author, n in pairs(target and p.notes or {}) do
			author = Fix(author)
			local have = author and target.notes[author]
			if author and (not have or have.t < n.t) then target.notes[author] = n end
		end
	end
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(self, event, ...)
	if event == "PLAYER_LOGIN" then
		RatCatcherNotesDB = RatCatcherNotesDB or {}
		db = RatCatcherNotesDB
		db.players = db.players or {}
		myRealm = GetNormalizedRealmName() or (GetRealmName() or ""):gsub("[%s%-]", "")
		surnames = DetectSurnames()
		me = UnitCharacter("player") or Canon(UnitName("player"))
		if db.point then
			UI:ClearAllPoints()
			UI:SetPoint(db.point[1], UIParent, db.point[2], db.point[3], db.point[4])
		end
		MigrateNames(UnitName("player") .. "-" .. myRealm)
		Prune()
		db.info = db.info or {}
		for key in pairs(db.info) do
			if not db.players[key] then db.info[key] = nil end
		end
		db.minimap = db.minimap or {}
		UpdateMinimapButton()

		C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
		self:RegisterEvent("CHAT_MSG_ADDON")
		self:RegisterEvent("PLAYER_LOGOUT")
		self:RegisterEvent("IGNORELIST_UPDATE")
		-- the ignore list comes in during login; start comparing once it is there
		C_Timer.After(10, function()
			ignoreReady = true
			CheckIgnores()
		end)

		local lastPeerBefore = db.lastPeer or 0
		C_Timer.After(10, function()
			if not IsInGuild() then return end
			queriedAt = GetTime()
			Send("Q^" .. math.max(0, (db.lastOnline or 0) - 300))
			-- what came in while nobody else with the addon was online has not reached anyone yet
			Offer(lastPeerBefore - 300, 15)
		end)
		C_Timer.NewTicker(60, MarkOnline)

		if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall then
			TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, OnUnitTooltip)
		else
			GameTooltip:HookScript("OnTooltipSetUnit", OnUnitTooltip)
		end
		GameTooltip:HookScript("OnTooltipCleared", function() marked = false end)
	elseif event == "CHAT_MSG_ADDON" then
		local prefix, text, channel, sender = ...
		if prefix == PREFIX and channel == "GUILD" then OnAddonMessage(text, sender) end
	elseif event == "IGNORELIST_UPDATE" then
		C_Timer.After(0.5, CheckIgnores)
	elseif event == "PLAYER_LOGOUT" then
		MarkOnline()
	end
end)

-- ** For the other files of the addon **

-- The canonical name and the live notes on a player named the way the game names them
-- (a sender, a leader name), or nil before login or when the name is unreadable.
function ns.NotesFor(name)
	if not db then return nil end
	local full = Canon(NotSecret(name))
	if not full then return nil end
	return full, LiveNotes(GetPlayer(full))
end

ns.NotSecret = NotSecret
ns.Short = Short
ns.RatingSummary = RatingSummary
ns.RATING_ICON = RATING_ICON
ns.FirstLine = FirstLine
