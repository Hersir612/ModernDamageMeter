-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: classes/class_heal.lua  (port of Details! classes/class_heal.lua, data-model core)
-- The heal actor: constructor + HPS refresh. Shares Tempo with the damage actor.

local MDM = _G.MDM
local healingClass = MDM.healingClass
local class_type = MDM.attributes.heal
local container_heal = MDM.container_type.CONTAINER_HEAL_CLASS

function healingClass.NovaTabela(_, _serial, _nome)
	local newActor = {
		tipo = class_type,
		total = 0,              -- effective healing
		totalover = 0,          -- overhealing
		totalabsorb = 0,        -- shields
		totaldenied = 0,
		healpotion = 0,
		custom = 0,
		total_without_pet = 0,
		totalover_without_pet = 0,
		healing_taken = 0,
		healing_from = {},
		iniciar_hps = false,
		last_event = 0,
		on_hold = false,
		delay = 0,
		last_hps = 0,
		start_time = 0,
		end_time = nil,
		pets = {},
		heal_enemy = {},
		heal_enemy_amt = 0,
		targets = {},   -- (who was overhealed, and absorbed, is the spells': class_spellhealing)
		spells = MDM.spellContainerClass:NovoContainer(container_heal),
	}
	setmetatable(newActor, healingClass)
	return newActor
end

-- same activity-time computation as the damage actor
healingClass.Tempo = MDM.damageClass.Tempo

function healingClass:ContainerRefreshHps(tableWithActors, combatTime)
	local total = 0
	for _, actorObject in ipairs(tableWithActors) do
		if (actorObject.grupo) then
			actorObject.last_hps = actorObject.total / combatTime
		else
			actorObject.last_hps = actorObject.total / actorObject:Tempo()
		end
		total = total + actorObject.last_hps
	end
	return total
end
