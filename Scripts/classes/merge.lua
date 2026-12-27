-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: classes/merge.lua
-- Combat merging — the overall/cumulative segment. combatClass:Merge(source) sums a finished
-- fight into a destination combat (actors, per-spell breakdowns, targets, combat totals, and
-- accumulated time), so the meter can show "everything so far". (Details! merges fights into
-- tabela_overall the same way.) Load after class_combat.

local MDM = _G.MDM

-- min/max merge helpers (mins are 0 when unset)
local function mergeMin(d, s) if (d == 0) then return s elseif (s == 0) then return d elseif (s < d) then return s end return d end
local function mergeMax(d, s) return (s > d) and s or d end

-- The overall is packed for the config after every fight (core/pack.lua), and most of its actors
-- took no part in that fight: the pack keeps the string it wrote for an actor and reuses it while
-- the actor is untouched. This is where an actor is touched. combat._packDirty is the pack's set:
-- nil until the pack has written this combat once with reuse (nothing to mark until then —
-- everything is packed fresh), the actors changed since afterwards.
local function touched(combat, actor)
	local dirty = combat._packDirty
	if (dirty) then dirty[actor] = true end
end

local MITIGATION_SUMS = {
	"blk_amt", "blk_dmg", "par_amt", "par_dmg", "res_amt", "res_dmg", "bar_amt", "bar_dmg",
	"abs_amt", "abs_dmg", "mul_dmg", "mit_amt", "mit_total", "MISS", "DODGE",
}

local function mergeDamageSpell(dest, src)
	dest.total = dest.total + src.total
	dest.counter = dest.counter + src.counter
	dest.n_amt = dest.n_amt + src.n_amt; dest.n_total = dest.n_total + src.n_total
	dest.n_min = mergeMin(dest.n_min, src.n_min); dest.n_max = mergeMax(dest.n_max, src.n_max)
	dest.c_amt = dest.c_amt + src.c_amt; dest.c_total = dest.c_total + src.c_total
	dest.c_min = mergeMin(dest.c_min, src.c_min); dest.c_max = mergeMax(dest.c_max, src.c_max)
	dest.g_amt = dest.g_amt + src.g_amt; dest.g_dmg = dest.g_dmg + src.g_dmg
	if ((src.g_sample or 0) > 0) then
		if ((dest.g_sample or 0) == 0 or src.g_min < dest.g_min) then dest.g_min = src.g_min end
		dest.g_max = math.max(dest.g_max or 0, src.g_max or 0)
		dest.g_sample = (dest.g_sample or 0) + src.g_sample
	end
	dest.r_amt = dest.r_amt + src.r_amt; dest.r_dmg = dest.r_dmg + src.r_dmg
	dest.b_amt = dest.b_amt + src.b_amt; dest.b_dmg = dest.b_dmg + src.b_dmg
	dest.a_amt = dest.a_amt + src.a_amt; dest.a_dmg = dest.a_dmg + src.a_dmg
	-- the per-kind defence split and the misses (MDM additions). nil-safe on BOTH sides: a fight
	-- restored from a config written before they existed carries none of them.
	for i = 1, #MITIGATION_SUMS do
		local k = MITIGATION_SUMS[i]
		dest[k] = (dest[k] or 0) + (src[k] or 0)
	end
	dest.mit_min = mergeMin(dest.mit_min or 0, src.mit_min or 0)
	dest.mit_max = mergeMax(dest.mit_max or 0, src.mit_max or 0)
	for t, v in pairs(src.targets) do dest.targets[t] = (dest.targets[t] or 0) + v end
end

