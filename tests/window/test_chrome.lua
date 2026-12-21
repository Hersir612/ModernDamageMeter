-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of window chrome: the meter header (mode/segment/raid-total) and the
-- click-row -> breakdown wiring. Run from repo root:
--   luajit Scripts/window/tests/test_chrome.lua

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
	if (ok) then print(string.format("  ok   %-30s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-30s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- the windows as Init builds them: placed and opened, so their rows land on screen
local function meterWin(opts)
	local w = MDM.CreateMeterWindow(DF, nil, opts)
	w.panel:SetPoint("topleft", 40, -220)
	DF.Backend:Open(w.panel)
	return w
end
local function newBreakdown(opts)
	local w = MDM.CreateBreakdownWindow(DF, nil, opts)
	w.panel:SetPoint("topleft", 300, -100)
	DF.Backend:Open(w.panel)
	return w
end

--------------------------------------------------------------------------------
-- a combat: Hero 5000 (Fireball 4500 / Melee 500), Ally 3000 (Frostbolt 3000); raid 8000
local combat = MDM:NewCombat(false)
combat:SetEndTime(3.5)
combat.totals[1] = 8000

local hero = combat:DamageContainer():GetOrCreateActor(1, "Hero", nil, true)
hero.total = 5000; hero.grupo = true; hero.end_time = 3.5
hero.spells:GetOrCreateSpell(100, true).total = 4500; hero.spells:GetSpell(100).counter = 3
hero.spells:GetOrCreateSpell(1, true).total = 500;    hero.spells:GetSpell(1).counter = 1
hero.targets = {["Boss"] = 4000, ["Add"] = 1000}   -- who Hero damaged (for the targets breakdown)

local ally = combat:DamageContainer():GetOrCreateActor(2, "Ally", nil, true)
ally.total = 3000; ally.grupo = true; ally.end_time = 3.5
ally.spells:GetOrCreateSpell(101, true).total = 3000; ally.spells:GetSpell(101).counter = 5

local names = {[100] = "Fireball", [1] = "Melee", [101] = "Frostbolt"}

--------------------------------------------------------------------------------
print("== meter header (mode / segment - raid total) ==")
local meter = meterWin({name = "M", rows = 5, width = 240})
meter:SetCombat(combat)
meter:SetAttribute(MDM.attributes.damage)
meter:SetSegmentLabel("Current")
meter:Refresh()
eq("header text", meter.header:GetText(), "00:03  Damage Done / Current  -  8.0K")   -- 00:03 = GetCombatTime 3.5
meter:SetAttribute(MDM.attributes.heal); meter:Refresh()
eq("header mode switches", meter.header:GetText(), "00:03  Healing Done / Current  -  0")
meter:SetAttribute(MDM.attributes.damage); meter:Refresh()

--------------------------------------------------------------------------------
print("== click row -> breakdown ==")
local breakdown = newBreakdown({
	name = "BD", rows = 5, width = 240,
	spellName = function(id) return names[id] or ("spell " .. id) end,
})
meter:SetRowClick(function(entry) breakdown:SetActor(entry.actor); breakdown:Refresh() end)

meter:ClickRow(1)   -- top row = Hero
eq("breakdown header (Hero)", breakdown.header:GetText(), "Hero  -  5.0K")
eq("breakdown shows Hero spells", breakdown.shownCount, 2)
eq("breakdown top spell", ui.name(breakdown, 1), "Fireball")
eq("breakdown top spell value", ui.amount(breakdown, 1), 4500)

meter:ClickRow(2)   -- second row = Ally
eq("breakdown header (Ally)", breakdown.header:GetText(), "Ally  -  3.0K")
eq("breakdown Ally spell", ui.name(breakdown, 1), "Frostbolt")
eq("breakdown Ally shown", breakdown.shownCount, 1)

-- clicking an empty row does nothing
meter:ClickRow(5)
eq("empty-row click is a no-op", breakdown.header:GetText(), "Ally  -  3.0K")

-- the in-game clickable element (the row's overlay button) dispatches through ClickRow
ui.click(meter, 1)   -- simulate a real click on row 1 (Hero)
eq("row overlay click -> breakdown", breakdown.header:GetText(), "Hero  -  5.0K")

--------------------------------------------------------------------------------
print("== breakdown tabs: Spells | Targets ==")
breakdown:SetActor(hero)
breakdown:SetBreakdownMode("spells"); breakdown:Refresh()
eq("spells tab active caption", ui.text(breakdown._tabs.spells), "[Spells]")
ui.press(breakdown._tabs.targets)   -- click the Targets tab
eq("targets tab -> top (Boss)", ui.name(breakdown, 1), "Boss")
eq("targets tab -> value", ui.amount(breakdown, 1), 4000)
eq("targets tab header (no tag)", breakdown.header:GetText(), "Hero  -  5.0K")
eq("targets tab active caption", ui.text(breakdown._tabs.targets), "[Targets]")
eq("spells tab now inactive", ui.text(breakdown._tabs.spells), "Spells")
ui.press(breakdown._tabs.spells)   -- click the Spells tab
eq("spells tab -> Fireball", ui.name(breakdown, 1), "Fireball")

--------------------------------------------------------------------------------
print("== row hover dispatch (df_hover; params.active enter/leave) ==")
local hov
meter:SetRowHover(function(entry, params) hov = {name = entry and entry.name, active = params and params.active} end)
ui.hover(meter, 1, true)    -- hover-enter on row 1 (Hero)
eq("hover enter -> entry", hov and hov.name, "Hero")
eq("hover enter -> active", hov and hov.active, true)
ui.hover(meter, 1, false)   -- hover-leave
eq("hover leave -> not active", hov and hov.active, false)

--------------------------------------------------------------------------------
boot.done(checks, fails)
