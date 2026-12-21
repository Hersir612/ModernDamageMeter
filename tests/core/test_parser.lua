-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the FULL data layer: Allods events -> parser -> the real ported
-- Details! classes. Run from repo root:  luajit Scripts/core/tests/test_parser.lua
-- Drives synthetic damage/heal through the per-unit-filtering mock engine and asserts the
-- real combat's aggregates, DPS/HPS, fight segmentation, and per-unit filtering.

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
local Engine = dofile("tests/mock/engine_mock.lua")

local MDM = _G.MDM
MDM.GetOrderNumber = function() return 0 end   -- exact totals (no sort tiebreaker)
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
local function heal(p) return "EVENT_UNIT_HEAL_RECEIVED", p end
local CS = "EVENT_OBJECT_COMBAT_STATUS_CHANGED"

--------------------------------------------------------------------------------
print("== Allods events -> parser -> real classes ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})

	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})
	parser:SetClock(0);    engine:Fire(dmg({sourceId=1, targetId=50, amount=1000, spellId=100, sourceName="Hero", targetName="Boss"}))
	parser:SetClock(1000); engine:Fire(dmg({sourceId=1, targetId=50, amount=2000, spellId=100, isCritical=true, sourceName="Hero", targetName="Boss"}))
	parser:SetClock(1500); engine:Fire(heal({sourceId=2, targetId=1, heal=800, spellId=200, sourceName="Medic", targetName="Hero"}))
	parser:SetClock(2000); engine:Fire(dmg({sourceId=1, targetId=50, amount=500, sourceName="Hero", targetName="Boss"}))   -- melee
	parser:SetClock(2500); engine:Fire(heal({sourceId=2, targetId=1, heal=1000, overload=200, isCritical=true, spellId=200, sourceName="Medic", targetName="Hero"}))
	parser:SetClock(3000); engine:Fire(dmg({sourceId=1, targetId=51, amount=1500, spellId=100, sourceName="Hero", targetName="Add"}))
	parser:SetClock(3500); engine:Fire(heal({sourceId=2, targetId=1, heal=0, overload=500, spellId=200, sourceName="Medic", targetName="Hero"}))

	parser:SetClock(3500); engine:Fire(CS, {inCombat = false, objectId = 1})
	parser:Tick(1000); parser:Tick(1000); parser:Tick(1000); parser:Tick(1000)   -- off-battle -> stop

	local combat = parser:GetCombat()
	local hero = combat:DamageContainer():GetActor(1)
	eq("hero.total", hero.total, 5000)
	eq("hero.targets.Boss", hero.targets["Boss"], 3500)
	eq("hero.targets.Add", hero.targets["Add"], 1500)
	local s100 = hero.spells:GetSpell(100)
	eq("spell100.total", s100.total, 4500)
	eq("spell100.counter", s100.counter, 3)
	eq("spell100.n_amt", s100.n_amt, 2)
	eq("spell100.c_amt", s100.c_amt, 1)
	eq("spell100.c_total", s100.c_total, 2000)
	eq("melee(spell1).total", hero.spells:GetSpell(1).total, 500)
	eq("boss.damage_taken", combat:DamageContainer():GetActor(50).damage_taken, 3500)
	eq("combat.totals[1]", combat.totals[1], 5000)

	local medic = combat:HealContainer():GetActor(2)
	eq("medic.total(effective)", medic.total, 1800)
	eq("medic.totalover", medic.totalover, 700)
	local s200 = medic.spells:GetSpell(200)
	eq("spell200.total", s200.total, 1800)
	eq("spell200.overheal", s200.overheal, 700)
	eq("hero.healing_taken", combat:HealContainer():GetActor(1).healing_taken, 1800)
	eq("combat.totals[2]", combat.totals[2], 1800)
	eq("partial heal on the graph", combat.timeline[2][2], 1000)
	eq("pure overheal on the graph", combat.timeline[2][3], 0)

	eq("collecting(stopped)", parser:IsCollecting(), false)
	eq("GetCombatTime", combat:GetCombatTime(), 3.5)
	eq("hero.last_dps", hero.last_dps, 5000 / 3.5)
	eq("medic.last_hps", medic.last_hps, 1800 / 3.5)
end

