-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: tests/core/test_packcache.lua
-- The overall packed with reuse (MDM.PackCombat(combat, nameOf, true)) must restore to exactly what
-- a fresh pack restores to — after plain merges, after the ceilings pruned enemies and forgot their
-- names, after the death recaps were trimmed, and on an overall read back from a config. And it must
-- actually reuse: only the actors the last merge touched are packed again.
-- Run from repo root:  luajit tests/core/test_packcache.lua

local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile(C .. "class_spelldamage.lua")
dofile(C .. "class_spellhealing.lua")
dofile(C .. "container_spells.lua")
dofile(C .. "class_damage.lua")
dofile(C .. "class_heal.lua")
dofile(C .. "class_misc.lua")
dofile(C .. "container_actors.lua")
dofile(C .. "class_combat.lua")
dofile(C .. "merge.lua")
dofile("Scripts/core/persist.lua")
dofile("Scripts/core/fightdetail.lua")
dofile("Scripts/core/pack.lua")

local MDM = _G.MDM
MDM.GetOrderNumber = function() return 0 end

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-58s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-58s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- the first path at which two values differ, or nil when they are the same all the way down
local function diff(a, b, path)
	path = path or "combat"
	if (type(a) ~= type(b)) then return path .. ": " .. type(a) .. " vs " .. type(b) end
	if (type(a) ~= "table") then
		if (a ~= b) then return path .. ": " .. tostring(a) .. " vs " .. tostring(b) end
		return nil
	end
	for k, v in pairs(a) do
		local d = diff(v, b[k], path .. "." .. tostring(k))
		if (d) then return d end
	end
	for k in pairs(b) do
		if (a[k] == nil) then return path .. "." .. tostring(k) .. ": nil vs " .. tostring(b[k]) end
	end
	return nil
end

--------------------------------------------------------------------------------
-- fights to merge: `seed` picks the boss and which of sixty names show up, so fights overlap in
-- actors the way an evening's pulls do
--------------------------------------------------------------------------------
local function newFight(seed, nActors, nSpells, deaths)
	local c = MDM:NewCombat(false)
	c:SetStartTime(0)
	local boss = "Boss" .. seed
	for i = 1, nActors do
		local name = "Actor" .. ((seed * 7 + i) % 60)
		local a = c:DamageContainer():GetOrCreateActor(nil, name, nil, true)
		a.total = 1000 * i + seed
		a.damage_taken = 100 * i
		a.grupo = (i <= 5)
		a.classe = (i % 2 == 0) and "WARRIOR" or "MAGE"
		a.start_time, a.end_time = 0, 60 + i
		a.targets[boss] = a.total
		for s = 1, nSpells do
			local sp = a.spells:GetOrCreateSpell("Spell" .. s .. "|ENUM_SubElement_FIRE", true)
			sp.total, sp.counter = (a.total / nSpells), 10 + s
			sp.n_amt, sp.n_total, sp.n_min, sp.n_max = 8, a.total / nSpells, 50 + s, 500 + s
			sp.targets[boss] = sp.total
			sp.school = "ENUM_SubElement_FIRE"
		end
		-- the boss hit this one back
		local b = c:DamageContainer():GetOrCreateActor(nil, boss, nil, true)
		b.total = (b.total or 0) + 100 * i
		b.targets[name] = (b.targets[name] or 0) + 100 * i
		local bs = b.spells:GetOrCreateSpell("Cleave|ENUM_SubElement_PHYSICAL", true)
		bs.total, bs.counter = bs.total + 100 * i, bs.counter + 1
		bs.targets[name] = (bs.targets[name] or 0) + 100 * i
	end
	-- a healer
	local h = c[2]:GetOrCreateActor(nil, "Healer" .. (seed % 3), nil, true)
	h.total, h.totalover, h.grupo, h.classe = 5000 + seed, 300, true, "PRIEST"
	h.targets["Actor" .. ((seed * 7 + 1) % 60)] = 5000 + seed
	local hs = h.spells:GetOrCreateSpell("Heal", true)
	hs.total, hs.counter, hs.overheal = 5000 + seed, 20, 300
	hs.targets["Actor" .. ((seed * 7 + 1) % 60)] = 5000 + seed
	-- deaths, with recaps
	for d = 1, deaths or 0 do
		local name = "Actor" .. ((seed * 7 + d) % 60)
		local m = c[4]:GetOrCreateActor(nil, name, nil, true)
		m.dead = (m.dead or 0) + 1
		m.deathLog = m.deathLog or {}
		m.deathLog[#m.deathLog + 1] = {tMs = 40000 + d * 1000, tFight = 40 + d, buffs = {{name = "Proc"}},
			events = {{tMs = 39000 + d * 1000, kind = "dmg", amount = 900, source = boss, ability = "Cleave", spellId = "Cleave|ENUM_SubElement_PHYSICAL", hp = 10},
				{tMs = 40000 + d * 1000, kind = "dmg", amount = 1200, source = boss, ability = "Cleave", lethal = true, hp = 0}}}
	end
	c:SetEndTime(90)
	c.totals[1], c.totals[2] = 50000 + seed, 5000 + seed
	c.timeline = {{[0] = 500, [10] = 700, [89] = 300}, {[5] = 200}}
	c.buff_uptime = {["Actor" .. ((seed * 7 + 2) % 60)] = {Proc = {ms = 12000, count = 3, icon = "tex1"}}}
	c.contra = boss
	return c
