-- SPDX-License-Identifier: GPL-3.0-or-later
-- Combat subscriptions use {sourceId} for roster+pets, {sourceMasterId} for owners and
-- {targetId} for the roster, each with its own handler. No event is double-counted however the engine
-- dispatches params (same table to each matching registration, per-registration copies, or
-- registration dedup by handler identity). Also: pet->owner attribution, the lethal
-- killing-blow death path, id-less ability-name spell keys, and fall/environment damage.
-- Run from repo root:  luajit tests/core/test_streams.lua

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
MDM.GetOrderNumber = function() return 0 end
local Parser = MDM.Parser

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-44s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-44s = %s (want %s)", label, tostring(got), tostring(want))) end
end

local CS = "EVENT_OBJECT_COMBAT_STATUS_CHANGED"
local DMG = "EVENT_UNIT_DAMAGE_RECEIVED"
local HEAL = "EVENT_UNIT_HEAL_RECEIVED"

--------------------------------------------------------------------------------
print("== friendly fire arrives on two filters -> counted once ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1})
	parser:SetRoster({[1] = "Hero", [2] = "Ally"})
	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})

	-- one event matches {sourceId=1} AND {targetId=2}: the mock hands the SAME table to both
	-- streams (per-registration dispatch, as UniverseMeter relies on)
	local delivered = engine:Fire(DMG, {sourceId=1, targetId=2, amount=300, spellId=7, sourceName="Hero", targetName="Ally"})
	eq("delivered to both streams", delivered, 2)
	local hero = parser:GetCombat():DamageContainer():GetActor(1)
	eq("FF counted once", hero.friendlyfire_total, 300)
	eq("taken counted once", parser:GetCombat():DamageContainer():GetActor(2).damage_taken, 300)

	-- worst-case engine: each registration gets its OWN copy of params — the handler
	-- routing (not table identity) is what dedups
	parser._onDamage({sourceId=1, targetId=2, amount=100, spellId=7, sourceName="Hero", targetName="Ally"})
	parser._onDamageTaken({sourceId=1, targetId=2, amount=100, spellId=7, sourceName="Hero", targetName="Ally"})
	eq("copied params still counted once", hero.friendlyfire_total, 400)

	-- incoming heal from outside the roster (enemy/NPC heal on us)
	engine:Fire(HEAL, {sourceId=77, targetId=1, heal=150, spellId=9, sourceName="Npc"})
	eq("healing_taken via incoming stream", parser:GetCombat():HealContainer():GetActor(1).healing_taken, 150)
end

--------------------------------------------------------------------------------
print("== pet damage/heal lands on the owner ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1})
	parser:SetRoster({[1] = "Hero"}, {[10] = 1})   -- pet 10 owned by Hero
	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})

	eq("pet source delivered ({sourceId=petId})",
		engine:Fire(DMG, {sourceId=10, targetId=50, amount=500, spellId=77, sourceName="Wolf", targetName="Boss"}), 1)
	local hero = parser:GetCombat():DamageContainer():GetActor(1)
	eq("owner total includes pet", hero.total, 500)
	eq("owner total_without_pet excludes it", hero.total_without_pet, 0)
	eq("spell tagged with the pet name", hero.spells:GetSpell(77).petName, "Wolf")
	eq("no separate actor for the pet", parser:GetCombat():DamageContainer():GetActor(10), nil)

	eq("pet heal matches all three filters", engine:Fire(HEAL,
		{sourceId=10, sourceMasterId=1, targetId=1, heal=200, spellId=88, sourceName="Wolf"}), 3)
	local heroHeal = parser:GetCombat():HealContainer():GetActor(1)
	eq("pet heal on the owner", heroHeal.total, 200)
	eq("pet heal counted once (taken)", heroHeal.healing_taken, 200)
end

