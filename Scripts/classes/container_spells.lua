-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: classes/container_spells.lua  (port of Details! classes/container_spells.lua)
-- Per-actor spell container: _ActorTable[spellId] = spellTable, lazily created.

local MDM = _G.MDM
local spellContainerClass = MDM.spellContainerClass

local classDamage = MDM.container_type.CONTAINER_DAMAGE_CLASS
local classHeal   = MDM.container_type.CONTAINER_HEAL_CLASS
local classEnergy = MDM.container_type.CONTAINER_ENERGY_CLASS
local classMisc   = MDM.container_type.CONTAINER_MISC_CLASS

-- returns the spelltable-creation function for a container type
function spellContainerClass:GetSpellTableFuncCreator(containerType)
	if (containerType == classDamage) then
		return MDM.spellDamageClass.NovaTabela
	elseif (containerType == classHeal) then
		return MDM.spellHealClass.NovaTabela
	elseif (containerType == classEnergy or containerType == classMisc) then
		-- energy/misc reuse the damage spelltable shape for now (rare for the meter MVP)
		return MDM.spellDamageClass.NovaTabela
	end
	error("GetSpellTableFuncCreator: invalid containerType: " .. tostring(containerType))
end

function spellContainerClass:NovoContainer(containerType)
	local spellContainer = {
		funcao_de_criacao = spellContainerClass:GetSpellTableFuncCreator(containerType),
		tipo = containerType,
		_ActorTable = {},
	}
	setmetatable(spellContainer, spellContainerClass)
	return spellContainer
end

function spellContainerClass:GetSpell(spellId)
	return self._ActorTable[spellId]
end

function spellContainerClass:GetOrCreateSpell(spellId, bCanCreateSpellIfMissing, cleuToken)
	local spellTable = self._ActorTable[spellId]
	if (spellTable) then
		return spellTable
	elseif (bCanCreateSpellIfMissing) then
		local newSpellTable = self.funcao_de_criacao(nil, spellId, nil, cleuToken)
		self._ActorTable[spellId] = newSpellTable
		return newSpellTable
	end
	return nil
end
