-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of segment persistence (core/persist.lua): fights driven through the real
-- parser are packed to a plain config-safe table (no functions/userdata anywhere, serials
-- dropped), survive a copy roundtrip, and restore into live combats — methods bound, spell
-- tables attached, window entries renderable, and Merge on top of a restored overall keys
-- by name (no duplicated players after a reload).
-- Run from repo root:  luajit tests/core/test_persist.lua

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
dofile("Scripts/core/persist.lua")
dofile("Scripts/core/fightdetail.lua")
dofile("Scripts/core/pack.lua")
dofile("Scripts/core/parser.lua")
local Engine = dofile("tests/mock/engine_mock.lua")

local MDM = _G.MDM
local Parser = MDM.Parser

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-46s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-46s = %s (want %s)", label, tostring(got), tostring(want))) end
end

local CS = "EVENT_OBJECT_COMBAT_STATUS_CHANGED"
local DMG = "EVENT_UNIT_DAMAGE_RECEIVED"
local HEAL = "EVENT_UNIT_HEAL_RECEIVED"

-- recursive scan: anything a config section cannot hold?
local function findUnserialisable(v, path)
	local t = type(v)
	if (t == "function" or t == "userdata" or t == "thread") then return path .. " is " .. t end
	if (t ~= "table") then return nil end
	for k, vv in pairs(v) do
		local kt = type(k)
		if (kt ~= "string" and kt ~= "number" and kt ~= "boolean") then
			return path .. " key of type " .. kt
		end
		local bad = findUnserialisable(vv, path .. "." .. tostring(k))
		if (bad) then return bad end
	end
	if (getmetatable(v)) then return path .. " has a metatable" end
	return nil
end

-- plain deep copy: stands in for the config write/read roundtrip
local function deepCopy(v)
	if (type(v) ~= "table") then return v end
	local out = {}
	for k, vv in pairs(v) do out[deepCopy(k)] = deepCopy(vv) end
	return out
end

--------------------------------------------------------------------------------
print("== two fights -> pack ==")
local engine = Engine.new()
local stops = 0
local parser = Parser.New({engine = engine, avatarId = 1,
	classResolver = function(id) return (id == 1) and "WARRIOR" or nil end,
	onFightStop = function() stops = stops + 1 end})
parser:SetRoster({[1] = "Hero", [2] = "Medic"})

-- fight 1: damage + a heal + an id-less ability + a death
parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})
engine:Fire(DMG, {sourceId=1, targetId=50, amount=1000, spellId=100, sourceName="Hero", targetName="Boss", sysSubElement="ENUM_SubElement_FIRE"})
parser:SetClock(500); engine:Fire(HEAL, {sourceId=2, targetId=1, heal=400, spellId=200, sourceName="Medic"})
parser:SetClock(900); engine:Fire(DMG, {sourceId=99, targetId=2, amount=800, ability="Doom Swing", sourceName="Boss", lethal=true})
parser:SetClock(1000); engine:Fire(CS, {inCombat = false, objectId = 1})
parser:Tick(2000); parser:Tick(2000)   -- off-battle -> StopFight
eq("fight 1 stopped (hook fired)", stops, 1)

-- fight 2
engine:Fire(CS, {inCombat = true, objectId = 1})
parser:SetClock(10000); engine:Fire(DMG, {sourceId=1, targetId=50, amount=3000, spellId=100, sourceName="Hero", targetName="Boss"})
parser:SetClock(11000); engine:Fire(CS, {inCombat = false, objectId = 1})
parser:Tick(2000); parser:Tick(2000)
eq("fight 2 stopped (hook fired)", stops, 2)

