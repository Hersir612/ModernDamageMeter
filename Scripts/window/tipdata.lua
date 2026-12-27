-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/tipdata.lua
-- What the hover tooltip of a meter bar says — a different thing in each mode (Details! per-display
-- tooltips), as up to three blocks of rows {name, amount, percent}:
--   damage / DPS / healing / HPS   the actor's spells, its targets, its pets
--   overhealing                    the spells by what they overhealed
--   damage taken / shields         who hit the actor, and with what
--   healing taken                  who healed it, and with what
--   friendly fire                  which friends it hit, and with what
--   deaths                         the last seconds before the newest death
-- A block shows its first few rows; ctx.expand[n] (Shift / Ctrl / Alt held over the bar, or the
-- "full tooltip" option) shows it up to the tooltip's own row pool. The block's title carries how
-- many rows there are in all, so a cut block says so.
-- Nothing here touches a widget or the engine: names and icons of spells come through ctx.

local MDM = _G.MDM

-- rows of each block as a bar is hovered, and with the block expanded (the tooltip's pools: 30 rows
-- in all; the fourth block, the Valor split, has no key to expand it)
MDM.TIP_COMPACT = {6, 3, 3, 4}
MDM.TIP_FULL = {12, 8, 6, 4}

local function byValueDesc(a, b)
	if (a.value ~= b.value) then return a.value > b.value end
	return tostring(a.name) < tostring(b.name)   -- equal amounts: a stable order, not pairs() order
end

