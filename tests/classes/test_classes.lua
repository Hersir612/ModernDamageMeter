-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the ported Details! data model (classes/). Run from repo root:
--   luajit tests/classes/test_classes.lua
-- Builds a combat, feeds it a synthetic stream of hits and heals through the REAL ported
-- classes (containers, actors, spell tables, :Add, GetCombatTime,
-- ContainerRefreshDps/Hps), and asserts the aggregates + DPS/HPS.

local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile(C .. "class_spelldamage.lua")
dofile(C .. "class_spellhealing.lua")
dofile(C .. "container_spells.lua")
dofile(C .. "class_damage.lua")
dofile(C .. "class_heal.lua")     -- after class_damage (shares Tempo)
dofile(C .. "class_misc.lua")     -- after class_damage (shares Tempo)
dofile(C .. "container_actors.lua")
dofile(C .. "class_combat.lua")

local MDM = _G.MDM
-- deterministic for exact asserts: no sort tiebreaker, fixed clock
MDM.GetOrderNumber = function() return 0 end
local clock = 0
MDM.GetTime = function() return clock end

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-30s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-30s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- mini-parser: the actor/spell accumulation Details!'s parser (and our ingest) performs
local function feedDamage(combat, e)
	local dmg = combat:DamageContainer()
	local src = dmg:GetOrCreateActor(e.source, e.sourceName, nil, true)
	src.grupo = true
	src.total = src.total + e.amount
	src.total_without_pet = src.total_without_pet + e.amount
	src.targets[e.targetName] = (src.targets[e.targetName] or 0) + e.amount
	-- spell tables are plain (serializable); Add is the class function with the spell as self
	local spell = src.spells:GetOrCreateSpell(e.spellId, true, e.token)
	MDM.spellDamageClass.Add(spell, e.target, e.targetName, nil, e.amount, e.sourceName, e.resisted, e.blocked, e.absorbed, e.crit, e.glancing, e.token)
	local tgt = dmg:GetOrCreateActor(e.target, e.targetName, nil, true)
	tgt.damage_taken = tgt.damage_taken + e.amount
	combat.totals[1] = combat.totals[1] + e.amount
end

local function feedHeal(combat, e)
	local heal = combat:HealContainer()
	local src = heal:GetOrCreateActor(e.healer, e.healerName, nil, true)
	src.grupo = true
	src.total = src.total + e.effective
	src.totalover = src.totalover + e.over
	src.targets[e.targetName] = (src.targets[e.targetName] or 0) + e.effective
	local spell = src.spells:GetOrCreateSpell(e.spellId, true)
	MDM.spellHealClass.Add(spell, e.target, e.targetName, nil, e.effective, e.healerName, e.absorbed, e.crit, e.over)
	local tgt = heal:GetOrCreateActor(e.target, e.targetName, nil, true)
	tgt.healing_taken = tgt.healing_taken + e.effective
	combat.totals[2] = combat.totals[2] + e.effective
end

--------------------------------------------------------------------------------
print("== feed synthetic combat through the real classes ==")
clock = 0
local combat = MDM:NewCombat(true)   -- start_time = 0

feedDamage(combat, {source=1, sourceName="Hero", target=50, targetName="Boss", amount=1000, spellId=100})
feedDamage(combat, {source=1, sourceName="Hero", target=50, targetName="Boss", amount=2000, spellId=100, crit=true})
feedDamage(combat, {source=1, sourceName="Hero", target=50, targetName="Boss", amount=500,  spellId=1})    -- melee
feedDamage(combat, {source=1, sourceName="Hero", target=51, targetName="Add",  amount=1500, spellId=100})

feedHeal(combat, {healer=2, healerName="Medic", target=1, targetName="Hero", effective=800,  over=0,   spellId=200})
feedHeal(combat, {healer=2, healerName="Medic", target=1, targetName="Hero", effective=1000, over=200, spellId=200, crit=true})
feedHeal(combat, {healer=2, healerName="Medic", target=1, targetName="Hero", effective=0,    over=500, spellId=200})

combat:SetEndTime(3.5)   -- trim to last hit

--------------------------------------------------------------------------------
print("damage:")
local hero = combat:DamageContainer():GetActor(1)
eq("hero.total", hero.total, 5000)
eq("hero.tipo (damage=1)", hero.tipo, 1)
eq("hero.targets.Boss", hero.targets["Boss"], 3500)
eq("hero.targets.Add", hero.targets["Add"], 1500)
local s100 = hero.spells:GetSpell(100)
eq("spell100.total", s100.total, 4500)
eq("spell100.counter", s100.counter, 3)
eq("spell100.n_amt", s100.n_amt, 2)
eq("spell100.n_total", s100.n_total, 2500)
eq("spell100.n_min", s100.n_min, 1000)
eq("spell100.n_max", s100.n_max, 1500)
eq("spell100.c_amt", s100.c_amt, 1)
eq("spell100.c_total", s100.c_total, 2000)
eq("spell100.targets.Boss", s100.targets["Boss"], 3000)
eq("melee(spell1).total", hero.spells:GetSpell(1).total, 500)
eq("boss.damage_taken", combat:DamageContainer():GetActor(50).damage_taken, 3500)
eq("add.damage_taken", combat:DamageContainer():GetActor(51).damage_taken, 1500)
eq("combat.totals[1]", combat.totals[1], 5000)

print("heal:")
local medic = combat:HealContainer():GetActor(2)
eq("medic.total(effective)", medic.total, 1800)
eq("medic.tipo (heal=2)", medic.tipo, 2)
eq("medic.totalover", medic.totalover, 700)
eq("medic.targets.Hero", medic.targets["Hero"], 1800)
local s200 = medic.spells:GetSpell(200)
eq("spell200.total", s200.total, 1800)
eq("spell200.counter", s200.counter, 3)
eq("spell200.c_amt", s200.c_amt, 1)
eq("spell200.c_total", s200.c_total, 1000)
eq("spell200.n_amt", s200.n_amt, 2)
eq("spell200.overheal", s200.overheal, 700)
eq("hero.healing_taken", combat:HealContainer():GetActor(1).healing_taken, 1800)
eq("combat.totals[2]", combat.totals[2], 1800)

print("time + dps/hps:")
eq("GetCombatTime", combat:GetCombatTime(), 3.5)
local dps, hps = combat:RefreshAmounts()
eq("hero.last_dps", hero.last_dps, 5000 / 3.5)
eq("medic.last_hps", medic.last_hps, 1800 / 3.5)
eq("raid dps total", dps, 5000 / 3.5)   -- only Hero deals
eq("raid hps total", hps, 1800 / 3.5)   -- only Medic heals
local _, _, divisor = combat:RefreshAmounts()
eq("RefreshAmounts hands back the divisor", divisor, 3.5)
-- an OPEN fight takes the caller's clock instead of reading its own (one engine call per redraw)
local live = MDM:NewCombat(true)
live:SetStartTime(10)
eq("open fight, the caller's clock", live:GetCombatTime(13.5), 3.5)
eq("...through RefreshAmounts too", select(3, live:RefreshAmounts(13.5)), 3.5)
eq("a closed fight ignores it", combat:GetCombatTime(99), 3.5)

--------------------------------------------------------------------------------
print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
