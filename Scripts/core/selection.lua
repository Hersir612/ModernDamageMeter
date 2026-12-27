-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/selection.lua — which fight the meter shows (MDM._seg: the
-- current one, a fight of the history held by reference, or the overall), how /mdm, the header
-- button and the switch grid step through them, the labels and the list of them, and the view as it
-- is saved (the mode, the fight, the last sub-display of each attribute, the lock).

local MDM = _G.MDM

local markDirty = MDM.SaveQueue.markDirty

-- the sub-display each attribute was last shown in: a click on "Damage" in the mode menu goes back
-- to the one used last (Details! sub_atributo_last)
---@type table<number, number>
MDM._lastSub = {}
-- Which fight the meter shows. A fight of the history is held by REFERENCE, not by its position:
-- the history shifts by one at every pull, and a window pinned to "the fight before last" by number
-- would silently move to another fight. kind: "current" (whatever is being fought, or was last),
-- "overall", or "fight" with combat = that fight. A pinned fight that fell off the end of the
-- history falls back to the current one.
---@type {kind: string, combat: table?}
MDM._seg = {kind = "current"}
local function segIndexOf(combat)
	local p = MDM.parser
	if (not (p and combat)) then return nil end
	local list = p:GetSegments():GetSegments()
	for i = 1, #list do
		if (list[i] == combat) then return i end
	end
	return nil
end
-- The current fight is already first on disk when it is still outside the
-- history in memory. Persist only the slot's committed stamp, never its position.
local function saveSegment()
	local cfg, sel = MDM._cfgMain, MDM._seg
	cfg.segMode = (sel.kind == "overall") and "overall" or "seg"
	cfg.segSeq = (sel.kind == "fight" and segIndexOf(sel.combat)) and sel.combat.seq or nil
	cfg.segIndex = nil
	markDirty("main")
end
local function saveView()
	local cfg = MDM._cfgMain
	if (MDM.window) then cfg.viewAttr, cfg.viewSub = MDM.window.attribute, MDM.window.sub end
	cfg.lastSub1, cfg.lastSub2, cfg.lastSub4 = MDM._lastSub[1], MDM._lastSub[2], MDM._lastSub[4]
	cfg.locked = MDM._locked
	saveSegment()
end
local function activeCombat()
	local p = MDM.parser
	if (not p) then return nil end
	local seg = p:GetSegments()
	local sel = MDM._seg
	if (sel.kind == "overall") then return seg:GetOverall() or seg:GetCurrent() end
	if (sel.kind == "fight") then
		if (segIndexOf(sel.combat)) then return sel.combat end
		sel.kind, sel.combat = "current", nil
		saveSegment()
	end
	local c = seg:GetCurrent()
	-- "current" can be a freshly-rotated empty segment (a new fight just opened, or a stray event
	-- rotated the previous one) — or nil right after a load, when the history was restored from
	-- config but no live fight has opened yet. Fall back to the most recent fight WITH data so the
	-- list never blanks out.
	if (not c or (c.IsEmpty and c:IsEmpty())) then c = seg:GetSegment(1) or c end
	return c or seg:GetOverall()
end

-- pick what the meter shows: "current", "overall", or "fight" with the fight itself
function MDM.SelectSegment(kind, combat)
	local sel = MDM._seg
	if (kind == "fight" and segIndexOf(combat)) then
		sel.kind, sel.combat = "fight", combat
	elseif (kind == "overall") then
		sel.kind, sel.combat = "overall", nil
	else
		sel.kind, sel.combat = "current", nil
	end
end
-- ...or by position: 0 = current, 1..N = that many fights back (a saved view, the slash commands)
function MDM.SelectSegmentIndex(index)
	local p = MDM.parser
	local combat = (p and index and index > 0) and p:GetSegments():GetSegment(index) or nil
	MDM.SelectSegment(combat and "fight" or "current", combat)
end
-- one step older (dir = 1) or newer (dir = -1). Plain, it stops at both ends (the oldest fight, the
-- current one). As a ring it walks Current -> fights, newest to oldest -> Overall -> Current.
function MDM.StepSegment(dir, ring)
	local p = MDM.parser
	local n = p and p:GetSegments():GetSegmentCount() or 0
	activeCombat()   -- a pinned fight that is gone becomes "current" first
	local sel = MDM._seg
	local pos = (sel.kind == "fight") and segIndexOf(sel.combat) or 0
	if (ring) then
		if (sel.kind == "overall") then pos = n + 1 end
		pos = (pos + dir) % (n + 2)
		if (pos == n + 1) then MDM.SelectSegment("overall") return end
	else
		pos = math.max(0, math.min(pos + dir, n))
	end
	MDM.SelectSegmentIndex(pos)
end
local function restoreSegment(cfg)
	if (cfg.segMode == "overall") then
		MDM.SelectSegment("overall")
	elseif (cfg.segSeq ~= nil) then
		for _, combat in ipairs(MDM.parser:GetSegments():GetSegments()) do
			if (combat.seq == cfg.segSeq) then MDM.SelectSegment("fight", combat) return end
		end
		MDM.SelectSegment("current")
		saveSegment()
	else
		-- Old versions saved only a position. Resolve it once, then pin its stamp.
		local index = tonumber(cfg.segIndex) or 0
		MDM.SelectSegmentIndex(index)
		if (index > 0) then saveSegment() end
	end
end

-- the segment's name in the header: which one, and whom it was against (the fight's main target,
-- set when it ended — a live fight has none yet)
local function segmentLabel(combat)
	local sel = MDM._seg
	if (sel.kind == "overall") then return L.SEG_OVERALL end
	local i = (sel.kind == "fight") and segIndexOf(sel.combat) or 0
	local label = (i == 0) and L.SEG_CURRENT or string.format(L.SEG_FIGHT_N, i)
	if (combat and combat.contra) then label = string.format(L.SEG_NAMED, label, combat.contra) end
	return label
end

-- the fights the fights window can pick from, newest first: the current one (when it has data),
-- then the history
local function fightList()
	local p = MDM.parser
	if (not p) then return {} end
	local seg = p:GetSegments()
	local out = {}
	local cur = seg:GetCurrent()
	if (cur and not (cur.IsEmpty and cur:IsEmpty())) then out[#out + 1] = {combat = cur, label = MDM.FightLabel(cur, 0)} end
	for i = 1, seg:GetSegmentCount() do
		local c = seg:GetSegment(i)
		out[#out + 1] = {combat = c, label = MDM.FightLabel(c, i)}
	end
	return out
end

MDM.Selection = {saveView = saveView, saveSegment = saveSegment, restoreSegment = restoreSegment,
	segIndexOf = segIndexOf, activeCombat = activeCombat, segmentLabel = segmentLabel, fightList = fightList}