print("== a new follower is picked up by the owner's filter ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1})
	parser:SetRoster({[1] = "Hero", [2] = "Ally"})
	engine:Fire(CS, {inCombat = true, objectId = 2})
	eq("the unlisted helper's hit matches its owner", engine:Fire(DMG,
		{sourceId=10, sourceMasterId=2, targetId=50, amount=31, sourceName="Helper", targetName="Boss"}), 1)
	local combat = parser:GetCombat()
	eq("the hit opens the ally's fight", parser:IsCollecting(), true)
	eq("damage goes to the owner", combat:DamageContainer():GetActor(2).total, 31)
	eq("owner filter uses the existing personal references", engine.pe[DMG][2], 2)

	eq("heal matches owner and target filters", engine:Fire(HEAL,
		{sourceId=10, sourceMasterId=2, targetId=1, heal=30, overload=20, sourceName="Helper"}), 2)
	eq("the heal goes to the owner once", combat:HealContainer():GetActor(2).total, 30)
	eq("the heal reaches the target once", combat:HealContainer():GetActor(1).healing_taken, 30)
	eq("overheal goes to the owner once", combat:HealContainer():GetActor(2).totalover, 20)
	engine:Fire(DMG, {sourceMasterId=2, targetId=50, amount=9, spellId=7, targetName="Boss"})
	local owner = combat:DamageContainer():GetActor(2)
	eq("an owner known before its follower still gets the damage", owner.total, 40)
	eq("the unnamed follower's contribution is separate", owner.total_without_pet, 0)
	eq("the spell has room for a pet name from a later hit", owner.spells:GetSpell(7).petName, nil)
	parser:SetRoster({[1] = "Hero"})
	eq("the owner filter is removed when the member leaves", engine:Fire(DMG,
		{sourceId=10, sourceMasterId=2, targetId=50, amount=31}), 0)
	eq("the owner's personal registrations are cleared", engine.pe[DMG][2], nil)
	eq("all personal registrations were balanced", #engine.peFails, 0)
end

--------------------------------------------------------------------------------
print("== a follower that is also a roster member is not subscribed twice ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1})
	-- the live client can return the queried unit among unit.GetFollowers(id), so buildRoster
	-- may hand us petOwners[1]=1 (self) and petOwners[2]=1 (a second roster member). Left in,
	-- those add a duplicate {sourceId=id}/{sourceId=id} the client rejects with a console error
	-- (mods.txt: EVENT_UNIT_DAMAGE_RECEIVED / EVENT_UNIT_HEAL_RECEIVED "same params" spam).
	parser:SetRoster({[1] = "Hero", [2] = "Ally"}, {[1] = 1, [2] = 1, [10] = 1})
	eq("no duplicate registrations rejected", engine.dupRejects or 0, 0)

	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})
	-- the genuine pet (10) still attributes to its owner
	engine:Fire(DMG, {sourceId=10, targetId=99, amount=500, spellId=7, sourceName="Wolf", targetName="Boss"})
	eq("real pet still lands on owner", parser:GetCombat():DamageContainer():GetActor(1).total, 500)
	-- member 2's own damage stays on member 2 — not stolen by the bogus "owner" 1
	engine:Fire(DMG, {sourceId=2, targetId=99, amount=300, spellId=8, sourceName="Ally", targetName="Boss"})
	eq("member damage stays on the member", parser:GetCombat():DamageContainer():GetActor(2).total, 300)
	eq("owner not credited with member damage", parser:GetCombat():DamageContainer():GetActor(1).total, 500)
end

--------------------------------------------------------------------------------
print("== lethal records the death at the killing blow ==")
do
	local engine = Engine.new()
	local deadFlags = {}
	local parser = Parser.New({engine = engine, avatarId = 1,
		deadResolver = function(id) return deadFlags[id] end})
	parser:SetRoster({[1] = "Hero", [2] = "Ally"})
	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})

	parser:SetClock(1000)
	engine:Fire(DMG, {sourceId=99, targetId=2, amount=500, spellId=5, sourceName="Boss"})
	parser:SetClock(2000)
	engine:Fire(DMG, {sourceId=99, targetId=2, amount=5000, spellId=5, sourceName="Boss", lethal=true})

	local ally = parser:GetCombat():MiscContainer():GetActor(2)
	eq("death recorded at the event", ally.dead, 1)
	eq("deathLog snapshotted", #ally.deathLog, 1)
	local death = ally.deathLog[1]
	eq("recap kept both hits", #death.events, 2)
	eq("killing blow flagged", death.events[#death.events].lethal, true)
	eq("fight-relative clock", death.tFight, 2)

	-- the engine's own death event arriving after the blow does not double-count
	deadFlags[2] = true; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2}); parser:Tick(1000)
	eq("the death event does not double-count", ally.dead, 1)

	-- resurrect (the event says so), die again -> second death
	deadFlags[2] = false; engine:Fire("EVENT_UNIT_DEAD_CHANGED", {unitId = 2}); parser:Tick(1000)
	parser:SetClock(5000)
	engine:Fire(DMG, {sourceId=99, targetId=2, amount=9000, spellId=5, sourceName="Boss", lethal=true})
	eq("second death after a res", ally.dead, 2)
end

--------------------------------------------------------------------------------
print("== id-less abilities key by name ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})

	engine:Fire(DMG, {sourceId=99, targetId=1, amount=700, ability="Fireball", sourceName="Boss"})
	local boss = parser:GetCombat():DamageContainer():GetActor(99)
	eq("enemy actor created (incoming stream)", boss and boss.nome, "Boss")
	eq("enemy actor is not group", boss.grupo, false)
	eq("spell keyed by the ability name", boss.spells:GetSpell("Fireball") ~= nil, true)
	eq("hero damage_taken", parser:GetCombat():DamageContainer():GetActor(1).damage_taken, 700)

	-- a spell WITH an id still keys by id but remembers the event-carried name
	engine:Fire(DMG, {sourceId=99, targetId=1, amount=100, spellId=42, ability="Frostbolt", sourceName="Boss"})
	eq("id key kept", boss.spells:GetSpell(42) ~= nil, true)
	eq("display name remembered", boss.spells:GetSpell(42).nome, "Frostbolt")

	_G.ENUM_DamageSource_DAMAGEPOOL, _G.ENUM_DamageSource_BARRIER = 7, 11
	engine:Fire(DMG, {sourceId=99, targetId=1, amount=35, damageSource=ENUM_DamageSource_DAMAGEPOOL})
	engine:Fire(DMG, {sourceId=99, targetId=1, amount=45, damageSource=ENUM_DamageSource_BARRIER})
	eq("numeric damage pool enum gets its own row", boss.spells:GetSpell("Damage Pool").total, 35)
	eq("numeric barrier enum gets its own row", boss.spells:GetSpell("Barrier").total, 45)
end

--------------------------------------------------------------------------------
print("== fall damage: recorded in-fight, never starts one ==")
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)

	-- source-less damage out of combat must NOT open a segment
	engine:Fire(DMG, {targetId=1, amount=100, isFall=true})
	eq("no fight from fall damage", parser:IsCollecting(), false)

	engine:Fire(CS, {inCombat = true, objectId = 1})
	engine:Fire(DMG, {targetId=1, amount=250, isFall=true})
	eq("fall recorded once in combat", parser:GetCombat():DamageContainer():GetActor(1).damage_taken, 250)
	local env = parser:GetCombat():DamageContainer():GetActor("Environment")
	eq("environment actor keyed by name", env and env.nome, "Environment")
	eq("fall keyed by name", env.spells:GetSpell("Fall") ~= nil, true)
end

--------------------------------------------------------------------------------
print("== class colour resolves on target-first creation ==")
do
	local engine = Engine.new()
	-- count every resolver call: in-game unit.GetClass C-errors on mobs/nil ids past
	-- pcall AND bumps the handler error counter — it must only ever see roster ids
	local resolverCalls = {}
	local parser = Parser.New({engine = engine, avatarId = 1,
		classResolver = function(id)
			resolverCalls[#resolverCalls + 1] = id
			return ({[1] = "WARRIOR", [2] = "PRIEST"})[id]
		end})
	parser:SetRoster({[1] = "Hero", [2] = "Medic"})
	parser:SetClock(0); engine:Fire(CS, {inCombat = true, objectId = 1})

	-- the boss engages first: roster actors are CREATED as targets (this is the path
	-- that left bars colourless — classe only resolved on source creation)
	engine:Fire(DMG, {sourceId=99, targetId=1, amount=100, spellId=5, sourceName="Boss"})
	engine:Fire(HEAL, {sourceId=77, targetId=2, heal=50, spellId=9, sourceName="Npc"})
	eq("damage-container classe via target path", parser:GetCombat():DamageContainer():GetActor(1).classe, "WARRIOR")
	eq("heal-container classe via target path", parser:GetCombat():HealContainer():GetActor(2).classe, "PRIEST")

	-- the first outgoing hit reuses the actor; the colour is already there
	engine:Fire(DMG, {sourceId=1, targetId=99, amount=100, spellId=5, sourceName="Hero", targetName="Boss"})
	eq("classe kept after the outgoing hit", parser:GetCombat():DamageContainer():GetActor(1).classe, "WARRIOR")

	-- the deaths-view (misc) actor is coloured too
	engine:Fire(DMG, {sourceId=99, targetId=2, amount=999, spellId=5, sourceName="Boss", lethal=true})
	eq("misc (deaths) classe", parser:GetCombat():MiscContainer():GetActor(2).classe, "PRIEST")

	-- spell school captured for the breakdown palette
	engine:Fire(DMG, {sourceId=1, targetId=99, amount=10, spellId=42, sourceName="Hero", targetName="Boss", sysSubElement="ENUM_SubElement_FIRE"})
	eq("spell school stored", parser:GetCombat():DamageContainer():GetActor(1).spells:GetSpell(42).school, "ENUM_SubElement_FIRE")

	-- enemies and source-less environment damage create actors too — the resolver must
	-- never have been consulted for them (in-game that spams the error counter)
	engine:Fire(DMG, {targetId=1, amount=50, isFall=true})   -- Environment actor (nil source)
	local badCalls = 0
	for _, id in ipairs(resolverCalls) do
		if (id ~= 1 and id ~= 2) then badCalls = badCalls + 1 end
	end
	eq("resolver only ever saw roster ids", badCalls, 0)
	eq("resolver was actually used", #resolverCalls > 0, true)
end

--------------------------------------------------------------------------------
print("== the boss opener starts the fight ==")
do
	local engine = Engine.new()
	-- the boss hit puts the avatar in combat, so the IsInCombat poll is true when it lands (UM opens a
	-- fight on a hit while ShouldCollectData); a lethal hit would open one even out of combat.
	local parser = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end})
	parser:SetRoster({[1] = "Hero"})
	parser:SetClock(0)

	engine:Fire(DMG, {sourceId=99, targetId=1, amount=100, spellId=5, sourceName="Boss"})
	eq("fight started by the opener", parser:IsCollecting(), true)
	eq("opener recorded", parser:GetCombat():DamageContainer():GetActor(1).damage_taken, 100)
end

--------------------------------------------------------------------------------
print("== combat status and buffs are scoped to the roster, not the whole world ==")
-- These three used to be registered with NO filter and sorted out in Lua. Unfiltered,
-- EVENT_OBJECT_COMBAT_STATUS_CHANGED is delivered for every interactive object around (it is
-- an ordinary event, not a personal one), and the buff pair is delivered for every object ANY
-- addon enabled — the personal-event table is global to the interface. In the open world that
-- is a constant walk into our Lua for traffic we drop on the first line.
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1})
	parser:SetRoster({[1] = "Hero", [2] = "Ally"})

	eq("combat status: roster member delivered", engine:Fire(CS, {objectId = 2, inCombat = true}), 1)
	eq("combat status: passer-by not delivered", engine:Fire(CS, {objectId = 4242, inCombat = true}), 0)
	local BA, BR = "EVENT_OBJECT_BUFF_ADDED", "EVENT_OBJECT_BUFF_REMOVED"
	eq("buff added: roster member delivered", engine:Fire(BA, {objectId = 2, buffId = 9, buffName = "B"}), 1)
	eq("buff added: passer-by not delivered", engine:Fire(BA, {objectId = 4242, buffId = 9, buffName = "B"}), 0)
	eq("buff removed: roster member delivered", engine:Fire(BR, {objectId = 2, buffId = 9, buffName = "B"}), 1)
	eq("buff removed: passer-by not delivered", engine:Fire(BR, {objectId = 4242, buffId = 9, buffName = "B"}), 0)

	-- the buff filters must NOT auto-enable a second personal-event reference: SetRoster already
	-- enables those pairs by hand, the per-pair counter is capped at 5 and the global one at 250.
	-- The damage stream is the positive control — it DOES rely on the auto-enable.
	eq("buff filters do not auto-enable", engine.personalAutoEnables["EVENT_OBJECT_BUFF_ADDED"], nil)
	eq("damage filters still auto-enable", engine.personalAutoEnables["EVENT_UNIT_DAMAGE_RECEIVED"] > 0, true)

	-- a member leaving the roster takes their scope with them
	parser:SetRoster({[1] = "Hero"})
	eq("dropped member: combat status no longer delivered", engine:Fire(CS, {objectId = 2, inCombat = true}), 0)
	eq("dropped member: buffs no longer delivered", engine:Fire(BA, {objectId = 2, buffId = 9, buffName = "B"}), 0)
	eq("avatar still scoped in", engine:Fire(CS, {objectId = 1, inCombat = true}), 1)
