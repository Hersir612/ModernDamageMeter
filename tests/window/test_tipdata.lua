-- SPDX-License-Identifier: GPL-3.0-or-later
-- What the bar tooltip says in each mode (window/tipdata.lua): the blocks, their order, the shares,
-- what a cut block's title says, and which block Shift / Ctrl / Alt open in full.
-- Run from repo root:  luajit tests/window/test_tipdata.lua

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
dofile("tests/locale_boot.lua")
for _, key in ipairs({"TIP_SPELLS", "TIP_TARGETS", "TIP_PETS", "TIP_AGGRESSORS", "TIP_HEALERS", "TIP_AMOUNT", "TIP_DPS", "TIP_HPS", "DEATH_TAG"}) do
	Locales.eng[key] = "~" .. Locales.eng[key]
end
dofile("Scripts/window/window.lua")
dofile("Scripts/window/tipdata.lua")
dofile("Scripts/window/breakdown.lua")

local MDM = _G.MDM
local A = MDM.attributes

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-56s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-56s = %s (want %s)", label, tostring(got), tostring(want))) end
end

--------------------------------------------------------------------------------
-- a fight: Hero (with a pet) and Ally hit Boss and Add; Boss hits Hero; Healer heals Hero
--------------------------------------------------------------------------------
local combat = MDM:NewCombat(false)
combat:SetStartTime(0); combat:SetEndTime(100)
local dmg, heal = combat:DamageContainer(), combat:HealContainer()
local function spell(actor, id, name, total, targets, petName)
	local sp = actor.spells:GetOrCreateSpell(id, true)
	sp.nome, sp.total, sp.counter, sp.petName = name, total, 1, petName
	sp.targets = targets
	actor.total = (actor.total or 0) + total
	for t, v in pairs(targets) do actor.targets[t] = (actor.targets[t] or 0) + v end
	return sp
end
local hero = dmg:GetOrCreateActor(1, "Hero", nil, true)
for i = 1, 14 do spell(hero, 100 + i, "Strike" .. i, i * 100, {Boss = i * 60, Add = i * 40}) end   -- 10500 in all
spell(hero, 200, "Bite", 1500, {Boss = 1500}, "Wolf")
spell(hero, 201, "Claw", 500, {Boss = 500}, "Wolf")
spell(hero, 202, "Peck", 250, {Add = 250}, "Hawk")
local boss = dmg:GetOrCreateActor(50, "Boss", nil, true)
spell(boss, 300, "Smash", 6000, {Hero = 6000})
spell(boss, 301, "Cleave", 3000, {Hero = 2000, Ally = 1000})
local add = dmg:GetOrCreateActor(51, "Add", nil, true)
spell(add, 302, "Nibble", 2000, {Hero = 2000})
hero.damage_taken = 10000
local ally = dmg:GetOrCreateActor(2, "Ally", nil, true)
ally.friendlyfire = {Hero = {total = 300, spells = {[400] = 300}}, Pal = {total = 100, spells = {[400] = 60, [401] = 40}}}
ally.friendlyfire_total = 400
local healer = heal:GetOrCreateActor(3, "Healer", nil, true)
local hs = spell(healer, 500, "Mend", 4000, {Hero = 3000, Ally = 1000})
hs.overheal, hs.targets_overheal = 900, {Hero = 600, Ally = 300}   -- as the parser writes them, per spell
local hs2 = spell(healer, 501, "Renew", 1000, {Hero = 1000})
hs2.overheal, hs2.targets_overheal = 100, {Hero = 100}
healer.totalover = 1000
local heroHealed = heal:GetOrCreateActor(1, "Hero", nil, true)
heroHealed.healing_taken = 4000

local function blocks(actor, attr, sub, expand)
	return MDM.BuildTipBlocks({actor = actor, combat = combat, attr = attr, sub = sub, time = 100, expand = expand,
		spellName = function(id) return "spell#" .. tostring(id) end, spellIcon = function(id) return id and ("icon#" .. tostring(id)) end})
end
local function pct(s) return tonumber((s:gsub("%%", ""))) end

