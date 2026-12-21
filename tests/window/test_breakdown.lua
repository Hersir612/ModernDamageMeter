-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the breakdown window: an actor's spells sorted by amount.
-- Run from repo root:  luajit Scripts/window/tests/test_breakdown.lua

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

-- a breakdown window as Init builds it: placed and opened, so its rows land on screen
local function newBreakdown(opts)
	local w = MDM.CreateBreakdownWindow(DF, nil, opts)
	w.panel:SetPoint("topleft", 300, -100)
	DF.Backend:Open(w.panel)
	return w
end

--------------------------------------------------------------------------------
-- a Hero actor with two spells: Fireball 4500 (3 hits), Melee 500 (1 hit); total 5000
local combat = MDM:NewCombat(false)
local hero = combat:DamageContainer():GetOrCreateActor(1, "Hero", nil, true)
hero.total = 5000
local s100 = hero.spells:GetOrCreateSpell(100, true); s100.total = 4500; s100.counter = 3
local s1 = hero.spells:GetOrCreateSpell(1, true);   s1.total = 500;  s1.counter = 1

local names = {[100] = "Fireball", [1] = "Melee"}
local icons = {[100] = "tex:Fireball"}   -- Melee (id 1) has none -> the icon slot stays hidden
local bd = newBreakdown({
	name = "BD", rows = 5, width = 240,
	spellName = function(id) return names[id] or ("spell " .. id) end,
	spellIcon = function(id) return icons[id] end,
})
bd:SetActor(hero)
bd:Refresh()

print("== actor spell breakdown ==")
eq("shown spells", bd.shownCount, 2)
eq("row1 name (top spell)", ui.name(bd, 1), "Fireball")
eq("row1 icon texture shown", ui.icon(bd, 1), "tex:Fireball")
eq("row1 icon visible", ui.shown(ui.row(bd, 1)._icon), true)
eq("row2 icon hidden (no texture)", ui.shown(ui.row(bd, 2)._icon), false)
eq("row1 value", ui.amount(bd, 1), 4500)
eq("row1 fill % (vs top spell)", ui.fill(bd, 1), 1.0)
eq("row1 label (% of actor, hits)", ui.value(bd, 1), "4.5K 90.0% (3)")
eq("row2 name", ui.name(bd, 2), "Melee")
eq("row2 value", ui.amount(bd, 2), 500)
eq("row2 fill % (500/4500)", ui.fill(bd, 2), 500 / 4500)
eq("row2 label", ui.value(bd, 2), "500 10.0% (1)")
eq("no row 3", ui.row(bd, 3), nil)

-- default resolver when no name map
local bd2 = newBreakdown({name = "BD2", rows = 2})
bd2:SetActor(hero); bd2:Refresh()
eq("default spell name", ui.name(bd2, 1), "spell 100")
ui.dispose(bd2)   -- the host has four scroll containers; this test builds five lists

--------------------------------------------------------------------------------
print("== spell -> targets drill-down (3rd level) ==")
s100.targets = {Boss = 3000, Add = 1500}   -- Fireball split across two targets
bd:SetActor(hero); bd:SetBreakdownMode("spells"); bd:Refresh()
bd:OnRowClick(ui.entry(bd, 1))            -- click the top spell (Fireball) -> its per-target split
eq("drilled to spelltargets", bd.bmode, "spelltargets")
eq("two targets shown", bd.shownCount, 2)
eq("top target is Boss", ui.name(bd, 1), "Boss")
eq("Boss amount + % of spell", ui.value(bd, 1), "3.0K 66.7%")
eq("row2 is Add", ui.name(bd, 2), "Add")
bd:OnRowClick(ui.entry(bd, 1))            -- click again -> back up to the spell list
eq("back to spell list", bd.bmode, "spells")
eq("spell list restored", ui.name(bd, 1), "Fireball")

