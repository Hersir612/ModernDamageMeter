-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: classes/class_spellhealing.lua  (port of Details! classes/class_spellhealing.lua)
-- Per-spell healing breakdown. :Add ported verbatim (effective/over/absorb, normal/crit, denied path).

local MDM = _G.MDM
local healingAbility = MDM.spellHealClass

function healingAbility.NovaTabela(_, id)
	local spellTable = {
		id = id,
		counter = 0,
		total = 0,          -- effective healing (normal + crit)
		totalabsorb = 0,    -- shields
		absorbed = 0,
		overheal = 0,
		totaldenied = 0,
		wounds = 0,         -- MDM: healing lost to wound difficulty (params.resisted + runeResisted)

		n_amt = 0, n_min = 0, n_max = 0, n_total = 0,
		c_amt = 0, c_min = 0, c_max = 0, c_total = 0,

		targets = {}, targets_overheal = {}, targets_absorbs = {},
	}
	return spellTable
end

function healingAbility:Add(_serial, nome, _flag, amount, extraSpellID, absorbed, critical, overhealing, bIsShield)
	amount = amount or 0
	self.targets[nome] = (self.targets[nome] or 0) + amount

	if (absorbed == "SPELL_HEAL_ABSORBED") then
		self.counter = self.counter + 1
		self.totaldenied = self.totaldenied + amount
		local healerName = critical
		if (not self.heal_denied) then
			self.heal_denied = {}
			self.heal_denied_healers = {}
		end
		self.heal_denied[extraSpellID] = (self.heal_denied[extraSpellID] or 0) + amount
		self.heal_denied_healers[healerName] = (self.heal_denied_healers[healerName] or 0) + amount
	else
		self.total = self.total + amount
		self.counter = self.counter + 1

		if (absorbed and absorbed > 0) then
			self.absorbed = self.absorbed + absorbed
		end
		if (overhealing and overhealing > 0) then
			self.overheal = self.overheal + overhealing
			self.targets_overheal[nome] = (self.targets_overheal[nome] or 0) + overhealing
		end
		if (bIsShield) then
			self.totalabsorb = self.totalabsorb + amount
			self.targets_absorbs[nome] = (self.targets_absorbs[nome] or 0) + amount
		end

		if (critical) then
			self.c_total = self.c_total + amount
			self.c_amt = self.c_amt + 1
			if (amount > self.c_max) then self.c_max = amount end
			if (self.c_min > amount or self.c_min == 0) then self.c_min = amount end
		else
			self.n_total = self.n_total + amount
			self.n_amt = self.n_amt + 1
			if (amount > self.n_max) then self.n_max = amount end
			if (self.n_min > amount or self.n_min == 0) then self.n_min = amount end
		end
	end
end
