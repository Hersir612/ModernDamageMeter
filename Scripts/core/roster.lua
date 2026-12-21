-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/roster.lua — who the parser listens to: the avatar, the group or
-- the raid, and their pets; the per-member subscription to pet changes; and the damper that turns a
-- raid join's dozen roster events into one rebuild a second.

local MDM = _G.MDM

local nameOf = MDM.Resolve.nameOf

-- roster {[unitId] = name} + petOwners {[petId] = ownerId}: avatar + raid/group members +
-- their pets. Member entries are { name = WString, id = ObjectId or nil, ... } — id is nil
-- for FAR/offline members. The OLD `m.id or m` fell back to the whole member TABLE when id
-- was nil, which then hit object.GetName(table) and poisoned the per-unit filter keys (both
-- spam the error counter). Skip id-less members and take the member's own name.
-- In a raid the roster comes from raid.GetMembers() — one nested list PER GROUP (the
-- UniverseMeter GetPartyMembers shape); group.GetMembers() covers a plain party only.
-- Pets from unit.GetFollowers(memberId) get direct source filters even when the combat header
-- lacks a master. The owner's sourceMasterId filter also covers followers not listed yet.
local function buildRoster(avatarId)
	local roster, petOwners = {}, {}
	local unitApi = unit   -- a plain read: client 18.0 puts a client global into _G on its first read, so rawget sees nil until then
	local function addMember(id, wsName)
		if (id == nil or type(id) == "table") then return end
		local nm = wsName and FromWS(wsName) or nil
		roster[id] = (nm and nm ~= "") and nm or nameOf(id) or ("unit:" .. tostring(id))
		-- unit.GetFollowers C-logs "InteractiveObject with ObjectId [...] not found (not an
		-- InteractiveObject?)" and bumps the raid handlers' error counter for every member whose
		-- object the client hasn't loaded — i.e. anyone out of range when the roster rebuilds.
		-- safeCall does NOT suppress that C-side line (same class as deadOf/inCombatOf/nameOf),
		-- so gate on the non-throwing object.IsExist. The AVATAR stays ungated: IsExist can read
		-- false for your own avatar, and gating it would drop your own pets' subscriptions.
		-- A far member's pets are picked up by the next rebuild (a raid event or
		-- EVENT_UNIT_FOLLOWERS_LIST_CHANGED re-runs buildRoster once the object is in range).
		local followers = nil
		if (unitApi and (id == avatarId or safeCall(object.IsExist, id))) then
			followers = safeCall(unitApi.GetFollowers, id)
		end
		if (type(followers) == "table") then
			for _, fid in ipairs(followers) do
				-- GetFollowers can include the queried unit itself; a unit is not its own pet
				-- (a self-mapping would double-subscribe {source=id} — the live client rejects
				-- the duplicate — and steal the unit's own damage onto its "owner")
				if (fid ~= nil and fid ~= id) then petOwners[fid] = id end
			end
		end
	end
	addMember(avatarId)
	local raidApi = raid
	local members = (raidApi and safeCall(raidApi.IsExist)) and safeCall(raidApi.GetMembers) or nil
	if (type(members) == "table") then
		for _, grp in ipairs(members) do
			if (type(grp) == "table") then
				for _, m in ipairs(grp) do
					if (type(m) == "table") then addMember(m.id, m.name) end
				end
			end
		end
	else
		members = safeCall(group.GetMembers)
		if (type(members) == "table") then
			for _, m in pairs(members) do
				if (type(m) == "table") then addMember(m.id, m.name) end
			end
		end
	end
	return roster, petOwners
end

-- EVENT_UNIT_FOLLOWERS_LIST_CHANGED is an ordinary global event: unfiltered, the client delivers
-- it for ANY player in range whose pet list changes — a whole city's worth of summons and
-- dismissals walking into our Lua only to be dropped by the roster test in the handler. Only a
-- ROSTER member's pets can change our subscriptions, so scope it per member, diffed on every
-- rebuild exactly like the parser's own streams. The handler is Init.lua's global, looked up at
-- the call (it is defined after this file loads).
local followerFilters = {}
local function syncFollowerSubs(roster)
	local engine = MDM.AllodsEngine
	if (not engine) then return end
	local want = {}
	for id in pairs(roster or {}) do want[#want + 1] = {id = id} end
	local del, add = MDM.Parser.CompareArrays(followerFilters, want)
	engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_FOLLOWERS_LIST_CHANGED",
		ModernDamageMeter_OnFollowersChanged, del)
	engine:RegisterEventHandlerWithParams("EVENT_UNIT_FOLLOWERS_LIST_CHANGED",
		ModernDamageMeter_OnFollowersChanged, add)
	followerFilters = want
end

-- Rebuild the roster and its per-unit subscriptions. Joining a raid fires a dozen roster
-- events inside one second (RAID_CHANGED + one
-- RAID_MEMBER_CHANGED per member), and each one used to run this in full: object.GetName /
-- GetFollowers per member plus a CompareArrays diff per stream over the whole raid. That is O(members) work a dozen times in the same
-- frame — visible in mods.txt as a burst of engine calls per raid join.
-- Damper: the FIRST event after a quiet second rebuilds immediately (subscriptions must never
-- lag a real roster change — a missed {source=id} filter means missed damage), and every
-- further event in that second only marks the roster dirty; OnSecondTimer does the one
-- coalesced rebuild. Worst case is one rebuild per second instead of one per event.
local function rebuildRosterNow()
	if (not MDM.parser) then return end
	MDM._rosterDirty = false
	MDM._rosterRebuiltThisSecond = true
	MDM.parser:SetRoster(buildRoster(safeCall(avatar.GetId)))
	syncFollowerSubs(MDM.parser.roster)
end

local function requestRosterRebuild()
	if (not MDM.parser) then return end
	if (MDM._rosterRebuiltThisSecond) then MDM._rosterDirty = true; return end
	rebuildRosterNow()
end

MDM.Roster = {build = buildRoster, syncFollowers = syncFollowerSubs, rebuildNow = rebuildRosterNow, request = requestRosterRebuild}
