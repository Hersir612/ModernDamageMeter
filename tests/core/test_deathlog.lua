-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the death recap (Details! death log): the parser rolls a ring of
-- incoming hits/heals per roster unit and snapshots it into the misc actor's deathLog
-- on the alive->dead edge. Run from repo root:  luajit tests/core/test_deathlog.lua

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
dofile("Scripts/core/persist.lua")
dofile("Scripts/core/pack.lua")
dofile("Scripts/core/parser.lua")
local Engine = dofile("tests/mock/engine_mock.lua")

local MDM = _G.MDM
MDM.GetOrderNumber = function() return 0 end
local Parser = MDM.Parser

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-42s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-42s = %s (want %s)", label, tostring(got), tostring(want))) end
end

print("== death recap: ring -> snapshot on the death edge ==")
do
	local engine = Engine.new()
	local dead = {}
	local parser = Parser.New({
		engine = engine, avatarId = 1, maxOffBattleSec = 3,
		deadResolver = function(id) return dead[id] == true end,
	})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	-- the engine's word: the status flips AND EVENT_UNIT_DEAD_CHANGED says so
	local function status(id, d) dead[id] = d; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = id}) end

	parser:SetClock(0)
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})

	-- 12 incoming hits on Hero, one per second: the 8 s window keeps only the last ones
	for i = 1, 12 do
		parser:SetClock(i * 1000)
		engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED",
			{sourceId = 99, targetId = 1, amount = 100 + i, spellId = 500 + i, sourceName = "Boss"})
	end
	-- a heal lands after the hits
	parser:SetClock(12300)
	engine:Fire("EVENT_UNIT_HEAL_RECEIVED",
		{sourceId = 2, targetId = 1, heal = 777, spellId = 900})

	-- death edge at t=12500: the event, then the tick that records it
	parser:SetClock(12500)
	status(1, true)
	parser:Tick(0)

	local misc = parser:GetSegments():GetCurrent():MiscContainer()
	local hero = misc:GetOrCreateActor(1, "Hero", nil, true)
	eq("dead counter", hero.dead, 1)
	eq("deathLog entries", #hero.deathLog, 1)
	local death = hero.deathLog[1]
	-- the window reaches back 8 s from the death (4.5 s .. 12.5 s): hits #5..#12 + the heal
	eq("recap = the last 8 seconds", #death.events, 9)
	eq("oldest kept event is hit #5", death.events[1].amount, 105)
	local last = death.events[#death.events]
	eq("newest event is the heal", last.kind, "heal")
	eq("heal amount recorded", last.amount, 777)
	eq("heal source resolved", last.source, "Medic")
	eq("death timestamp", death.tMs, 12500)
	eq("relative time of last event", (death.tMs - last.tMs) / 1000, 0.2)

	-- second death in the same fight: the ring restarted after the snapshot
	status(1, false)
	parser:SetClock(2000)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED",
		{sourceId = 99, targetId = 1, amount = 5000, spellId = 555, sourceName = "Boss"})
	parser:SetClock(2100)
	status(1, true); parser:Tick(0)
	eq("second death appended", #hero.deathLog, 2)
	eq("second recap starts fresh", #hero.deathLog[2].events, 1)
	eq("killing blow recorded", hero.deathLog[2].events[1].amount, 5000)

	-- a NEW fight clears the rings (no leak across segments)
	status(1, false)
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = false, objectId = 1})
	parser:SetClock(10000); parser:Tick(5000)  -- off-battle window -> StopFight
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	parser:SetClock(11000)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED",
		{sourceId = 99, targetId = 1, amount = 42, spellId = 1, sourceName = "Boss"})
	parser:SetClock(11100)
	status(1, true); parser:Tick(0)
	local hero2 = parser:GetSegments():GetCurrent():MiscContainer():GetOrCreateActor(1, "Hero", nil, true)
	eq("new fight: fresh deathLog", #hero2.deathLog, 1)
	eq("new fight: ring did not leak", #hero2.deathLog[1].events, 1)
end

print("== the recap is capped even inside its window ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	for i = 1, 100 do engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 1, amount = i, spellId = 5}) end
	-- the ring is an array with a moving head: the live entries are ring[ring.first .. #ring]
	local ring = parser._recap[1]
	eq("a DoT storm keeps at most 40", #ring - ring.first + 1, 40)
	eq("...the newest ones", ring[#ring].amount, 100)
	eq("...and the oldest of them", ring[ring.first].amount, 61)
	eq("the dead entries behind the head never outnumber the ring", ring.first <= 41, true)
end

print("== health after each step, rebuilt from the events ==")
do
	-- no anchor: backward from the death (0 after the killing blow)
	local ev = {
		{kind = "dmg", hpd = -300},
		{kind = "heal", hpd = 200},
		{kind = "dmg", hpd = -500, lethal = true},
	}
	Parser.ReconstructHP(ev, 1000)
	eq("killing blow leaves 0%", ev[3].hp, 0)
	eq("before it: 500 of 1000", ev[2].hp, 50)
	eq("before the heal: 300", ev[1].hp, 30)

	-- an overheal is full health: counted forward from it, and backward before it
	local ev2 = {
		{kind = "dmg", hpd = -100},
		{kind = "heal", hpd = 50, full = true},
		{kind = "dmg", hpd = -400},
		{kind = "dmg", hpd = -700, lethal = true},
	}
	Parser.ReconstructHP(ev2, 1000)
	eq("after the overheal: full", ev2[2].hp, 100)
	eq("forward: 600 left", ev2[3].hp, 60)
	eq("the killing blow is 0 even with overkill", ev2[4].hp, 0)
	eq("backward from the anchor: 950", ev2[1].hp, 95)

	-- clamped to [0, limit]; nothing without a limit
	local ev3 = {{kind = "heal", hpd = 5000}, {kind = "dmg", hpd = -10, lethal = true}}
	Parser.ReconstructHP(ev3, 1000)
	eq("clamped at full", ev3[1].hp, 1)   -- 10 of 1000 before the last 10 damage
	local ev4 = {{kind = "dmg", hpd = -10}}
	Parser.ReconstructHP(ev4, nil)
	eq("no limit -> no hp", ev4[1].hp, nil)
end

print("== a death records health, buffs, and tells who killed ==")
do
	local engine = Engine.new()
	local announced, edges = {}, {}
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end,
		deadResolver = function() return false end,
		healthLimitResolver = function(id) return (id == 1) and 2000 or nil end,
		onDeath = function(d) announced[#announced + 1] = d end,
		onDeathEdge = function(name, inFight) edges[#edges + 1] = name .. ":" .. tostring(inFight) end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0)
	parser:Tick(0)   -- the poll sees everyone alive: a death from here on is a real edge
	engine:Fire("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 71, buffName = "Aspect"})
	engine:Fire("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 72, buffName = "Barrier"})
	-- a heal that overheals: the Hero is at full (2000) after it
	parser:SetClock(1000)
	engine:Fire("EVENT_UNIT_HEAL_RECEIVED", {sourceId = 2, targetId = 1, heal = 300, overload = 100, spellId = 900})
	-- a shielded hit: only params.amount reaches the health bar
	parser:SetClock(2000)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 1, amount = 500, absorb = 400, spellId = 5, sourceName = "Boss", isCritical = true})
	parser:SetClock(3000)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 1, amount = 1600, spellId = 6, ability = "Crush", sourceName = "Boss", lethal = true})
	local hero = parser:GetCombat():MiscContainer():GetActor(1)
	local death = hero.deathLog[1]
	eq("three events", #death.events, 3)
	eq("the heal reached the recap in full", death.events[1].amount, 300)
	eq("the recap adds all health restored", death.events[1].hpd, 300)
	eq("full after the overheal", death.events[1].hp, 100)
	eq("the shield's part never reached the health", death.events[2].hp, 75)
	eq("dead after the killing blow", death.events[3].hp, 0)
	eq("the hit keeps its crit flag", death.events[2].crit, true)
	eq("buffs at death recorded", #death.buffs, 2)
	eq("sorted by name", death.buffs[1].name, "Aspect")
	eq("announced once", #announced, 1)
	eq("the killing blow's ability", announced[1].ability, "Crush")
	eq("...its source", announced[1].source, "Boss")
	eq("...its amount", announced[1].amount, 1600)
	eq("the watch edge fired in the fight", edges[1], "Hero:true")
end

print("== a miss is never named the killer; a never-seen-alive unit is not a watch death ==")
do
	local engine = Engine.new()
	local announced, edges = {}, {}
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end,
		onDeath = function(d) announced[#announced + 1] = d end,
		onDeathEdge = function(name) edges[#edges + 1] = name end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 1, amount = 900, ability = "Crush", sourceName = "Boss"})
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 1, amount = 0, isDodge = true, ability = "Swipe", sourceName = "Boss"})
	parser:_recordDeath(1, "Hero")   -- the sweep's path: no lethal flag, no proven edge
	eq("the last real hit without lethal leaves the killer unknown", announced[1] and announced[1].ability, nil)
	eq("no watch edge for a unit never seen alive", #edges, 0)
end

print("== the death watch also counts a death between fights (by the sweep) ==")
do
	local engine = Engine.new()
	local dead, edges = {}, {}
	local parser = Parser.New({engine = engine, avatarId = 1, deadSweepTicks = 1,   -- sweep every tick
		deadResolver = function(id) return dead[id] == true end,
		onDeathEdge = function(name, inFight) edges[#edges + 1] = name .. ":" .. tostring(inFight) end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	dead[2] = true
	parser:Tick(1000)
	eq("a corpse seen at the first read is not a new death", #edges, 0)
	dead[2] = false; parser:Tick(1000)
	dead[2] = true; parser:Tick(1000)
	eq("an out-of-fight death is an edge", edges[1], "Medic:false")
	parser:Tick(1000)
	eq("...counted once", #edges, 1)
end

print("== a roster member first becomes readable during a fight ==")
do
	local dead, alerts, edges = {[1] = false}, 0, 0
	local p = Parser.New({engine = Engine.new(), avatarId = 1, deadSweepTicks = 1,
		deadResolver = function(id) return dead[id] end,
		combatResolver = function() return true end,
		onDeath = function() alerts = alerts + 1 end,
		onDeathEdge = function() edges = edges + 1 end})
	p:SetRoster({[1] = "Hero", [2] = "Medic"})
	p:StartFight()
	p:Tick(1000)
	dead[2] = true
	p:Tick(1000)
	local medic = p:GetCombat():MiscContainer():GetActor(2)
	eq("first readable state after coming into range is a baseline", medic and medic.dead or 0, 0)
	eq("no alert for a previously unseen corpse", alerts, 0)
	dead[2] = false; p:Tick(1000)
	dead[2] = true; p:Tick(1000); p:Tick(1000)
	medic = p:GetCombat():MiscContainer():GetActor(2)
	eq("one recap after revival and a new death", medic and #medic.deathLog, 1)
	eq("one death alert", alerts, 1)
	eq("one death watch notification", edges, 1)
end

print("== the death watch also counts deaths reported by the event ==")
do
	local engine = Engine.new()
	local dead, edges = {}, {}
	local parser = Parser.New({engine = engine, avatarId = 1,
		deadResolver = function(id) return dead[id] end,
		onDeathEdge = function(name, inFight) edges[#edges + 1] = name .. ":" .. tostring(inFight) end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	dead[1], dead[2] = false, true                    -- a corpse at the first read
	parser:Tick(1000)
	eq("a corpse seen at the first read is not a death", #edges, 0)
	dead[2] = false; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	dead[2] = true; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	eq("the event alone is not counted yet", #edges, 0)
	parser:Tick(1000)
	eq("an out-of-fight death is an edge", edges[1], "Medic:false")
	parser:Tick(1000)
	eq("...counted once", #edges, 1)
	-- a newcomer dying before its first read: the event itself proves the edge
	parser:SetRoster({[1] = "Hero", [2] = "Medic", [3] = "Guest"})
	dead[3] = true; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 3})
	parser:Tick(1000)
	eq("a newcomer's death by event counts", edges[2], "Guest:false")
	-- a corpse that JOINS mid-fight is not a death in the fight either
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	dead[4] = true
	parser:SetRoster({[1] = "Hero", [2] = "Medic", [3] = "Guest", [4] = "Late"})
	parser:Tick(1000)
	local late = parser:GetCombat():MiscContainer():GetActor(4)
	eq("a corpse joining mid-fight: no death recorded", late and late.dead or 0, 0)
	eq("...but its state is known", parser._deadState[4], true)
end

print("== the engine's death event, in either order with the killing blow ==")
do
	local engine = Engine.new()
	local dead, polls = {}, 0
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end,
		deadResolver = function(id) polls = polls + 1; return dead[id] end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0); parser:Tick(0)   -- the newcomers' state, read once
	eq("newcomers read once", polls, 2)
	parser:SetClock(1000)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 2, amount = 100, spellId = 5, sourceName = "Boss"})

	-- the event BEFORE the blow: the blow records the death, with itself in the recap, once
	parser:SetClock(2000)
	dead[2] = true; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	local medic = parser:GetCombat():MiscContainer():GetActor(2)
	eq("the event alone records nothing yet", medic and medic.dead or 0, 0)
	parser:SetClock(2050)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 2, amount = 900, spellId = 6, sourceName = "Boss", lethal = true})
	medic = parser:GetCombat():MiscContainer():GetActor(2)
	eq("the blow records the death", medic.dead, 1)
	eq("...with itself in the recap", medic.deathLog[1].events[#medic.deathLog[1].events].lethal, true)
	eq("...at the blow's time", medic.deathLog[1].tMs, 2050)
	parser:Tick(1000)
	eq("the tick does not record it twice", medic.dead, 1)
	eq("one engine read per event", polls, 3)

	-- the blow BEFORE the event: the event is a duplicate
	parser:SetClock(5000)
	dead[2] = false; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})   -- a res
	parser:SetClock(6000)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 2, amount = 900, spellId = 6, sourceName = "Boss", lethal = true})
	dead[2] = true; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	parser:Tick(1000)
	eq("blow then event: one death more", medic.dead, 2)

	-- the event WITHOUT a flagged blow: the next tick records it at the event's time
	parser:SetClock(8000)
	dead[2] = false; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	parser:SetClock(9000)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 2, amount = 900, spellId = 6, sourceName = "Boss"})
	parser:SetClock(9200)
	dead[2] = true; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	parser:SetClock(9900); parser:Tick(700)
	eq("event without a blow: recorded on the tick", medic.dead, 3)
	eq("...at the event's time, not the tick's", medic.deathLog[3].tMs, 9200)
	eq("...the last hit is the killer", medic.deathLog[3].events[#medic.deathLog[3].events].amount, 900)

	-- died and got up inside one tick: still a death
	parser:SetClock(12000)
	dead[2] = false; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	dead[2] = true; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	dead[2] = false; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	eq("a death and a res inside one tick: the death is recorded", medic.dead, 4)
	eq("...and the unit is alive", parser._deadState[2], false)

	-- an unreadable answer (out of range) is no news
	dead[2] = nil; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2})
	parser:Tick(1000)
	eq("nil from the resolver changes nothing", parser._deadState[2], false)
	-- a stranger's event is ignored before any engine read
	polls = 0
	parser:OnDeadChanged({unitId = 77})
	eq("not in the roster: not even read", polls, 0)
end

print("== the avatar's own death comes as EVENT_AVATAR_ALIVE_CHANGED ==")
do
	local engine = Engine.new()
	local polls, edges = 0, {}
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end,
		deadResolver = function() polls = polls + 1; return false end,
		onDeathEdge = function(name, inFight) edges[#edges + 1] = name .. ":" .. tostring(inFight) end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0); parser:Tick(0)
	polls = 0
	parser:SetClock(1000)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 1, amount = 100, spellId = 5, sourceName = "Boss"})
	parser:SetClock(1500)
	engine:Fire("EVENT_AVATAR_ALIVE_CHANGED", {alive = false})
	parser:Tick(1000)
	local hero = parser:GetCombat():MiscContainer():GetActor(1)
	eq("the avatar's death is recorded", hero.dead, 1)
	eq("...at the event's time", hero.deathLog[1].tMs, 1500)
	eq("...without asking the engine", polls, 0)
	eq("...and the watch counted it", edges[1], "Hero:true")
	engine:Fire("EVENT_AVATAR_ALIVE_CHANGED", {alive = true})
	eq("up again", parser._deadState[1], false)
	engine:Fire("EVENT_AVATAR_ALIVE_CHANGED", {})   -- malformed: ignored
	eq("a malformed event is ignored", parser._deadState[1], false)
end

print("== the death-status subscription follows the roster ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, deadResolver = function() return false end})
	local function regs(event)
		local n = 0
		for _, r in ipairs(engine.regs) do if (r.event == event) then n = n + 1 end end
		return n
	end
	parser:SetRoster({[1] = "Hero", [2] = "Mate", [3] = "Guest"})
	eq("one per roster unit", regs("EVENT_UNIT_DEAD_CHANGED"), 3)
	eq("the avatar's alive event, once", regs("EVENT_AVATAR_ALIVE_CHANGED"), 1)
	parser:SetRoster({[1] = "Hero"})
	eq("pruned with the roster", regs("EVENT_UNIT_DEAD_CHANGED"), 1)
	parser:SetRoster({[1] = "Hero", [2] = "Mate"})
	eq("re-added", regs("EVENT_UNIT_DEAD_CHANGED"), 2)
	eq("the alive event still once", regs("EVENT_AVATAR_ALIVE_CHANGED"), 1)
	eq("no duplicate registrations", engine.dupRejects or 0, 0)
	eq("no personal-event pair for it", engine.pe["EVENT_UNIT_DEAD_CHANGED"], nil)
	-- the avatar outside the roster is still covered
	parser:SetRoster({[2] = "Mate"})
	eq("the avatar outside the roster: subscribed anyway", regs("EVENT_UNIT_DEAD_CHANGED"), 2)
end

print("== the fallback sweep catches what no event reached ==")
do
	local engine = Engine.new()
	local dead, edges, polls = {}, {}, 0
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end,
		deadSweepTicks = 3,
		deadResolver = function(id) polls = polls + 1; return dead[id] end,
		onDeathEdge = function(name, inFight) edges[#edges + 1] = name .. ":" .. tostring(inFight) end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	dead[1], dead[2] = false, false
	parser:SetClock(0); parser:Tick(1000)   -- tick 1: both read alive, once
	eq("the first tick reads the newcomers", polls, 2)
	parser:SetClock(1000)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 2, amount = 100, spellId = 5, sourceName = "Boss"})
	-- Medic dies out of range: no event, no flagged blow
	dead[2] = true
	polls = 0
	parser:SetClock(2000); parser:Tick(1000)   -- tick 2: no sweep yet
	local medic = parser:GetCombat():MiscContainer():GetActor(2)
	eq("between sweeps: nothing, and no engine read", (medic and medic.dead or 0) + polls, 0)
	parser:SetClock(3000); parser:Tick(1000)   -- tick 3: the sweep
	medic = parser:GetCombat():MiscContainer():GetActor(2)
	eq("the sweep records the death", medic.dead, 1)
	eq("...stamped with the last thing that hit the unit", medic.deathLog[1].tMs, 1000)
	eq("...as a real edge (seen alive before)", edges[1], "Medic:true")
	eq("...one read per roster unit", polls, 2)
	-- gets up out of range: the sweep sees it
	dead[2] = false
	parser:SetClock(6000); parser:Tick(1000); parser:Tick(1000); parser:Tick(1000)   -- ticks 4..6
	eq("the sweep sees the res", parser._deadState[2], false)
end

print("== client 18.0: a source the main event lacked, named by its *_UPDATE ==")
do
	local engine = Engine.new()
	local dead = {}
	local parser = Parser.New({
		engine = engine, avatarId = 1, maxOffBattleSec = 3,
		deadResolver = function(id) return dead[id] == true end,
	})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0)
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	-- the hit arrives without a source; sequenceId says a refinement may follow
	parser:SetClock(1000)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {targetId = 1, amount = 300, spellId = 700, sequenceId = 41})
	-- the refinement for another target or another number changes nothing
	eq("a refinement of somebody else's hit: no handler", engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE",
		{targetId = 77, sequenceId = 41, sourceName = "Wrong", isFinalEvent = true}), 0)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = 1, sequenceId = 40, sourceName = "Wrong", isFinalEvent = true})
	-- the matching one names the source and its master
	eq("the refinement reaches the parser", engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE",
		{targetId = 1, sequenceId = 41, sourceName = "Imp", sourceHasMaster = true, sourceMasterName = "Warlock", isFinalEvent = true}), 1)
	eq("...and the final one closes the wait", parser._srcPending.dmg[1], nil)
	-- a heal refinement with the number of a waiting hit does not touch the hit (per-kind maps)
	parser:SetClock(1100)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {targetId = 1, amount = 20, spellId = 701, sequenceId = 9})
	engine:Fire("EVENT_UNIT_HEAL_RECEIVED_UPDATE", {targetId = 1, sequenceId = 9, sourceName = "Wrong kind", isFinalEvent = true})
	eq("a heal refinement leaves the hit with that number waiting", parser._srcPending.dmg[1][9] ~= nil, true)
	-- the heal side has its own refinement event
	parser:SetClock(1200)
	engine:Fire("EVENT_UNIT_HEAL_RECEIVED", {targetId = 1, heal = 50, spellId = 901, sequenceId = 7})
	engine:Fire("EVENT_UNIT_HEAL_RECEIVED_UPDATE", {targetId = 1, sequenceId = 7, sourceName = "Shrine", isFinalEvent = false})
	eq("a refinement that is not final keeps waiting", parser._srcPending.heal[1][7] ~= nil, true)
	parser:SetClock(1500)
	dead[1] = true; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 1})
	parser:Tick(0)
	local hero = parser:GetSegments():GetCurrent():MiscContainer():GetOrCreateActor(1, "Hero", nil, true)
	local events = hero.deathLog[1] and hero.deathLog[1].events or {}
	eq("the recap line of the hit names the refined source", events[1] and events[1].source, "Imp (Warlock)")
	eq("the hit the heal refinement missed keeps its stand-in", events[2] and events[2].source, "Environment")
	eq("the recap line of the heal names its source", events[3] and events[3].source, "Shrine")
	-- their personal filter is the main event's (client 18.0): registered with registerPersonal = false
	local updRegs, updPersonal = 0, 0
	for _, r in ipairs(engine.regs) do
		if (r.event == "EVENT_UNIT_DAMAGE_RECEIVED_UPDATE" or r.event == "EVENT_UNIT_HEAL_RECEIVED_UPDATE") then
			updRegs = updRegs + 1
			if (r.registerPersonal ~= false) then updPersonal = updPersonal + 1 end
		end
	end
	eq("the *_UPDATE events ride the incoming filters", updRegs, 4)
	eq("...and enable no personal pair of their own", updPersonal, 0)
end

print("== client 18.0: a refinement of a hit still in the stash renames it before the replay ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	-- out of combat: the hit on the hero is stashed (a pull's opener), its source still unknown
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 66, targetId = 1, amount = 30, spellId = 3, sequenceId = 5})
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = 1, sequenceId = 5, sourceId = 66, sourceName = "Ambusher"})
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = 1, sequenceId = 5, sourceMasterName = "Chief"})
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = 1, sequenceId = 5, sourceMasterName = "Chief", isFinalEvent = true})
	local copy = parser._stash[1] and parser._stash[1].p
	eq("...and keeps its own source name", copy and copy.sourceName, nil)
	eq("the final update ends the stashed chain", copy and copy.sequenceId, nil)
	-- the pull opens: the replayed hit names the enemy actor as before, only the recap line is refined
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	parser:SetClock(500)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 66, targetId = 1, amount = 10, spellId = 3, sourceName = "Ambusher"})
	local foe = parser:GetCombat():DamageContainer():GetActor(66)
	eq("the enemy actor is not renamed by a refinement", foe and foe.nome ~= "Ambusher (Chief)", true)
	local ring = parser._recap[1]
	eq("the replayed recap line is refined", ring and ring[ring.first] and ring[ring.first].source, "Ambusher (Chief)")
