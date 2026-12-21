-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: classes/class_damage.lua  (port of Details! classes/class_damage.lua, data-model core)
-- The damage actor: constructor (full field shape), per-actor activity time (Tempo),
-- and DPS refresh. Actor-level accumulation (total/targets/damage_taken) is done by the
-- ingest (the parser replacement), exactly as Details!'s parser does it.

local MDM = _G.MDM
local damageClass = MDM.damageClass
local class_type = MDM.attributes.damage
local container_damage = MDM.container_type.CONTAINER_DAMAGE_CLASS

-- Live spell IDs supply icons. Keep the event name alongside them for saving the fight.
function damageClass.AddFriendlySpell(friend, id, amount, name)
	friend.spells[id] = (friend.spells[id] or 0) + amount
	if (name and type(id) ~= "string" and type(id) ~= "number") then
		friend.spellNames = friend.spellNames or {}
		friend.spellNames[id] = name
	end
end

-- called by the actor container as funcao_de_criacao(nil, serial, nome)
function damageClass.NovaTabela(_, _serial, _nome)
	local alphabetical = MDM:GetOrderNumber()
	local newActor = {
		tipo = class_type,
		total = alphabetical,
		total_extra = 0,
		totalabsorbed = alphabetical,
		avoidable_damage_taken = alphabetical,
		total_without_pet = alphabetical,
		custom = 0,
		damage_taken = alphabetical,
		damage_from = {},
		avoidable_damage = {},
		damage_from_players = {},
		dps_started = false,
		last_event = 0,
		on_hold = false,
		delay = 0,
		last_dps = 0,
		last_dps_realtime = 0,
		start_time = 0,
		end_time = nil,
		pets = {},
		raid_targets = {},
		friendlyfire_total = 0,
		friendlyfire = {},
		targets = {},                  -- [targetName] = amount
		-- the Valor split (parser _creditValor; the option off writes none of it): the part of
		-- total a support's buff added, and who gave it / whom this actor's own buff gave it to.
		-- Plain zeros, not the sort seed: no mode ranks by them
		valor_recv = 0,
		valor_from = {},               -- [supportName] = amount of valor_recv ("?" = caster unknown)
		valor_given = 0,               -- what this actor's Valor added to OTHERS' total (not in its own)
		valor_to = {},                 -- [memberName] = amount of valor_given
		spells = MDM.spellContainerClass:NovoContainer(container_damage),
		avoidable_damage_spells = MDM.spellContainerClass:NovoContainer(container_damage),
	}
	setmetatable(newActor, damageClass)
	return newActor
end

-- per-actor activity time (Details:Tempo / core/timemachine.lua). PvE floor 10s, PvP 3s.
-- Used as the DPS divisor for non-group actors; group actors use the combat time.
function damageClass:Tempo()
	local floor = self.pvp and 3 or 10
	if (self.end_time) then
		return math.max(self.end_time - self.start_time, floor)
	elseif (self.on_hold) then
		return math.max(self.delay - self.start_time, floor)
	elseif (self.start_time == 0) then
		return floor
	end
	return math.max(MDM:GetTime() - self.start_time, floor)
end

-- refresh last_dps for a list of actors (damageClass:ContainerRefreshDps). group actors
-- use the combat duration; others their own activity time.
function damageClass:ContainerRefreshDps(tableWithActors, combatTime)
	local total = 0
	for _, actorObject in ipairs(tableWithActors) do
		if (actorObject.grupo) then
			actorObject.last_dps = actorObject.total / combatTime
		else
			actorObject.last_dps = actorObject.total / actorObject:Tempo()
		end
		total = total + actorObject.last_dps
	end
	return total
end
