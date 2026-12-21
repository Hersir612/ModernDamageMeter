-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: classes/class_combat.lua  (port of Details! classes/class_combat.lua, data-model core)
-- A combat segment: the 4 actor containers ([1]=damage [2]=heal [3]=energy [4]=misc), the combat
-- totals, and the start/end time -> GetCombatTime (the DPS/HPS divisor). [3] stays though nothing
-- fills it: the containers are walked 1..4 (pack, restore, the window's lookups).
-- The WoW-specific bits of the original (boss name, instance/mythic info, training-dummy, talents,
-- C_Timer, cleu timelines) are dropped — the Allods ingest fills roster/contra differently.

local MDM = _G.MDM
local combatClass = MDM.combatClass
local ct = MDM.container_type

function combatClass.NovaTabela(_, bTimeStarted)
	local combatObject = {}

	combatObject[1] = MDM.actorContainer:NovoContainer(ct.CONTAINER_DAMAGE_CLASS, combatObject)  -- Damage
	combatObject[2] = MDM.actorContainer:NovoContainer(ct.CONTAINER_HEAL_CLASS, combatObject)    -- Healing
	combatObject[3] = MDM.actorContainer:NovoContainer(ct.CONTAINER_ENERGY_CLASS, combatObject)  -- Energies
	combatObject[4] = MDM.actorContainer:NovoContainer(ct.CONTAINER_MISC_CLASS, combatObject)    -- Misc

	setmetatable(combatObject, combatClass)

	MDM._combatCounter = (MDM._combatCounter or 0) + 1
	combatObject.combat_counter = MDM._combatCounter
	-- bumped by the parser on every event of the open fight and by the segments on every merge into
	-- the overall: a window showing this fight redraws when it moved, never otherwise. Session-only
	-- (PackCombat copies named fields; a restored fight starts at 0 again).
	combatObject.rev = 0

	-- combat totals: the parser adds to [1] damage and [2] healing (the pack keeps these two)
	combatObject.totals = {0, 0}

	combatObject.contra = nil          -- enemy/boss name (set by the ingest)

	if (bTimeStarted) then
		combatObject.start_time = MDM:GetTime()
		combatObject.end_time = nil
	else
		combatObject.start_time = 0
		combatObject.end_time = nil
	end

	return combatObject
end

-- the fight duration, >= 0.1 (Details!:GetCombatTime). end_time set -> closed segment;
-- else measured from start to now.
-- now: the clock already read by the caller (seconds), for an OPEN fight — one redraw asked it twice
-- (RefreshAmounts, then the header), and every ask is an engine call.
function combatClass:GetCombatTime(now)
	if (self.end_time) then
		return math.max(self.end_time - self.start_time, 0.1)
	end
	if (self.start_time and self.start_time > 0) then
		return math.max((now or MDM:GetTime()) - self.start_time, 0.1)
	end
	return 0.1
end

-- Friendly fire, misses, overhealing and deaths can leave both effective totals at zero.
function combatClass:IsEmpty()
	if ((self.totals[1] or 0) > 0 or (self.totals[2] or 0) > 0) then return false end
	for _, actor in ipairs(self[4]._ActorTable) do
		if ((actor.dead or 0) > 0) then return false end
	end
	for attr = 1, 2 do
		for _, actor in ipairs(self[attr]._ActorTable) do
			if ((actor.friendlyfire_total or 0) > 0 or next(actor.spells._ActorTable)) then return false end
		end
	end
	return true
end

function combatClass:SetStartTime(t) self.start_time = t end
function combatClass:GetEndTime() return self.end_time end
function combatClass:SetEndTime(t) self.end_time = t end

-- container accessors
function combatClass:GetContainer(attribute) return self[attribute] end
function combatClass:DamageContainer() return self[1] end
function combatClass:HealContainer() return self[2] end
function combatClass:MiscContainer() return self[4] end

-- get an actor by attribute (1 damage / 2 heal / ...) and key (serial or name)
function combatClass:GetActor(attribute, keyOrName)
	local container = self[attribute]
	return container and container:GetActor(keyOrName)
end

-- refresh DPS/HPS across the group; returns raid total dps, total hps, and the combat time they
-- were divided by (so the caller need not read the clock again for it)
function combatClass:RefreshAmounts(now)
	local t = self:GetCombatTime(now)
	local dps = MDM.damageClass:ContainerRefreshDps(self[1]._ActorTable, t)
	local hps = MDM.healingClass:ContainerRefreshHps(self[2]._ActorTable, t)
	return dps, hps, t
end

-- factory (Details!: Details:NovaTabela / Details.combate)
function MDM:NewCombat(bTimeStarted)
	return combatClass.NovaTabela(nil, bTimeStarted)
end
