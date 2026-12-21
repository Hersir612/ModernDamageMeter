-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the named fights: a finished fight is named after its main target, and it is a
-- BOSS fight when the toughest thing the group hit ranked mini-boss or higher (unit.GetQuality) — or,
-- when no rank could be read at all, when it lasted a minute. Both survive the config round trip.
-- Run from repo root: luajit tests/core/test_bosses.lua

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
local DMG = "EVENT_UNIT_DAMAGE_RECEIVED"

local function newParser(ranks)
	local engine = Engine.new()
	local asked = {}
	local p = Parser.New({engine = engine, avatarId = 1, combatResolver = function() return true end,
		nameResolver = function(id) return ({[50] = "Boss", [51] = "Add", [52] = "Wolf"})[id] end,
		qualityResolver = ranks and function(id) asked[id] = (asked[id] or 0) + 1; return ranks[id] end})
	p:SetRoster({[1] = "Hero", [2] = "Medic"})
	return p, engine, asked
end

print("== the fight is named after the enemy the group hurt most ==")
do
	local p, e = newParser({[50] = 3, [51] = 1})
	p:SetClock(0)
	p:StartFight()
	e:Fire(DMG, {sourceId = 1, targetId = 51, amount = 900, spellId = 7})
	e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 500, spellId = 7})
	e:Fire(DMG, {sourceId = 2, targetId = 50, amount = 600, spellId = 8})
	p:SetClock(5000); p:StopFight()
	eq("main target by the group's total", p:GetCombat().contra, "Boss")
	eq("a mini-boss makes a boss fight", p:GetCombat().isBoss, true)
	eq("the toughest rank is kept", p:GetCombat().maxQuality, 3)
end
do
	-- a fight that was all taking hits: named after who hurt the group
	local p, e = newParser({})
	p:SetClock(0); p:StartFight()
	e:Fire(DMG, {sourceId = 52, targetId = 1, amount = 300, spellId = 9, sourceName = "Wolf"})
	p:SetClock(3000); p:StopFight()
	eq("named after the attacker", p:GetCombat().contra, "Wolf")
end

print("== quality is read once per target per fight, only for what the group hits ==")
do
	local p, e, asked = newParser({[50] = 1})
	p:SetClock(0); p:StartFight()
	for _ = 1, 10 do e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 10, spellId = 7}) end
	e:Fire(DMG, {sourceId = 50, targetId = 1, amount = 10, spellId = 9})   -- the mob hitting us: not asked again
	eq("ten hits -> one read", asked[50], 1)
	p:SetClock(90000); p:StopFight()
	eq("common + long is still not a boss (a rank was read)", p:GetCombat().isBoss, false)
	p:SetClock(100000); p:StartFight()
	e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 10, spellId = 7})
	eq("a new fight reads again (ids are recycled)", asked[50], 2)
end

print("== with no rank readable, a long fight stands in for a boss ==")
do
	local p, e = newParser(nil)   -- no resolver at all
	p:SetClock(0); p:StartFight()
	e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 10, spellId = 7})
	p:SetClock(30000)
	e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 10, spellId = 7})
	p:StopFight()
	eq("30 s: no", p:GetCombat().isBoss, false)
	p:SetClock(40000); p:StartFight()
	e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 10, spellId = 7})
	p:SetClock(110000)
	e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 10, spellId = 7})
	p:StopFight()
	eq("70 s: yes", p:GetCombat().isBoss, true)
end

print("== name and verdict survive the config round trip ==")
do
	local p, e = newParser({[50] = 5})
	p:SetClock(0); p:StartFight()
	e:Fire(DMG, {sourceId = 1, targetId = 50, amount = 1000, spellId = 7})
	p:SetClock(5000); p:StopFight()
	local packed = MDM.PackSegments(p:GetSegments(), 5)
	local c = MDM.RestoreSegments(packed):GetSegment(1)
	eq("contra restored", c.contra, "Boss")
	eq("isBoss restored", c.isBoss, true)
	eq("maxQuality restored", c.maxQuality, 5)
end

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
