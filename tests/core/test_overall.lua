-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the overall/cumulative segment: two fights merge into a running total.
-- Run from repo root:  luajit Scripts/core/tests/test_overall.lua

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
dofile("Scripts/core/segments.lua")
dofile("Scripts/core/fightdetail.lua")
dofile("Scripts/core/parser.lua")
dofile("tests/locale_boot.lua")   -- L proxy + English catalog (window/Init read L at load)
dofile("Scripts/window/window.lua")
dofile("Scripts/window/tipdata.lua")   -- the bar tooltip's blocks (the overall's overheal targets)
dofile("Scripts/core/persist.lua")
dofile("Scripts/core/pack.lua")
local Engine = dofile("tests/mock/engine_mock.lua")

local MDM = _G.MDM
MDM.GetOrderNumber = function() return 0 end
local Parser = MDM.Parser

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-30s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-30s = %s (want %s)", label, tostring(got), tostring(want))) end
end

local function dmg(p) return "EVENT_UNIT_DAMAGE_RECEIVED", p end
local CS = "EVENT_OBJECT_COMBAT_STATUS_CHANGED"

--------------------------------------------------------------------------------
local engine = Engine.new()
local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3})
parser:SetRoster({[1] = "Hero", [2] = "Ally"})

-- Fight 1: Hero 1000 (spell 100)
parser:SetClock(0);    engine:Fire(CS, {inCombat = true, objectId = 1})
parser:SetClock(1000); engine:Fire(dmg({sourceId=1, targetId=50, amount=1000, spellId=100, sourceName="Hero", targetName="Boss"}))
parser:SetClock(1100); engine:Fire(CS, {inCombat = false, objectId = 1})
parser:Tick(1000); parser:Tick(1000); parser:Tick(1000); parser:Tick(1000)

-- Fight 2: Hero 2000 (spell 100) + Ally 500 (spell 101)
parser:SetClock(5000); engine:Fire(CS, {inCombat = true, objectId = 1})
parser:SetClock(6000); engine:Fire(dmg({sourceId=1, targetId=50, amount=2000, spellId=100, sourceName="Hero", targetName="Boss"}))
parser:SetClock(6000); engine:Fire(dmg({sourceId=2, targetId=50, amount=500, spellId=101, sourceName="Ally", targetName="Boss"}))
parser:SetClock(6100); engine:Fire(CS, {inCombat = false, objectId = 1})
parser:Tick(1000); parser:Tick(1000); parser:Tick(1000); parser:Tick(1000)

local segments = parser:GetSegments()
local overall = segments:GetOverall()

print("== overall = fight1 + fight2 ==")
eq("overall Hero total (1000+2000)", overall:DamageContainer():GetActor("Hero").total, 3000)
eq("overall Hero spell100 total", overall:DamageContainer():GetActor("Hero").spells:GetSpell(100).total, 3000)
eq("overall Hero spell100 counter", overall:DamageContainer():GetActor("Hero").spells:GetSpell(100).counter, 2)
eq("overall Ally total", overall:DamageContainer():GetActor("Ally").total, 500)
eq("overall totals[1] (3500)", overall.totals[1], 3500)
eq("overall time (1.0+1.0)", overall:GetCombatTime(), 2.0)

print("== overall vs per-fight (current/history unchanged) ==")
eq("current(fight2) Hero", segments:GetSegment(0):DamageContainer():GetActor(1).total, 2000)
eq("history(fight1) Hero", segments:GetSegment(1):DamageContainer():GetActor(1).total, 1000)

print("== the meter's rows on the overall segment ==")
local es = MDM.BuildMeterEntries(overall, MDM.attributes.damage, 1)
eq("overall row1 name", es[1].name, "Hero")
eq("overall row1 value", es[1].value, 3000)
eq("overall row1 label (dps=3000/2)", es[1].right, "3.0K (1.5K)")
eq("overall row2 name", es[2].name, "Ally")

