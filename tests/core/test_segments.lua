-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of segments: two fights -> the parser rotates the first into history while
-- the current holds the second; the window can show either. Run from repo root:
--   luajit Scripts/core/tests/test_segments.lua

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
print("== two fights -> history rotation ==")
local engine = Engine.new()
local parser = Parser.New({engine = engine, avatarId = 1, maxOffBattleSec = 3})
parser:SetRoster({[1] = "Hero", [2] = "Ally"})

-- Fight 1: Hero deals 1000
parser:SetClock(0);   engine:Fire(CS, {inCombat = true, objectId = 1})
parser:SetClock(100); engine:Fire(dmg({sourceId=1, targetId=50, amount=1000, spellId=100, sourceName="Hero", targetName="Boss"}))
parser:SetClock(200); engine:Fire(CS, {inCombat = false, objectId = 1})
parser:Tick(1000); parser:Tick(1000); parser:Tick(1000); parser:Tick(1000)   -- stop fight 1

-- Fight 2: Ally deals 2000
parser:SetClock(5000); engine:Fire(CS, {inCombat = true, objectId = 1})
parser:SetClock(5100); engine:Fire(dmg({sourceId=2, targetId=50, amount=2000, spellId=101, sourceName="Ally", targetName="Boss"}))
parser:SetClock(5200); engine:Fire(CS, {inCombat = false, objectId = 1})
parser:Tick(1000); parser:Tick(1000); parser:Tick(1000); parser:Tick(1000)   -- stop fight 2

local segments = parser:GetSegments()
eq("history count", segments:GetSegmentCount(), 1)

local cur = segments:GetSegment(0)   -- current = fight 2
eq("current = fight2 (Ally 2000)", cur:DamageContainer():GetActor(2).total, 2000)
eq("current has no Hero", cur:DamageContainer():GetActor(1), nil)

local prev = segments:GetSegment(1)  -- previous = fight 1
eq("prev = fight1 (Hero 1000)", prev:DamageContainer():GetActor(1).total, 1000)
eq("prev has no Ally", prev:DamageContainer():GetActor(2), nil)

--------------------------------------------------------------------------------
print("== the meter's rows follow the segment ==")
local es = MDM.BuildMeterEntries(segments:GetSegment(0), MDM.attributes.damage, 1)
eq("current segment -> Ally", es[1].name, "Ally")
eq("current row1 value", es[1].value, 2000)
es = MDM.BuildMeterEntries(segments:GetSegment(1), MDM.attributes.damage, 1)
eq("previous segment -> Hero", es[1].name, "Hero")
eq("previous row1 value", es[1].value, 1000)

--------------------------------------------------------------------------------
print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