--------------------------------------------------------------------------------
print("== post-combat healing does NOT blank the segment (regression) ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})

	-- a fight: combat-status + Hero damage, then it ends (status off + off-battle timeout)
	parser:SetClock(0);    engine:Fire(CS, {inCombat = true, objectId = 1})
	parser:SetClock(0);    engine:Fire(dmg({sourceId=1, targetId=50, amount=4000, spellId=100, sourceName="Hero", targetName="Boss"}))
	parser:SetClock(1000); engine:Fire(CS, {inCombat = false, objectId = 1})
	parser:Tick(1000); parser:Tick(1000); parser:Tick(1000); parser:Tick(1000)   -- off-battle (>3s) -> StopFight
	eq("fight stopped", parser:IsCollecting(), false)
	eq("fight has damage", parser:GetCombat().totals[1], 4000)
	eq("no history yet", parser:GetSegments():GetSegmentCount(), 0)

	-- healers top the group off AFTER the fight — this must NOT open a new (empty) segment
	parser:SetClock(5000); engine:Fire(heal({sourceId=2, targetId=1, heal=900, spellId=200, sourceName="Medic", targetName="Hero"}))
	eq("post-combat heal didn't start a fight", parser:IsCollecting(), false)
	eq("current still the finished fight", parser:GetCombat().totals[1], 4000)
	eq("segment not rotated away", parser:GetSegments():GetSegmentCount(), 0)
	eq("current not blanked", parser:GetCombat():IsEmpty(), false)
end

--------------------------------------------------------------------------------
print("== post-combat-status healing does NOT hold the fight open (exit-combat bug) ==")
do
	-- the fight is still `collecting` when combat-status goes false; healers then top the group
	-- off every tick. Heals must NOT keep resetting the off-battle window, or the meter never
	-- leaves combat. (Damage still keeps a live fight alive — see the flaky-IsInCombat test.)
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})
	parser:SetClock(0); engine:Fire(dmg({sourceId=1, targetId=50, amount=1000, spellId=100, sourceName="Hero", targetName="Boss"}))
	eq("fight running", parser:IsCollecting(), true)
	parser:SetClock(1000); engine:Fire(CS, {inCombat = false, objectId = 1})   -- avatar leaves combat
	-- steady post-combat healing for 6s — under the old (heal resets idle) model this looped forever
	for t = 2, 7 do
		parser:SetClock(t * 1000)
		engine:Fire(heal({sourceId=2, targetId=1, heal=300, spellId=200, sourceName="Medic", targetName="Hero"}))
		parser:Tick(1000)
	end
	eq("fight exited despite post-combat heals", parser:IsCollecting(), false)
end

--------------------------------------------------------------------------------
print("== UniverseMeter model: in-combat opens + keeps a fight, decays once out of combat ==")
do
	-- UM ShouldCollectData: while object.IsInCombat (re-polled each Tick) is true the off-battle timer
	-- resets; once nobody is in combat it accrues and the fight stops after maxOffBattleSec. Damage
	-- does NOT reset the timer (UM) — only the live combat state does.
	local inCombat = {}
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3,
		combatResolver = function(id) return inCombat[id] == true end})
	parser:SetRoster({[1] = "Hero", [2] = "Ally"})
	inCombat[2] = true   -- Ally is in combat
	parser:SetClock(1000); engine:Fire(dmg({sourceId=2, targetId=50, amount=500, sourceName="Ally", targetName="Boss"}))
	eq("a hit while in combat opens a fight", parser:IsCollecting(), true)
	for t = 2, 8 do   -- steady damage; being in combat keeps it alive well past the off-battle window
		parser:SetClock(t * 1000)
		engine:Fire(dmg({sourceId=2, targetId=50, amount=100, sourceName="Ally", targetName="Boss"}))
		parser:Tick(1000)
	end
	eq("still collecting while in combat", parser:IsCollecting(), true)
	inCombat[2] = false   -- combat ends: the poll goes false -> off-battle accrues -> stop
	parser:Tick(1000); parser:Tick(1000); parser:Tick(1000); parser:Tick(1000)
	eq("stops after off-battle once out of combat", parser:IsCollecting(), false)
	eq("trimmed + frozen to the last hit (clock 8000)", parser:GetCombat():GetEndTime(), 8.0)
end

