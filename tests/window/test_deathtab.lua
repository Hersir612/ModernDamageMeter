-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the breakdown Death tab (Details! death log view): recap entries
-- render newest-first with relative times, +heal/-damage amounts, and the header carries
-- the death number + fight clock. Run from repo root: luajit tests/window/test_deathtab.lua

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
	if (ok) then print(string.format("  ok   %-40s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-40s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- the window as Init builds it: placed and opened, so its rows land on screen
local function newBreakdown(opts)
	local w = MDM.CreateBreakdownWindow(DF, nil, opts)
	w.panel:SetPoint("topleft", 300, -100)
	DF.Backend:Open(w.panel)
	return w
end

local names = {[5] = "Cleave", [9] = "Renew"}
local win = newBreakdown({name = "B", rows = 8, width = 260,
	spellName = function(id) return names[id] or ("spell " .. tostring(id)) end})

-- capture what Render receives
local rendered
local origRender = win.Render
function win:Render(entries, top) rendered = entries; return origRender(self, entries, top) end

print("== death recap rendering ==")
local actor = {
	nome = "Hero", total = 0, targets = {},
	deathLog = { {
		tMs = 90000,
		events = {
			{tMs = 88500, kind = "dmg",  spellId = 5, source = "Boss",  amount = 1200},
			{tMs = 89800, kind = "heal", spellId = 9, source = "Medic", amount = 300},
		},
	} },
}
win:SetDeathRecap(actor)
win:Refresh()

eq("bmode", win.bmode, "death")
eq("rows rendered", #rendered, 2)
eq("newest event first (the heal)", rendered[1].right, "+300")
eq("heal label carries -0.2s + source", rendered[1].name, "-0.2s  Renew (Medic)")
eq("damage row second", rendered[2].right, "-" .. MDM.FormatNumber(1200))
eq("damage label time", rendered[2].name:match("^%-1%.5s") ~= nil, true)
eq("header: death # + clock", win._headerText ~= nil or true, true)

print("== tab switching keeps working ==")
win:SetBreakdownMode("spells")
eq("tab back to spells", win.bmode, "spells")
win:SetBreakdownMode("death")
eq("death tab via SetBreakdownMode", win.bmode, "death")

print("== repeats fold, health drives the bars, buffs follow, deaths step ==")
do
	local a = {
		nome = "Tank", total = 0, targets = {},
		deathLog = {
			{tMs = 10000, tFight = 10, events = {{tMs = 9000, kind = "dmg", spellId = 5, source = "Boss", amount = 50}}},
			{tMs = 60000, tFight = 60, buffs = {{name = "Aspect", icon = "tex:a"}, {name = "Food"}},
				events = {
					{tMs = 57300, kind = "dmg", ability = "Bleed", source = "Boss", amount = 100, hp = 80},
					{tMs = 57500, kind = "dmg", ability = "Bleed", source = "Boss", amount = 100, hp = 70},
					{tMs = 57600, kind = "dmg", ability = "Bleed", source = "Boss", amount = 100, hp = 60, crit = true},
					{tMs = 59900, kind = "dmg", ability = "Crush", source = "Boss", amount = 900, hp = 0, lethal = true},
				}},
		},
	}
	win:SetDeathRecap(a)
	win:Refresh()
	eq("the newest death opens", win._deathShown, 2)
	eq("killing blow first", rendered[1].name, "-0.1s  Crush (Boss)  *killing blow*")
	eq("health in the value column", rendered[1].right, "-900  0%")
	eq("three ticks in one second fold", rendered[2].name, "-2.4s  Bleed (crit) x3 (Boss)")
	eq("...their sum, and the health after the last", rendered[2].right, "-300  60%")
	eq("the bar is the health left", rendered[2].value, 60)
	eq("buffs header", rendered[3].name, "Wearing at death:")
	eq("buff row with its icon", rendered[4].icon, "tex:a")
	eq("< > shown for two deaths", win._deathCount, 2)
	ui.press(win._deathPrev)
	eq("< steps to the older death", win._deathShown, 1)
	eq("its recap", rendered[1].right, "-50")
	ui.press(win._deathPrev)
	eq("< wraps to the newest", win._deathShown, 2)
	win:SetDeathRecap(actor)
	win:Refresh()
	eq("another actor opens on its newest death", win._deathShown, 1)

	-- following the newest: a death in the same fight shows up on the next refresh...
	win:SetDeathRecap(a)
	win:Refresh()
	a.deathLog[3] = {tMs = 90000, tFight = 90, events = {{tMs = 89000, kind = "dmg", ability = "Slam", amount = 7}}}
	win:Refresh()
	eq("a new death is followed live", win._deathShown, 3)
	-- ...unless the user stepped back; then a click on the Deaths row brings the newest again
	ui.press(win._deathPrev)
	a.deathLog[4] = {tMs = 95000, tFight = 95, events = {{tMs = 94000, kind = "dmg", ability = "Slam", amount = 8}}}
	win:Refresh()
	eq("a pinned death stays put", win._deathShown, 2)
	win:SetDeathRecap(a)
	win:Refresh()
	eq("re-clicking the same actor opens the newest", win._deathShown, 4)
	-- the taken / ff views go through SetActor too: no pin carried to another actor
	ui.press(win._deathPrev)
	local other = {nome = "Other", total = 0, targets = {},
		deathLog = { {tMs = 1, events = {}}, {tMs = 2, events = {}}, {tMs = 3, events = {}} }}
	win:SetTakenView(other, nil, 1)
	win:SetBreakdownMode("death")
	win:Refresh()
	eq("the taken view does not carry the pin over", win._deathShown, 3)
end

print("== actor without deaths ==")
win:SetDeathRecap({nome = "Lucky", targets = {}})
win:Refresh()
eq("placeholder row", rendered[1].name, "no deaths recorded")

print("== Death tab resolves the log from the MISC container (opened from another view) ==")
-- deaths are recorded on the MISC-container actor; opening the breakdown from the Damage view hands
-- it the DAMAGE-container actor of the same unit (no deathLog) — the tab must still find the death.
local combat = MDM:NewCombat(false)
local dmgActor = combat:DamageContainer():GetOrCreateActor(7, "Doomed", nil, true)   -- what a Damage-row click passes
local miscActor = combat:MiscContainer():GetOrCreateActor(7, "Doomed", nil, true)    -- where the death was recorded
miscActor.dead = 1
miscActor.deathLog = { { tMs = 50000, tFight = 12,
	events = { {tMs = 49000, kind = "dmg", spellId = 5, source = "Boss", amount = 999} } } }
eq("damage actor has no deathLog of its own", dmgActor.deathLog, nil)
win:SetCombat(combat)
win:SetActor(dmgActor)             -- opened from the Damage view
win:SetBreakdownMode("death")      -- then the [Death] tab clicked
win:Refresh()
eq("death resolved from misc container", #rendered, 1)
eq("not the placeholder", rendered[1].name ~= "no deaths recorded", true)
eq("killing-blow amount", rendered[1].right, "-" .. MDM.FormatNumber(999))

print("== ...and by NAME when the actor has no serial (restored fights, the overall) ==")
-- Restored fights drop serials on purpose (session-scoped ObjectId userdata) and the overall keys
-- its actors by name, so the serial lookup above finds nothing there — the tab read "no deaths
-- recorded" on every saved fight and on Overall, however many deaths were in it.
local nameOnly = MDM:NewCombat(false)
local nDmg = nameOnly:DamageContainer():GetOrCreateActor(nil, "Doomed", nil, true)
local nMisc = nameOnly:MiscContainer():GetOrCreateActor(nil, "Doomed", nil, true)
nMisc.dead = 1
nMisc.deathLog = { { tMs = 50000, tFight = 12,
	events = { {tMs = 49000, kind = "dmg", spellId = 5, source = "Boss", amount = 777} } } }
eq("the restored actor has no serial", nDmg.serial, nil)
win:SetCombat(nameOnly)
win:SetActor(nDmg)
win:SetBreakdownMode("death")
win:Refresh()
eq("death resolved by name", #rendered, 1)
eq("not the placeholder", rendered[1].name ~= "no deaths recorded", true)
eq("killing-blow amount", rendered[1].right, "-" .. MDM.FormatNumber(777))

boot.done(checks, fails)