print("== taking damage and healing in the next fight preserves the overall ranking ==")
do
	local p = Parser.New({engine = Engine.new(), avatarId = 1})
	p:SetRoster({[1] = "Hero", [2] = "Ally"})
	p:StartFight()
	p:OnDamage({sourceId = 1, targetId = 50, targetName = "Boss", amount = 200})
	p:OnHeal({sourceId = 1, targetId = 2, heal = 90})
	p:StopFight()
	p:StartFight()
	p:OnDamage({sourceId = 50, sourceName = "Boss", targetId = 1, amount = 500})
	p:OnHeal({sourceId = 2, targetId = 1, heal = 25})
	p:StopFight()
	local ov = p:GetSegments():GetOverall()
	local rows, damage = MDM.BuildMeterEntries(ov, 1, 1)
	eq("only the group damage dealer ranks", #rows, 1)
	eq("damage row survives a receiving-only fight", rows[1] and rows[1].name, "Hero")
	eq("damage header includes the previous contribution", damage, 200)
	local heals, healing = MDM.BuildMeterEntries(ov, 2, 1)
	eq("the healer still leads", heals[1] and heals[1].name, "Hero")
	eq("healing header includes both fights", healing, 115)
end

--------------------------------------------------------------------------------
print("== overall carries deaths, friendly fire, the graph and buff uptime ==")
-- Merge only ever folded containers [1]/[2] and totals[1]/[2], so on the Overall segment the
-- Deaths mode, the Friendly Fire mode and the Graph/Buffs tabs were all blank no matter how many
-- fights had gone by.
do
	local e2 = Engine.new()
	local p2 = Parser.New({engine = e2, avatarId = 1, maxOffBattleSec = 3,
		deadResolver = function() return false end})
	p2:SetRoster({[1] = "Hero", [2] = "Ally"})
	-- each fight lasts 2s of clock: hero hit at +1s, the boss's killing blow at +2s, so the
	-- per-second buckets are 1 and 2 within the fight
	local function fight(t0, amount, ffAmount)
		p2:SetClock(t0); e2:Fire(CS, {inCombat = true, objectId = 1})
		e2:Fire("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 11, buffName = "Rage", isNeedVisualize = true})
		p2:SetClock(t0 + 1000)
		e2:Fire(dmg({sourceId=1, targetId=50, amount=amount, spellId=100, sourceName="Hero", targetName="Boss"}))
		p2:SetClock(t0 + 2000)
		e2:Fire(dmg({sourceId=1, targetId=2, amount=ffAmount, spellId=101, sourceName="Hero", targetName="Ally"}))
		e2:Fire(dmg({sourceId=99, targetId=2, amount=9000, ability="Doom", sourceName="Boss", lethal=true}))
		p2:SetClock(t0 + 3000); e2:Fire("EVENT_OBJECT_BUFF_REMOVED", {objectId = 1, buffId = 11})
		e2:Fire(CS, {inCombat = false, objectId = 1})
		for _ = 1, 4 do p2:Tick(1000) end
		e2:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})   -- the victim gets up before the next pull
	end
	fight(0, 1000, 100)
	fight(20000, 3000, 300)

	local ov = p2:GetSegments():GetOverall()
	local deaths = ov:MiscContainer():GetActor("Ally")
	eq("overall counts both deaths", deaths and deaths.dead, 2)
	eq("overall keeps both recaps", deaths and #deaths.deathLog, 2)
	local hero = ov:DamageContainer():GetActor("Hero")
	eq("overall friendly fire total", hero.friendlyfire_total, 400)
	eq("overall friendly fire per friend", hero.friendlyfire["Ally"].total, 400)
	eq("overall buff uptime summed within each fight", ov.buff_uptime["Hero"]["Rage"].ms, 4000)
	-- the second fight's buckets sit AFTER the first fight's 2s, not on top of them
	local buckets = 0
	for _ in pairs(ov.timeline[1]) do buckets = buckets + 1 end
	eq("overall graph lays outgoing group damage end to end", buckets, 2)
	eq("overall graph retains group-only provenance", ov.timelineGroupOnly, true)
	eq("fight 1 bucket kept its amount", ov.timeline[1][1], 1000)
	eq("fight 2 bucket shifted past fight 1", ov.timeline[1][3], 3000)
end

--------------------------------------------------------------------------------
print("== a seed-only actor does not reach the overall ==")
-- Every numeric actor field is seeded with a GetOrderNumber fraction, so the old `total > 0` gate
-- was true for every actor the engine ever created — in game (seed stubbed to 0 here) the overall
-- grew a row per mob ever seen. The gate now asks for a real amount, while still keeping an actor
-- that ONLY took damage.
do
	local seedSaved = MDM.GetOrderNumber
	MDM.GetOrderNumber = function() return 0.001234 end
	local fight = MDM:NewCombat(false)
	local victim = fight:DamageContainer():GetOrCreateActor(9, "Victim", nil, true)
	victim.damage_taken = victim.damage_taken + 4000
	fight:DamageContainer():GetOrCreateActor(10, "Bystander", nil, true)   -- nothing but seeds
	fight:SetStartTime(0); fight:SetEndTime(10)
	local ov = MDM:NewCombat(false)
	ov:Merge(fight)
	eq("taken-only actor still merges", ov:DamageContainer():GetActor("Victim") ~= nil, true)
	eq("seed-only actor is dropped", ov:DamageContainer():GetActor("Bystander"), nil)
	MDM.GetOrderNumber = seedSaved
end

--------------------------------------------------------------------------------
print("== misses, the defence split, wounds and shields reach the overall ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	local function fight(t0)
		parser:SetClock(t0)
		parser:StartFight()
		engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 1000, spellId = 7, shieldBlock = 100, parry = 50}))
		engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 0, isDodge = true, spellId = 7}))
		engine:Fire(dmg({sourceId = 50, targetId = 1, amount = 500, absorb = 200, spellId = 9}))
		engine:Fire("EVENT_UNIT_HEAL_RECEIVED", {sourceId = 2, targetId = 1, heal = 300, resisted = 40, spellId = 201})
		parser:SetClock(t0 + 5000)
		parser:StopFight()
	end
	fight(0)
	fight(10000)
	local ov = parser:GetSegments():GetOverall()
	local sp = ov:DamageContainer():GetActor("Hero").spells:GetSpell(7)
	eq("dodges summed", sp.DODGE, 2)
	eq("block summed", sp.blk_dmg, 200)
	eq("parry summed", sp.par_dmg, 100)
	eq("reduced hits summed", sp.mit_amt, 2)
	eq("reduced min kept", sp.mit_min, 150)
	eq("shields summed", ov:DamageContainer():GetActor("Hero").totalabsorbed, 400)
	eq("wounds summed", ov:HealContainer():GetActor("Medic").spells:GetSpell(201).wounds, 80)

	-- a spell restored from a config written before these fields existed merges without error
	local old = MDM:NewCombat(false)
	local a = old:DamageContainer():GetOrCreateActor(nil, "Hero", nil, true)
	a.total = 900
	a.spells._ActorTable[7] = {total = 900, counter = 1, n_amt = 1, n_total = 900, n_min = 900, n_max = 900,
		c_amt = 0, c_total = 0, c_min = 0, c_max = 0, g_amt = 0, g_dmg = 0, r_amt = 0, r_dmg = 0,
		b_amt = 0, b_dmg = 0, a_amt = 0, a_dmg = 0, targets = {Boss = 900}}
	old:SetStartTime(0); old:SetEndTime(5)
	local dst = MDM:NewCombat(false)
	dst:Merge(old)
	dst:Merge(old)
	local m = dst:DamageContainer():GetActor("Hero").spells:GetSpell(7)
	eq("an old-shape spell merges", m.total, 1800)
	eq("...its missing fields read as zero", m.blk_dmg, 0)