--------------------------------------------------------------------------------
print("== a teammate still in combat keeps the fight alive (UM ShouldCollectData over the group) ==")
do
	-- UM's ShouldCollectData polls the avatar AND every roster unit/pet — so a teammate still fighting
	-- (even after the avatar's own poll drops) keeps the segment open, and it closes once nobody is.
	local inCombat = {}
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3,
		combatResolver = function(id) return inCombat[id] == true end})
	parser:SetRoster({[1] = "Hero", [2] = "Ally"})
	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})
	parser:SetClock(0); engine:Fire(dmg({sourceId=1, targetId=50, amount=1000, spellId=100, sourceName="Hero", targetName="Boss"}))
	inCombat[2] = true                                              -- Ally is still fighting (avatar poll may be false)
	for t = 2, 7 do parser:SetClock(t * 1000); parser:Tick(1000) end           -- 6s, no avatar activity
	eq("stays in combat while a teammate fights", parser:IsCollecting(), true)
	inCombat[2] = false                                            -- the whole group disengages
	parser:Tick(1000); parser:Tick(1000); parser:Tick(1000); parser:Tick(1000)   -- off-battle elapses -> close
	eq("closes once the group is out of combat", parser:IsCollecting(), false)
end

--------------------------------------------------------------------------------
print("== a group member's fall does not start the group's clock ==")
do
	-- the report: someone invited to the group took damage from the world (a fall), and the fight
	-- timer started for everybody. Such a member is "in combat" for a few seconds; nobody hit anybody.
	local inCombat = {}
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3,
		combatResolver = function(id) return inCombat[id] == true end})
	parser:SetRoster({[1] = "Hero", [2] = "Ally"})
	inCombat[2] = true
	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 2})
	eq("a member's combat flag opens nothing", parser:IsCollecting(), false)
	engine:Fire(dmg({targetId = 2, amount = 300, targetName = "Ally"}))                 -- the fall: no source
	eq("...nor does damage from nobody", parser:IsCollecting(), false)
	engine:Fire(dmg({sourceId = 2, targetId = 2, amount = 300, sourceName = "Ally", targetName = "Ally"}))
	eq("...nor a hit a unit deals itself", parser:IsCollecting(), false)
	engine:Fire(heal({sourceId = 1, targetId = 1, heal = 50, spellId = 300}))           -- the avatar's regeneration
	eq("...nor a heal while that member is 'in combat'", parser:IsCollecting(), false)
	engine:Fire(heal({sourceId = 2, targetId = 2, heal = 50, spellId = 300}))           -- the member's own
	eq("...the member's included", parser:IsCollecting(), false)
	eq("nothing was rotated into history", parser:GetSegments():GetSegmentCount(), 0)
	-- a real fight still opens on its first hit, and the heal just ahead of it is not lost
	engine:Fire(dmg({sourceId = 2, targetId = 50, amount = 500, sourceName = "Ally", targetName = "Boss"}))
	eq("the member's first hit on an enemy opens the fight", parser:IsCollecting(), true)
	eq("the heal ahead of it was replayed", parser:GetCombat():HealContainer():GetActor(2) ~= nil, true)
	-- and the avatar's own flag still opens one at once (a boss that engages first)
	local e2 = Engine.new()
	local p2 = Parser.New({engine = e2, avatarId = 1, combatResolver = function() return true end})
	p2:SetRoster({[1] = "Hero"})
	p2:SetClock(0); e2:Fire(CS, {inCombat = true, objectId = 1})
	eq("the avatar's own flag opens a fight", p2:IsCollecting(), true)
end

--------------------------------------------------------------------------------
print("== a lingering DoT out of combat does NOT open a new fight (UM opens only when in combat) ==")
do
	-- UM opens a fight on a hit only when ShouldCollectData (in combat) or the hit is lethal, so a DoT
	-- ticking after combat ended can't spin up a new (empty) segment and reset the displayed log.
	local inCombat = {[1] = true}
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3,
		combatResolver = function(id) return inCombat[id] == true end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0); engine:Fire(dmg({sourceId=1, targetId=50, amount=5000, spellId=100, sourceName="Hero", targetName="Boss"}))
	eq("fight opened (in combat)", parser:IsCollecting(), true)
	inCombat[1] = false                                       -- combat ends
	parser:Tick(1000); parser:Tick(1000); parser:Tick(1000); parser:Tick(1000)   -- off-battle -> StopFight
	eq("fight stopped", parser:IsCollecting(), false)
	local finished = parser:GetCombat()
	eq("finished fight kept its data", finished:DamageContainer():GetActor(1).total, 5000)
	-- a lingering DoT ticks AFTER combat ended (out of combat) — must NOT open a new segment
	parser:SetClock(8000); engine:Fire(dmg({sourceId=1, targetId=50, amount=200, spellId=100, sourceName="Hero", targetName="Boss"}))
	eq("DoT did not open a new fight", parser:IsCollecting(), false)
	eq("no history rotated (log not reset)", parser:GetSegments():GetSegmentCount(), 0)
	eq("current is still the finished fight", parser:GetCombat() == finished, true)
	eq("DoT dropped (total unchanged)", parser:GetCombat():DamageContainer():GetActor(1).total, 5000)