--------------------------------------------------------------------------------
print("== damage done: spells, targets, pets ==")
local b = blocks(hero, A.damage, 1)
eq("three blocks", #b, 3)
eq("spells first, titled by the locale with the full count", b[1].title, string.format(L.TIP_TITLE_N, L.TIP_SPELLS, 17))
eq("...six of them", #b[1].rows, MDM.TIP_COMPACT[1])
eq("the biggest spell on top, a pet's with its pet named", b[1].rows[1].name, "Bite (Wolf)")
eq("its amount as the meter writes it", b[1].rows[1].amount, MDM.FormatNumber(1500))
eq("its share of the actor's total", b[1].rows[1].pct, string.format("%.1f%%", 1500 / 12750 * 100))
eq("its icon comes from the resolver", b[1].rows[1].icon, "icon#200")
eq("the column says amount", b[1].amountTitle, L.TIP_AMOUNT)
eq("targets second: both fit, so no count in the title", b[2].title, L.TIP_TARGETS)
eq("...the bigger target first", b[2].rows[1].name, "Boss")
local shares = pct(b[2].rows[1].pct) + pct(b[2].rows[2].pct)
eq("...their shares add up to the whole", shares, 100)
eq("pets third", b[3].title, L.TIP_PETS)
eq("...summed over the pet's spells", b[3].rows[1].name .. " " .. b[3].rows[1].amount, "Wolf " .. MDM.FormatNumber(2000))
eq("...and the second pet", b[3].rows[2].name, "Hawk")

print("== the Valor split: a fourth block, the option on ==")
do
	hero.valor_recv, hero.valor_from = 2550, {Bard = 2550}   -- a fifth of 12750 came from the bard
	local bard = dmg:GetOrCreateActor(4, "Bard", nil, true)
	spell(bard, 600, "Chord", 1000, {Boss = 1000})
	bard.valor_given, bard.valor_to = 2550, {Hero = 2000, Ally = 550}
	eq("off: three blocks as before", #blocks(hero, A.damage, 1), 3)
	MDM.valorSplit = true
	local v = blocks(hero, A.damage, 1)
	eq("on: four blocks", #v, 4)
	eq("the fourth is the split", v[4].title, L.TIP_VALOR)
	eq("the own damage first", v[4].rows[1].name, L.TIP_VALOR_OWN)
	eq("...the total less what came in", v[4].rows[1].amount, MDM.FormatNumber(12750 - 2550))
	eq("...four fifths of the bar", v[4].rows[1].pct, "80.0%")
	eq("then who gave the rest", v[4].rows[2].name, string.format(L.TIP_VALOR_FROM, "Bard"))
	eq("...a fifth of the bar", v[4].rows[2].pct, "20.0%")
	eq("the first three blocks as they were", #v[1].rows .. "/" .. #v[2].rows .. "/" .. #v[3].rows, "6/2/2")
	local s = blocks(bard, A.damage, 1)
	eq("the support: its own hit, then the split", s[#s].title, L.TIP_VALOR)
	eq("...whom it gave, the bigger first", s[#s].rows[1].name, string.format(L.TIP_VALOR_TO, "Hero"))
	eq("...of the bar's length (total + given)", s[#s].rows[1].pct, string.format("%.1f%%", 2000 / 3550 * 100))
	eq("...and the other", s[#s].rows[2].name, string.format(L.TIP_VALOR_TO, "Ally"))
	eq("DPS: the amounts over the clock", blocks(hero, A.damage, 2)[4].rows[1].amount, MDM.FormatNumber(10200 / 100))
	eq("the taken view: no split block", #blocks(hero, A.damage, 3), 2)
	MDM.valorSplit = false
	hero.valor_recv, hero.valor_from = 0, {}
end

print("== which key opens which block ==")
b = blocks(hero, A.damage, 1, {true, false, false})
eq("Shift: the spells in full (the pool's size)", #b[1].rows, MDM.TIP_FULL[1])
eq("...still more than fit: the title keeps the count", b[1].title, string.format(L.TIP_TITLE_N, L.TIP_SPELLS, 17))
eq("...the other blocks as they were", #b[2].rows .. "/" .. #b[3].rows, "2/2")
ally.targets = {}
for i = 1, 7 do ally.targets["Mob" .. i] = i * 10 end
ally.total = 280
eq("Ctrl closed: three targets", #blocks(ally, A.damage, 1)[1].rows, MDM.TIP_COMPACT[2])
eq("Ctrl: the targets in full", #blocks(ally, A.damage, 1, {false, true, false})[1].rows, 7)
eq("an actor with targets only: one block, the targets", blocks(ally, A.damage, 1)[1].title, string.format(L.TIP_TITLE_N, L.TIP_TARGETS, 7))
eq("the blocks' full sizes fit the tooltip's 26 rows", MDM.TIP_FULL[1] + MDM.TIP_FULL[2] + MDM.TIP_FULL[3], 26)

print("== DPS: the same blocks, per second ==")
b = blocks(hero, A.damage, 2)
eq("the column says DPS", b[1].amountTitle, L.TIP_DPS)
eq("the amount is over the fight's length", b[1].rows[1].amount, MDM.FormatNumber(15))
eq("the share is the same", b[1].rows[1].pct, string.format("%.1f%%", 1500 / 12750 * 100))
eq("HPS names its column so", blocks(healer, A.heal, 2)[1].amountTitle, L.TIP_HPS)

print("== overhealing: by what the spells overhealed ==")
b = blocks(healer, A.heal, 3)
eq("the spell that overhealed most", b[1].rows[1].name .. " " .. b[1].rows[1].amount, "Mend " .. MDM.FormatNumber(900))
eq("its share of the overhealing, not of the healing", pct(b[1].rows[1].pct), 90)
eq("the targets by overheal too", b[2].rows[1].name .. " " .. b[2].rows[1].amount, "Hero " .. MDM.FormatNumber(700))
eq("no pets block", b[3], nil)

print("== damage taken: who, then with what ==")
b = blocks(hero, A.damage, 3)
eq("two blocks", #b, 2)
eq("who first", b[1].title, L.TIP_AGGRESSORS)
eq("the hardest hitter on top, summed over its spells", b[1].rows[1].name .. " " .. b[1].rows[1].amount, "Boss " .. MDM.FormatNumber(8000))
eq("its share of what the actor took", pct(b[1].rows[1].pct), 80)
eq("then the other one", b[1].rows[2].name, "Add")
eq("with what second: four spells, three shown", b[2].title, string.format(L.TIP_TITLE_N, L.TIP_SPELLS, 4))
eq("a spell names its source", b[2].rows[1].name, "Smash (Boss)")
eq("only the part that landed on this actor", b[2].rows[2].amount, MDM.FormatNumber(2000))
eq("shields: the same view", blocks(hero, A.damage, 5)[1].title, L.TIP_AGGRESSORS)
ally.damage_taken = 1300
local t = blocks(ally, A.damage, 3)
eq("another victim: its own share of the cleave", t[2].rows[1].name .. " " .. t[2].rows[1].amount, "Cleave (Boss) " .. MDM.FormatNumber(1000))
-- friendly fire lands in the victim's list, marked
local viaFF = blocks(hero, A.damage, 3, {true, true})
local sawFF = false
for _, r in ipairs(viaFF[2].rows) do if (r.name == "spell#400 (Ally, ff)") then sawFF = true end end
eq("a friend's hit is listed, marked as friendly fire", sawFF, true)

print("== healing taken ==")
b = blocks(heroHealed, A.heal, 4)
eq("who healed", b[1].title .. ": " .. b[1].rows[1].name, L.TIP_HEALERS .. ": Healer")
eq("...all of it", pct(b[1].rows[1].pct), 100)
eq("with what", b[2].rows[1].name .. " " .. b[2].rows[1].amount, "Mend (Healer) " .. MDM.FormatNumber(3000))

print("== friendly fire: whom, then with what ==")
b = blocks(ally, A.damage, 4)
eq("whom first", b[1].title .. ": " .. b[1].rows[1].name, L.TIP_TARGETS .. ": Hero")
eq("...three quarters of it", pct(b[1].rows[1].pct), 75)
eq("the spells summed over the friends", b[2].rows[1].name .. " " .. b[2].rows[1].amount, "spell#400 " .. MDM.FormatNumber(360))
do
	local id = {}
	MDM.damageClass.AddFriendlySpell(ally.friendlyfire.Pal, id, 400, "Backlash")
	ally.friendlyfire.Pal.total, ally.friendlyfire_total = 500, 800
	local top = blocks(ally, A.damage, 4)[2].rows[1]
	eq("live friendly fire shows the event name", top.name, "Backlash")
	eq("the icon still uses the engine ID", top.icon, "icon#" .. tostring(id))
end

print("== deaths: the newest death's last moments ==")
local dead = combat:MiscContainer():GetOrCreateActor(1, "Hero", nil, true)
eq("nobody died: no blocks", #blocks(dead, A.misc, 5), 0)
dead.deathLog = {
	{tMs = 5000, events = {{tMs = 4000, kind = "damage", ability = "Old", amount = 10, source = "Add"}}},
	{tMs = 90000, events = {}},
}
for i = 1, 9 do
	dead.deathLog[2].events[i] = {tMs = 90000 - (10 - i) * 1000, kind = "damage", ability = "Hit" .. i, amount = i * 100, source = "Boss", hp = 100 - i * 10, spellId = 300}
end
dead.deathLog[2].events[9].lethal = true
b = blocks(dead, A.misc, 5)
eq("one block", #b, 1)
eq("...without column heads", b[1].plain, true)
eq("titled Death, with how many events there are", b[1].title, string.format(L.TIP_TITLE_N, L.DEATH_TAG, 9))
eq("the newest death, its last event first", b[1].rows[1].name:find("Hit9", 1, true) ~= nil, true)
eq("...marked as the killing blow", b[1].rows[1].name:find(L.KILLING_BLOW, 1, true) ~= nil, true)
eq("the right text: amount and health", b[1].rows[1].amount, "-" .. MDM.FormatNumber(900) .. "  10%")
eq("six events as hovered", #b[1].rows, MDM.TIP_COMPACT[1])
eq("Shift: all nine", #blocks(dead, A.misc, 5, {true})[1].rows, 9)

print("== nothing to say ==")
local idle = dmg:GetOrCreateActor(9, "Idle", nil, true)
eq("an actor that did nothing: no blocks", #blocks(idle, A.damage, 1), 0)
eq("...and took nothing", #blocks(idle, A.damage, 3), 0)

print("== equal amounts keep a stable order ==")
local twin = dmg:GetOrCreateActor(10, "Twin", nil, true)
for _, n in ipairs({"Zeta", "Alpha", "Mid"}) do spell(twin, n, n, 100, {Boss = 100}) end
local order = {}
for i = 1, 5 do
	local r = blocks(twin, A.damage, 1)[1].rows
	order[i] = r[1].name .. r[2].name .. r[3].name
end
eq("by name when the amounts tie", order[1], "AlphaMidZeta")
eq("...every time", order[1] == order[2] and order[2] == order[5], true)

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