end

--------------------------------------------------------------------------------
-- the overall's ceilings (classes/merge.lua): it is saved and restored, so whatever it keeps
-- without limit it keeps for the life of the character
--------------------------------------------------------------------------------
-- a finished fight of `sec` seconds: Hero (group) hits `mobs` for 100 each and is hit back for 10
local function fightAgainst(mobs, sec)
	local c = MDM:NewCombat(false)
	c.timeline = {{}, {}}
	local hero = c:DamageContainer():GetOrCreateActor(1, "Hero", nil, true)
	hero.grupo = true
	local spell = hero.spells:GetOrCreateSpell(7, true)
	for _, mob in ipairs(mobs) do
		local name, hit = mob[1], mob[2] or 100
		hero.total = hero.total + hit
		hero.targets[name] = (hero.targets[name] or 0) + hit
		hero.damage_from[name] = true
		spell.total = spell.total + hit
		spell.targets[name] = (spell.targets[name] or 0) + hit
		local m = c:DamageContainer():GetOrCreateActor(nil, name, nil, true)
		m.damage_taken = m.damage_taken + hit
		c.totals[1] = c.totals[1] + hit
	end
	for s = 0, sec - 1 do c.timeline[1][s] = 10; c.timeline[2][s] = 1 end
	c:SetStartTime(0); c:SetEndTime(sec)
	return c