end

print("== client 18.0: partial refinements preserve both names ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0)
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	parser:SetClock(100)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 70, targetId = 1, amount = 5, spellId = 9, sourceName = "Imp", sequenceId = 3})
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = 1, sequenceId = 3, sourceMasterName = "Warlock", isFinalEvent = false})
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = 1, sequenceId = 3, sourceId = 70, sourceName = "Demon", isFinalEvent = true})
	local ring = parser._recap[1]
	eq("the source name update retains the master", ring and ring[#ring].source, "Demon (Warlock)")
	-- A member leaving drops their waiting lines. A new fight may start before a final update.
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 70, targetId = 2, amount = 5, spellId = 9, sequenceId = 4})
	eq("a hit on the medic waits", parser._srcPending.dmg[2] ~= nil, true)
	parser:SetRoster({[1] = "Hero"})
	eq("the member left: its waiting lines go", parser._srcPending.dmg[2], nil)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 70, targetId = 1, amount = 5, spellId = 9, sequenceId = 5, lethal = true})
	eq("a hit on the hero waits", parser._srcPending.dmg[1] ~= nil, true)
	local first = parser:GetCombat()
	parser:StopFight()
	parser:StartFight()
	local second = parser:GetCombat()
	local firstRev, secondRev = first.rev, second.rev
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = 1, sequenceId = 5, sourceId = 70, sourceName = "Ambusher", isFinalEvent = true})
	local death = first:MiscContainer():GetActor(1).deathLog[1]
	eq("the update follows the killing blow into the previous fight", death.events[#death.events].source, "Ambusher")
	eq("the previous fight is marked for redraw", first.rev, firstRev + 1)
	eq("the new fight did not change", second.rev, secondRev)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {targetId = 1, amount = 5, sequenceId = 6})
	parser:ResetData()
	eq("reset data: nothing waiting", next(parser._srcPending.heal) == nil and next(parser._srcPending.dmg) == nil, true)
end

print("== client 18.0: an update has five seconds from the base event ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1})
	parser:SetRoster({[1] = "Hero"})
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	for seq = 1, 40 do
		engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {targetId = 1, amount = 5, sequenceId = seq})
	end
	parser:SetClock(4000)
	parser:Tick(0)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = 1, sequenceId = 1, sourceId = 70, sourceName = "Ambusher"})
	local ring = parser._recap[1]
	eq("an update four seconds later still renames the entry", ring[ring.first].source, "Ambusher")
	parser:SetClock(5001)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = 1, sequenceId = 1, sourceName = "Too late"})
	eq("a partial update did not extend the deadline", ring[ring.first].source, "Ambusher")
	parser:Tick(0)
	eq("the remaining expired chains are discarded on the tick", parser._srcPending.dmg[1], nil)
