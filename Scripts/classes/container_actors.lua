-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: classes/container_actors.lua  (port of Details! classes/container_actors.lua, core)
-- An actor container (one per attribute on a combat): _ActorTable (array) + _NameIndexTable
-- (key -> index). GetOrCreateActor creates via the per-type constructor and stamps identity.
-- The WoW spec/class/pet-flag detection in the original is deferred — the Allods ingest sets
-- actor.grupo / actor.classe directly. Actors are keyed by serial (unit id) or name.

local MDM = _G.MDM
local actorContainer = MDM.actorContainer

-- the actor-creation function for a container type
function actorContainer:FuncaoDeCriacao(containerType)
	local ct = MDM.container_type
	if (containerType == ct.CONTAINER_DAMAGE_CLASS) then
		return MDM.damageClass.NovaTabela
	elseif (containerType == ct.CONTAINER_HEAL_CLASS) then
		return MDM.healingClass.NovaTabela
	elseif (containerType == ct.CONTAINER_ENERGY_CLASS or containerType == ct.CONTAINER_MISC_CLASS) then
		return MDM.miscClass.NovaTabela
	end
	error("FuncaoDeCriacao: invalid containerType: " .. tostring(containerType))
end

function actorContainer:NovoContainer(containerType, _combatObject, combatId)
	local newContainer = {
		funcao_de_criacao = actorContainer:FuncaoDeCriacao(containerType),
		tipo = containerType,
		combatId = combatId,
		_ActorTable = {},        -- array of actors
		_NameIndexTable = {},    -- key (serial|name) -> index in _ActorTable
	}
	setmetatable(newContainer, actorContainer)
	return newContainer
end

---@param serial any   unit id (preferred key) or nil
---@param name string  actor name
---@param flags any    original flags (stored; not interpreted here)
---@param bCreate boolean create if missing
function actorContainer:GetOrCreateActor(serial, name, flags, bCreate)
	local key = serial or name
	local index = self._NameIndexTable[key]
	if (index) then
		return self._ActorTable[index], false
	end
	if (not bCreate) then
		return nil, false
	end
	local newActor = self.funcao_de_criacao(nil, serial, name)
	newActor.nome = name
	newActor.serial = serial
	newActor.flag_original = flags
	if (newActor.classe == nil) then newActor.classe = "UNKNOW" end
	local newIndex = #self._ActorTable + 1
	self._ActorTable[newIndex] = newActor
	self._NameIndexTable[key] = newIndex
	return newActor, true
end

-- lookup by the key it was created with (serial or name)
function actorContainer:GetActor(keyOrName)
	local index = self._NameIndexTable[keyOrName]
	return index and self._ActorTable[index]
end
