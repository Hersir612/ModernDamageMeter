-- SPDX-License-Identifier: GPL-3.0-or-later
local boot = require("tests.boot")
boot.load({upto = "Scripts/core/parser.lua"})
local MDM = _G.MDM
local Engine = dofile("tests/mock/engine_mock.lua")
local engine = Engine.new()
local rage = {[1] = 0}
local parser = MDM.Parser.New({engine = engine, avatarId = 1, trackedEffects = {Haste = true},
	combatResolver = function() return true end,
	rageResolver = function(id) return rage[id] end,
	tagResolver = function(tag) return tag.name, tag.helpful end})
parser:SetRoster({[1] = "Hero", [2] = "Healer"}, {[3] = 1})
parser:StartFight()
local combat = parser:GetCombat()
local function fire(t, ev, p)
	parser:SetClock(t)
	engine:Fire(ev, p)
end
local damage = "EVENT_UNIT_DAMAGE_RECEIVED"
local add = "EVENT_OBJECT_BUFF_ADDED"
local remove = "EVENT_OBJECT_BUFF_REMOVED"
local tag = {name = "Vulnerability", helpful = false}
fire(100, add, {objectId = 1, buffId = 30, buffName = "Haste"})
fire(500, add, {objectId = 1, buffId = 31, buffName = "Haste"})
fire(1000, damage, {sourceId = 1, targetId = 5, amount = 100, ability = "Strike", targetTags = {tag, tag}, isGlancing = true})
fire(1050, damage, {sourceId = 3, sourceMasterId = 1, sourceName = "Pet", targetId = 5, amount = 20, ability = "Claw"})
fire(1200, remove, {objectId = 1, buffId = 30, buffName = "Haste"})
fire(2000, damage, {sourceId = 1, targetId = 5, amount = 200, ability = "Strike", targetTags = {}, isGlancing = true})
fire(2950, remove, {objectId = 1, buffId = 31, buffName = "Haste"})
rage[1] = 80
fire(3000, "EVENT_UNIT_RAGE_CHANGED", {unitId = 1})
fire(3100, damage, {sourceId = 1, targetId = 5, amount = 300, ability = "Strike"})
fire(3200, "EVENT_UNIT_HEAL_RECEIVED", {sourceId = 2, targetId = 1, heal = 90, overload = 110})
parser:StopFight()

local player = combat.detail.players.Hero
assert(player[1].Strike[1] == 100 and player[1].Strike[3] == 300)
assert(player[1].Claw[1] == 20, "pet amount is attributed once")
assert(player.coverage[1].Haste.hits == 2 and player.coverage[1].Haste.total == 3)
assert(player.tags.total == 2 and player.tags.counts.Vulnerability == 1, "tags count only when present and deduplicate")
assert(MDM.FightDetail.effectsAt(player.effects, 2, 2).Haste)
assert(not MDM.FightDetail.effectsAt(player.effects, 3, 3).Haste)
local lo, hi = MDM.FightDetail.rageAt(player.rage, 0, 3)
assert(lo == 0 and hi == 80)
assert(not combat.detail.players.Healer.rage)
assert(combat.detail.players.Healer[2].Heal[3] == 90)
assert(not parser:GetSegments():GetOverall().detail)

local packed = MDM.PackCombat(combat)
local restored = MDM.RestoreCombat(packed)
local restoredHero = restored.detail.players.Hero
assert(restoredHero[1].Strike[2] == 200 and restoredHero[1].Claw[1] == 20)
assert(restoredHero.effects.Haste[1] == 0 and restoredHero.effects.Haste[2] == 2)
assert(restoredHero.rage[0] == 0 and restoredHero.rage[3] == 80)
assert(restoredHero.coverage[1].Haste.hits == 2 and restoredHero.tags.counts.Vulnerability == 1)
local spell = restored:GetActor(1, "Hero").spells._ActorTable.Strike
assert(spell.g_min == 100 and spell.g_max == 200 and spell.g_sample == 2)
packed.pd = nil
assert(not MDM.RestoreCombat(packed).detail, "old sections have no player graph")

local long = MDM:NewCombat(false)
long.detail = MDM.FightDetail.new()
for i = 0, 1599 do MDM.FightDetail.record(long.detail, "Hero", 1, i, "Strike", 10) end
assert(long.detail.step == 2, "live data folds once")
local roundTrip = MDM.RestoreCombat(MDM.PackCombat(long))
local sum = 0
for _, amount in pairs(roundTrip.detail.players.Hero[1].Strike) do sum = sum + amount end
assert(roundTrip.detail.step == 16 and roundTrip.detail.last == 99 and sum == 16000, "saved folding and run encoding keep totals")

local observedRage = 20
local bounded = MDM.Parser.New({avatarId = 1, rageResolver = function() return observedRage end})
bounded:SetRoster({[1] = "Hero"}, {[3] = 1})
bounded:SetClock(1002)
bounded:StartFight()
local timed = bounded:GetCombat()
bounded:SetClock(2001)
bounded:OnDamage({sourceId = 1, targetId = 5, amount = 100, ability = "Strike"})
bounded:SetClock(2002)
bounded:OnDamage({sourceId = 3, targetId = 5, amount = 20, ability = "Claw"})
bounded:OnDamage({sourceId = 5, targetId = 1, amount = 90, ability = "Vengeance"})
bounded:OnHeal({sourceId = 6, targetId = 1, heal = 99})
bounded:OnHeal({sourceId = 3, targetId = 1, heal = 12})
assert(timed.timelineGroupOnly and timed.timeline[1][0] == 100 and timed.timeline[1][1] == 20)
assert(timed.timeline[2][1] == 12 and timed.totals[1] == 210 and timed.totals[2] == 111)
bounded:SetClock(1002 + 899000)
bounded:OnDamage({sourceId = 5, targetId = 1, amount = 1})
bounded:SetClock(1002 + 899700)
observedRage = 50
bounded:OnRageChanged({unitId = 1})
bounded:SetClock(1002 + 900000)
observedRage = 80
bounded:OnRageChanged({unitId = 1})
bounded:StopFight()
assert(timed.detail.step == 1 and timed.detail.last == 899, "Rage tail cannot extend or fold the chart")
assert(timed.detail.players.Hero.rage[899] == nil and timed.detail.players.Hero.rage[900] == nil,
	"Rage changes after the last combat event do not overwrite the visible bucket")

print("  ok   fight details: outgoing series, pets, effects, tags, rage, folding and saved fights")