local packed = MDM.PackSegments(parser:GetSegments(), 5)
eq("both fights packed", #packed.fights, 2)
eq("overall packed", packed.overall ~= nil, true)
eq("config-safe (no fn/userdata/metatable)", findUnserialisable(packed, "packed"), nil)
eq("serial dropped from actors", packed.fights[1].c[1][1].serial, nil)
eq("written in the current form", packed.fights[1].v, MDM.PACK_VERSION)

--------------------------------------------------------------------------------
print("== copy roundtrip -> restore ==")
local mgr = MDM.RestoreSegments(deepCopy(packed))
eq("two fights restored", mgr:GetSegmentCount(), 2)

local fight1 = mgr:GetSegment(2)   -- oldest (most-recent-first order kept)
eq("fight1 damage total", fight1.totals[1], 1800)
eq("combat time from end_time", fight1:GetCombatTime() > 0, true)
local hero = fight1:DamageContainer():GetActor("Hero")   -- name-keyed after restore
eq("hero restored by name", hero and hero.nome, "Hero")
eq("hero classe survives", hero.classe, "WARRIOR")
eq("hero total", hero.total, 1000)
eq("spell table attached", hero.spells:GetSpell(100).total, 1000)
eq("spell school survives", hero.spells:GetSpell(100).school, "ENUM_SubElement_FIRE")
eq("methods bound (Tempo)", hero:Tempo() > 0, true)
local boss = fight1:DamageContainer():GetActor("Boss")
eq("name-keyed spell survives", boss.spells:GetSpell("Doom Swing").total, 800)
local medicDeath = fight1:MiscContainer():GetActor("Medic")
eq("death counter survives", medicDeath.dead, 1)
eq("deathLog survives (recap renderable)", #medicDeath.deathLog[1].events, 1)
eq("RefreshAmounts works on restored", fight1:RefreshAmounts() ~= nil, true)

eq("restored heal container", fight1:HealContainer():GetActor("Medic").total, 400)

--------------------------------------------------------------------------------
print("== merge a live fight into the restored overall (no dup) ==")
eq("restored overall total", mgr:GetOverall().totals[1], 4800)
local live = MDM:NewCombat(false)
local liveHero = live:DamageContainer():GetOrCreateActor(111, "Hero", nil, true)   -- live serial
liveHero.grupo = true
liveHero.total = 500
live.totals[1] = 500
live:SetStartTime(0); live:SetEndTime(10)
mgr:MergeIntoOverall(live)
local overallDmg = mgr:GetOverall():DamageContainer()
eq("overall total accumulates", mgr:GetOverall().totals[1], 5300)
local heroRows = 0
for _, a in ipairs(overallDmg._ActorTable) do
	if (a.nome == "Hero") then heroRows = heroRows + 1 end
end
eq("ONE Hero row (name-keyed merge)", heroRows, 1)
eq("merged total on the one row", overallDmg:GetActor("Hero").total, 4500)

--------------------------------------------------------------------------------
print("== the fight cap is honoured from the first fight (0 = keep none) ==")
-- `current` used to be packed BEFORE the cap was consulted, so persistN=0 (the option's
-- minimum) still wrote one fight into the config.
eq("cap 0 packs no fights", #MDM.PackSegments(parser:GetSegments(), 0).fights, 0)
eq("cap 0 still packs overall", MDM.PackSegments(parser:GetSegments(), 0).overall ~= nil, true)
eq("cap 1 packs exactly one", #MDM.PackSegments(parser:GetSegments(), 1).fights, 1)
eq("nil cap falls back to 5", #MDM.PackSegments(parser:GetSegments(), nil).fights, 2)

--------------------------------------------------------------------------------
print("== a packed fight keeps its own identity across the roundtrip ==")
local idCombat = MDM:NewCombat(false)
idCombat:SetStartTime(0); idCombat:SetEndTime(5)
idCombat:DamageContainer():GetOrCreateActor(1, "Hero", nil, true).total = 10
local idPacked = MDM.PackCombat(idCombat)
MDM:NewCombat(false)   -- bump the session-global counter so a fresh stamp would differ
eq("combat_counter survives restore", MDM.RestoreCombat(idPacked).combat_counter, idCombat.combat_counter)

--------------------------------------------------------------------------------
print("== a spell keyed by an engine id survives as its display name ==")
-- In game a spell id is ResourceId USERDATA and packValue drops every key that is not
-- string/number/boolean, so a saved fight came back with an EMPTY spell list: the breakdown of
-- anything restored after a relog showed only the id-less rows ("Heal", "Fall"). A table key is
-- the headless stand-in — it takes the same branch. Numeric keys are config-safe and stay numeric,
-- which is why the fights packed above still answer GetSpell(100).
do
	local resourceId = setmetatable({}, {})     -- an unserialisable key, like a ResourceId
	local names = {[resourceId] = "Poison Spray"}
	local e3 = Engine.new()
	local p3 = Parser.New({engine = e3, avatarId = 1})
	p3:SetRoster({[1] = "Hero"})
	p3:SetClock(0); e3:Fire(CS, {inCombat = true, objectId = 1})
	e3:Fire(DMG, {sourceId=1, targetId=50, amount=1200, spellId=resourceId, sourceName="Hero", targetName="Boss"})
	p3:SetClock(1000); e3:Fire(CS, {inCombat = false, objectId = 1})
	p3:Tick(2000); p3:Tick(2000)

	local live = p3:GetSegments():GetCurrent():DamageContainer():GetActor(1)
	eq("the live fight has the spell", live.spells:GetSpell(resourceId).total, 1200)

	local pk = MDM.PackSegments(p3:GetSegments(), 5, function(id) return names[id] end)
	eq("packed section is config-safe", findUnserialisable(pk, "packed"), nil)
	local rmgr = MDM.RestoreSegments(deepCopy(pk))
	local rHero = rmgr:GetSegment(1):DamageContainer():GetActor("Hero")
	eq("the restored fight kept the spell", rHero.spells:GetSpell("Poison Spray").total, 1200)
	eq("...with its hit counter", rHero.spells:GetSpell("Poison Spray").counter, 1)
	eq("...and its per-target split", rHero.spells:GetSpell("Poison Spray").targets["Boss"], 1200)

	-- without a resolver the key still has to be SOMETHING config-safe, never dropped
	local noNames = MDM.PackSegments(p3:GetSegments(), 5)
	local rNo = MDM.RestoreSegments(deepCopy(noNames)):GetSegment(1):DamageContainer():GetActor("Hero")
	local kept = 0
	for _ in pairs(rNo.spells._ActorTable) do kept = kept + 1 end
	eq("no resolver still keeps the row", kept, 1)
end

--------------------------------------------------------------------------------
print("== a config written by an older version still restores ==")
-- older sections stored spells as a MAP under their own key; the reader accepts both shapes
do
	local legacy = {
		v = 1, start_time = 0, end_time = 5, containers = {
			[1] = {{nome = "Hero", total = 900, spells_packed = {[42] = {total = 900, counter = 3, targets = {Boss = 900}}}}},
			[2] = {}, [3] = {}, [4] = {},
		},
	}
	local c = MDM.RestoreCombat(legacy)
	eq("legacy spell map restored", c:DamageContainer():GetActor("Hero").spells:GetSpell(42).total, 900)
end

--------------------------------------------------------------------------------
print("== two ids under one name: sums add, extremes do not ==")
-- the spell statistics block shows min/max, so a collision must keep real extremes
do
	local rankA, rankB = setmetatable({}, {}), setmetatable({}, {})
	local names = {[rankA] = "Cleave", [rankB] = "Cleave"}
	local e = Engine.new()
	local p = Parser.New({engine = e, avatarId = 1, combatResolver = function() return true end})
	p:SetRoster({[1] = "Hero"})
	p:SetClock(0)
	e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 800, spellId = rankA, shieldBlock = 50})
	e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 1500, spellId = rankB, shieldBlock = 300})
	e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 1100, spellId = rankB})
	p:SetClock(1000); p:StopFight()
	local pk = MDM.PackSegments(p:GetSegments(), 5, function(id) return names[id] end)
	local sp = MDM.RestoreSegments(deepCopy(pk)):GetSegment(1):DamageContainer():GetActor("Hero").spells:GetSpell("Cleave")
	eq("hits summed", sp.n_amt, 3)
	eq("total summed", sp.n_total, 3400)
	eq("min is the smallest hit", sp.n_min, 800)
	eq("max is the biggest hit", sp.n_max, 1500)
	eq("reduced min is the smallest reduction", sp.mit_min, 50)
	eq("reduced max is the biggest reduction", sp.mit_max, 300)
