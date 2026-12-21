-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: classes/class_spelldamage.lua  (port of Details! classes/class_spelldamage.lua)
-- Per-spell damage breakdown. :Add is ported verbatim (normal/crit/glancing/resist/block/absorb buckets).

local MDM = _G.MDM
local classDamageSpellTable = MDM.spellDamageClass

-- called by the spell container as funcao_de_criacao(nil, spellId, link, token)
function classDamageSpellTable.NovaTabela(_, spellId, _link, token)
	local spellTable = {
		total = 0,             -- total damage
		counter = 0,           -- hit counter
		id = spellId,
		successful_casted = 0,
		isDot = (token == "SPELL_PERIODIC_DAMAGE") or nil,   -- Details: SetAsDotSpell (global dot tracking deferred)

		n_min = 0, n_max = 0, n_amt = 0, n_total = 0,   -- normal hits
		c_min = 0, c_max = 0, c_amt = 0, c_total = 0,   -- critical hits
		g_amt = 0, g_dmg = 0,                            -- glancing
		g_min = 0, g_max = 0, g_sample = 0,               -- extrema are available for this many hits
		r_amt = 0, r_dmg = 0,                            -- resisted
		b_amt = 0, b_dmg = 0,                            -- blocked
		a_amt = 0, a_dmg = 0,                            -- absorbed

		-- MDM: what the defence took OFF each hit, per kind (the Details! *_dmg buckets above sum the
		-- damage of the hits that were blocked/resisted, not the part that was prevented, and Allods
		-- reports each kind separately). count + prevented amount per kind; see AddMitigation.
		blk_amt = 0, blk_dmg = 0,     -- shieldBlock
		par_amt = 0, par_dmg = 0,     -- parry
		res_amt = 0, res_dmg = 0,     -- resist
		bar_amt = 0, bar_dmg = 0,     -- barrier
		abs_amt = 0, abs_dmg = 0,     -- absorb + runesAbsorb + toMount (shields, runes, the mount)
		mul_dmg = 0,                  -- multipliersAbsorb, signed: negative when the target TOOK MORE
		-- the whole reduction of one hit (all the kinds above, multipliers counted only when they reduce)
		mit_amt = 0, mit_total = 0, mit_min = 0, mit_max = 0,
		MISS = 0, DODGE = 0,          -- AddMiss counters (the Details! miss-type keys)

		targets = {}, extra = {},
	}
	return spellTable
end

-- MDM: one hit's defence, by kind. Called for every landed hit that the target reduced; amounts are
-- the event's own (EVENT_UNIT_DAMAGE_RECEIVED shieldBlock/parry/resist/barrier/absorb/runesAbsorb/
-- toMount/multipliersAbsorb).
function classDamageSpellTable:AddMitigation(block, parry, resist, barrier, absorb, multipliers)
	local total = 0
	if (block > 0) then self.blk_amt = self.blk_amt + 1; self.blk_dmg = self.blk_dmg + block; total = total + block end
	if (parry > 0) then self.par_amt = self.par_amt + 1; self.par_dmg = self.par_dmg + parry; total = total + parry end
	if (resist > 0) then self.res_amt = self.res_amt + 1; self.res_dmg = self.res_dmg + resist; total = total + resist end
	if (barrier > 0) then self.bar_amt = self.bar_amt + 1; self.bar_dmg = self.bar_dmg + barrier; total = total + barrier end
	if (absorb > 0) then self.abs_amt = self.abs_amt + 1; self.abs_dmg = self.abs_dmg + absorb; total = total + absorb end
	if (multipliers ~= 0) then
		self.mul_dmg = self.mul_dmg + multipliers
		if (multipliers > 0) then total = total + multipliers end
	end
	if (total <= 0) then return end
	self.mit_amt = self.mit_amt + 1
	self.mit_total = self.mit_total + total
	if (total > self.mit_max) then self.mit_max = total end
	if (self.mit_min == 0 or total < self.mit_min) then self.mit_min = total end
end

function classDamageSpellTable:AddMiss(_serial, targetName, _targetFlags, _sourceName, missType)
	self.counter = self.counter + 1
	self[missType] = (self[missType] or 0) + 1
	self.targets[targetName] = self.targets[targetName] or 0
end

function classDamageSpellTable:Add(_targetSerial, targetName, _targetFlags, amount, _sourceName, resisted, blocked, absorbed, critical, glacing, _token, _bIsOffhand, bIsReflected)
	self.total = self.total + amount

	if (bIsReflected) then
		self.extra[bIsReflected] = (self.extra[bIsReflected] or 0) + amount
	end

	self.targets[targetName] = (self.targets[targetName] or 0) + amount
	self.counter = self.counter + 1

	if (resisted and resisted > 0) then
		self.r_dmg = self.r_dmg + amount
		self.r_amt = self.r_amt + 1
	end
	if (blocked and blocked > 0) then
		self.b_dmg = self.b_dmg + amount
		self.b_amt = self.b_amt + 1
	end
	if (absorbed and absorbed > 0) then
		self.a_dmg = self.a_dmg + amount
		self.a_amt = self.a_amt + 1
	end

	if (glacing) then
		self.g_dmg = self.g_dmg + amount
		self.g_amt = self.g_amt + 1
		if (self.g_sample == 0 or amount < self.g_min) then self.g_min = amount end
		if (amount > self.g_max) then self.g_max = amount end
		self.g_sample = self.g_sample + 1
	elseif (critical) then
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