local function mergeHealSpell(dest, src)
	dest.total = dest.total + src.total
	dest.counter = dest.counter + src.counter
	dest.overheal = dest.overheal + src.overheal
	dest.absorbed = dest.absorbed + src.absorbed
	dest.totalabsorb = dest.totalabsorb + src.totalabsorb
	dest.totaldenied = (dest.totaldenied or 0) + (src.totaldenied or 0)
	dest.wounds = (dest.wounds or 0) + (src.wounds or 0)
	dest.n_amt = dest.n_amt + src.n_amt; dest.n_total = dest.n_total + src.n_total
	dest.n_min = mergeMin(dest.n_min, src.n_min); dest.n_max = mergeMax(dest.n_max, src.n_max)
	dest.c_amt = dest.c_amt + src.c_amt; dest.c_total = dest.c_total + src.c_total
	dest.c_min = mergeMin(dest.c_min, src.c_min); dest.c_max = mergeMax(dest.c_max, src.c_max)
	for t, v in pairs(src.targets) do dest.targets[t] = (dest.targets[t] or 0) + v end
	-- who was overhealed rides along (the tooltip's Targets block in the Overhealing mode). It lives
	-- in memory only: the pack does not write it, so an overall restored after a relog has none
	-- (targets_absorbs, which nothing reads, stays behind)
	for t, v in pairs(src.targets_overheal or {}) do dest.targets_overheal[t] = (dest.targets_overheal[t] or 0) + v end
end

-- nameOf: the spell-name resolver the pack names an engine id with (nil: the event's name alone)
local function mergeSpells(destActor, srcActor, isHeal, nameOf)
	local destTable = destActor.spells._ActorTable
	for spellId, srcSpell in pairs(srcActor.spells._ActorTable) do
		-- An overall restored after a relog keys its spells by NAME (an engine id cannot be saved), a
		-- live fight by id. A live spell the overall does not hold by id takes over the restored row
		-- saved under the key the pack gives it: one row, with its id — and so its icon and tooltip —
		-- back, instead of a second row of the same name for the rest of the session.
		local t = type(spellId)
		if (t ~= "string" and t ~= "number" and destTable[spellId] == nil) then
			local key = MDM.SpellPackKey(spellId, srcSpell.nome, nameOf)
			local restored = destTable[key]
			if (restored ~= nil) then
				destTable[key], destTable[spellId] = nil, restored
				restored.id = spellId
			end
		end
		local destSpell = destActor.spells:GetOrCreateSpell(spellId, true)
		-- what the spell IS travels with it: on the overall an ability used to lose its school (the
		-- row's colour), its event-carried name and the pet that cast it
		if (destSpell.school == nil) then destSpell.school = srcSpell.school end
		if (destSpell.nome == nil) then destSpell.nome = srcSpell.nome end
		if (destSpell.petName == nil) then destSpell.petName = srcSpell.petName end
		if (isHeal) then mergeHealSpell(destSpell, srcSpell) else mergeDamageSpell(destSpell, srcSpell) end
	end
end

local function mergeDamageActor(dest, src, nameOf)
	dest.total = dest.total + src.total
	dest.total_without_pet = dest.total_without_pet + src.total_without_pet
	dest.totalabsorbed = (dest.totalabsorbed or 0) + (src.totalabsorbed or 0)   -- the Shields mode
	for t, v in pairs(src.targets) do dest.targets[t] = (dest.targets[t] or 0) + v end
	-- (damage_from — who hit this actor — is likewise written by the parser and read by nobody)
	-- friendly fire has its own budget (the parser keeps it out of total/spells/combat totals),
	-- so it needs its own merge or the Friendly Fire mode reads empty on the overall segment
	dest.friendlyfire_total = (dest.friendlyfire_total or 0) + (src.friendlyfire_total or 0)
	for friend, t in pairs(src.friendlyfire or {}) do
		local d = dest.friendlyfire[friend]
		if (not d) then d = {total = 0, spells = {}}; dest.friendlyfire[friend] = d end
		d.total = d.total + (t.total or 0)
		for spellId, amount in pairs(t.spells or {}) do
			local name = t.spellNames and t.spellNames[spellId]
			local key = MDM.SpellPackKey(spellId, name, nameOf)
			if (key ~= spellId and d.spells[key]) then
				amount = amount + d.spells[key]
				d.spells[key] = nil
			end
			MDM.damageClass.AddFriendlySpell(d, spellId, amount, name)
		end
	end
	-- the Valor split: the shares and the two name maps (a fight restored from before the split
	-- has none of them)
	dest.valor_recv = (dest.valor_recv or 0) + (src.valor_recv or 0)
	dest.valor_given = (dest.valor_given or 0) + (src.valor_given or 0)
	if (src.valor_from) then
		local d = dest.valor_from or {}
		dest.valor_from = d
		for who, v in pairs(src.valor_from) do d[who] = (d[who] or 0) + v end
	end
	if (src.valor_to) then
		local d = dest.valor_to or {}
		dest.valor_to = d
		for who, v in pairs(src.valor_to) do d[who] = (d[who] or 0) + v end
	end
	mergeSpells(dest, src, false, nameOf)
end

-- deaths live on the MISC container's actor (dead counter + the recap snapshots), which the
-- overall never received — so the Deaths mode and the Death tab were blank on "Overall".
local function mergeMiscActor(dest, src)
	dest.dead = (dest.dead or 0) + (src.dead or 0)
	if (src.deathLog) then
		dest.deathLog = dest.deathLog or {}
		-- the source fight is frozen once merged, so the recap entries are shared, not copied
		for _, entry in ipairs(src.deathLog) do dest.deathLog[#dest.deathLog + 1] = entry end
	end
end

local function mergeHealActor(dest, src, nameOf)
	dest.total = dest.total + src.total
	dest.totalover = dest.totalover + src.totalover
	dest.totalabsorb = dest.totalabsorb + src.totalabsorb
	for t, v in pairs(src.targets) do dest.targets[t] = (dest.targets[t] or 0) + v end
	mergeSpells(dest, src, true, nameOf)
end

-- Old saves may still contain fractional ordering seeds. An actual spell
-- application counts even with zero totals (miss, dodge, full mitigation).
local function hasAmount(...)
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if (type(v) == "number" and v >= 1) then return true end
	end
	return false
end

--------------------------------------------------------------------------------
-- the overall's ceilings
--------------------------------------------------------------------------------
-- A fight is bounded by its own length. The overall is not: it is every fight laid end to end, and
-- it is saved to the config and restored at the next login, so without ceilings it carried an actor
-- for every mob name the character ever met, a graph bucket for every second ever fought and the
-- recap of every death — and the cost of saving it grew with all three. Totals are never trimmed;
-- what is trimmed is the DETAIL nobody can read at that scale anyway.
MDM.OVERALL_DEATHS_MAX = 30       -- death recaps kept (the newest; the Deaths counters stay whole)
MDM.OVERALL_GRAPH_BUCKETS = 144   -- graph buckets per series (the Graph tab draws 36 columns: four to a column is plenty)
MDM.OVERALL_ENEMIES_MAX = 200     -- non-group actors kept per container, by amount
local ENEMIES_SLACK = 50          -- pruned back to the cap only when this far over it

-- Death recaps: keep the newest OVERALL_DEATHS_MAX across all actors. The recap entries are shared
-- with the fight they came from (see mergeMiscActor), and `ord` — the order they reached the
-- overall in — is stamped on the entry itself, so the order survives a save and a restore.
local function trimDeaths(overall)
	local all, maxOrd = {}, 0
	for _, a in ipairs(overall[4]._ActorTable) do
		for _, entry in ipairs(a.deathLog or {}) do
			all[#all + 1] = entry
			if ((entry.ord or 0) > maxOrd) then maxOrd = entry.ord end
		end
	end
	for _, entry in ipairs(all) do
		if (not entry.ord) then maxOrd = maxOrd + 1; entry.ord = maxOrd end
	end
	if (#all <= MDM.OVERALL_DEATHS_MAX) then return end
	table.sort(all, function(x, y) return x.ord < y.ord end)
	local oldest = all[#all - MDM.OVERALL_DEATHS_MAX].ord   -- everything up to this one goes
	for _, a in ipairs(overall[4]._ActorTable) do
		if (a.deathLog) then
			local kept = {}
			for _, entry in ipairs(a.deathLog) do
				if (entry.ord > oldest) then kept[#kept + 1] = entry end
			end
			if (#kept ~= #a.deathLog) then touched(overall, a) end
			a.deathLog = kept
		end
	end
end

-- The graph: a bucket is `timelineStep` seconds wide (1 for a fight). When a series would outgrow
-- OVERALL_GRAPH_BUCKETS, neighbouring buckets are summed in pairs and the step doubles — both
-- series together, they share the step. The curve keeps its shape and its area.
-- Returns the folded timeline and its step. The timeline handed in is never changed: a fold builds
-- new series (so a fight can be folded for saving while it stays whole in memory), and one that
-- already fits comes back as it is.
function MDM.FoldTimeline(tl, step, maxBuckets)
	if (type(tl) ~= "table") then return nil, step end
	local function lastBucket()
		local last = -1
		for i = 1, 2 do
			for b in pairs(tl[i] or {}) do if (b > last) then last = b end end
		end
		return last
	end
	while (lastBucket() >= maxBuckets) do
		local folded = {}
		for i = 1, 2 do
			local series = {}
			for b, v in pairs(tl[i] or {}) do
				local nb = math.floor(b / 2)
				series[nb] = (series[nb] or 0) + v
			end
			folded[i] = series
		end
		tl, step = folded, step * 2
	end
	return tl, step
end
local function foldTimeline(overall)
	if (not overall.timeline) then return end
	local tl, step = MDM.FoldTimeline(overall.timeline, overall.timelineStep or 1, MDM.OVERALL_GRAPH_BUCKETS)
	if (tl ~= overall.timeline) then overall.timeline, overall.timelineStep = tl, step end
end

-- Enemies: group members are always kept; of everyone else, the OVERALL_ENEMIES_MAX with the
-- largest amounts. `weigh` reads the amount a row could be built from. Returns the names dropped.
local function pruneEnemies(container, weigh, gone)
	local actors = container._ActorTable
	local strangers = {}
	for _, a in ipairs(actors) do
		if (not a.grupo) then strangers[#strangers + 1] = a end
	end
	if (#strangers <= MDM.OVERALL_ENEMIES_MAX + ENEMIES_SLACK) then return end
	table.sort(strangers, function(x, y) return weigh(x) > weigh(y) end)
	local drop = {}
	for i = MDM.OVERALL_ENEMIES_MAX + 1, #strangers do
		drop[strangers[i]] = true
		if (strangers[i].nome) then gone[strangers[i].nome] = true end
	end
	container._ActorTable, container._NameIndexTable, container._outside = {}, {}, nil
	for _, a in ipairs(actors) do
		if (not drop[a]) then
			container:AppendActor(a)
		end
	end
end
-- ...and the dropped names leave the per-name maps of everyone who stays: a player's targets, who
-- hit them, each spell's targets. Those maps are the same unbounded list seen from the other side —
-- a row per mob name, on every player and under every one of their spells.
local ACTOR_NAME_MAPS = {"targets"}
local SPELL_NAME_MAPS = {"targets", "targets_overheal"}
local function forgetNames(container, gone)
	for _, a in ipairs(container._ActorTable) do
		for _, field in ipairs(ACTOR_NAME_MAPS) do
			local map = a[field]
			if (type(map) == "table") then
				for name in pairs(gone) do map[name] = nil end
			end
		end
		for _, spell in pairs((a.spells and a.spells._ActorTable) or {}) do
			for _, field in ipairs(SPELL_NAME_MAPS) do
				local map = spell[field]
				if (type(map) == "table") then
					for name in pairs(gone) do map[name] = nil end
				end
			end
		end
	end
end
local function damageWeight(a)
	return math.max(a.total or 0, a.damage_taken or 0, a.friendlyfire_total or 0, a.totalabsorbed or 0, a.valor_given or 0)
end
local function healWeight(a)
	return math.max(a.total or 0, a.totalover or 0, a.totalabsorb or 0, a.healing_taken or 0)
end

-- A saved number and its newly available BuffId are the same effect.
-- Reattach anonymous slots only for an unambiguous match on both sides.
local function rebindSavedBuffs(dest, source, slots)
	local matches = {}
	for key, b in pairs(source) do
		if (type(key) == "userdata" and not dest[key]) then
			local lookup = MDM.FightDetail.effectNumber(key) or b.name
			if (slots[lookup]) then matches[lookup] = matches[lookup] == nil and key or false end
		end
	end
	for lookup, key in pairs(matches) do
		local old = slots[lookup]
		if (key) then dest[key], dest[old] = dest[old], nil end
		slots[lookup] = nil
	end
end

-- Incoming remains on the primary row, even when this fight contributed
-- outside abilities. A promotion can move it off an already packed actor.
local function mergeRow(overall, attr, src, field)
	local container = overall[attr]
	local old = container:GetActor(src.nome)
	-- A victim-only outsider needs no extra source when the group
	-- already has a row for that name.
	if (old and old.grupo and not src.grupo and src.total == 0 and not next(src.spells._ActorTable)) then
		old[field] = old[field] + src[field]
		return old
	end
	local dest = container:GetOrCreateActor(nil, src.nome, src.flag_original, true, src.grupo or false)
	local primary = container:GetActor(src.nome)
	if (old and old ~= dest) then touched(overall, old) end
	primary[field] = primary[field] + src[field]
	return dest
end

-- Also used for a single late source whose target was already merged.
function MDM.combatClass:MergeSource(attr, src, nameOf)
	local dest = mergeRow(self, attr, src, attr == 1 and "damage_taken" or "healing_taken")
	if (src.grupo or not dest.grupo) then dest.classe = src.classe end
	if (attr == 1) then mergeDamageActor(dest, src, nameOf)
	else mergeHealActor(dest, src, nameOf) end
	touched(self, dest)
end

-- merge a finished `source` combat into this (overall/cumulative) combat.
-- Overall actors are keyed by NAME (the Details! actor identity): serials are
-- session-scoped (and absent on segments restored from config), names are not.
-- nameOf (optional): the spell-name resolver the pack uses, so a live spell finds the row an overall
-- restored from the config keeps it under (see mergeSpells)
function MDM.combatClass:Merge(source, nameOf)
	for _, srcActor in ipairs(source[1]._ActorTable) do   -- damage
		-- (valor_given: a support whose only mark on the fight is what its buff gave the others)
		if (next(srcActor.spells._ActorTable) or hasAmount(srcActor.total, srcActor.damage_taken, srcActor.friendlyfire_total, srcActor.totalabsorbed, srcActor.valor_given)) then
			self:MergeSource(1, srcActor, nameOf)
		end
	end
	for _, srcActor in ipairs(source[2]._ActorTable) do   -- heal
		if (next(srcActor.spells._ActorTable) or hasAmount(srcActor.total, srcActor.totalover, srcActor.totalabsorb, srcActor.healing_taken)) then
			self:MergeSource(2, srcActor, nameOf)
		end
	end
	for _, srcActor in ipairs(source[4]._ActorTable) do   -- misc (deaths)
		if ((srcActor.dead or 0) > 0) then
			local destActor = self[4]:GetOrCreateActor(nil, srcActor.nome, srcActor.flag_original, true)
			destActor.grupo = srcActor.grupo
			destActor.classe = srcActor.classe
			mergeMiscActor(destActor, srcActor)
			touched(self, destActor)
		end
	end

	self.totals[1] = self.totals[1] + source.totals[1]
	self.totals[2] = self.totals[2] + source.totals[2]

	-- The per-second graph buckets are fight-relative, so they are shifted by the time already
	-- accumulated here — the overall's curve is the fights laid end to end. Read the offset BEFORE
	-- end_time moves below.
	if (source.timeline) then
		local offset = math.floor(self.end_time or 0)
		local step = self.timelineStep or 1          -- seconds per bucket here (see foldTimeline)
		local srcStep = source.timelineStep or 1
		self.timelineGroupOnly = (not self.timeline or self.timelineGroupOnly) and source.timelineGroupOnly or nil
		self.timeline = self.timeline or {{}, {}}
		for i = 1, 2 do
			local src = source.timeline[i]
			if (src) then
				local dst = self.timeline[i] or {}
				self.timeline[i] = dst
				for b, v in pairs(src) do
					local bucket = math.floor((offset + b * srcStep) / step)
					dst[bucket] = (dst[bucket] or 0) + v
				end
			end
		end
		-- (folded to its ceiling by TrimOverall below: FoldTimeline halves until it fits)
	end

	-- Buff uptime uses a resource key (a name in older fights). Summing both keeps the Buffs tab's
	-- percentage honest against the summed fight time below
	if (source.buff_uptime) then
		self.buff_uptime = self.buff_uptime or {}
		for unitName, byBuff in pairs(source.buff_uptime) do
			local d = self.buff_uptime[unitName]
			if (not d) then d = {}; self.buff_uptime[unitName] = d end
			local slots = self._savedBuffKeys and self._savedBuffKeys[unitName]
			if (slots) then
				rebindSavedBuffs(d, byBuff, slots)
				if (not next(slots)) then self._savedBuffKeys[unitName] = nil end
			end
			for key, b in pairs(byBuff) do
				local e = d[key]
				if (not e) then e = {ms = 0, count = 0}; d[key] = e end
				e.name = b.name or e.name
				e.ms = e.ms + (b.ms or 0)
				e.count = e.count + (b.count or 0)
				e.icon = e.icon or b.icon
				e.desc = e.desc or b.desc
			end
		end
	end

	MDM.TrimOverall(self)

	-- accumulate effective time: overall duration = sum of fight durations (start 0, end = sum)
	self.start_time = 0
	self.end_time = (self.end_time or 0) + source:GetCombatTime()
end

-- The ceilings above, applied to an overall as it stands. Merge runs them after every fight; an
-- overall read back from a config written before they existed (or with wider ones) is trimmed once
-- at load instead of waiting for the next fight to end — until then it would be saved, shown and
-- carried at its old size.
function MDM.TrimOverall(overall)
	if (not overall) then return end
	trimDeaths(overall)
	foldTimeline(overall)
	local gone = {}
	pruneEnemies(overall[1], damageWeight, gone)
	pruneEnemies(overall[2], healWeight, gone)
	if (next(gone)) then
		-- a name still kept in the other container is not gone
		for attr = 1, 2 do
			for _, a in ipairs(overall[attr]._ActorTable) do
				if (a.nome) then gone[a.nome] = nil end
			end
		end
		forgetNames(overall[1], gone)
		forgetNames(overall[2], gone)
		-- the name maps of everyone who stays just changed, so every packed string is stale — and
		-- the names dropped would stay in the pack's list of names for good. Start the record over:
		-- the next pack writes everything fresh, with a list that holds only what is still there.
		overall._packDirty = nil
	end
end