end

print("== a pending death belongs to the roster and fight at its original edge ==")
do
	local seen = {}
	local dead = {[2] = true}
	local p = Parser.New({avatarId = 1, deadResolver = function(id) return dead[id] == true end,
		onDeathEdge = function(name, inFight) seen[#seen + 1] = {name, inFight} end})
	p:SetRoster({[1] = "Hero", [2] = "Medic", [3] = "Mage"})
	p:SetClock(1000)
	p:OnDeadChanged({unitId = 2})
	p:SetClock(1100)
	p:OnCombatStatus({objectId = 1, inCombat = true})
	p:Tick(0)
	eq("death before the pull counts only in the watch", seen[1][2], false)
	eq("the new fight has no death for Medic", p:GetCombat():GetActor(4, 2), nil)
	p:SetClock(1500)
	dead[3] = true
	p:OnDeadChanged({unitId = 3})
	p:SetRoster({[1] = "Hero", [2] = "Medic"})
	p:Tick(0)
	eq("a departing member's pending death is recorded", seen[2][1], "Mage")
	eq("the watch identifies the in-fight edge", seen[2][2], true)
	eq("the death keeps its timestamp after roster removal", p:GetCombat():GetActor(4, 3).deathLog[1].tMs, 1500)

	local q = Parser.New({avatarId = 1, deadResolver = function() return true end})
	q:SetRoster({[1] = "Hero"})
	q:SetClock(3000)
	q:OnDeadChanged({unitId = 1})
	q:SetClock(3001)
	q:OnDamage({sourceId = 50, targetId = 1, amount = 100, lethal = true})
	q:Tick(0)
	local hero = q:GetCombat():GetActor(4, 1)
	eq("a lethal opener records same death exactly once", hero.dead, 1)
	eq("the lethal opener goes in the recap", hero.deathLog[1].events[1].lethal, true)
end

print("== a late recap refinement invalidates the previously packed Overall ==")
do
	local dirtySaves = 0
	local p = Parser.New({avatarId = 1, onOverallRecapUpdate = function() dirtySaves = dirtySaves + 1 end})
	p:SetRoster({[1] = "Hero"})
	p:StartFight()
	p:SetClock(1000)
	p:OnDamage({targetId = 1, amount = 1000, sequenceId = 55, lethal = true})
	local fight = p:GetCombat()
	p:StopFight()
	local overall = p:GetSegments():GetOverall()
	local function restoredSource()
		return MDM.RestoreRows(MDM.PackCombat(overall, nil, true)):GetActor(4, "Hero").deathLog[1].events[1].source
	end
	eq("initial config contains source stand-in", restoredSource(), "Environment")
	local deathRev, overallRev, overallDeathRev = fight.deathRevision, overall.rev, overall.deathRevision or 0
	p:SetClock(1200)
	p:OnSourceUpdate("dmg", {targetId = 1, sequenceId = 55, sourceName = "Ambusher", isFinalEvent = true})
	eq("fight death logs redraw", fight.deathRevision, deathRev + 1)
	eq("Overall model redraws", overall.rev, overallRev + 1)
	eq("Overall death logs redraw", overall.deathRevision, overallDeathRev + 1)
	eq("Overall queued for save", dirtySaves, 1)
	eq("updated Overall config contains the refined source", restoredSource(), "Ambusher")
end

print("== client 18.0: a pet the follower list missed lands on its master ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)
	engine:Fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	-- The owner and target filters both match when an unlisted assistant hits its own master.
	parser:SetClock(500)
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 10, spellId = 1, sourceName = "Hero"})
	engine:Fire("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 31, sourceMasterId = 1, sourceHasMaster = true,
		targetId = 1, amount = 40, spellId = 2, sourceName = "Golem"})
	local dmg = parser:GetCombat():DamageContainer()
	eq("no actor for the assistant itself", dmg:GetActor(31), nil)
	local hero = dmg:GetActor(1)
	eq("the master carries it", hero and hero.friendlyfire_total, 40)
	-- the same assistant heals the hero: the heal lands on the master too
	engine:Fire("EVENT_UNIT_HEAL_RECEIVED", {sourceId = 31, sourceMasterId = 1, sourceHasMaster = true,
		targetId = 1, heal = 25, spellId = 6, sourceName = "Golem"})
	local heals = parser:GetCombat():HealContainer()
	eq("no heal actor for the assistant", heals:GetActor(31), nil)
	eq("the master's heal total carries it", heals:GetActor(1) and heals:GetActor(1).total, 25)
end

print(string.format("%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
