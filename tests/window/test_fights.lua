-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the fights window: the boss journal (list -> a fight's ranking -> back) and the
-- fight comparison (per player, per second of each fight, A > B with the difference and the change;
-- A/B step through the history, <> swaps). Run from repo root: luajit tests/window/test_fights.lua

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
dofile("tests/locale_boot.lua")
dofile("Scripts/window/window.lua")
dofile("Scripts/window/fights.lua")

local MDM = _G.MDM
boot.watch(MDM)
MDM.GetOrderNumber = function() return 0 end

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-44s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-44s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- the fights window as Init builds it: placed, opened, then hidden until asked for
local function fightsWin(opts)
	local w = MDM.CreateFightsWindow(DF, nil, opts)
	w.panel:SetPoint("topleft", 310, -220)
	DF.Backend:Open(w.panel)
	w.panel:Hide()
	w:SyncScroll()
	return w
end

-- a fight: names -> damage, over `sec` seconds
local function fight(sec, dmg, contra)
	local c = MDM:NewCombat(false)
	c:SetStartTime(0); c:SetEndTime(sec)
	c.contra = contra
	for name, v in pairs(dmg) do
		local a = c:DamageContainer():GetOrCreateActor(name, name, nil, true)
		a.grupo = true
		a.total = v
		a.classe = "WARRIOR"
	end
	return c
end

print("== CompareFights: per second of each fight, newcomers flagged ==")
do
	local A = fight(10, {Hero = 1000, Medic = 500})
	local B = fight(20, {Hero = 3000, Rogue = 400})
	local rows, ta, tb = MDM.CompareFights(A, B, 1, 1)
	eq("sorted by B", rows[1].name, "Hero")
	eq("Hero A per second", rows[1].a, 100)
	eq("Hero B per second", rows[1].b, 150)
	eq("Hero change", rows[1].pct, 50)
	eq("a newcomer has no change %", rows[2].name == "Rogue" and rows[2].pct, nil)
	eq("who left reads 0 in B", rows[3].name == "Medic" and rows[3].b, 0)
	eq("raid A", ta, 150)
	eq("raid B", tb, 170)
end

print("== the window: boss journal ==")
local bosses = {
	{when = "25.09 21:05", tgt = "Dragon", dur = 192, dps = 12345, top = {{n = "Hero", cl = "WARRIOR", a = 900000}, {n = "Medic", a = 100000}}},
	{when = "25.09 20:40", tgt = "Golem", dur = 60, dps = 5000, top = {}},
}
local fights = {}
local win = fightsWin({name = "F", rows = 8, width = 380,
	getFights = function() return fights end,
	getBosses = function() return bosses end,
	getMode = function() return 1, 1 end})
win:Open("bosses")
eq("open", win.visible, true)
eq("row per boss fight", ui.name(win, 1), "25.09 21:05  Dragon")
eq("duration and raid per second", ui.value(win, 1), "3:12  12.3K/s")
eq("A/B selectors hidden on this tab", ui.shown(win.btnA), false)
win._rowClick(ui.entry(win, 1))
eq("click -> that fight's ranking", ui.name(win, 1), "1. Hero")
eq("amount and per second", ui.value(win, 1), "900.0K (4.7K)")
win._rowClick(ui.entry(win, 1))
eq("click again -> back to the list", ui.name(win, 2), "25.09 20:40  Golem")

print("== the window: compare ==")
eq("the header strip is a drag handle", win.dragHandle ~= nil, true)
eq("...and so is the free stretch of the tab row", win.stripHandle ~= nil, true)
fights = {
	{combat = fight(20, {Hero = 3000}, "Dragon"), label = "Current | Dragon | 0:20"},
	{combat = fight(10, {Hero = 1000}, "Wolf"), label = "Fight -1 | Wolf | 0:10"},
	{combat = fight(10, {Hero = 2000}, "Bear"), label = "Fight -2 | Bear | 0:10"},
}
win:Open("compare")
eq("selectors shown", ui.shown(win.btnA), true)
eq("A = the fight before", ui.text(win.btnA), "A: Fight -1 | Wolf | 0:10")
eq("B = the newest", ui.text(win.btnB), "B: Current | Dragon | 0:20")
eq("raid row first", ui.name(win, 1), "Raid")
eq("Hero: A > B, difference, change", ui.value(win, 2), "100 > 150  +50 +50%")
ui.press(win._tabs.deathlog)
eq("death log replaces comparison rows", ui.name(win, 1), L.DEATH_NONE)
ui.press(win._tabs.compare)
eq("comparison restores its rows", ui.value(win, 2), "100 > 150  +50 +50%")
ui.press(win.btnA)
eq("A steps older", ui.text(win.btnA), "A: Fight -2 | Bear | 0:10")
eq("a drop shows negative", ui.value(win, 2), "200 > 150  -50 -25%")
ui.press(win.btnA)
eq("A wraps past the fight selected for B", ui.text(win.btnA), "A: Fight -1 | Wolf | 0:10")
ui.press(win.btnA)
ui.press(win.btnSwap)
eq("<> swaps", ui.text(win.btnB), "B: Fight -2 | Bear | 0:10")
ui.press(win.btnA)   -- A was 1 (newest) -> 2 -> ...
eq("A wraps through the list", ui.text(win.btnA), "A: Fight -1 | Wolf | 0:10")
-- the list shifts under the window (a live fight joins it at the top): A and B stay on their fights
local wolf, dragon = fights[2], fights[1]
win.ca, win.cb = nil, nil
win:Refresh()
table.insert(fights, 1, {combat = fight(5, {Hero = 50}, "Rat"), label = "Current | Rat | 0:05"})
win:Refresh()
eq("A still on its fight after the shift", ui.text(win.btnA), "A: " .. wolf.label)
eq("B still on its fight after the shift", ui.text(win.btnB), "B: " .. dragon.label)
local only = fights[1]
fights = {only}
win:Refresh()
eq("one fight: nothing to compare", ui.name(win, 1), "needs at least two fights")
-- opened with one fight, then a second arrives: the pair is two DIFFERENT fights
fights = {{combat = fight(10, {Hero = 1000}, "New"), label = "Current | New | 0:10"}, only}
win:Refresh()
eq("a second fight: A is the older", ui.text(win.btnA), "A: " .. only.label)
eq("...B the newer", ui.text(win.btnB), "B: Current | New | 0:10")
ui.press(win.btnA)
eq("with two fights A moves to the newer one", ui.text(win.btnA), "A: Current | New | 0:10")
eq("B moves to the older one", ui.text(win.btnB), "B: " .. only.label)
win:Close()
eq("closed", win.visible, false)

print("== the comparison is redrawn only when its fights moved, or one is live ==")
do
	local A, B = fight(10, {Hero = 1000}, "Wolf"), fight(20, {Hero = 3000}, "Dragon")
	local liveOne = nil
	local mode = {1, 1}
	local compares = 0
	local rawCompare = MDM.CompareFights
	MDM.CompareFights = function(...) compares = compares + 1; return rawCompare(...) end
	local pair = {{combat = B, label = "Fight -1 | Dragon | 0:20"}, {combat = A, label = "Fight -2 | Wolf | 0:10"}}
	local w = fightsWin({name = "G", rows = 8, width = 380,
		getFights = function() return pair end, getBosses = function() return {} end,
		getMode = function() return mode[1], mode[2] end,
		isLive = function(c) return c == liveOne end})
	w:Open("compare")
	eq("opened: compared once", compares, 1)
	w:Refresh(); w:Refresh(); w:Refresh()
	eq("the meter's ticker: nothing moved, not compared again", compares, 1)
	eq("the rows are still there", ui.value(w, 2), "100 > 150  +50 +50%")
	B.rev = (B.rev or 0) + 1   -- B changed (a merge into the overall, say)
	w:Refresh()
	eq("a fight moved: compared again", compares, 2)
	mode = {1, 3}   -- the meter switched to Damage Taken
	w:Refresh()
	eq("the mode changed: compared again", compares, 3)
	liveOne = B
	w:Refresh(); w:Refresh()
	eq("a live fight in the pair: compared every time", compares, 5)
	liveOne = nil
	ui.press(w.btnSwap)
	eq("<> swapped: compared again", compares, 6)
	w:Close()
	MDM.CompareFights = rawCompare
end

print("== a closed fight's label is built once per position ==")
do
	local c = fight(75, {Hero = 1}, "Troll")
	local s1 = MDM.FightLabel(c, 3)
	eq("the label", s1, "Fight -3 | Troll | 1:15")
	eq("the same string object next time", MDM.FightLabel(c, 3) == s1, true)
	eq("another position: a new label", MDM.FightLabel(c, 4), "Fight -4 | Troll | 1:15")
	-- a fight still open (no end time) is not kept: its clock moves, and so may its target
	local live = MDM:NewCombat(false); live:SetStartTime(0); live.contra = "Rat"
	local l1 = MDM.FightLabel(live, 0)
	eq("a live fight's label", l1:find("Current | Rat", 1, true) ~= nil, true)
	live.contra = "Mouse"
	eq("...is built afresh each time", MDM.FightLabel(live, 0):find("Mouse", 1, true) ~= nil, true)
end

print("== same-named rows are summed, so they add up to the raid row ==")
do
	local A = MDM:NewCombat(false); A:SetStartTime(0); A:SetEndTime(10)
	for i = 1, 3 do local a = A:DamageContainer():GetOrCreateActor(100 + i, "Boar", nil, true); a.damage_taken = 100 * i end
	local rows, ta = MDM.CompareFights(A, A, 1, 3)
	eq("one Boar row", #rows, 1)
	eq("its three mobs summed (per second)", rows[1].a, 60)
	eq("equal to the raid row", ta, 60)
end

print("== the opened boss fight stays open when a new boss enters the journal ==")
win:Open("bosses")
win._rowClick(ui.entry(win, 2))   -- open Golem
eq("Golem opened", ui.name(win, 1) == nil or win.bossSel == bosses[2], true)
table.insert(bosses, 1, {when = "25.09 22:00", tgt = "Hydra", dur = 90, dps = 9000, top = {}})
win:Refresh()
eq("still Golem after the insert", win.bossSel and win.bossSel.tgt, "Golem")
win:Close()

--------------------------------------------------------------------------------
print("== the fights window is built without reading an option ==")
-- Init builds its windows before it reads the saved options (setup); an option read at build time
-- would see the default, whatever the player saved (the meter did so with the old `scroll`)
do
	local saved = rawget(MDM, "_opt")
	local read = {}
	MDM._opt = setmetatable({}, {__index = function(_, k) read[#read + 1] = tostring(k) end})
	local w = MDM.CreateFightsWindow(DF, nil, {name = "OPT", rows = 3, width = 380, getFights = function() return {} end, getBosses = function() return {} end, getMode = function() return 1, 1 end})
	MDM._opt = saved
	eq("no option read while it is built", table.concat(read, ","), "")
	ui.dispose(w)
end

boot.done(checks, fails)