end


--------------------------------------------------------------------------------
print("== per-unit filtering + resubscription ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})

	eq("roster source delivered", engine:Fire(dmg({sourceId=1, targetId=50, amount=100, sourceName="Hero", targetName="Boss"})), 1)
	eq("non-roster source filtered", engine:Fire(dmg({sourceId=99, targetId=50, amount=9999, sourceName="X", targetName="Boss"})), 0)
	eq("totals unaffected by filtered", parser:GetCombat().totals[1], 100)
	eq("no actor for filtered source", parser:GetCombat():DamageContainer():GetActor(99), nil)

	parser:SetRoster({[2] = "Medic", [3] = "Ally3"})   -- 1 unsubscribed, 3 subscribed
	eq("old source now filtered", engine:Fire(dmg({sourceId=1, targetId=50, amount=1, sourceName="Hero", targetName="Boss"})), 0)
	eq("new source now delivered", engine:Fire(dmg({sourceId=3, targetId=50, amount=1, sourceName="Ally3", targetName="Boss"})), 1)
end

--------------------------------------------------------------------------------
print("== friendly fire + deaths (#3) ==")
do
	local engine = Engine.new()
	local deadFlags = {}
	local parser = Parser.New({engine = engine, avatarId = 1,
		deadResolver = function(id) return deadFlags[id] end})
	parser:SetRoster({[1] = "Hero", [2] = "Ally"})
	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})

	parser:SetClock(0);   engine:Fire(dmg({sourceId=1, targetId=50, amount=1000, sourceName="Hero", targetName="Boss"}))
	parser:SetClock(100); engine:Fire(dmg({sourceId=1, targetId=2,  amount=300,  sourceName="Hero", targetName="Ally"}))   -- friendly fire
	local hero = parser:GetCombat():DamageContainer():GetActor(1)
	-- Details! semantics: friendly fire goes to friendlyfire_total + the per-friend table,
	-- NOT into total / combat totals (parser.lua is_friendly_fire branch)
	eq("hero.total (FF excluded)", hero.total, 1000)
	eq("hero.friendlyfire (hit Ally)", hero.friendlyfire_total, 300)
	eq("FF per-friend table", hero.friendlyfire["Ally"] and hero.friendlyfire["Ally"].total, 300)
	eq("combat totals exclude FF", parser:GetCombat().totals[1], 1000)
	eq("ally damage_taken counts FF", parser:GetCombat():DamageContainer():GetActor(2).damage_taken, 300)

	deadFlags[2] = true            -- Ally dies: the engine says so, the next Tick records it
	engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	parser:Tick(1000)
	eq("ally death recorded", parser:GetCombat():MiscContainer():GetActor(2).dead, 1)
	parser:Tick(1000)             -- still dead -> not double-counted
	eq("death not double-counted", parser:GetCombat():MiscContainer():GetActor(2).dead, 1)
end

--------------------------------------------------------------------------------
print("== the out-of-combat roster sweep is paid once per tick, not once per event ==")
do
	-- object.IsInCombat over a 25-man roster + pets is ~30 engine calls, and OnDamage/OnHeal used
	-- to run the whole sweep on EVERY event while no fight was open (a lingering DoT, a healer
	-- topping the group off). Each call is a C call that can bump the handler's error counter
	-- toward the engine's 100-error auto-disable. The avatar stays live-probed; the rest is cached
	-- for the tick.
	local engine = Engine.new()
	local probes = 0
	local roster, pets = {}, {}
	for i = 1, 25 do roster[i] = "Raider" .. i end
	for i = 1, 5 do pets[100 + i] = i end
	local parser = Parser.New({engine = engine, avatarId = 1,
		combatResolver = function() probes = probes + 1; return false end})
	parser:SetRoster(roster, pets)

	local hit = {sourceId = 1, targetId = 50, amount = 10, spellId = 7, sourceName = "Raider1", targetName = "Boss"}
	probes = 0
	engine:Fire(dmg(hit))
	local first = probes
	probes = 0
	for _ = 1, 10 do engine:Fire(dmg(hit)) end
	eq("first event sweeps the roster", first > 10, true)
	-- the avatar's "not in combat" is cached for the tick as well: a DoT tail of a hundred events
	-- used to ask it a hundred times
	eq("further events in the tick cost nothing", probes, 0)

	probes = 0
	parser:Tick(1000)                      -- a new tick expires the cached sweep (and the avatar's idle answer)
	engine:Fire(dmg(hit))
	eq("the next tick sweeps again", probes > 10, true)

	-- a teammate entering combat must be seen at once, not at the next tick
	probes = 0
	engine:Fire(dmg(hit))                  -- warm the cache inside this tick
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 7})
	eq("a combat-status event drops the cache", parser._sweepTick, nil)
	-- ...and the avatar's own combat-status event drops its idle answer
	parser:Tick(1000)
	engine:Fire(dmg(hit))
	eq("the avatar is idle this tick", parser._avatarIdleTick, parser.tickSeq)
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	eq("the avatar's combat-status event drops it", parser._avatarIdleTick, nil)
end