--------------------------------------------------------------------------------
print("== the spell drill-down opens with the spell's statistics ==")
do
	local s = hero.spells:GetOrCreateSpell(300, true)
	s.total = 6000; s.counter = 6
	s.n_amt = 3; s.n_total = 3000; s.n_min = 800; s.n_max = 1200
	s.c_amt = 2; s.c_total = 3000; s.c_min = 1400; s.c_max = 1600
	s.MISS = 1; s.DODGE = 0
	s.mit_amt = 2; s.mit_total = 500; s.mit_min = 200; s.mit_max = 300
	s.blk_dmg = 200; s.par_dmg = 300
	s.targets = {Boss = 6000}
	names[300] = "Cleave"
	bd:SetActor(hero); bd:SetSpellDetail(300); bd:Refresh()
	eq("normal row", ui.name(bd, 1), "Normal: 3  min 800 / avg 1.0K / max 1.2K")
	eq("normal share of swings", ui.value(bd, 1), "50.0%")
	eq("normal bar = its share of the spell", ui.amount(bd, 1), 3000)
	eq("crit row", ui.name(bd, 2), "Critical: 2  min 1.4K / avg 1.5K / max 1.6K")
	eq("misses row", ui.name(bd, 3), "Misses: 1, dodges: 0")
	eq("reduced row", ui.name(bd, 4), "Reduced: 2 hits  min 200 / avg 250 / max 300")
	eq("reduced total", ui.value(bd, 4), "500")
	eq("kinds row", ui.name(bd, 5), "  block 200, parry 300")
	-- the heal side: normal/crit + overhealing + wound difficulty
	local medic = combat:HealContainer():GetOrCreateActor(2, "Medic", nil, true)
	local h = medic.spells:GetOrCreateSpell(201, true)
	h.total = 1000; h.counter = 2; h.n_amt = 2; h.n_total = 1000; h.n_min = 400; h.n_max = 600
	h.overheal = 250; h.wounds = 90; h.targets = {Hero = 1000}
	local rows = MDM.SpellStatRows(h, true)
	eq("heal: normal + overheal + wounds", #rows, 3)
	eq("heal: wounds row", rows[3].name, "Wound difficulty")
	eq("heal: wounds amount", rows[3].right, "90")
end

--------------------------------------------------------------------------------
print("== the spell list stops at the window's row cap ==")
do
	local grinder = combat:DamageContainer():GetOrCreateActor(9, "Grinder", nil, true)
	grinder.total = 0
	for i = 1, MDM.METER_ROWS_MAX + 30 do
		local s = grinder.spells:GetOrCreateSpell(1000 + i, true)
		s.total = i * 10; s.counter = 1
		grinder.total = grinder.total + s.total
	end
	local big = newBreakdown({name = "BIG", rows = MDM.METER_ROWS_MAX + 30, maxRows = MDM.METER_ROWS_MAX + 30})
	big:SetActor(grinder); big:Refresh()
	eq("rows shown = the cap", big.shownCount, MDM.METER_ROWS_MAX)
	eq("the biggest spell on top", ui.amount(big, 1), (MDM.METER_ROWS_MAX + 30) * 10)
	eq("the cut is at the bottom", ui.amount(big, MDM.METER_ROWS_MAX), 310)
	eq("no row past the cap", ui.row(big, MDM.METER_ROWS_MAX + 1), nil)
	eq("the header still counts everything", big.header:GetText():find(MDM.FormatNumber(grinder.total), 1, true) ~= nil, true)
	ui.dispose(big)
end

--------------------------------------------------------------------------------
print("== RefreshIfChanged: redrawn when the fight is live or moved, not otherwise ==")
do
	local draws = 0
	local rawRefresh = bd.Refresh
	bd.Refresh = function(...) draws = draws + 1; return rawRefresh(...) end
	bd:SetActor(hero); bd:SetCombat(combat); bd:SetBreakdownMode("spells"); bd:Refresh()
	draws = 0
	bd:RefreshIfChanged(false)
	eq("a closed, unchanged fight: not drawn", draws, 0)
	combat.rev = (combat.rev or 0) + 1   -- the parser touched it (an event, a merge)
	bd:RefreshIfChanged(false)
	eq("the fight moved: drawn once", draws, 1)
	bd:RefreshIfChanged(false)
	eq("...and not again", draws, 1)
	bd:RefreshIfChanged(true)
	eq("a live fight: drawn", draws, 2)
	bd:RefreshIfChanged(true)
	eq("a live fight: drawn every time", draws, 3)
	local other = MDM:NewCombat(false)
	bd:SetCombat(other)
	bd:RefreshIfChanged(false)
	eq("another fight: drawn", draws, 4)
	bd:Refresh()   -- an explicit draw (a tab click) counts as the last draw
	bd:RefreshIfChanged(false)
	eq("an explicit draw is remembered", draws, 5)
	bd.Refresh = rawRefresh
	bd:SetCombat(combat)
end

--------------------------------------------------------------------------------
print("== tabs: content-sized + active bracketed ==")
-- the active tab is shown bracketed "[Caption]", so each tab must be wide enough for that state
-- (the old fixed 54px clipped "Targets" -> "[Target...")
bd:SetBreakdownMode("targets"); bd:Refresh()
eq("active tab bracketed", ui.text(bd._tabs.targets), "[Targets]")
eq("inactive tab plain", ui.text(bd._tabs.spells), "Spells")
eq("targets tab fits [Targets]", ui.place(bd._tabs.targets).sizeX >= MDM.TextPx("[Targets]"), true)
eq("targets tab wider than old fixed 54", ui.place(bd._tabs.targets).sizeX > 54, true)

--------------------------------------------------------------------------------
print("== the window's own buttons: player, fight, report, close ==")
do
	local nav = newBreakdown({name = "BDN", rows = 5, width = 340,
		spellName = function(id) return names[id] or ("spell " .. id) end})
	eq("three buttons under the tabs", (nav._nav.player and nav._nav.segment and nav._nav.report) ~= nil, true)
	eq("captions from the locale", ui.text(nav._nav.player) .. ui.text(nav._nav.segment) .. ui.text(nav._nav.report),
		L.BD_PLAYER .. L.BD_SEGMENT .. L.BD_REPORT)
	eq("a close button", nav.closeBtn ~= nil, true)
	eq("the rows start under two rows of buttons and the header", nav.rowTop, 44 + 18 + 4)
	local box = nav:NavBox("segment")
	eq("a button's box, for hanging a menu from it", box.x > nav:NavBox("player").x and box.y == 24 and box.h, 18)
	local got = {}
	nav:SetNavHandler("player", function(btn) got.player = (btn == nav._nav.player) end)
	nav:SetNavHandler("close", function() got.close = true end)
	nav:SetNavHover(function(btn, active) got.hover = (btn == nav._nav.report) and active end)
	ui.press(nav._nav.player)
	eq("a click reaches its handler, with the button", got.player, true)
	ui.press(nav.closeBtn)
	eq("close reaches its handler", got.close, true)
	ui.enter(nav._nav.report, true)
	eq("hover is passed on", got.hover, true)
	ui.press(nav._nav.segment)
	eq("a button nobody wired does nothing", true, true)

	print("== the report says what the window shows ==")
	nav:SetActor(hero)
	nav:Refresh()
	local lines = nav:GetReportLines(5)
	eq("the header first", lines[1], nav._headerText)
	eq("...which names the actor", lines[1]:find("Hero", 1, true) ~= nil, true)
	local firstRow
	firstRow = "1. " .. ui.name(nav, 1) .. "  " .. ui.value(nav, 1)
	eq("then the rows, numbered, with their right text", lines[2], firstRow)
	eq("...as many as are shown", #lines, 1 + math.min(5, nav.shownCount))
	eq("no more rows than asked", #nav:GetReportLines(1), 2)
	nav:SetBreakdownMode("targets"); nav:Refresh()
	eq("another tab: its rows", nav:GetReportLines(5)[1] ~= lines[1] or #nav:GetReportLines(5) ~= #lines, true)

	print("== a right click steps out of a spell's targets before anything else ==")
	nav:SetBreakdownMode("spells"); nav:Refresh()
	firstRow = nav:GetReportLines(5)[2]
	eq("on the spell list: nothing to step out of", nav:StepBack(), false)
	nav:OnRowClick({_id = 100})
	eq("a row click drills into the spell", nav:IsDrilled(), true)
	eq("stepping back", nav:StepBack(), true)
	eq("...lands on the spell list", nav.bmode, "spells")
	eq("...and redraws it", nav:GetReportLines(5)[2], firstRow)
end

--------------------------------------------------------------------------------
print("== a pet's spells sit under one row for the pet ==")
do
	local c2 = MDM:NewCombat(false)
	local owner = c2:DamageContainer():GetOrCreateActor(7, "Owner", nil, true)
	local function sp(id, name, total, counter, pet, targets)
		local t = owner.spells:GetOrCreateSpell(id, true)
		t.nome, t.total, t.counter, t.petName, t.targets = name, total, counter, pet, targets or {}
		owner.total = (owner.total or 0) + total
	end
	sp(1, "Shot", 3000, 10, nil, {Boss = 2000, Add = 1000})
	sp(2, "Bite", 4000, 20, "Wolf", {Boss = 4000})
	sp(3, "Claw", 1000, 5, "Wolf", {Add = 1000})
	sp(4, "Peck", 500, 2, "Hawk", {Boss = 500})
	sp(5, "Stab", 1500, 3, nil, {Boss = 1500})
	local w = newBreakdown({name = "BDP", rows = 8, width = 340})
	w:SetActor(owner); w:Refresh()
	local function names()
		local out = {}
		for i = 1, w.shownCount do out[i] = ui.name(w, i) end
		return table.concat(out, " | ")
	end
	local wolfClosed = string.format(L.BD_PET_CLOSED, "Wolf", 2)
	eq("closed: the pets are one row each, placed by their sums", names(),
		wolfClosed .. " | Shot | Stab | " .. string.format(L.BD_PET_CLOSED, "Hawk", 1))
	eq("a pet's row sums its spells and their hits", ui.value(w, 1), "5.0K 50.0% (25)")
	ui.click(w, 1)
	eq("a click opens it: its spells under it, indented, biggest first", names(),
		string.format(L.BD_PET_OPEN, "Wolf", 2) .. " |     Bite |     Claw | Shot | Stab | " .. string.format(L.BD_PET_CLOSED, "Hawk", 1))
	eq("still on the spell list", w.bmode, "spells")
	eq("a pet's spell keeps its own share of the actor's total", ui.value(w, 2), "4.0K 40.0% (20)")
	ui.click(w, 2)
	eq("a click on a pet's spell drills into it like any spell", w.bmode == "spelltargets" and w._spellDetail, 2)
	w:StepBack()
	eq("back: the pet is still open", ui.name(w, 2), "    Bite")
	ui.click(w, 1)
	eq("a second click closes it", names():find("Bite", 1, true), nil)

	print("== what a hover adds: a spell's statistics, the spells used on a target ==")
	local bite = owner.spells:GetSpell(2)
	bite.n_amt, bite.n_total, bite.n_min, bite.n_max = 15, 2500, 100, 250
	bite.c_amt, bite.c_total, bite.c_min, bite.c_max = 5, 1500, 250, 400
	local stat = w:SpellStatLines(2)
	eq("two hit classes for this spell", #stat, 2)
	eq("the normal hits: count, min / avg / max, share", stat[1], string.format(L.ST_HITS_MINMAX, L.ST_NORMAL, 15, "100", "166", "250") .. "  75.0%")
	eq("no such spell: nothing", w:SpellStatLines(99), nil)
	local onBoss = w:TargetSpellLines("Boss")
	eq("four spells landed on the boss", #onBoss, 4)
	eq("the biggest first, a pet's with its pet named, with its share of what the target took", onBoss[1], "Bite (Wolf)  4.0K  50.0%")
	eq("a target nothing landed on: no lines", #w:TargetSpellLines("Nobody"), 0)
	owner.targets = {Boss = 8000, Add = 2000}
	w:SetBreakdownMode("targets"); w:Refresh()
	eq("a target row says which target it is", w._shownEntries[1]._target, "Boss")
end

--------------------------------------------------------------------------------
print("== the breakdown is built without reading an option ==")
-- Init builds its windows before it reads the saved options (setup); an option read at build time
-- would see the default, whatever the player saved (the meter did so with the old `scroll`)
do
	local saved = rawget(MDM, "_opt")
	local read = {}
	MDM._opt = setmetatable({}, {__index = function(_, k) read[#read + 1] = tostring(k) end})
	local w = MDM.CreateBreakdownWindow(DF, nil, {name = "OPT", rows = 3, width = 340})
	MDM._opt = saved
	eq("no option read while it is built", table.concat(read, ","), "")
	ui.dispose(w)
end

boot.done(checks, fails)
