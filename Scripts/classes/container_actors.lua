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

-- Live IDs and restored names have one primary row for all incoming amounts.
-- When a source changes sides, retain its outside contributions separately. The
-- group row always wins direct lookups, regardless of creation or restore order.
function actorContainer:AppendActor(actor)
	local key = actor.serial or actor.nome
	local index = #self._ActorTable + 1
	self._ActorTable[index] = actor
	local old = self._NameIndexTable[key]
	if (old and (actor.grupo or false) ~= (self._ActorTable[old].grupo or false)) then
		self._outside = self._outside or {}
		if (not actor.grupo) then
			self._outside[key] = index
			return
		end
		self._outside[key] = old
	end
	self._NameIndexTable[key] = index
end

---@param serial any   unit id (preferred key) or nil
---@param name string  actor name
---@param flags any    original flags (stored; not interpreted here)
---@param bCreate boolean create if missing
---@param group boolean|nil true for a member, false for an outside source, nil for a lookup or target
function actorContainer:GetOrCreateActor(serial, name, flags, bCreate, group)
	local key = serial or name
	local index = self._NameIndexTable[key]
	local primary = self._ActorTable[index]
	if (primary) then
		if (group == nil or group == primary.grupo) then return primary, false end
		if (not group) then
			if (not primary.grupo) then return primary, false end
			local out = self._outside and self._outside[key]
			if (out) then return self._ActorTable[out], false end
		elseif (not next(primary.spells._ActorTable) and primary.total == 0) then
			primary.grupo = true
			return primary, false
		end
	end
	if (not bCreate) then return nil, false end
	local newActor = self.funcao_de_criacao(nil, serial, name)
	newActor.nome, newActor.serial, newActor.grupo = name, serial, group
	newActor.flag_original = flags
	newActor.classe = newActor.classe or "UNKNOW"
	if (primary and group) then
		local field = (self.tipo == MDM.attributes.damage) and "damage_taken" or "healing_taken"
		newActor[field], primary[field] = primary[field], 0
	end
	self:AppendActor(newActor)
	return newActor, true
end

-- lookup by the key it was created with (serial or name)
function actorContainer:GetActor(keyOrName)
	local index = self._NameIndexTable[keyOrName]
	return index and self._ActorTable[index]
end