--------------------------------------------------------------------------------
print("== the death-edge state is pruned with the roster ==")
do
	local engine = Engine.new()
	local dead = {}
	local parser = Parser.New({engine = engine, avatarId = 1,
		deadResolver = function(id) return dead[id] and true or false end})
	parser:SetRoster({[1] = "Hero", [2] = "Mate", [3] = "Guest"})
	parser:Tick(1000)                       -- reads every newcomer once -> one _deadState entry each
	local function count(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end
	eq("state for every roster unit", count(parser._deadState), 3)
	parser:SetRoster({[1] = "Hero"})         -- the group breaks up
	eq("state pruned to the new roster", count(parser._deadState), 1)
	eq("the remaining unit kept its state", parser._deadState[1] ~= nil, true)
end

--------------------------------------------------------------------------------
print("== non-roster names are resolved once, not once per event ==")
-- The events do not carry the target's name (EVENT_UNIT_DAMAGE_RECEIVED documents sourceName but
-- no targetName; EVENT_UNIT_HEAL_RECEIVED carries none at all), so every hit on a boss used to cost
-- object.IsExist + object.GetName + FromWString to re-derive a string that had not moved.
do
	local engine = Engine.new()
	local calls = 0
	local known = {[77] = "Boss"}
	local parser = Parser.New({engine = engine, avatarId = 1,
		combatResolver = function() return true end,
		nameResolver = function(id) calls = calls + 1; return known[id] end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	for _ = 1, 20 do
		engine:Fire(dmg({sourceId = 1, targetId = 77, amount = 10, spellId = 5, sourceName = "Hero"}))
	end
	eq("20 hits on the same boss -> one resolve", calls, 1)
	eq("the name is right", parser:GetCombat():DamageContainer():GetActor(77).nome, "Boss")

	-- a resolver that cannot answer yet (object out of range, the real one answers nil) must NOT be
	-- cached: the name has to appear as soon as the engine knows it. It is asked again once a tick,
	-- not on every event (an unnamed unit can be hit or healed on every one).
	calls = 0
	local function hit88() engine:Fire(dmg({sourceId = 1, targetId = 88, amount = 10, spellId = 5, sourceName = "Hero"})) end
	for _ = 1, 3 do hit88() end
	eq("an unnamed id is asked once in a tick", calls, 1)
	eq("...its actor carries the stand-in meanwhile", parser:GetCombat():DamageContainer():GetActor(88).nome, "unit:88")
	parser:Tick(1000)
	hit88()
	eq("...asked again the next tick", calls, 2)
	known[88] = "Add"
	parser:Tick(1000)
	hit88()
	eq("and picked up once the engine answers", parser._nameCache[88], "Add")
	eq("the actor it opened under the stand-in takes the name", parser:GetCombat():DamageContainer():GetActor(88).nome, "Add")
	hit88(); hit88()
	eq("named: not asked again", calls, 3)

	-- the engine recycles an ObjectId after its object despawns, so the cache is per fight
	parser:StopFight()
	parser:StartFight()
	eq("a new fight starts with a clean cache", next(parser._nameCache), nil)
end

--------------------------------------------------------------------------------
print("== a roster member's name is not re-converted from the event's WString ==")
-- params.sourceName is a WString: turning it into a Lua string is a C call plus a fresh string,
-- and for a raider we already hold that exact text in the roster. Order is roster -> the event's
-- own name -> NameOf, so a stranger's name still comes from the event and costs one conversion.
do
	local savedFromWS = rawget(_G, "FromWS")
	local wsCalls = 0
	_G.FromWS = function(w) wsCalls = wsCalls + 1; return (type(w) == "table") and w.ws or w end

	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1,
		combatResolver = function() return true end,
		nameResolver = function() return nil end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	for _ = 1, 20 do
		engine:Fire(dmg({sourceId = 1, targetId = 90, amount = 10, spellId = 5,
			sourceName = {ws = "Hero"}}))
	end
	eq("20 hits by a raider -> no WString conversions", wsCalls, 0)
	eq("and the roster name is what was recorded",
		parser:GetCombat():DamageContainer():GetActor(1).nome, "Hero")

	-- a stranger hitting us: the event's name is still the cheapest source there is (a fresh id —
	-- 90 above is already an actor, and GetOrCreateActor never renames one)
	engine:Fire(dmg({sourceId = 91, targetId = 1, amount = 10, spellId = 6,
		sourceName = {ws = "Wolf"}}))
	eq("a stranger's name comes from the event", wsCalls, 1)
	eq("and it is recorded", parser:GetCombat():DamageContainer():GetActor(91).nome, "Wolf")

	-- ...and only once: the next 19 bites by the same wolf find the name in the per-fight cache
	for _ = 1, 19 do
		engine:Fire(dmg({sourceId = 91, targetId = 1, amount = 10, spellId = 6, sourceName = {ws = "Wolf"}}))
	end
	eq("the same stranger again: no further conversions", wsCalls, 1)
	eq("the event's name went into the per-fight cache", parser._nameCache[91], "Wolf")

	-- the ability's display name is a WString too, the same text for the same id every time
	wsCalls = 0
	for _ = 1, 20 do
		engine:Fire(dmg({sourceId = 1, targetId = 90, amount = 10, spellId = 7, sourceName = {ws = "Hero"},
			ability = {ws = "Fireball"}}))
	end
	eq("20 casts of one ability -> one conversion of its name", wsCalls, 1)
	local hero = parser:GetCombat():DamageContainer():GetActor(1)
	eq("and the spell row carries it", hero.spells:GetOrCreateSpell(7).nome, "Fireball")
	-- an id-less ability is keyed by its name: the text has to be read to find the row at all
	wsCalls = 0
	for _ = 1, 5 do
		engine:Fire(dmg({sourceId = 1, targetId = 90, amount = 10, sourceName = {ws = "Hero"}, ability = {ws = "Swipe"}}))
	end
	eq("an id-less ability converts every time", wsCalls, 5)

	-- both caches are per fight (ObjectIds are recycled; a DoT's buffId is a live instance)
	parser:StopFight()
	parser:StartFight()
	eq("a new fight: the ability names start over", next(parser._abilityName), nil)

	_G.FromWS = savedFromWS
end

--------------------------------------------------------------------------------
print("== misses and dodges are their own outcome, not zero-damage normal hits ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 1000, spellId = 7}))
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 3000, spellId = 7}))
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 0, isMiss = true, spellId = 7}))
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 0, isDodge = true, spellId = 7}))
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 0, isDodge = true, spellId = 7}))
	-- a flag on a hit that DID land is not a miss: the damage counts
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 500, isMiss = true, spellId = 7}))
	local sp = parser:GetCombat():DamageContainer():GetActor(1).spells:GetSpell(7)
	eq("misses counted", sp.MISS, 1)
	eq("dodges counted", sp.DODGE, 2)
	eq("counter = every swing", sp.counter, 6)
	eq("normal hits = only what landed", sp.n_amt, 3)
	eq("normal min is a real hit", sp.n_min, 500)
	eq("normal total", sp.n_total, 4500)
	eq("spell total", sp.total, 4500)