end
local function count(t) local n = 0; for _ in pairs(t) do n = n + 1 end return n end
local function sum(t) local n = 0; for _, v in pairs(t) do n = n + v end return n end

print("== the graph folds instead of growing ==")
do
	local o = MDM:NewCombat(false)
	for _ = 1, 10 do o:Merge(fightAgainst({{"Mob"}}, 100)) end   -- 1000 s of fighting
	eq("buckets within the cap", count(o.timeline[1]) <= MDM.OVERALL_GRAPH_BUCKETS, true)
	eq("the step doubled three times (1000 s / 144)", o.timelineStep, 8)
	eq("both series share the step", count(o.timeline[2]) <= MDM.OVERALL_GRAPH_BUCKETS, true)
	eq("no damage lost in the fold", sum(o.timeline[1]), 10000)
	eq("no healing lost in the fold", sum(o.timeline[2]), 1000)
	eq("an even curve stays even", o.timeline[1][0], 80)
	o:Merge(fightAgainst({{"Mob"}}, 100))
	eq("a later fight lands after the folded ones", o.timeline[1][math.floor(1050 / 8)], 80)
	eq("total time is untouched", o:GetCombatTime(), 1100)
	-- an overall restored with wide buckets merged into another keeps real seconds
	local o2 = MDM:NewCombat(false)
	o2:Merge(o)
	eq("a folded source merges by its own step", sum(o2.timeline[1]), 11000)
	local last = 0
	for b in pairs(o2.timeline[1]) do if (b > last) then last = b end end
	eq("...at the right place on the time axis", last * (o2.timelineStep or 1) >= 1096, true)
end

