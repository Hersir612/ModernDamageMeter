-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the taken/ff breakdown views: "who hit/healed this actor, by spell"
-- scanned off the attackers' spell tables (+ the friendly-fire per-friend tables), and the
-- per-friend ff detail. Run from repo root:  luajit tests/window/test_taken.lua

local boot = require("tests.boot")
local ui = require("tests.ui")
local DF = boot.ui()   -- the lib + its widget mock (vendored by scripts/vendor-df.sh)
dofile("Scripts/Utils.lua")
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
dofile("tests/locale_boot.lua")   -- L proxy + English catalog (window/Init read L at load)
dofile("Scripts/window/window.lua")
dofile("Scripts/window/tipdata.lua")
dofile("Scripts/window/breakdown.lua")

local MDM = _G.MDM
boot.watch(MDM)
MDM.GetOrderNumber = function() return 0 end

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-38s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-38s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- the window as Init builds it: placed and opened, so its rows land on screen
local function newBreakdown(opts)
	local w = MDM.CreateBreakdownWindow(DF, nil, opts)
	w.panel:SetPoint("topleft", 300, -100)
	DF.Backend:Open(w.panel)
	return w
end

--------------------------------------------------------------------------------
-- fixture: Hero took 1650 damage — Boss "Cleave" 1200 + Boss spell 55 300 + Mage ff 150;
-- and 800 healing from Healer spell 200. Mage's ff also hit Tank for 50.
local combat = MDM:NewCombat(false)
local dmg = combat:DamageContainer()

local hero = dmg:GetOrCreateActor(1, "Hero", nil, true)
hero.damage_taken = 1650
local boss = dmg:GetOrCreateActor(99, "Boss", nil, true)
local cleave = boss.spells:GetOrCreateSpell("Cleave", true)
cleave.total = 1200; cleave.targets = {Hero = 1200}; cleave.school = "ENUM_SubElement_PHYSICAL"
local s55 = boss.spells:GetOrCreateSpell(55, true)
s55.total = 300; s55.targets = {Hero = 300}
local mage = dmg:GetOrCreateActor(2, "Mage", nil, true)
mage.friendlyfire_total = 200
mage.friendlyfire = {
	Hero = {total = 150, spells = {[42] = 150}},
	Tank = {total = 50,  spells = {[42] = 50}},
}

local heal = combat:HealContainer()
local heroHeal = heal:GetOrCreateActor(1, "Hero", nil, true)
heroHeal.healing_taken = 800
local healer = heal:GetOrCreateActor(3, "Healer", nil, true)
local s200 = healer.spells:GetOrCreateSpell(200, true)
s200.total = 800; s200.targets = {Hero = 800}

local bd = newBreakdown({name = "BD", rows = 6, width = 260})

--------------------------------------------------------------------------------
print("== damage taken: who hit me ==")
bd:SetTakenView(hero, combat, 1)
bd:Refresh()
eq("bmode", bd.bmode, "taken")
eq("one row per source", bd.shownCount, 2)
eq("row1 = who hit hardest, summed over their spells", ui.name(bd, 1), "Boss")
eq("row1 amount + % of taken", ui.value(bd, 1), "1.5K 90.9%")
eq("row2: a friend's fire counts as a source", ui.name(bd, 2), "Mage")
eq("row2 amount", ui.value(bd, 2), "150 9.1%")
mage.friendlyfire.Hero.spells = {}
bd:Refresh()
eq("old saved source with missing spell details still appears", ui.name(bd, 2), "Mage")
eq("its recorded per-victim total survives", ui.value(bd, 2), "150 9.1%")
mage.friendlyfire.Hero.spells = {[42] = 60}
bd:ClickRow(2)
eq("partial saved spell data uses the recorded source total", ui.value(bd, 1), "60 40.0%")
bd:StepBack()
mage.friendlyfire.Hero.spells = {[42] = 150}
bd:Refresh()
eq("header names the view", bd.header:GetText():find("Damage Taken", 1, true) ~= nil, true)

print("== ...and a click on one of them: with what ==")
bd:ClickRow(1)
eq("drilled into the source", bd.bmode, "takenspells")
eq("it counts as drilled (a right click steps back)", bd:IsDrilled(), true)
eq("that source's spells on this actor", bd.shownCount, 2)
eq("the biggest first", ui.name(bd, 1), "Cleave")
eq("its share of what that source did", ui.value(bd, 1), "1.2K 80.0%")
eq("the second", ui.name(bd, 2), "spell 55")
eq("the header names the source and its sum", bd.header:GetText():find("Boss " .. MDM.FormatNumber(1500), 1, true) ~= nil, true)
bd:ClickRow(1)
eq("a click goes back up", bd.bmode, "taken")
bd:ClickRow(2)
eq("a friend's fire is marked as such", ui.name(bd, 1), "spell 42 (ff)")
eq("stepping back by the right click's path", bd:StepBack() and bd.bmode, "taken")
eq("...and the list is the sources again", ui.name(bd, 1), "Boss")
ui.press(bd._tabs.spells)
bd:SetTakenView(hero, combat, 1); bd:Refresh()
eq("opened anew: on the sources, not where a drill was left", bd.bmode, "taken")

print("== healing taken: who healed me ==")
bd:SetTakenView(heroHeal, combat, 2)
bd:Refresh()
eq("a row per healer", ui.name(bd, 1), "Healer")
eq("heal amount = 100%", ui.value(bd, 1), "800 100.0%")
eq("header is Healing Taken", bd.header:GetText():find("Healing Taken", 1, true) ~= nil, true)
bd:ClickRow(1)
eq("...and what with", ui.name(bd, 1), "spell 200")
bd:ClickRow(1)

print("== friendly fire: per friend ==")
bd:SetFFView(mage)
bd:Refresh()
eq("bmode", bd.bmode, "ff")
eq("row1 friend by amount", ui.name(bd, 1), "Hero")
eq("row1 amount + %", ui.value(bd, 1), "150 75.0%")
eq("row2 friend", ui.name(bd, 2), "Tank")
eq("header total", bd.header:GetText():find("Friendly Fire 200", 1, true) ~= nil, true)

print("== the taken header goes through the locale catalog ==")
-- it used to be a hardcoded English literal, which the tests could not tell apart from the
-- English catalog value — on a Russian client the header read "Damage Taken" while every other
-- caption was translated. Swap the catalog entry to prove the header actually reads L.
local savedDmg, savedHeal = Locales.eng.MODE_DMG_TAKEN, Locales.eng.MODE_HEAL_TAKEN
Locales.eng.MODE_DMG_TAKEN, Locales.eng.MODE_HEAL_TAKEN = "DMG-XX", "HEAL-XX"
bd:SetTakenView(hero, combat, 1); bd:Refresh()
eq("damage-taken header is translated", bd.header:GetText():find("DMG-XX", 1, true) ~= nil, true)
bd:SetTakenView(hero, combat, 2); bd:Refresh()
eq("healing-taken header is translated", bd.header:GetText():find("HEAL-XX", 1, true) ~= nil, true)
Locales.eng.MODE_DMG_TAKEN, Locales.eng.MODE_HEAL_TAKEN = savedDmg, savedHeal

print("== tabs still switch back ==")
ui.press(bd._tabs.spells)
eq("back to spells", bd.bmode, "spells")

boot.done(checks, fails)