end

--------------------------------------------------------------------------------
print("== a member leaving releases every personal pair exactly once ==")
-- mods.txt 27.09: two "Fail disable standalone personal event" lines per member leaving the
-- group, from the manual DisablePersonalEvent in SetRoster. The buff filters were registered
-- with registerPersonal = false but UNregistered with the default unregisterPersonal = true,
-- so the unregister already disabled the pair the manual enable owned, and the manual disable
-- right after found it at zero. Unregister must mirror the registration's params.
do
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1})
	local BA, BR = "EVENT_OBJECT_BUFF_ADDED", "EVENT_OBJECT_BUFF_REMOVED"
	local function pe(ev, id) return engine.pe[ev] and engine.pe[ev][id] or 0 end

	parser:SetRoster({[1] = "Hero", [2] = "Ally"})
	eq("joined: buff pair enabled once", pe(BA, 2), 1)
	eq("joined: damage pair enabled by the filters", pe(DMG, 2) > 0, true)

	parser:SetRoster({[1] = "Hero"})
	eq("left: no failed disables", #engine.peFails, 0)
	eq("left: buff-added pair released", pe(BA, 2), 0)
	eq("left: buff-removed pair released", pe(BR, 2), 0)
	eq("left: damage pair released", pe(DMG, 2), 0)
	eq("left: healing pair released", pe(HEAL, 2), 0)
	eq("stayed: buff pair still held once", pe(BA, 1), 1)

	parser:SetRoster({[1] = "Hero", [2] = "Ally"})
	eq("rejoined: buff pair held once, not twice", pe(BA, 2), 1)
	parser:SetRoster({})   -- the group disappears
	eq("group gone: no failed disables", #engine.peFails, 0)
	eq("group gone: buff pair released", pe(BA, 1), 0)
end

print(string.format("%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