-- The source drill-down selects a name. The same source can have separate
-- records inside and outside the group, or be several identically named mobs.
local function sourceRow(sources, byName, name)
	local row = byName[name]
	if (not row) then
		row = {name = name, value = 0}
		byName[name], sources[#sources + 1] = row, row
	end
	return row
end

local function addTakenSpell(spells, row, id, amount, name, school, ff)
	local kind = ff and "friendly" or "regular"
	local byId = row[kind]
	if (not byId) then byId = {}; row[kind] = byId end
	local spell = byId[id]
	if (not spell) then
		spell = {id = id, value = 0, source = row.name, ff = ff}
		byId[id], spells[#spells + 1] = spell, spell
	end
	spell.value = spell.value + amount
	spell.nome, spell.school = spell.nome or name, spell.school or school
end

-- Everything that hit (attr 1) or healed (attr 2) `victim` in a fight, read off the ATTACKERS:
-- their spell tables carry .targets[victimName], and friendly fire lives in the attacker's
-- per-friend table. Returns the sources {name, value} and the spells {name?, id, value, school,
-- source, ff}, both unsorted, plus the total received under that target name.
-- Shared with the breakdown's taken view.
function MDM.TakenFrom(combat, attr, victim)
	local sources, spells, byName = {}, {}, {}
	local container = combat and combat:GetContainer(attr or 1)
	local field = attr == 2 and "healing_taken" or "damage_taken"
	local taken = 0
	for _, src in ipairs((container and container._ActorTable) or {}) do
		if (src.nome == victim) then taken = taken + (src[field] or 0) end
		local row
		for spellId, sp in pairs(src.spells._ActorTable) do
			local amt = sp.targets and sp.targets[victim]
			if (amt and amt > 0) then
				row = row or sourceRow(sources, byName, src.nome or "?")
				row.value = row.value + amt
				addTakenSpell(spells, row, spellId, amt, sp.nome, sp.school)
			end
		end
		local ff = src.friendlyfire and src.friendlyfire[victim]
		if (ff and (ff.total or 0) > 0) then
			row = row or sourceRow(sources, byName, src.nome or "?")
			row.value = row.value + ff.total
			for spellId, amt in pairs(ff.spells or {}) do
				addTakenSpell(spells, row, spellId, amt, ff.spellNames and ff.spellNames[spellId], nil, true)
			end
		end
	end
	return sources, spells, taken
end

-- one block: the list sorted, cut to its size, each row with its share of `total`
local function block(key, title, list, total, limit, fmtAmount)
	table.sort(list, byValueDesc)
	local rows = {}
	for i = 1, math.min(limit, #list) do
		local e = list[i]
		rows[i] = {name = e.name, icon = e.icon, amount = fmtAmount(e.value),
			pct = (total and total > 0) and string.format("%.1f%%", e.value / total * 100) or ""}
	end
	return {key = key, title = (#list > #rows) and string.format(L.TIP_TITLE_N, title, #list) or title, count = #list, rows = rows}
end

-- deaths: the newest death, its last events first (the breakdown's Death tab has all of them)
local function deathBlocks(ctx, env)
	local log = ctx.actor.deathLog
	local death = log and log[#log]
	if (not death) then return end
	local rows = {}
	local recap = MDM.DeathRecapRows(death, env.spellName)
	for i = 1, math.min(env.limit(1), #recap) do
		rows[i] = {name = recap[i].text, icon = env.spellIcon(recap[i].spellId), amount = recap[i].right, pct = ""}
	end
	if (#rows == 0) then return end
	env.out[1] = {key = 1, title = (#recap > #rows) and string.format(L.TIP_TITLE_N, L.DEATH_TAG, #recap) or L.DEATH_TAG,
		count = #recap, rows = rows, amountTitle = "", plain = true}
end

-- taken: who, then with what
local function takenBlocks(ctx, env)
	local actor, isHeal = ctx.actor, (ctx.attr == MDM.attributes.heal)
	local sources, spells, total = MDM.TakenFrom(ctx.combat, ctx.attr, actor.nome)
	for _, s in ipairs(spells) do
		s.name = (s.nome or env.spellName(s.id)) .. " (" .. s.source .. (s.ff and ", ff" or "") .. ")"
		s.icon = env.spellIcon(s.id)
	end
	env.push(block(1, isHeal and L.TIP_HEALERS or L.TIP_AGGRESSORS, sources, total, env.limit(1), env.fmtAmount))
	env.push(block(2, L.TIP_SPELLS, spells, total, env.limit(2), env.fmtAmount))
end

-- friendly fire: whom, then with what
local function friendlyFireBlocks(ctx, env)
	local actor = ctx.actor
	local total = actor.friendlyfire_total or 0
	local friends, bySpell, names = {}, {}, {}
	for friend, t in pairs(actor.friendlyfire or {}) do
		if ((t.total or 0) > 0) then friends[#friends + 1] = {name = friend, value = t.total} end
		for spellId, amt in pairs(t.spells or {}) do bySpell[spellId] = (bySpell[spellId] or 0) + amt end
		for id, name in pairs(t.spellNames or {}) do names[id] = name end
	end
	local spells = {}
	for spellId, amt in pairs(bySpell) do
		if (amt > 0) then spells[#spells + 1] = {name = names[spellId] or env.spellName(spellId), icon = env.spellIcon(spellId), value = amt} end
	end
	env.push(block(1, L.TIP_TARGETS, friends, total, env.limit(1), env.fmtAmount))
	env.push(block(2, L.TIP_SPELLS, spells, total, env.limit(2), env.fmtAmount))
end

-- done modes: spells, targets, pets. Overhealing ranks the spells by what they overhealed.
local function doneBlocks(ctx, env)
	local actor = ctx.actor
	local overheal = (ctx.attr == MDM.attributes.heal and ctx.sub == 3)
	local total = overheal and (actor.totalover or 0) or (actor.total or 0)
	local spells, pets = {}, {}
	-- who was overhealed: the spells keep it (the parser fills each spell's targets_overheal; the
	-- actor has no such map), summed here along the way
	local overTargets = overheal and {} or nil
	for id, sp in pairs(actor.spells._ActorTable) do
		local v = overheal and (sp.overheal or 0) or (sp.total or 0)
		if (overTargets) then
			for tname, amt in pairs(sp.targets_overheal or {}) do overTargets[tname] = (overTargets[tname] or 0) + amt end
		end
		if (v > 0) then
			local nm = sp.nome or env.spellName(id)
			if (sp.petName) then
				nm = nm .. " (" .. sp.petName .. ")"
				pets[sp.petName] = (pets[sp.petName] or 0) + v
			end
			spells[#spells + 1] = {name = nm, icon = env.spellIcon(id), value = v}
		end
	end
	env.push(block(1, L.TIP_SPELLS, spells, total, env.limit(1), env.fmtAmount))
	local targets = {}
	local byTarget = overTargets or actor.targets
	for tname, amt in pairs(byTarget or {}) do
		if (amt and amt > 0) then targets[#targets + 1] = {name = tname, value = amt} end
	end
	env.push(block(2, L.TIP_TARGETS, targets, total, env.limit(2), env.fmtAmount))
	local petList = {}
	for petName, v in pairs(pets) do petList[#petList + 1] = {name = petName, value = v} end
	env.push(block(3, L.TIP_PETS, petList, total, env.limit(3), env.fmtAmount))
	-- the Valor split (the option on; damage and DPS): what the bar's two segments are — the actor's
	-- own damage and who gave the rest, and / or whom this actor's own Valor gave theirs. The shares
	-- are of the bar's length (total + given), as the bar draws them.
	if (MDM.valorSplit and ctx.attr == MDM.attributes.damage and (ctx.sub == 1 or ctx.sub == 2)) then
		local recv, given = actor.valor_recv or 0, actor.valor_given or 0
		if (recv > 0 or given > 0) then
			local base, rows = actor.total or 0, {}
			if (recv > 0) then
				rows[#rows + 1] = {name = L.TIP_VALOR_OWN, value = base - recv}
				for who, v in pairs(actor.valor_from or {}) do
					rows[#rows + 1] = {name = string.format(L.TIP_VALOR_FROM, who), value = v}
				end
			end
			for who, v in pairs(actor.valor_to or {}) do
				rows[#rows + 1] = {name = string.format(L.TIP_VALOR_TO, who), value = v}
			end
			env.push(block(4, L.TIP_VALOR, rows, base + given, env.limit(4), env.fmtAmount))
		end
	end
end

-- ctx: actor, combat, attr, sub, time (the fight's length, for the rate modes), expand = {b, b, b},
-- spellName(id), spellIcon(id). Returns the blocks, first to last; an empty block is left out.
function MDM.BuildTipBlocks(ctx)
	local attr, sub = ctx.attr, ctx.sub
	local A = MDM.attributes
	local expand = ctx.expand or {}
	local isRate = (sub == 2 and (attr == A.damage or attr == A.heal))
	local time = ctx.time or 0
	local amountTitle = isRate and ((attr == A.heal) and L.TIP_HPS or L.TIP_DPS) or L.TIP_AMOUNT
	local env = {out = {}}
	env.spellName = ctx.spellName or function(id) return tostring(id) end
	env.spellIcon = ctx.spellIcon or function(_) return nil end
	function env.limit(n) return expand[n] and MDM.TIP_FULL[n] or MDM.TIP_COMPACT[n] end
	function env.fmtAmount(v)
		if (isRate) then return (time > 0) and MDM.FormatNumber(v / time) or "" end
		return MDM.FormatNumber(v)
	end
	function env.push(b)
		if (#b.rows > 0) then
			b.amountTitle = amountTitle
			env.out[#env.out + 1] = b
		end
	end
	if (attr == A.misc) then
		deathBlocks(ctx, env)
	elseif ((attr == A.damage and (sub == 3 or sub == 5)) or (attr == A.heal and sub == 4)) then
		takenBlocks(ctx, env)
	elseif (attr == A.damage and sub == 4) then
		friendlyFireBlocks(ctx, env)
	else
		doneBlocks(ctx, env)
	end
	return env.out
end
