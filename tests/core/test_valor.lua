-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the Valor split: a support's group buff raises a member's damage by
-- MDM.VALOR_BONUS, and with the option on the share above the base is marked on the member
-- (valor_recv / valor_from) and credited to the caster (valor_given / valor_to) — never moved out of
-- total. The buff is followed through BUFF_ADDED / BUFF_REMOVED and the newcomer scan; the caster
-- comes from the resolver at ADDED, or from the last one seen when a re-apply brings none.
-- Run from repo root:  luajit tests/core/test_valor.lua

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
	if (ok) then print(string.format("  ok   %-52s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-52s = %s (want %s)", label, tostring(got), tostring(want))) end
end

local CS = "EVENT_OBJECT_COMBAT_STATUS_CHANGED"
local DMG = "EVENT_UNIT_DAMAGE_RECEIVED"
local BUFF_ON = "EVENT_OBJECT_BUFF_ADDED"
local BUFF_OFF = "EVENT_OBJECT_BUFF_REMOVED"
local VALOR, RES = "Valor", 4242   -- the buff as the client names it, and its resource id

eq("the talent's share", MDM.VALOR_BONUS, 0.25)

-- a parser with the split on; the caster resolver answers per instance id
local casterOf = {}
local resolverCalls = 0
local function newParser(opts)
	opts = opts or {}
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1, valorName = VALOR,
		valorSplit = (opts.valorSplit ~= false),
		classResolver = function(id) return ({"WARRIOR", "BARD", "MAGE", "PRIEST"})[id] end,
		buffCasterResolver = function(instId) resolverCalls = resolverCalls + 1; return casterOf[instId] end,
		buffScanner = opts.buffScanner})
	parser:SetRoster(opts.roster or {[1] = "Hero", [2] = "Bard", [3] = "Mage"}, opts.pets)
	parser:SetClock(0)
	engine:Fire(CS, {inCombat = true, objectId = 1})
	return parser, engine
end
local function hit(engine, source, amount)
	engine:Fire(DMG, {sourceId = source, targetId = 50, amount = amount, spellId = 100 + source, targetName = "Boss"})
end
-- a live fight's actors are keyed by unit id (the overall's and a restored fight's by name)
local function actor(parser, id) return parser:GetCombat():GetActor(1, id) end

--------------------------------------------------------------------------------
print("== off: nothing is written ==")
do
	local parser, engine = newParser({valorSplit = false})
	casterOf[700] = 2
	engine:Fire(BUFF_ON, {objectId = 1, buffId = 700, resourceId = RES, buffName = VALOR})
	hit(engine, 1, 1000)
	local hero = actor(parser, 1)
	eq("total as before", hero.total, 1000)
	eq("no share marked", hero.valor_recv, 0)
	eq("nobody credited", actor(parser, 2), nil)
	eq("the buff is still followed (the key)", parser._valorKey[1], 700)
	eq("...and its caster", parser._valorCaster[1], 2)
end

--------------------------------------------------------------------------------
print("== on: the share above the base, on both actors ==")
local parser, engine = newParser()
casterOf[701] = 2
resolverCalls = 0
engine:Fire(BUFF_ON, {objectId = 1, buffId = 701, resourceId = RES, buffName = VALOR})
eq("the caster asked once, at ADDED", resolverCalls, 1)
hit(engine, 1, 1000)
local hero, bard = actor(parser, 1), actor(parser, 2)
eq("hero.total keeps the whole hit", hero.total, 1000)
eq("hero.valor_recv = hit - hit / 1.25", hero.valor_recv, 200)
eq("hero.valor_from[Bard]", hero.valor_from["Bard"], 200)
eq("the bard appears without a hit of its own", bard ~= nil, true)
eq("bard.total is nothing", bard.total, 0)
eq("bard.valor_given", bard.valor_given, 200)
eq("bard.valor_to[Hero]", bard.valor_to["Hero"], 200)
eq("bard is in the group", bard.grupo, true)
eq("bard's class resolved", bard.classe, "BARD")
eq("combat total is the real damage", parser:GetCombat().totals[1], 1000)
eq("the hit's spell has the whole amount", hero.spells:GetOrCreateSpell(101).total, 1000)

-- a second member under the same bard's Valor
casterOf[702] = 2
engine:Fire(BUFF_ON, {objectId = 3, buffId = 702, resourceId = RES, buffName = VALOR})
hit(engine, 3, 500)
eq("mage's share", actor(parser, 3).valor_recv, 100)
eq("bard credited for both", bard.valor_given, 300)
eq("bard.valor_to[Mage]", bard.valor_to["Mage"], 100)