end

--------------------------------------------------------------------------------
print("== the defence is split per kind, by the amount it prevented ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 800, spellId = 8, shieldBlock = 200}))
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 900, spellId = 8, parry = 100, resist = 50}))
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 600, spellId = 8, barrier = 300, absorb = 100,
		runesAbsorb = 40, toMount = 10, multipliersAbsorb = -25}))
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 1000, spellId = 8}))   -- nothing reduced
	local sp = parser:GetCombat():DamageContainer():GetActor(1).spells:GetSpell(8)
	eq("block: one hit, 200 prevented", sp.blk_amt .. "/" .. sp.blk_dmg, "1/200")
	eq("parry: 100", sp.par_dmg, 100)
	eq("resist: 50", sp.res_dmg, 50)
	eq("barrier: 300", sp.bar_dmg, 300)
	eq("absorb + runes + mount: 150", sp.abs_dmg, 150)
	eq("multipliers keep their sign", sp.mul_dmg, -25)
	eq("reduced hits (an amplified hit still counts its other kinds)", sp.mit_amt, 3)
	eq("reduced total", sp.mit_total, 200 + 150 + 450)
	eq("reduced min per hit", sp.mit_min, 150)
	eq("reduced max per hit", sp.mit_max, 450)
end

--------------------------------------------------------------------------------
print("== Shields: what a member's shields absorbed, on the member ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0)
	-- the boss hits the Hero through a shield, a barrier and the mount
	engine:Fire(dmg({sourceId = 60, targetId = 1, amount = 700, absorb = 300, barrier = 150, toMount = 50, spellId = 9}))
	engine:Fire(dmg({sourceId = 60, targetId = 1, amount = 1000, spellId = 9}))
	-- the Hero's own hit on a shielded boss is NOT the group's shield
	engine:Fire(dmg({sourceId = 1, targetId = 60, amount = 400, absorb = 999, spellId = 7}))
	-- healing carries no shield flag at all any more: a heal never feeds this mode
	engine:Fire(heal({sourceId = 2, targetId = 1, heal = 500, spellId = 200, isLifeSteal = true}))
	local dc = parser:GetCombat():DamageContainer()
	eq("Hero's shields absorbed 500", dc:GetActor(1).totalabsorbed, 500)
	eq("the boss gets nothing", dc:GetActor(60).totalabsorbed, 0)
	eq("the heal container keeps no shield total", parser:GetCombat():HealContainer():GetActor(2).totalabsorb, 0)
	-- a member who never hit anything exists in the damage container only as a victim, and the
	-- mode is group-only: the victim path has to mark them as group
	engine:Fire(dmg({sourceId = 60, targetId = 2, amount = 100, absorb = 80, spellId = 9}))
	eq("a healer who only got hit is a group row", dc:GetActor(2).grupo, true)
	eq("the heal spell is keyed by its id, never 'Bloodlust'",
		parser:GetCombat():HealContainer():GetActor(2).spells:GetSpell(200) ~= nil, true)
end

--------------------------------------------------------------------------------
print("== wound difficulty is recorded on the heal spell ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0)
	engine:Fire(dmg({sourceId = 60, targetId = 1, amount = 100, spellId = 9}))   -- a hit opens the fight; a heal does not
	engine:Fire(heal({sourceId = 2, targetId = 1, heal = 500, resisted = 120, runeResisted = 30, spellId = 201}))
	engine:Fire(heal({sourceId = 2, targetId = 1, heal = 500, spellId = 201}))
	eq("wounds = resisted + runeResisted",
		parser:GetCombat():HealContainer():GetActor(2).spells:GetSpell(201).wounds, 150)
end

--------------------------------------------------------------------------------
print("== an id-less ability is keyed by name AND school ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	engine:Fire(dmg({sourceId = 60, targetId = 1, amount = 100, ability = "Strike", sysSubElement = "ENUM_SubElement_FIRE"}))
	engine:Fire(dmg({sourceId = 60, targetId = 1, amount = 200, ability = "Strike", sysSubElement = "ENUM_SubElement_PHYSICAL"}))
	engine:Fire(dmg({sourceId = 60, targetId = 1, amount = 300, ability = "Strike", sysSubElement = "ENUM_SubElement_FIRE"}))
	local spells = parser:GetCombat():DamageContainer():GetActor(60).spells
	local fire = spells:GetSpell("Strike|ENUM_SubElement_FIRE")
	local phys = spells:GetSpell("Strike|ENUM_SubElement_PHYSICAL")
	eq("fire Strike is its own spell", fire and fire.total, 400)
	eq("physical Strike is its own spell", phys and phys.total, 200)
	eq("the display name has no school", fire and fire.nome, "Strike")
	eq("SpellKeyName strips the school", MDM.SpellKeyName("Strike|ENUM_SubElement_FIRE"), "Strike")
	eq("SpellKeyName leaves a plain name", MDM.SpellKeyName("Heal"), "Heal")
end

--------------------------------------------------------------------------------
print("== a pull's opener that beats the combat flag is replayed into the fight ==")
do
	local engine = Engine.new()
	local inCombat = false
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return inCombat end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0)
	-- the opener lands before anyone is flagged in combat
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 1000, spellId = 7}))
	engine:Fire(heal({sourceId = 2, targetId = 1, heal = 300, spellId = 200}))
	eq("no fight opened yet", parser:IsCollecting(), false)
	parser:SetClock(400)
	inCombat = true
	-- the engine raises the avatar's combat-status event along with the flag; the idle answer the
	-- poll just gave is cached for the tick, and this event is what drops it
	engine:Fire(CS, {inCombat = true, objectId = 1})
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 2000, spellId = 7}))
	local combat = parser:GetCombat()
	local sp = combat:DamageContainer():GetActor(1).spells:GetSpell(7)
	eq("the opener is in the fight", combat:DamageContainer():GetActor(1).total, 3000)
	eq("replayed first, in arrival order (two hits)", sp.counter, 2)
	eq("the stashed heal is in too", combat:HealContainer():GetActor(2).total, 300)
	eq("the stash is spent", #parser._stash, 0)
end
do
	-- the flag flips and NO status event follows (not what the client does — the contract if it ever
	-- happens): the idle answer holds for the tick, the hit is stashed, the next tick re-reads the
	-- flag, and nothing is lost
	local engine = Engine.new()
	local inCombat = false
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return inCombat end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 1000, spellId = 7}))
	inCombat = true
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 2000, spellId = 7}))
	eq("without the status event: not yet (the idle answer is cached for the tick)", parser:IsCollecting(), false)
	parser:SetClock(1000); parser:Tick(1000)
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 3000, spellId = 7}))
	eq("the next tick re-reads the flag and opens the fight", parser:IsCollecting(), true)
	eq("with every stashed hit replayed", parser:GetCombat():DamageContainer():GetActor(1).total, 6000)