end

local function restoredFromReuse(overall) return MDM.RestoreRows(MDM.PackCombat(overall, nil, true)) end
local function restoredFresh(overall) return MDM.RestoreRows(MDM.PackCombat(overall, nil, false)) end
local function actorCount(overall) return #overall[1]._ActorTable + #overall[2]._ActorTable + #overall[4]._ActorTable end

--------------------------------------------------------------------------------
print("== three pulls, packed after each; the fourth pack reuses what the fourth pull left alone ==")
do
	local overall = MDM:NewCombat(false)
	for seed = 1, 3 do
		overall:Merge(newFight(seed, 20, 4, 2))
		MDM.PackCombat(overall, nil, true)
	end
	local before = actorCount(overall)
	overall:Merge(newFight(4, 3, 4, 0))   -- three actors and the boss, the healer: five touched, one or two new
	local cached, fresh = restoredFromReuse(overall), restoredFresh(overall)
	local packed, reused = MDM.PackCombatStats()
	-- the stats are the FRESH pack's now (it ran last); run the reused one again for its stats
	MDM.PackCombat(overall, nil, true)
	local p2, r2 = MDM.PackCombatStats()
	eq("the overall restored from the reused pack is the fresh one", diff(cached, fresh), nil)
	eq("the fresh pack packed every actor", packed, actorCount(overall))
	eq("...and reused none", reused, 0)
	eq("the reused pack right after it packed nothing", p2, 0)
	eq("...and reused every actor", r2, actorCount(overall))
	-- the fourth pull's touch: pack with reuse, merge a small fight, pack again
	overall:Merge(newFight(5, 2, 4, 0))   -- 2 actors + boss (damage), 1 healer: at most 4 packed, plus any born
	MDM.PackCombat(overall, nil, true)
	local p3, r3 = MDM.PackCombatStats()
	eq("after a small pull only the touched actors are packed", p3 <= 4 + 3, true)
	eq("...the rest are reused", r3, actorCount(overall) - p3)
	eq("the overall grew (new names joined)", actorCount(overall) >= before, true)
	eq("...and still restores to the fresh pack", diff(restoredFromReuse(overall), restoredFresh(overall)), nil)
end