-- the bard's own hit under its own Valor: whole, nobody's gift
casterOf[703] = 2
engine:Fire(BUFF_ON, {objectId = 2, buffId = 703, resourceId = RES, buffName = VALOR})
hit(engine, 2, 400)
eq("bard.total is its own hit", bard.total, 400)
eq("self-cast: no share on the bard", bard.valor_recv, 0)
eq("self-cast: not given either", bard.valor_given, 300)

-- a miss / zero hit under the buff adds nothing
engine:Fire(DMG, {sourceId = 1, targetId = 50, amount = 0, spellId = 101, targetName = "Boss", isMiss = true})
eq("a miss adds no share", hero.valor_recv, 200)

--------------------------------------------------------------------------------
print("== the buff goes: the next hit is whole ==")
engine:Fire(BUFF_OFF, {objectId = 1, buffId = 701, resourceId = RES, buffName = VALOR})
eq("the key is gone", parser._valorKey[1], nil)
hit(engine, 1, 1000)
eq("hero.total", hero.total, 2000)
eq("hero.valor_recv unchanged", hero.valor_recv, 200)
eq("bard.valor_given unchanged", bard.valor_given, 300)

--------------------------------------------------------------------------------
print("== a re-apply without a caster takes the last one seen ==")
casterOf[704] = nil   -- no caster on this refresh
engine:Fire(BUFF_ON, {objectId = 1, buffId = 704, resourceId = RES, buffName = VALOR})
hit(engine, 1, 1000)
eq("hero.valor_recv grew", hero.valor_recv, 400)
eq("the bard still credited", bard.valor_given, 500)

--------------------------------------------------------------------------------
print("== the next application arrives before the old one's removal ==")
casterOf[705] = 2
engine:Fire(BUFF_ON, {objectId = 1, buffId = 705, resourceId = RES, buffName = VALOR})
engine:Fire(BUFF_OFF, {objectId = 1, buffId = 704, resourceId = RES, buffName = VALOR})
eq("the key moved to the open one", parser._valorKey[1], 705)
hit(engine, 1, 1000)
eq("still under the buff", hero.valor_recv, 600)
eq("...and the bard credited for it", bard.valor_given, 700)
engine:Fire(BUFF_OFF, {objectId = 1, buffId = 705, resourceId = RES, buffName = VALOR})
eq("both gone: no key", parser._valorKey[1], nil)

--------------------------------------------------------------------------------
print("== the match: by resourceId once seen, by name without one ==")
-- a renamed event with the known resource id still counts (the name is the fallback)
casterOf[706] = 2
engine:Fire(BUFF_ON, {objectId = 1, buffId = 706, resourceId = RES, buffName = "Renamed"})
eq("matched by resourceId", parser._valorKey[1], 706)
engine:Fire(BUFF_OFF, {objectId = 1, buffId = 706, resourceId = RES, buffName = "Renamed"})
-- another buff with another resource id and a near name is not it
engine:Fire(BUFF_ON, {objectId = 1, buffId = 707, resourceId = 4343, buffName = "Rhythm: Valor"})
eq("the caster's proxy buff is not it", parser._valorKey[1], nil)
eq("...and the resolver was not asked", resolverCalls, 6)
-- no resourceId at all: the name decides
casterOf[708] = 2
engine:Fire(BUFF_ON, {objectId = 1, buffId = 708, buffName = VALOR})
eq("matched by name", parser._valorKey[1], 708)
engine:Fire(BUFF_OFF, {objectId = 1, buffId = 708, buffName = VALOR})
engine:Fire(BUFF_OFF, {objectId = 1, buffId = 707, resourceId = 4343, buffName = "Rhythm: Valor"})

--------------------------------------------------------------------------------
print("== a caster not in the roster: the share is marked, nobody is credited ==")
casterOf[709] = 77
engine:Fire(BUFF_ON, {objectId = 1, buffId = 709, resourceId = RES, buffName = VALOR})
hit(engine, 1, 1000)
eq("hero.valor_recv grew", hero.valor_recv, 800)
eq("hero.valor_from['?']", hero.valor_from["?"], 200)
eq("no actor for the stranger", actor(parser, 77), nil)
eq("bard not credited", bard.valor_given, 700)
engine:Fire(BUFF_OFF, {objectId = 1, buffId = 709, resourceId = RES, buffName = VALOR})

--------------------------------------------------------------------------------
print("== a pet's hit under the owner's Valor is whole ==")
do
	local p2, e2 = newParser({pets = {[9] = 1}})
	casterOf[710] = 2
	e2:Fire(BUFF_ON, {objectId = 1, buffId = 710, resourceId = RES, buffName = VALOR})
	e2:Fire(DMG, {sourceId = 9, targetId = 50, amount = 1000, spellId = 900, sourceName = "Wolf", targetName = "Boss"})
	local h = actor(p2, 1)
	eq("owner total includes the pet", h.total, 1000)
	eq("no share for a pet's hit", h.valor_recv, 0)
	eq("the bard not credited", actor(p2, 2), nil)