end
do
	-- ...but an out-of-combat hit that no fight follows expires, and never reaches a later fight
	local engine = Engine.new()
	local inCombat = false
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return inCombat end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 1000, spellId = 7}))
	-- held through the tick it arrived in and the next one (an opener that lands just before a tick
	-- boundary must survive the flag arriving just after it), gone with the tick after that
	parser:SetClock(1500)
	parser:Tick(1500)
	eq("still held through the next tick", #parser._stash, 1)
	parser:SetClock(2500)
	parser:Tick(1000)
	eq("expired with the tick after that", #parser._stash, 0)
	inCombat = true
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 2000, spellId = 7}))
	eq("the stale hit is not replayed", parser:GetCombat():DamageContainer():GetActor(1).total, 2000)
end
do
	-- a stranger's hit on a stranger is never stashed (it is none of the group's business)
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return false end})
	parser:SetRoster({[1] = "Hero"})
	parser:OnDamage({sourceId = 70, targetId = 71, amount = 5})
	eq("not stashed", #parser._stash, 0)
	-- and the stash is bounded: full, it drops its older half rather than shifting on every event
	for _ = 1, 100 do engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 1, spellId = 7})) end
	eq("capped at 64", #parser._stash <= 64, true)
	eq("...keeping the newer half", #parser._stash >= 32, true)
	eq("...the newest last", parser._stash[#parser._stash].p.amount, 1)
end

--------------------------------------------------------------------------------
print("== buffs a unit already carries are opened when it joins the roster ==")
do
	local engine = Engine.new()
	local scans = 0
	local standing = {
		[1] = { {key = 501, name = "Aspect"}, {key = 502, name = "Food"} },
		[2] = nil,   -- out of range: unreadable
	}
	local parser = Parser.New({engine = engine, avatarId = 1,
		combatResolver = function() return true end,
		buffScanner = function(id) scans = scans + 1; return standing[id] end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	eq("both members scanned", scans, 2)
	eq("Hero's standing buffs are open", parser._buffOpen[1] and parser._buffOpen[1][501] and parser._buffOpen[1][501].name, "Aspect")
	eq("an unreadable member is not marked done", parser._buffPrimed[2], nil)
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	eq("a known member is not rescanned; the unreadable one is retried", scans, 3)
	-- the event for the same instance closes the primed stretch
	parser:SetClock(0)
	parser:StartFight()
	parser:SetClock(4000)
	engine:Fire("EVENT_OBJECT_BUFF_REMOVED", {objectId = 1, buffId = 501})
	parser:SetClock(5000)
	engine:Fire(dmg({sourceId = 1, targetId = 50, amount = 1, spellId = 7}))   -- the fight ends at its last hit
	parser:StopFight()
	local up = parser:GetCombat().buff_uptime.Hero
	eq("the primed buff's uptime is clamped to the fight", up and up.Aspect and up.Aspect.ms, 4000)
	eq("the one still up runs to the fight's end", up and up.Food and up.Food.ms, 5000)
end

--------------------------------------------------------------------------------
print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