print("== death recaps: the newest ones, the counters whole ==")
do
	local o = MDM:NewCombat(false)
	local total = MDM.OVERALL_DEATHS_MAX + 12
	for i = 1, total do
		local c = fightAgainst({{"Mob"}}, 5)
		local who = (i % 2 == 0) and "Hero" or "Ally"
		local m = c:MiscContainer():GetOrCreateActor(nil, who, nil, true)
		m.grupo = true
		m.dead = 1
		m.deathLog = {{tMs = i, events = {}, buffs = {}}}
		o:Merge(c)
	end
	local hero, ally = o:MiscContainer():GetActor("Hero"), o:MiscContainer():GetActor("Ally")
	eq("recaps kept", #hero.deathLog + #ally.deathLog, MDM.OVERALL_DEATHS_MAX)
	eq("every death still counted", hero.dead + ally.dead, total)
	eq("the oldest went first", math.min(hero.deathLog[1].tMs, ally.deathLog[1].tMs), 13)
	eq("the newest is there", math.max(hero.deathLog[#hero.deathLog].tMs, ally.deathLog[#ally.deathLog].tMs), total)
	eq("still in order per player", hero.deathLog[1].tMs < hero.deathLog[2].tMs, true)
	-- recaps restored from a config written before the cap carry no order stamp
	local old = MDM:NewCombat(false)
	local om = old:MiscContainer():GetOrCreateActor(nil, "Hero", nil, true)
	om.dead, om.deathLog = 40, {}
	for i = 1, 40 do om.deathLog[i] = {tMs = i, events = {}} end
	local c = fightAgainst({{"Mob"}}, 5)
	local cm = c:MiscContainer():GetOrCreateActor(nil, "Hero", nil, true)
	cm.dead, cm.deathLog = 1, {{tMs = 99, events = {}}}
	old:Merge(c)
	eq("unstamped recaps: trimmed to the cap", #om.deathLog, MDM.OVERALL_DEATHS_MAX)
	eq("unstamped recaps: the new death survives", om.deathLog[#om.deathLog].tMs, 99)
	eq("unstamped recaps: the oldest went", om.deathLog[1].tMs, 12)
end

print("== enemies: the group and the biggest of the rest ==")
do
	local o = MDM:NewCombat(false)
	local cap = MDM.OVERALL_ENEMIES_MAX
	local mobs = {}
	for i = 1, cap + 60 do mobs[i] = {"Mob" .. i, i} end   -- Mob1 took 1 ... the last took the most
	o:Merge(fightAgainst(mobs, 5))
	local dmgC = o:DamageContainer()
	eq("pruned back to the cap (+ the group)", #dmgC._ActorTable, cap + 1)
	eq("the group member stays", dmgC:GetActor("Hero") ~= nil, true)
	eq("the biggest enemy stays", dmgC:GetActor("Mob" .. (cap + 60)) ~= nil, true)
	eq("the smallest is gone", dmgC:GetActor("Mob1"), nil)
	eq("the index still finds a survivor", dmgC:GetActor("Mob61").nome, "Mob61")
	local hero = dmgC:GetActor("Hero")
	eq("Hero's total is untouched", hero.total, (cap + 60) * (cap + 61) / 2)
	eq("the combat total is untouched", o.totals[1], (cap + 60) * (cap + 61) / 2)
	eq("gone from Hero's targets", hero.targets.Mob1, nil)
	eq("gone from who hit Hero", hero.damage_from.Mob1, nil)
	eq("gone from the spell's targets", hero.spells:GetSpell(7).targets.Mob1, nil)
	eq("a survivor is still a target", hero.targets["Mob" .. (cap + 60)], cap + 60)
	eq("targets map is bounded", count(hero.targets), cap)
	-- a few more names do not trigger a prune on every merge
	o:Merge(fightAgainst({{"Late1", 1}, {"Late2", 1}}, 5))
	eq("within the slack: nothing pruned", #dmgC._ActorTable, cap + 3)
	eq("a merge after the prune still adds up", dmgC:GetActor("Hero").total, (cap + 60) * (cap + 61) / 2 + 2)
end

--------------------------------------------------------------------------------
print("== who was overhealed: carried into the overall, shown by the tooltip, not saved ==")
do
	-- a healer's two fights, as the parser leaves them: the spell keeps who it overhealed
	local function healFight(over)
		local c = MDM:NewCombat(false)
		c:SetStartTime(0); c:SetEndTime(10)
		local medic = c:HealContainer():GetOrCreateActor(9, "Medic", nil, true)
		medic.grupo = true
		local sp = medic.spells:GetOrCreateSpell(800, true)
		for tname, amt in pairs(over) do
			sp.total, sp.counter = (sp.total or 0) + 100, (sp.counter or 0) + 1
			sp.overheal = (sp.overheal or 0) + amt
			sp.targets_overheal[tname] = (sp.targets_overheal[tname] or 0) + amt
			sp.targets[tname] = (sp.targets[tname] or 0) + 100
			medic.total, medic.totalover = (medic.total or 0) + 100, (medic.totalover or 0) + amt
		end
		return c
	end
	local o = MDM:NewCombat(false)
	o:Merge(healFight({Hero = 300, Ally = 50}))
	o:Merge(healFight({Hero = 200}))
	local medic = o:HealContainer():GetActor("Medic")
	local sp = medic and medic.spells:GetSpell(800)
	eq("the overall's spell: who it overhealed, summed", sp and sp.targets_overheal.Hero, 500)
	eq("...every target", sp and sp.targets_overheal.Ally, 50)
	local blocks = MDM.BuildTipBlocks({actor = medic, combat = o, attr = MDM.attributes.heal, sub = 3, time = 20,
		spellName = function() return "Mend" end, spellIcon = function() return nil end})
	local targets = blocks[2]
	eq("the Overhealing tooltip on the overall: the Targets block", targets and #targets.rows, 2)
	eq("...the most overhealed first", targets and targets.rows[1].name, "Hero")
	local back = MDM.RestoreCombat(MDM.PackCombat(o, function() return "Mend" end))
	local backSp = back and back:HealContainer():GetActor("Medic")
	local key = backSp and next(backSp.spells._ActorTable)
	eq("not saved: an overall restored after a relog has none", key and next(backSp.spells._ActorTable[key].targets_overheal), nil)
end

--------------------------------------------------------------------------------
print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