end

--------------------------------------------------------------------------------
print("== a newcomer already under Valor: the scan brings the caster ==")
do
	local scanned = {[3] = {{key = 801, name = VALOR, caster = 2}, {key = 802, name = "Food"}}}
	local p3, e3 = newParser({roster = {[1] = "Hero", [2] = "Bard"},
		buffScanner = function(id) return scanned[id] end})
	p3:SetRoster({[1] = "Hero", [2] = "Bard", [3] = "Mage"})
	eq("the key from the scan", p3._valorKey[3], 801)
	eq("the caster from the scan", p3._valorCaster[3], 2)
	hit(e3, 3, 1000)
	eq("the newcomer's share", actor(p3, 3).valor_recv, 200)
	eq("the bard credited", actor(p3, 2).valor_given, 200)
	-- the member leaves: its Valor state goes with it
	p3:SetRoster({[1] = "Hero", [2] = "Bard"})
	eq("left: no key", p3._valorKey[3], nil)
	eq("left: no caster", p3._valorCaster[3], nil)
end

--------------------------------------------------------------------------------
print("== the fight closes: the overall sums it, the pack keeps it ==")
engine:Fire(CS, {inCombat = false, objectId = 1})
parser:Tick(2000); parser:Tick(2000)
local fight = parser:GetSegments():GetCurrent()
local overall = parser:GetSegments():GetOverall()
local oHero, oBard = overall:GetActor(1, "Hero"), overall:GetActor(1, "Bard")
eq("overall hero.valor_recv", oHero.valor_recv, 800)
eq("overall hero.valor_from[Bard]", oHero.valor_from["Bard"], 600)
eq("overall hero.valor_from['?']", oHero.valor_from["?"], 200)
eq("overall bard.valor_given", oBard.valor_given, 700)
eq("overall bard.valor_to[Hero]", oBard.valor_to["Hero"], 600)
eq("overall bard.valor_to[Mage]", oBard.valor_to["Mage"], 100)

local packed = MDM.PackSegments(parser:GetSegments(), 5)
local mgr = MDM.RestoreSegments(packed)
local rFight = mgr:GetSegment(1)
local rHero, rBard = rFight:GetActor(1, "Hero"), rFight:GetActor(1, "Bard")
eq("restored hero.total", rHero.total, fight:GetActor(1, 1).total)
eq("restored hero.valor_recv", rHero.valor_recv, 800)
eq("restored hero.valor_from[Bard]", rHero.valor_from["Bard"], 600)
eq("restored hero.valor_from['?']", rHero.valor_from["?"], 200)
eq("restored bard.valor_given", rBard.valor_given, 700)
eq("restored bard.valor_to[Hero]", rBard.valor_to["Hero"], 600)
eq("restored bard.total", rBard.total, 400)
local rOverall = mgr:GetOverall()
eq("restored overall bard.valor_given", rOverall:GetActor(1, "Bard").valor_given, 700)

-- a support whose only mark on the fight is what it gave reaches the overall
do
	local p4, e4 = newParser()
	casterOf[720] = 4
	p4:SetRoster({[1] = "Hero", [4] = "Priest"})
	e4:Fire(BUFF_ON, {objectId = 1, buffId = 720, resourceId = RES, buffName = VALOR})
	hit(e4, 1, 1000)
	e4:Fire(CS, {inCombat = false, objectId = 1})
	p4:Tick(2000); p4:Tick(2000)
	local o = p4:GetSegments():GetOverall():GetActor(1, "Priest")
	eq("a giving-only support is merged", o and o.valor_given, 200)
	eq("...with no total of its own", o and o.total, 0)
end

--------------------------------------------------------------------------------
print("== a record from before the split reads as zeros ==")
-- the option off writes none of the fields, and the row's trailing zeros are not written: such a
-- record IS the older form (five numbers), and the two new places read as the constructor's zero
do
	local p5, e5 = newParser({valorSplit = false})
	hit(e5, 1, 1000)
	e5:Fire(CS, {inCombat = false, objectId = 1})
	p5:Tick(2000); p5:Tick(2000)
	local old = MDM.PackSegments(p5:GetSegments(), 5)
	local h = MDM.RestoreSegments(old):GetSegment(1):GetActor(1, "Hero")   -- restored: by name
	eq("old record: total", h.total, 1000)
	eq("old record: valor_recv zero", h.valor_recv, 0)
	eq("old record: valor_given zero", h.valor_given, 0)
	eq("old record: no names", next(h.valor_from or {}), nil)
end

print(string.format("%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