end

--------------------------------------------------------------------------------
print("== a name key saved before the school joined it is re-keyed on restore ==")
do
	local legacy = {
		v = 1, start_time = 0, end_time = 5, containers = {
			[1] = {{nome = "Boss", total = 700, spells_packed = {
				{k = "Strike", v = {total = 700, counter = 2, nome = "Strike", school = "ENUM_SubElement_FIRE", targets = {Hero = 700}}},
				{k = "Fall", v = {total = 50, counter = 1, nome = "Fall", targets = {Hero = 50}}},
			}}},
			[2] = {}, [3] = {}, [4] = {},
		},
	}
	local spells = MDM.RestoreCombat(legacy):DamageContainer():GetActor("Boss").spells
	eq("re-keyed with its school", spells:GetSpell("Strike|ENUM_SubElement_FIRE") ~= nil, true)
	eq("the plain key is gone", spells:GetSpell("Strike"), nil)
	eq("a school-less name keeps its key", spells:GetSpell("Fall") ~= nil, true)
end

--------------------------------------------------------------------------------
-- the segment store: a section per fight, the overall apart
--------------------------------------------------------------------------------
-- a config stand-in that copies on the way in and out, and remembers what was written
local function newConfig()
	local sections, log = {}, {}
	return {
		sections = sections, log = log,
		get = function(name) return sections[name] and deepCopy(sections[name]) or nil end,
		set = function(name, section)
			log[#log + 1] = name
			sections[name] = section and deepCopy(section) or nil
		end,
	}
end
local function clearLog(c) for i = #c.log, 1, -1 do c.log[i] = nil end end

print("== fights with no effective damage or healing survive a reload ==")
do
	local cfg = newConfig()
	local store = MDM.NewSegmentStore(cfg)
	local p = Parser.New({engine = Engine.new(), avatarId = 1,
		onFightStop = function(combat) store:SaveFight(combat, 5) end})
	p:SetRoster({[1] = "Hero", [2] = "Medic"})
	p:StartFight()
	p:GetCombat():DamageContainer():GetOrCreateActor(1, "Hero", nil, true)
	p:StopFight()
	eq("a genuinely empty fight writes no section", #cfg.log, 0)
	p:StartFight()
	p:OnAvatarAlive({alive = false})
	p:StopFight()
	p:StartFight()
	p:OnDamage({sourceId = 1, targetId = 2, amount = 246, ability = "Backlash"})
	p:StopFight()
	p:StartFight()
	p:OnDamage({sourceId = 1, targetId = 2, amount = 246, ability = "Backlash", lethal = true})
	p:StopFight()
	local loaded = MDM.NewSegmentStore(cfg):Load(nil)
	eq("all three non-empty fights restored", loaded:GetSegmentCount(), 3)
	local lethal, ff, death = loaded:GetSegment(1), loaded:GetSegment(2), loaded:GetSegment(3)
	eq("lethal friendly fire keeps the death recap", lethal and #lethal:GetActor(4, "Medic").deathLog, 1)
	eq("friendly fire alone keeps the actor", ff and ff:GetActor(1, "Hero").friendlyfire_total, 246)
	eq("a death alone keeps the actor", death and death:GetActor(4, "Hero").dead, 1)
	p:StartFight()
	p:OnHeal({sourceId = 2, targetId = 1, heal = 0, overload = 100})
	p:StopFight()
	p:StartFight()
	p:OnDamage({sourceId = 1, targetId = 50, spellId = 123, amount = 0, isMiss = true})
	p:StopFight()
	loaded = MDM.NewSegmentStore(cfg):Load(nil)
	eq("fully overhealed spell survives", loaded:GetSegment(2):GetActor(2, "Medic").totalover, 100)
	eq("missed spell survives", loaded:GetSegment(1):GetActor(1, "Hero").spells:GetSpell(123).MISS, 1)
end

print("== friendly-fire spell IDs survive saving and merging after a reload ==")
do
	local first, second, resolved = {}, {}, {}  -- stand-ins for engine ResourceIds
	local function nameOf(id) return id == resolved and "Arc" or nil end
	local cfg = newConfig()
	local store = MDM.NewSegmentStore(cfg)
	local p = Parser.New({engine = Engine.new(), avatarId = 1, spellNameResolver = nameOf})
	p:SetRoster({[1] = "Hero", [2] = "Medic", [3] = "Ally"})
	p:StartFight()
	local function hit(target, id, ability, amount)
		p:OnDamage({sourceId = 1, targetId = target, spellId = id, ability = ability, amount = amount})
	end
	hit(2, first, "Burst", 100); hit(2, second, "Burst", 120)
	hit(2, resolved, nil, 20); hit(2, 42, nil, 6)
	hit(3, first, "Burst", 35)
	p:StopFight()
	store:SaveFight(p:GetCombat(), 5, nameOf)
	store:SaveOverall(p:GetSegments():GetOverall(), nameOf)
	eq("the config has only serializable keys", findUnserialisable(cfg.sections, "sections"), nil)
	local loaded = MDM.NewSegmentStore(cfg):Load(nil)
	local ff = loaded:GetSegment(1):GetActor(1, "Hero").friendlyfire
	eq("events with the same display name combine", ff.Medic.spells.Burst, 220)
	eq("an unnamed event uses the resolver", ff.Medic.spells.Arc, 20)
	eq("numeric IDs survive alongside the names", ff.Medic.spells[42], 6)
	eq("all damage to the first target is present", ff.Medic.total, 246)
	eq("the other target has its own spell amounts", ff.Ally.spells.Burst, 35)
	eq("saving leaves the live spell ID intact", p:GetCombat():GetActor(1, 1).friendlyfire.Medic.spells[first], 100)
	p:StartFight(); hit(2, first, "Burst", 10); p:StopFight()
	local overall = loaded:GetOverall()
	overall:Merge(p:GetCombat(), nameOf)
	local spells = overall:GetActor(1, "Hero").friendlyfire.Medic.spells
	eq("a new hit reclaims the saved spell and its icon", spells[first], 230)
	eq("no duplicate restored spell remains", spells.Burst, nil)
end

-- a finished fight worth `total` damage by Hero
local function fight(total)
	local c = MDM:NewCombat(false)
	local a = c:DamageContainer():GetOrCreateActor(1, "Hero", nil, true)
	a.grupo = true
	a.total = total
	c.totals[1] = total
	c:SetStartTime(0); c:SetEndTime(10)
	return c
end
local function totals(m)
	local out = {}
	for i = 1, m:GetSegmentCount() do out[i] = m:GetSegment(i).totals[1] end
	return table.concat(out, ",")
end

local function heldFights(c)
	local n = 0
	for name in pairs(c.sections) do if (name:find("^fight%d")) then n = n + 1 end end
	return n
end

-- The client rewrites its whole config file after EVERY section write, so the count of writes at a
-- fight's end is the count of rewrites the player sits through. It is one.
print("== a fight's end writes that fight, nothing else ==")
do
	local cfg = newConfig()
	local store = MDM.NewSegmentStore(cfg)
	store:SaveFight(fight(100), 3)
	eq("one section written", table.concat(cfg.log, ","), "fight1")
	eq("config-safe", findUnserialisable(cfg.sections.fight1, "fight1"), nil)
	eq("stamped with its place in the order", cfg.sections.fight1.seq, 1)
	store:SaveFight(fight(200), 3)
	store:SaveFight(fight(300), 3)
	clearLog(cfg)
	local before = cfg.sections.fight1
	store:SaveFight(fight(400), 3)
	eq("at the cap: still one write, into the oldest fight's slot", table.concat(cfg.log, ","), "fight1")
	eq("the slot holds the new fight", cfg.sections.fight1 ~= before
		and MDM.RestoreCombat(deepCopy(cfg.sections.fight1)).totals[1], 400)
	eq("no index section", cfg.sections.fights, nil)
	eq("no fourth slot", cfg.sections.fight4, nil)

	local loaded = MDM.NewSegmentStore(cfg)
	local mgr = loaded:Load(nil)
	eq("restored newest first, by the stamps", totals(mgr), "400,300,200")
	eq("nothing to rewrite", loaded:HasWork(), false)
	clearLog(cfg)
	loaded:SaveFight(fight(500), 3)
	eq("the next session goes on from the stamps", cfg.sections[cfg.log[1]].seq, 5)
	eq("...and evicts the oldest", totals(MDM.NewSegmentStore(cfg):Load(nil)), "500,400,300")
end

-- a slot a fight leaves is not deleted on the spot (a deletion is a rewrite of the client's whole
-- config file; a reset dropped ten at once): it waits for MigrateStep, one per quiet tick
local function drain(store)
	local steps = 0
	while (store:MigrateStep()) do steps = steps + 1 end
	return steps
end

print("== the cap: zero keeps none, a lowered cap drops the oldest ==")
do
	local cfg = newConfig()
	local store = MDM.NewSegmentStore(cfg)
	store:SaveFight(fight(100), 0)
	eq("cap 0 writes nothing", #cfg.log, 0)
	for i = 1, 4 do store:SaveFight(fight(i * 100), 5) end
	clearLog(cfg)
	store:SaveFight(fight(500), 2)   -- the option was turned down to 2
	eq("the fight's end is one section write, the dropped ones wait", #cfg.log, 1)
	store = MDM.NewSegmentStore(cfg)
	local reduced = store:Load(nil, {persistN = 2})
	eq("restart before cleanup shows only the retained fights", totals(reduced), "500,400")
	eq("restart schedules both excess slots", #store:PendingDrops(), 2)
	eq("restart writes no sections", #cfg.log, 1)
	eq("...one deletion per quiet tick", drain(store), 2)
	eq("the dropped fights' sections are deleted", heldFights(cfg), 2)
	eq("the newest two are left", totals(MDM.NewSegmentStore(cfg):Load(nil)), "500,400")
	store:SaveFight(fight(600), 0)
	store = MDM.NewSegmentStore(cfg)
	eq("zero survives a restart before cleanup", store:Load(nil, {persistN = 0}):GetSegmentCount(), 0)
	eq("both physical slots are still pending", drain(store), 2)
	eq("cap 0 now: no fights kept", heldFights(cfg), 0)
	for i = 1, 12 do store:SaveFight(fight(i), 99) end
	drain(store)
	eq("never more than the slots there are", heldFights(cfg), MDM.FIGHT_SLOTS)
	clearLog(cfg)
	store:SaveFight(MDM:NewCombat(false), 5)
	drain(store)
	eq("an empty fight is not saved, the cap still applies", heldFights(cfg), 5)
	eq("...newest kept", totals(MDM.NewSegmentStore(cfg):Load(nil)), "12,11,10,9,8")
end

print("== a reset: the overall goes now, the slots one per quiet tick, and a login in between restores none ==")
do
	local cfg = newConfig()
	local store = MDM.NewSegmentStore(cfg)
	for i = 1, 4 do store:SaveFight(fight(i * 100), 5) end
	store:SaveOverall(fight(900), nil, 1)
	clearLog(cfg)
	store:Reset()
	eq("the click: one write, the overall's", table.concat(cfg.log, ","), "overall")
	eq("the four slots wait", #store:PendingDrops(), 4)
	-- what Init writes into the main section until they are gone, and what a login reads back
	local pending = store:PendingDrops()
	local again = MDM.NewSegmentStore(cfg)
	local mgr = again:Load(nil)
	eq("read back blind, the slots come back", mgr:GetSegmentCount(), 4)
	again:DropSlots(pending, mgr)
	eq("...told of the reset, none is restored", mgr:GetSegmentCount(), 0)
	eq("...and their deletion resumes", drain(again), 4)
	eq("the sections are gone", heldFights(cfg), 0)
	eq("a reset with nothing on disk waits for nothing", #MDM.NewSegmentStore(newConfig()):PendingDrops(), 0)
end

print("== a section from before the split is taken over once ==")
do
	local cfg = newConfig()
	local legacy = deepCopy(packed)   -- the old single-section form: {fights = {...}, overall = ...}
	local store = MDM.NewSegmentStore(cfg)
	local mgr, migrated = store:Load(legacy)
	eq("reported as the only copy on disk", migrated, true)
	eq("both fights restored", mgr:GetSegmentCount(), 2)
	eq("overall restored", mgr:GetOverall().totals[1], 4800)
	-- a login writes nothing: every section written is a rewrite of the whole config file
	eq("loading wrote nothing", #cfg.log, 0)
	eq("the fights wait to be written", store:HasWork(), true)
	eq("the overall is marked for its write", store.overallStale, true)
	eq("one fight a step", store:MigrateStep() ~= nil and #cfg.log, 1)
	eq("then the other", store:MigrateStep() ~= nil and #cfg.log, 2)
	eq("then nothing", store:MigrateStep(), nil)
	eq("done", store:HasWork(), false)
	eq("the fights now live in their own sections", cfg.sections.fight1 ~= nil and cfg.sections.fight2 ~= nil, true)
	eq("stamped newest-highest", cfg.sections.fight1.seq > cfg.sections.fight2.seq, true)
	store:SaveOverall(mgr:GetOverall())
	eq("and the overall in its own", cfg.sections.overall.combat ~= nil, true)
	-- next session: the main section no longer carries them, the store does
	local again, migratedAgain = MDM.NewSegmentStore(cfg):Load(nil)
	eq("second load is not a migration", migratedAgain, false)
	eq("same fights", again:GetSegmentCount(), 2)
	eq("same fight on top", again:GetSegment(1).totals[1], mgr:GetSegment(1).totals[1])
	eq("same overall", again:GetOverall().totals[1], 4800)
	-- a stale legacy blob (an old build ran in between) does not override the store
	local third = MDM.NewSegmentStore(cfg):Load({fights = {}, overall = nil})
	eq("the store wins over a stale legacy section", third:GetSegmentCount(), 2)
	local fresh, freshMigrated = MDM.NewSegmentStore(newConfig()):Load(nil)
	eq("a new character: empty, nothing to migrate", fresh:GetSegmentCount() == 0 and freshMigrated == false, true)
end

print("== a restart resumes legacy copies and honors the written slots ==")
do
	local cfg = newConfig()
	local legacy = {fights = {MDM.PackCombat(fight(300)), MDM.PackCombat(fight(200)), MDM.PackCombat(fight(100))},
		overall = MDM.PackCombat(fight(600))}
	for i = 1, 4 do
		local store = MDM.NewSegmentStore(cfg)
		local mgr = store:Load(deepCopy(legacy))
		eq("all fights survive restart " .. i, totals(mgr), "300,200,100")
		eq("the overall survives restart " .. i, mgr:GetOverall().totals[1], 600)
		store:MigrateStep()
	end
	cfg.sections.fight2 = MDM.PackCombat(fight(900))
	cfg.sections.fight2.seq = 5
	cfg.sections.overall = {combat = {}}
	local resumed = MDM.NewSegmentStore(cfg):Load(deepCopy(legacy))
	eq("the separate slot replaces its reserved legacy slot", totals(resumed), "900,300,100")
	eq("an unusable overall section leaves the legacy overall available", resumed:GetOverall().totals[1], 600)
end

print("== rejected writes keep the old state and can be retried ==")
do
	local cfg = newConfig()
	local set = cfg.set
	local reject = false
	cfg.set = function(name, section)
		if (reject) then return false end
		return set(name, section)
	end
	local store = MDM.NewSegmentStore(cfg)
	store:SaveFight(fight(100), 1)
	reject = true
	local nextFight = fight(200)
	local ok, attempted = store:SaveFight(nextFight, 1)
	eq("replacement reports failure", ok, false)
	eq("replacement attempted one write", attempted, true)
	eq("the old slot stamp is still authoritative", store.seq, 1)
	eq("a failed write does not stamp the selected fight", nextFight.seq, nil)
	eq("the disk slot still contains the original", totals(MDM.NewSegmentStore(cfg):Load(nil)), "100")
	reject = false
	eq("replacement can be retried", store:SaveFight(nextFight, 1), true)
	eq("retry advances by one stamp", cfg.sections.fight1.seq, 2)
	eq("the live fight gets its committed stamp", nextFight.seq, 2)
	eq("the restored fight has the same stamp", MDM.NewSegmentStore(cfg):Load(nil):GetSegment(1).seq, 2)
	store:ResetFights()
	reject = true
	local name, saved = store:MigrateStep()
	eq("failed cleanup identifies the attempted slot", name, "fight1")
	eq("failed cleanup reports failure", saved, false)
	eq("failed cleanup leaves the slot pending", store:HasWork(), true)
	reject = false
	eq("cleanup retries the same slot", store:MigrateStep(), "fight1")
	eq("successful cleanup clears the slot", cfg.sections.fight1, nil)
end

print("== reset stamps exclude old fights and overall through slot reuse ==")
do
	local cfg = newConfig()
	local store = MDM.NewSegmentStore(cfg)
	store:SaveFight(fight(100), 5)
	store:SaveOverall(fight(100))
	local opts = {fightResetSeq = store:ResetFights(), overallGeneration = 1}
	local pending = MDM.NewSegmentStore(cfg)
	local mgr = pending:Load(nil, opts)
	eq("old slots are already hidden on restart", mgr:GetSegmentCount(), 0)
	eq("old overall is already hidden on restart", mgr:GetOverall(), nil)
	eq("old overall awaits physical cleanup", pending.overallDrop, true)
	pending:SaveFight(fight(200), 5)
	pending:SaveOverall(fight(200))
	local restored = MDM.NewSegmentStore(cfg):Load(nil, opts)
	eq("a new fight in the same slot remains visible", totals(restored), "200")
	eq("a new overall in the same section remains visible", restored:GetOverall().totals[1], 200)
end

print("== the previous layout (an index section, fights without stamps) is taken over a step at a time ==")
do
	local cfg = newConfig()
	-- as v0.6.1–v0.7.0 left it: the index orders the slots, newest first; slot 5 is a leftover
	-- nothing points at
	cfg.sections.fights = {v = 2, order = {2, 3, 1}}
	cfg.sections.fight1 = MDM.PackCombat(fight(100))
	cfg.sections.fight2 = MDM.PackCombat(fight(300))
	cfg.sections.fight3 = MDM.PackCombat(fight(200))
	cfg.sections.fight5 = MDM.PackCombat(fight(999))
	cfg.sections.overall = {v = 2, hour = 480000, combat = MDM.PackCombat(fight(600))}
	local store = MDM.NewSegmentStore(cfg)
	local mgr, migrated = store:Load(nil)
	eq("ordered by the index", totals(mgr), "300,200,100")
	eq("not the oldest layout", migrated, false)
	eq("loading wrote nothing", #cfg.log, 0)
	eq("work is waiting", store:HasWork(), true)
	eq("a step is one section", store:MigrateStep() ~= nil and #cfg.log, 1)
	-- the session ends here: the next one picks up where this one stopped
	local store2 = MDM.NewSegmentStore(cfg)
	eq("interrupted: same order next time", totals(store2:Load(nil)), "300,200,100")
	clearLog(cfg)
	local steps = 0
	while (store2:MigrateStep()) do steps = steps + 1 end
	eq("the rest: two fights, the leftover, the index", steps, 4)
	eq("...each step one write", #cfg.log, 4)
	eq("the leftover slot is gone", cfg.sections.fight5, nil)
	eq("the index is gone", cfg.sections.fights, nil)
	eq("every fight is stamped", cfg.sections.fight1.seq ~= nil and cfg.sections.fight2.seq ~= nil
		and cfg.sections.fight3.seq ~= nil, true)
	local store3 = MDM.NewSegmentStore(cfg)
	eq("the stamps keep the order", totals(store3:Load(nil)), "300,200,100")
	eq("nothing left to do", store3:HasWork(), false)
	-- a fight that ends while the old layout is still being taken over
	local cfgB = newConfig()
	cfgB.sections.fights = {v = 2, order = {1, 2}}
	cfgB.sections.fight1 = MDM.PackCombat(fight(200))
	cfgB.sections.fight2 = MDM.PackCombat(fight(100))
	local storeB = MDM.NewSegmentStore(cfgB)
	storeB:Load(nil)
	storeB:SaveFight(fight(300), 2)   -- the cap is 2: the oldest (slot 2) gives way
	eq("a new fight outranks the old ones", totals(MDM.NewSegmentStore(cfgB):Load(nil)), "300,200")
	while (storeB:MigrateStep()) do end
	eq("...and still does once the index is gone", totals(MDM.NewSegmentStore(cfgB):Load(nil)), "300,200")
end

print("== the overall: saved apart, expires after a long break, reset wipes all ==")
do
	local cfg = newConfig()
	local store = MDM.NewSegmentStore(cfg)
	store:SaveFight(fight(100), 5)
	clearLog(cfg)
	store:SaveOverall(fight(900), nil, 480000.5)
	eq("one section written", table.concat(cfg.log, ","), "overall")
	local loaded = MDM.NewSegmentStore(cfg)
	eq("overall restored", loaded:Load(nil):GetOverall().totals[1], 900)
	eq("its hour came back", loaded.overallHour, 480000.5)
	eq("an hour later: kept", loaded:OverallExpired(480001.5, 6), false)
	eq("seven hours later: expired", loaded:OverallExpired(480007.6, 6), true)
	eq("the clock went back a day: expired", loaded:OverallExpired(479976, 6), true)
	eq("no clock: kept", loaded:OverallExpired(nil, 6), false)
	eq("never stamped: kept", MDM.NewSegmentStore(newConfig()):OverallExpired(480000, 6), false)
	store:Reset()
	drain(store)   -- the slots go one per quiet tick
	eq("reset: no fight sections", cfg.sections.fight1, nil)
	eq("reset: no overall", cfg.sections.overall, nil)
	eq("reset: no index either", cfg.sections.fights, nil)
	eq("reset: nothing restored", MDM.NewSegmentStore(cfg):Load(nil):GetSegmentCount(), 0)
end

print("== what a packed fight no longer carries ==")
do
	local c = fight(100)
	c.buff_uptime = {Hero = {Fury = {ms = 4000, count = 2, icon = "tex", desc = "A paragraph of tooltip text."}}}
	local pk = MDM.PackCombat(c)
	local back = MDM.RestoreCombat(deepCopy(pk))
	eq("buff uptime kept", back.buff_uptime.Hero.Fury.ms, 4000)
	eq("...with its count", back.buff_uptime.Hero.Fury.count, 2)
	eq("buff icon kept", back.buff_uptime.Hero.Fury.icon, "tex")
	eq("buff description dropped", back.buff_uptime.Hero.Fury.desc, nil)
	eq("the live fight keeps its description", c.buff_uptime.Hero.Fury.desc ~= nil, true)
	eq("no raw spell container in the actor", pk.c[1][1].spells, nil)
	eq("serial dropped", pk.c[1][1].serial, nil)
end

--------------------------------------------------------------------------------
-- rows: a record's numbers as one line of text
--------------------------------------------------------------------------------
print("== a row: numbers in a fixed order, the zeros at the end left off ==")
do
	local F = {"a", "b", "c", "d"}
	eq("in the order of the fields", MDM.PackRow({a = 1200, b = 3, c = 0, d = 7}, F), "1200 3 0 7")
	eq("zeros at the end are not written", MDM.PackRow({a = 5, b = 0, c = 0, d = 0}, F), "5")
	eq("a missing field is a zero", MDM.PackRow({b = 2}, F), "0 2")
	eq("all zero: no row at all", MDM.PackRow({a = 0}, F), nil)
	eq("a negative number", MDM.PackRow({a = -350}, F), "-350")
	-- %d is a 32-bit long on the client's Lua; an evening's total passes it
	eq("past 2^31, in full", MDM.PackRow({a = 24529412345}, F), "24529412345")
	eq("a fraction keeps three places", MDM.PackRow({a = 667.4567}, F), "667.457")
	eq("...and no trailing zeros", MDM.PackRow({a = 12.5}, F), "12.5")
	-- Very old records can contain ordering fractions.
	eq("the tie-break seed is dropped", MDM.PackRow({a = 1000.0000013}, F), "1000")

	local back = MDM.UnpackRow("1200 3 0 7", F, {a = 0, b = 0, c = 0, d = 0})
	eq("read back", back.a == 1200 and back.b == 3 and back.c == 0 and back.d, 7)
	back = MDM.UnpackRow("5", F, {a = 0, b = 0, c = 0, d = 0})
	eq("what the row leaves off stays the constructor's zero", back.d, 0)
	back = MDM.UnpackRow("1000", F, {a = 0.0000013})
	eq("reading into an existing value is additive", back.a > 1000 and back.a < 1000.001, true)
	eq("no row: nothing changes", MDM.UnpackRow(nil, F, {a = 4}).a, 4)

	-- a row longer than the client can be trusted with is cut between numbers
	local wide, big = {}, {}
	for i = 1, 60 do wide[i] = "f" .. i; big["f" .. i] = 100000 + i end
	local row = MDM.PackRow(big, wide)
	eq("a long row is several strings", type(row), "table")
	local longest = 0
	for _, chunk in ipairs(row) do if (#chunk > longest) then longest = #chunk end end
	eq("none longer than 120 characters", longest <= 120, true)
	local out = MDM.UnpackRow(row, wide, {})
	eq("...and reads back whole", out.f1 == 100001 and out.f37 == 100037 and out.f60, 100060)
end

print("== a fight comes back from its rows as it went in ==")
do
	local c = MDM.RestoreCombat(deepCopy(packed.fights[2]))   -- fight 1 of the two above
	local live = parser:GetSegments():GetSegment(1)
	eq("it is that fight", c.combat_counter, live.combat_counter)
	local a, b = live:DamageContainer():GetActor(1), c:DamageContainer():GetActor("Hero")
	for _, f in ipairs({"total", "damage_taken", "totalabsorbed", "friendlyfire_total"}) do
		eq("hero " .. f, b[f], a[f])
	end
	local sa, sb = a.spells:GetSpell(100), b.spells:GetSpell(100)
	for k, v in pairs(sa) do
		if (type(v) == "number" and k ~= "id") then eq("spell " .. k, sb[k], v) end   -- the id is the key now
	end
	eq("spell targets", sb.targets.Boss, sa.targets.Boss)
	eq("actor targets", b.targets.Boss, a.targets.Boss)
	eq("fight length", c:GetCombatTime(), live:GetCombatTime())
	-- the death recap, event for event
	local da = live:MiscContainer():GetActor(2).deathLog[1]
	local db = c:MiscContainer():GetActor("Medic").deathLog[1]
	eq("death: the moment", db.tMs, da.tMs)
	eq("death: seconds into the fight", db.tFight, da.tFight)
	local ea, eb = da.events[1], db.events[1]
	eq("event: when", eb.tMs, ea.tMs)
	eq("event: what", eb.kind == ea.kind and eb.ability, ea.ability)
	eq("event: who", eb.source, ea.source)
	eq("event: how much", eb.amount, ea.amount)
	eq("event: the killing blow", eb.lethal, ea.lethal)
	eq("event: not a crit, not a miss", eb.crit == ea.crit and eb.miss, ea.miss)
	-- what only the health reconstruction needed stays behind
	eq("the per-step health delta is not saved", eb.hpd, nil)
	-- every name is written once per fight, joined into a list; one that cannot be joined (the
	-- separator, a quote: nothing says how the client escapes those) is kept as a table key, the
	-- way all names used to be
	local odd = MDM:NewCombat(false)
	local oa = odd:DamageContainer():GetOrCreateActor(1, "Hero", nil, true)
	oa.total = 300
	oa.targets['Mob "Crooked"; the first'] = 200
	oa.targets["Plain"] = 100
	odd:SetStartTime(0); odd:SetEndTime(4)
	local op = MDM.PackCombat(odd)
	eq("plain names are joined into one value", type(op.N) == "string" and op.N:find("Plain", 1, true) ~= nil, true)
	eq("an odd name is kept as a key", type(op.NX) == "table" and op.NX['Mob "Crooked"; the first'] ~= nil, true)
	eq("...and is not in the joined list", op.N:find("Crooked", 1, true), nil)
	eq("an actor that is only numbers and names is one string", type(op.c[1][1]), "string")
	local ob = MDM.RestoreCombat(deepCopy(op)):DamageContainer():GetActor("Hero")
	eq("both targets come back", ob.targets['Mob "Crooked"; the first'] == 200 and ob.targets.Plain, 100)
	-- a name is written once however many records use it
	local many = MDM:NewCombat(false)
	for i = 1, 20 do
		local a = many:DamageContainer():GetOrCreateActor(i, "Player" .. i, nil, true)
		a.total = 100 * i
		a.targets["The Same Boss Everyone Hits"] = 100 * i
		a.spells:GetOrCreateSpell("Strike", true).targets["The Same Boss Everyone Hits"] = 100 * i
	end
	many:SetStartTime(0); many:SetEndTime(4)
	local mp = MDM.PackCombat(many)
	local seen = 0
	for _ in (type(mp.N) == "table" and table.concat(mp.N, ";") or mp.N):gmatch("The Same Boss Everyone Hits") do seen = seen + 1 end
	eq("forty uses, one copy of the name", seen, 1)
end

print("== what the segment menu says about a fight and about the overall survives a save ==")
do
	local mgr = MDM.NewSegmentManager()
	local function fought(name, wallEnd)
		local c = mgr:StartSegment()
		c:SetStartTime(0); c:SetEndTime(30)
		c.contra, c.wallEnd = name, wallEnd
		mgr:MergeIntoOverall(c)
		return c
	end
	local first = fought("Вепрь", "08.10 21:40")
	fought("Boss", nil)
	local c = MDM.RestoreCombat(deepCopy(MDM.PackCombat(first)))
	eq("a fight: the wall clock at its end", c.wallEnd, "08.10 21:40")
	eq("a fight has no merge count", c.mergedN, nil)
	local o = MDM.RestoreCombat(deepCopy(MDM.PackCombat(mgr:GetOverall())))
	eq("the overall: how many fights", o.mergedN, 2)
	eq("the overall: the last names, newest first", o.mergedNames[1] .. "," .. o.mergedNames[2], "Boss,Вепрь")
	eq("the overall has no clock of its own", o.wallEnd, nil)
	eq("the restored names are a copy, not the packed table", o.mergedNames ~= mgr:GetOverall().mergedNames, true)
	-- a section written before these fields existed
	local old = deepCopy(MDM.PackCombat(first))
	old.we, old.mn, old.ml = nil, nil, nil
	local r = MDM.RestoreCombat(old)
	eq("an older section: nothing to say, nothing breaks", r.wallEnd == nil and r.mergedN == nil and r.mergedNames, nil)
	mgr:MergeIntoOverall(first)
	eq("an overall restored without a count starts counting", (function()
		local m2 = MDM.NewSegmentManager()
		m2.overall = r
		m2:MergeIntoOverall(first)
		return m2.overall.mergedN
	end)(), 1)
end

--------------------------------------------------------------------------------
print("== a spell used before and after a relog is one row of the overall ==")
-- An overall restored from the config keys its spells by name (an engine id cannot be saved), the
-- next live fight by id: merged as they came, the same spell was two rows of one name for the rest
-- of the session. A table key is the headless stand-in for a ResourceId.
do
	local K, K2 = setmetatable({}, {}), setmetatable({}, {})
	local names = {[K] = "Fireball", [K2] = "Mend"}
	local function nameOf(id) return names[id] end
	local function fight(dmgAmt, healAmt)
		local c = MDM:NewCombat(false)
		c:SetStartTime(0); c:SetEndTime(10)
		local dealer = c:DamageContainer():GetOrCreateActor(1, "Hero", nil, true)
		dealer.grupo, dealer.total = true, dmgAmt
		local sp = dealer.spells:GetOrCreateSpell(K, true)
		sp.nome = "Fireball"   -- a damage event carries its ability's name
		sp.total, sp.counter, sp.n_amt, sp.n_total, sp.n_min, sp.n_max = dmgAmt, 1, 1, dmgAmt, dmgAmt, dmgAmt
		local medic = c:HealContainer():GetOrCreateActor(2, "Medic", nil, true)
		medic.grupo, medic.total = true, healAmt
		local hs = medic.spells:GetOrCreateSpell(K2, true)   -- a heal event names nothing
		hs.total, hs.counter, hs.n_amt, hs.n_total, hs.n_min, hs.n_max = healAmt, 1, 1, healAmt, healAmt, healAmt
		return c
	end
	local function rows(actor) local n = 0; for _ in pairs(actor.spells._ActorTable) do n = n + 1 end; return n end
	local before = MDM:NewCombat(false)
	before:Merge(fight(1000, 400), nameOf)
	local packed = MDM.PackCombat(before, nameOf)
	local overall = MDM.RestoreCombat(deepCopy(packed))   -- the login after a relog
	overall:Merge(fight(3000, 600), nameOf)               -- the first fight after it
	local heroAfter = overall:DamageContainer():GetActor("Hero")
	eq("damage: one row, not two", rows(heroAfter), 1)
	local row = heroAfter.spells._ActorTable[K]
	eq("...under the live id again (its icon, its tooltip)", row ~= nil and row.id == K, true)
	eq("...the sum of both sessions", row and row.total, 4000)
	eq("...its min and max kept", row and (row.n_min .. "/" .. row.n_max), "1000/3000")
	local medic = overall:HealContainer():GetActor("Medic")
	eq("heal (named by the resolver, not the event): one row", rows(medic), 1)
	eq("...summed", medic.spells._ActorTable[K2] and medic.spells._ActorTable[K2].total, 1000)
	-- no resolver: a heal has no name to find its row by, and keeps one of its own (as before)
	local bare = MDM.RestoreCombat(deepCopy(packed))
	bare:Merge(fight(3000, 600))
	eq("no resolver: a nameless heal keeps a row of its own", rows(bare:HealContainer():GetActor("Medic")), 2)
	eq("...a damage spell named by its event still finds its row", rows(bare:DamageContainer():GetActor("Hero")), 1)
	-- and the overall still saves as it did: under the name, once
	local again = MDM.RestoreCombat(deepCopy(MDM.PackCombat(overall, nameOf)))
	eq("saved again: one row under the name", again:DamageContainer():GetActor("Hero").spells:GetSpell("Fireball").total, 4000)
end

print(string.format("%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