--------------------------------------------------------------------------------
print("== the ceilings: three hundred strangers pruned to two hundred, their names forgotten ==")
do
	local overall = MDM:NewCombat(false)
	overall:Merge(newFight(1, 20, 2, 0))
	MDM.PackCombat(overall, nil, true)
	-- a fight against 300 distinct mobs the group hit: the overall prunes to OVERALL_ENEMIES_MAX
	local mobs = MDM:NewCombat(false)
	mobs:SetStartTime(0)
	local hero = mobs:DamageContainer():GetOrCreateActor(nil, "Actor1", nil, true)
	hero.total, hero.grupo, hero.classe = 1, true, "MAGE"
	local spell = hero.spells:GetOrCreateSpell("Bolt|ENUM_SubElement_FIRE", true)
	for m = 1, 300 do
		local mob = mobs:DamageContainer():GetOrCreateActor(nil, "Mob" .. m, nil, true)
		mob.total = m
		mob.targets["Actor1"] = m
		hero.total = hero.total + m * 2
		hero.targets["Mob" .. m] = m * 2
		spell.total, spell.counter = spell.total + m * 2, spell.counter + 1
		spell.targets["Mob" .. m] = m * 2
	end
	mobs:SetEndTime(600)
	mobs.totals[1] = hero.total
	overall:Merge(mobs)
	eq("the strangers were pruned", #overall[1]._ActorTable <= MDM.OVERALL_ENEMIES_MAX + 25, true)
	eq("after the pruning the reused pack restores to the fresh one", diff(restoredFromReuse(overall), restoredFresh(overall)), nil)
	-- the dict kept the pruned names; the section is bigger by those names alone
	local reusedBytes = MDM.CfgBytes({combat = MDM.PackCombat(overall, nil, true)})
	local freshBytes = MDM.CfgBytes({combat = MDM.PackCombat(overall, nil, false)})
	print(string.format("  · the section: %d bytes fresh, %d with the pruned names still listed", freshBytes, reusedBytes))
	eq("the stale names cost less than a tenth of the section", reusedBytes < freshBytes * 1.1, true)
	-- and from here on the cache works again: one more small pull touches few
	MDM.PackCombat(overall, nil, true)
	overall:Merge(newFight(6, 1, 1, 0))
	MDM.PackCombat(overall, nil, true)
	local p, r = MDM.PackCombatStats()
	eq("the next small pull packs few", p <= 5, true)
	eq("...and reuses the two hundred", r >= 200, true)
end

--------------------------------------------------------------------------------
print("== the death recaps trimmed to the newest thirty ==")
do
	local overall = MDM:NewCombat(false)
	for seed = 1, 20 do
		overall:Merge(newFight(seed, 6, 1, 2))   -- 40 deaths in all: the ceiling is 30
		MDM.PackCombat(overall, nil, true)
	end
	local deaths = 0
	for _, a in ipairs(overall[4]._ActorTable) do deaths = deaths + #(a.deathLog or {}) end
	eq("thirty recaps kept", deaths, MDM.OVERALL_DEATHS_MAX)
	eq("the reused pack restores to the fresh one", diff(restoredFromReuse(overall), restoredFresh(overall)), nil)
end

--------------------------------------------------------------------------------
print("== an overall read back from the config, merged into, packed with reuse ==")
do
	local overall = MDM:NewCombat(false)
	for seed = 1, 3 do overall:Merge(newFight(seed, 10, 3, 1)) end
	local restored = MDM.RestoreRows(MDM.PackCombat(overall, nil, true))
	MDM.TrimOverall(restored)   -- as Init does at load
	MDM.PackCombat(restored, nil, true)
	restored:Merge(newFight(4, 10, 3, 1))
	eq("restored, merged, reused: the fresh pack's twin", diff(restoredFromReuse(restored), restoredFresh(restored)), nil)
	-- and a fight packed WITHOUT reuse keeps no record on the combat
	local fight = newFight(9, 5, 2, 1)
	MDM.PackCombat(fight, nil)
	eq("a fight packed once carries no change record", fight._packDirty, nil)
end

--------------------------------------------------------------------------------
print("== the saved player graph uses the same skill keys as the actor rows ==")
do
	local fight = MDM:NewCombat(false)
	fight.timeline = {{[250] = 100}, {[250] = 20}}
	fight.timelineGroupOnly = true
	fight.detail = MDM.FightDetail.new()
	local id, skill = newproxy(), newproxy()
	local player = fight[1]:GetOrCreateActor(id, "Hero", nil, true)
	local damage = player.spells:GetOrCreateSpell(skill, true)
	damage.nome, damage.petName = "Event name", "Pet"
	local healer = fight[2]:GetOrCreateActor(id, "Hero", nil, true)
	healer.spells:GetOrCreateSpell(skill, true).nome = "Healing name"
	MDM.FightDetail.record(fight.detail, "Hero", 1, 250, skill, 100)
	MDM.FightDetail.record(fight.detail, "Hero", 2, 250, skill, 20)
	local packed = MDM.PackCombat(fight, function() return "Resolver name" end)
	local restored = MDM.RestoreCombat(packed)
	local detail = restored.detail.players.Hero
	eq("saved graph groups two seconds for this span", restored.detail.step, 2)
	eq("damage graph shares the restored key", detail[1]["Event name"] and detail[1]["Event name"][125], 100)
	eq("healing graph uses the healing actor key", detail[2]["Healing name"] and detail[2]["Healing name"][125], 20)
	eq("damage spell retains the pet name", restored:GetActor(1, "Hero").spells._ActorTable["Event name"].petName, "Pet")
	eq("group-only graph remains marked on restore", restored.timelineGroupOnly, true)
	fight.timelineGroupOnly = nil
	eq("an existing graph lacks group-only provenance", MDM.RestoreCombat(MDM.PackCombat(fight)).timelineGroupOnly, nil)
end

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
