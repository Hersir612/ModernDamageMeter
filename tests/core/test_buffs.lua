-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of buff uptime (the UniverseMeter personal-event model) + the per-second
-- damage/heal timeline: PE enable/disable follows the roster, uptime stretches clamp to the
-- fight window, open buffs close at fight end and carry into the next fight, and both new
-- combat fields survive the persistence roundtrip.
-- Run from repo root:  luajit tests/core/test_buffs.lua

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
local BUFF_ON = "EVENT_OBJECT_BUFF_ADDED"
local BUFF_OFF = "EVENT_OBJECT_BUFF_REMOVED"

--------------------------------------------------------------------------------
print("== PE enable/disable follows the roster ==")
local buffIcons = {[77] = "tex:Haste"}   -- keyed by the buff INSTANCE id (params.buffId)
local buffDescs = {[77] = "Increases haste for a while."}
local engine = Engine.new()
local parser = Parser.New({engine = engine, avatarId = 1,
	buffIconResolver = function(instId) return buffIcons[instId], buffDescs[instId] end})
parser:SetRoster({[1] = "Hero", [2] = "Medic"})
eq("PE on for Hero", engine.pe[BUFF_ON][1], 1)
eq("PE on for Medic", engine.pe[BUFF_OFF][2], 1)
parser:SetRoster({[1] = "Hero"})
eq("PE off for the removed member", engine.pe[BUFF_ON][2], nil)
eq("PE kept for the staying member", engine.pe[BUFF_ON][1], 1)
eq("no failed disables", #engine.peFails, 0)
parser:SetRoster({[1] = "Hero", [2] = "Medic"})

--------------------------------------------------------------------------------
print("== uptime clamps to the fight window ==")
-- a buff opens BEFORE the fight: its stretch must count from the fight start
parser:SetClock(1000)
engine:Fire(BUFF_ON, {objectId = 1, buffId = 77, buffName = "Haste"})
parser:SetClock(5000)
engine:Fire(CS, {inCombat = true, objectId = 1})   -- fight starts at 5s
engine:Fire(DMG, {sourceId = 1, targetId = 50, amount = 100, spellId = 9, sourceName = "Hero", targetName = "Boss"})
parser:SetClock(8000)
engine:Fire(BUFF_OFF, {objectId = 1, buffId = 77})   -- 3s INSIDE the fight (not 7s total)
local up = parser:GetCombat().buff_uptime["Hero"]
eq("clamped to the fight start", up and up["Haste"] and up["Haste"].ms, 3000)
eq("one application counted", up["Haste"].count, 1)
eq("icon resolved at add-time + carried", up["Haste"].icon, "tex:Haste")
eq("description resolved at add-time + carried", up["Haste"].desc, "Increases haste for a while.")

-- non-roster buffs are ignored; hidden (isNeedVisualize=false) buffs are ignored
engine:Fire(BUFF_ON, {objectId = 99, buffId = 5, buffName = "BossBuff"})
engine:Fire(BUFF_ON, {objectId = 1, buffId = 6, buffName = "Hidden", isNeedVisualize = false})
parser:SetClock(9000)
engine:Fire(BUFF_OFF, {objectId = 99, buffId = 5})
engine:Fire(BUFF_OFF, {objectId = 1, buffId = 6})
eq("non-roster ignored", parser:GetCombat().buff_uptime["unit:99"], nil)
eq("hidden buff ignored", up["Hidden"], nil)

--------------------------------------------------------------------------------
print("== open buff closes at fight end and carries on ==")
parser:SetClock(10000)
engine:Fire(BUFF_ON, {objectId = 2, buffId = 88, buffName = "Shield"})
parser:SetClock(12000)
engine:Fire(DMG, {sourceId = 1, targetId = 50, amount = 50, spellId = 9, sourceName = "Hero", targetName = "Boss"})
engine:Fire(CS, {inCombat = false, objectId = 1})
parser:Tick(2000); parser:Tick(2000)   -- off-battle -> StopFight at lastHit (12s)
local fight1 = parser:GetSegments():GetCurrent()
eq("open buff closed at the last hit", fight1.buff_uptime["Medic"]["Shield"].ms, 2000)

-- the buff is still up: the NEXT fight counts it from ITS start
parser:SetClock(20000)
engine:Fire(CS, {inCombat = true, objectId = 1})
engine:Fire(DMG, {sourceId = 1, targetId = 50, amount = 70, spellId = 9, sourceName = "Hero", targetName = "Boss"})
parser:SetClock(26000)
engine:Fire(BUFF_OFF, {objectId = 2, buffId = 88})
eq("carried buff clamps to fight 2 start",
	parser:GetCombat().buff_uptime["Medic"]["Shield"].ms, 6000)

--------------------------------------------------------------------------------
print("== timeline buckets + persistence roundtrip ==")
parser:SetClock(21000)   -- 1s into fight 2 (started at 20s)
engine:Fire(DMG, {sourceId = 1, targetId = 50, amount = 300, spellId = 9, sourceName = "Hero", targetName = "Boss"})
engine:Fire(HEAL, {sourceId = 2, targetId = 1, heal = 90, spellId = 4, sourceName = "Medic"})
parser:SetClock(23000)
engine:Fire(DMG, {sourceId = 1, targetId = 50, amount = 500, spellId = 9, sourceName = "Hero", targetName = "Boss"})
local tl = parser:GetCombat().timeline
eq("bucket 0 (fight-start hit)", tl[1][0], 70)
eq("bucket 1 damage", tl[1][1], 300)
eq("bucket 3 damage", tl[1][3], 500)
eq("heal bucket", tl[2][1], 90)

engine:Fire(CS, {inCombat = false, objectId = 1})
parser:Tick(2000); parser:Tick(2000)
local packed = MDM.PackSegments(parser:GetSegments(), 5)
local mgr = MDM.RestoreSegments(packed)
local restored = mgr:GetSegment(1)
eq("timeline survives persist", restored.timeline[1][3], 500)
eq("saved uptime stops at the last hit", restored.buff_uptime["Medic"]["Shield"].ms, 3000)

--------------------------------------------------------------------------------
print("== an id-less (name-only) buff pair still opens and closes ==")
-- ADD filed the stretch under the NAME when the event carried no buffId, while REMOVE looked it
-- up by buffId — so such a stretch never closed: no uptime, and the entry sat in _buffOpen until
-- the unit left the roster. Both sides now derive the key the same way.
local p2 = Parser.New({engine = Engine.new(), avatarId = 1})
local e2 = p2.engine
p2:SetRoster({[1] = "Hero"})
p2:SetClock(0); e2:Fire(CS, {inCombat = true, objectId = 1})
e2:Fire(DMG, {sourceId = 1, targetId = 50, amount = 10, spellId = 9, sourceName = "Hero", targetName = "Boss"})
e2:Fire(BUFF_ON, {objectId = 1, buffName = "Nameless", isNeedVisualize = true})
p2:SetClock(3000)
e2:Fire(BUFF_OFF, {objectId = 1, buffName = "Nameless"})
local stillOpen = 0
for _ in pairs(p2._buffOpen[1] or {}) do stillOpen = stillOpen + 1 end
eq("id-less stretch closed on remove", stillOpen, 0)
eq("id-less uptime accrued", p2:GetCombat().buff_uptime["Hero"]["Nameless"].ms, 3000)

--------------------------------------------------------------------------------
print("== the resolver is handed the buff's RESOURCE id, so it can cache ==")
-- params.buffId is the live INSTANCE's ObjectId: a new one every application, useless as a cache
-- key. EventObjectBuffAdded also carries resourceId, the buff resource, which is stable — and a
-- resource's icon and description never change at runtime. Without it every proc re-ran
-- GetBuffInfo + GetBuffTooltipInfo + four gsubs for every roster member.
do
	local seen = {}
	local p3 = Parser.New({engine = Engine.new(), avatarId = 1,
		buffIconResolver = function(instId, resourceId)
			seen[#seen + 1] = {inst = instId, res = resourceId}
			return "icon", "desc"
		end})
	local e3 = p3.engine
	p3:SetRoster({[1] = "Hero"})
	p3:SetClock(0); e3:Fire(CS, {inCombat = true, objectId = 1})
	-- the same buff re-applied three times: three instance ids, one resource id
	for i = 1, 3 do
		e3:Fire(BUFF_ON, {objectId = 1, buffId = 500 + i, resourceId = 77,
			buffName = "Proc", isNeedVisualize = true})
		e3:Fire(BUFF_OFF, {objectId = 1, buffId = 500 + i, resourceId = 77, buffName = "Proc"})
	end
	eq("resolver called per application", #seen, 3)
	eq("instance ids differ", seen[1].inst ~= seen[3].inst, true)
	eq("resource id is the same every time", seen[3].res, 77)
	eq("and it is passed through", seen[1].res, 77)
end

print("== overlap uses millisecond union, and the final fight trims its tail ==")
do
	local p = Parser.New({avatarId = 1})
	p:SetRoster({[1] = "Hero"})
	p:SetClock(1002)
	p:StartFight()
	local function add(ms, id, name)
		p:SetClock(ms)
		p:OnBuffAdded({objectId = 1, buffId = id, buffName = name})
	end
	local function remove(ms, id)
		p:SetClock(ms)
		p:OnBuffRemoved({objectId = 1, buffId = id})
	end
	add(1102, 1, "Haste")
	add(1502, 2, "Haste")
	remove(2002, 2)
	p:SetClock(2502)
	local combat = p:GetCombat()
	local live = p:BuffUptime(combat, "Hero").Haste
	eq("live open and closed overlap counts once", live.ms, 1400)
	eq("live application count still counts both", live.count, 2)
	remove(3102, 1)
	eq("out-of-order closures merge into one span", combat.buff_uptime.Hero.Haste.ms, 2000)
	add(4502, 3, "Haste")
	p:SetClock(6002)
	p:OnDamage({sourceId = 1, targetId = 50, amount = 10})
	add(6102, 4, "Haste")
	add(6202, 5, "PostFightOnly")
	remove(6302, 5)
	remove(6502, 4)
	remove(6702, 3)
	p:StopFight()
	local saved = combat.buff_uptime.Hero
	eq("overlap plus clamped tail has exact duration", saved.Haste.ms, 3500)
	eq("only applications intersecting the fight count", saved.Haste.count, 3)
	eq("no entry for an effect entirely after the fight", saved.PostFightOnly, nil)
	local effects = combat.detail.players.Hero.effects
	eq("second ending at the fight boundary is included", MDM.FightDetail.effectsAt(effects, 4, 4).Haste, true)
	eq("following second is excluded", MDM.FightDetail.effectsAt(effects, 5, 5).Haste, nil)
end

print("== reconciliation reads one list and passes open instances to the scanner ==")
do
	local lists, scans = 0, 0
	local p = Parser.New({avatarId = 1, buffIdsScanner = function()
		lists = lists + 1
		return {42, 43}
	end, buffScanner = function(_, ids, open)
		scans = scans + 1
		if (not ids) then return {{key = 42, name = "Haste"}} end
		assert(open[42] and not open[43] and ids[2] == 43)
		return {{key = 43, name = "Shield"}}
	end})
	p:SetRoster({"Hero"})
	p:_syncBuffs(1)
	p:_syncBuffs(1)
	eq("one list per check", lists, 2)
	eq("one scan for the initial set and one for the delta", scans, 2)
	eq("new buff retained", p._buffOpen[1][43].name, "Shield")
end

print(string.format("%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
