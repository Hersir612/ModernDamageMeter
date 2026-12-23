-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the meter window: data (real classes) -> window -> the REAL DetailsFramework-Allods
-- (on its widget mock) -> what the engine was told. Run from repo root:  luajit tests/window/test_window.lua
-- Builds a combat with known actors and asserts the rows are sorted by amount with relative bar fill
-- and formatted name/value, read off the rows the scroll container holds (tests/ui.lua).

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
-- Exercise the client path from Refresh through BuildMeterEntries to the texture group.
local classIcons = {UnknownIcon = true, MageIcon = true}
function common.GetAddonRelatedTextureGroup(name)
	if (name ~= "classicons") then return nil end
	return {
		HasTexture = function(_, key) return classIcons[key] == true end,
		GetTexture = function(_, key)
			assert(classIcons[key], "Can't find related texture with key '" .. key .. "'")
			return key
		end,
	}
end
dofile("Scripts/core/resolvers.lua")
dofile("Scripts/window/window.lua")

local MDM = _G.MDM

MDM.GetOrderNumber = function() return 0 end   -- exact totals

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-28s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-28s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- a meter window as Init builds it: placed and opened, so the rows land on screen
local function meter(name, rows)
	local w = MDM.CreateMeterWindow(DF, nil, {name = name, rows = rows or 5, width = 240, rowHeight = 18})
	w.panel:SetPoint("topleft", 40, -220)
	DF.Backend:Open(w.panel)
	return w
end

--------------------------------------------------------------------------------
-- build a combat with known actors (totals set directly; per-second via RefreshAmounts)
--------------------------------------------------------------------------------
local combat = MDM:NewCombat(false)
combat:SetStartTime(0)

local function addDamage(id, name, total)
	local a = combat:DamageContainer():GetOrCreateActor(id, name, nil, true)
	a.total = total; a.grupo = true; a.start_time = 0; a.end_time = 3.5
end
addDamage(1, "Hero", 5000)
addDamage(2, "Ally", 3000)
addDamage(3, "Sub", 1000)

local function addHeal(id, name, total)
	local a = combat:HealContainer():GetOrCreateActor(id, name, nil, true)
	a.total = total; a.grupo = true; a.start_time = 0; a.end_time = 3.5
end
addHeal(2, "Medic", 2000)
addHeal(4, "Priest", 4000)

combat:SetEndTime(3.5)   -- GetCombatTime = 3.5

local win = meter("MDM")
win:SetCombat(combat)

--------------------------------------------------------------------------------
print("== damage mode: sorted bar-rows ==")
win:SetAttribute(MDM.attributes.damage)
win:Refresh()
eq("shown rows", win.shownCount, 3)
eq("a row before its class is known", ui.icon(win, 1), "UnknownIcon")
eq("row1 name (top dmg)", ui.name(win, 1), "1. Hero")
eq("row1 value", ui.amount(win, 1), 5000)
eq("row1 fill %", ui.fill(win, 1), 1.0)
eq("row1 label", ui.value(win, 1), "5.0K (1.4K)")   -- total (dps=5000/3.5)
eq("row2 name", ui.name(win, 2), "2. Ally")
eq("row2 fill % (3000/5000)", ui.fill(win, 2), 0.6)
eq("row2 label", ui.value(win, 2), "3.0K (857)")
eq("row3 name", ui.name(win, 3), "3. Sub")
eq("row3 fill % (1000/5000)", ui.fill(win, 3), 0.2)
eq("row3 label", ui.value(win, 3), "1.0K (285)")
eq("no row 4 (no actor)", ui.row(win, 4), nil)
eq("no row 5", ui.row(win, 5), nil)

--------------------------------------------------------------------------------
print("== right-click routes the row's entry (context menu) ==")
do
	local got
	win:SetRowRightClick(function(entry) got = entry and entry.name end)
	ui.rclick(win, 1)
	eq("right-click delivered row1 entry", got, "Hero")
	win:SetRowRightClick(nil)   -- don't leak into later sections
end

--------------------------------------------------------------------------------
print("== heal mode: attribute switch re-sorts ==")
win:SetAttribute(MDM.attributes.heal)
win:Refresh()
eq("shown rows", win.shownCount, 2)
eq("row1 name (top heal)", ui.name(win, 1), "1. Priest")   -- 4000 > 2000
eq("row1 value", ui.amount(win, 1), 4000)
eq("row1 fill %", ui.fill(win, 1), 1.0)
eq("row1 label (hps)", ui.value(win, 1), "4.0K (1.1K)")  -- 4000/3.5
eq("row2 name", ui.name(win, 2), "2. Medic")
eq("row2 fill % (2000/4000)", ui.fill(win, 2), 0.5)
eq("row 3 gone after the switch", ui.row(win, 3), nil)

--------------------------------------------------------------------------------
print("== seed-only (target) actors are filtered out ==")
-- A target-only actor (a mob the group hit) carries just the tiny GetOrderNumber seed in
-- .total, here simulated as a sub-1 value. It must NOT render as a "0 (0)" row.
addDamage(99, "SwampFire", 0.0007)
win:SetAttribute(MDM.attributes.damage)
win:Refresh()
eq("seed-only actor excluded", win.shownCount, 3)
eq("row1 still top damager", ui.name(win, 1), "1. Hero")

--------------------------------------------------------------------------------
print("== class colour drives the bar ==")
combat:DamageContainer():GetActor(1).classe = "MAGE"   -- Hero -> MAGE (blue)
win:SetAttribute(MDM.attributes.damage)
win:Refresh()
eq("row1 bar uses MAGE colour", ui.color(win, 1) and ui.color(win, 1)[1], 126/255)
eq("the same row after class resolution", ui.icon(win, 1), "MageIcon")

--------------------------------------------------------------------------------
print("== Damage Taken sub-mode (reads actor.damage_taken) ==")
combat:DamageContainer():GetActor(1).damage_taken = 1200   -- Hero took 1200
combat:DamageContainer():GetActor(2).damage_taken = 800    -- Ally took 800 (Sub took none -> filtered)
win:SetMode(MDM.attributes.damage, 3)   -- Damage Taken
win:Refresh()
eq("taken: shown rows", win.shownCount, 2)
eq("taken: row1 (most taken)", ui.name(win, 1), "1. Hero")
eq("taken: row1 value", ui.amount(win, 1), 1200)
eq("taken: row2", ui.name(win, 2), "2. Ally")

--------------------------------------------------------------------------------
print("== Friendly Fire (damage[4]) + Deaths (misc[4][5]) modes ==")
combat:DamageContainer():GetActor(1).friendlyfire_total = 500   -- only Hero friendly-fired
win:SetMode(MDM.attributes.damage, 4)   -- Friendly Fire
win:Refresh()
eq("ff: shown rows", win.shownCount, 1)
eq("ff: row1 value", ui.amount(win, 1), 500)

local deadAlly = combat:MiscContainer():GetOrCreateActor(7, "DeadAlly", nil, true)
deadAlly.dead = 2
win:SetMode(MDM.attributes.misc, 5)   -- Deaths (misc container)
win:Refresh()
eq("deaths: shown rows", win.shownCount, 1)
eq("deaths: row1 name", ui.name(win, 1), "1. DeadAlly")
eq("deaths: row1 value", ui.amount(win, 1), 2)

--------------------------------------------------------------------------------
print("== resize: refit visible rows to height + restretch width ==")
-- chrome = the header buttons(22) + rowTop(22) + 2 + footerH(28) = 74; each row = rowHeight+1 = 19
win:SetMode(MDM.attributes.damage, 1); win:Refresh()
win:Resize(300, 74 + 5 * 19)
eq("resize: width applied", win.width, 300)
eq("resize: the backdrop takes it", ui.place(win.panel).sizeX, 300)
eq("resize: bars restretched (300-4)", ui.place(ui.row(win, 1)).sizeX, 296)
eq("resize: the header line takes the width (300-8)", ui.place(win.header).sizeX, 292)
eq("resize: value column tracks width", ui.place(ui.row(win, 1)._valueLabel).posX, 300 - 8 - 128)
-- name column = width - VAL_W(128) - 12 - NAME_X(21): NAME_X reserves the left class-icon slot (4+ICON 14+3)
eq("resize: name column grows with width", ui.place(ui.row(win, 1)._nameLabel).sizeX, 300 - 128 - 12 - 21)
eq("resize: visibleRows fits 5", win.visibleRows, 5)
win:Resize(240, 74 + 3 * 19)
eq("resize: narrower width", win.width, 240)
eq("resize: visibleRows shrinks to 3", win.visibleRows, 3)
eq("resize: the rows stay pushed (the container clips)", ui.name(win, 3), "3. Sub")
win:Resize(120, 74 + 40 * 19)   -- below min width; forty rows tall
eq("resize: width clamps to 160 min", win.width, 160)
eq("resize: visibleRows fits 40 (no pool to cap it)", win.visibleRows, 40)

--------------------------------------------------------------------------------
print("== scroll path renders rows through the scrollbox ==")
do
	local sw = meter("SW")
	sw:SetCombat(combat)
	sw:SetMode(MDM.attributes.damage, 1)
	sw:Refresh()
	eq("scroll path active (has .scroll)", sw.scroll ~= nil, true)
	eq("scroll row1 name", ui.name(sw, 1), "1. Hero")
	eq("scroll row1 bar value", ui.amount(sw, 1), 5000)
	-- in-place refill (same count) keeps the same row widgets
	local r1ref = sw.scroll:GetRow(1)
	sw:Refresh()
	eq("scroll row reused on refresh", sw.scroll:GetRow(1) == r1ref, true)

	-- the list is not virtualised (a widget per data row), so the window caps what it hands it
	print("== a long list stops at the row cap ==")
	local crowd = MDM:NewCombat(false)
	local n = MDM.METER_ROWS_MAX + 40
	for i = 1, n do
		local a = crowd:DamageContainer():GetOrCreateActor(1000 + i, "Mob" .. i, nil, true)
		a.damage_taken = i * 10
	end
	crowd:SetStartTime(0); crowd:SetEndTime(10)
	sw:SetCombat(crowd)
	sw:SetMode(MDM.attributes.damage, 3)   -- Damage Taken lists every mob
	sw:Refresh()
	eq("rows shown", sw.shownCount, MDM.METER_ROWS_MAX)
	eq("no row past the cap", sw.scroll:GetRow(MDM.METER_ROWS_MAX + 1), nil)
	eq("the biggest on top", sw.scroll:GetRow(1)._nameLabel:GetText(), "1. Mob" .. n)
	eq("the cut is at the bottom", sw.scroll:GetRow(MDM.METER_ROWS_MAX)._nameLabel:GetText(),
		MDM.METER_ROWS_MAX .. ". Mob" .. (n - MDM.METER_ROWS_MAX + 1))
	-- the header total still counts everyone: 10 * (1 + ... + n)
	eq("header total counts all " .. n, sw.header:GetText():find(MDM.FormatNumber(10 * n * (n + 1) / 2), 1, true) ~= nil, true)
	-- /mdm report reads the full ranking, not the window's cut
	local entries = MDM.BuildMeterEntries(crowd, MDM.attributes.damage, 3)
	eq("the report still sees every actor", #entries, n)

	print("== the strings are built for the rows that will be shown ==")
	-- The report asks for its n. The meter and comparison ask for none and format their own rows.
	-- Past that count an entry carries whatever an earlier call left (here: nothing yet).
	local fresh = MDM:NewCombat(false)
	for i = 1, 8 do
		local a = fresh:DamageContainer():GetOrCreateActor(2000 + i, "M" .. i, nil, true)
		a.damage_taken = i * 100
		a.grupo = true
	end
	fresh:SetStartTime(0); fresh:SetEndTime(10)
	local es = MDM.BuildMeterEntries(fresh, MDM.attributes.damage, 3, nil, 3)
	eq("the top three have their strings", es[1].right ~= nil and es[2].right ~= nil and es[3].right ~= nil, true)
	eq("the fourth was not formatted", es[4].right, nil)
	eq("its value is there all the same", es[4].value, 500)
	es = MDM.BuildMeterEntries(fresh, MDM.attributes.damage, 3, nil, 0)
	eq("formatN = 0 builds no strings", es[1].right ~= nil, true)   -- cached from the call above: the value did not move
	eq("...but reads every value", #es, 8)
	es = MDM.BuildMeterEntries(fresh, MDM.attributes.damage, 3)
	eq("no formatN formats everything", es[8].right, "100 (10)")
	-- a rate string has the clock in it (the per-second part), so it follows a clock change
	local rateStr = MDM.BuildMeterEntries(fresh, MDM.attributes.damage, 3)[1].right
	fresh:SetEndTime(40)
	eq("a rate string follows the clock", MDM.BuildMeterEntries(fresh, MDM.attributes.damage, 3)[1].right ~= rateStr, true)
	local a = es[1].actor
	a.damage_taken = 1249
	eq("below a rounding boundary", MDM.BuildMeterEntries(fresh, MDM.attributes.damage, 3)[1].right, "1.2K (31)")
	a.damage_taken = 1250
	eq("at the boundary the displayed amount changes", MDM.BuildMeterEntries(fresh, MDM.attributes.damage, 3)[1].right, "1.3K (31)")
	a.damage_taken = 1251
	eq("the cached amount matches the new value", MDM.BuildMeterEntries(fresh, MDM.attributes.damage, 3)[1].right,
		MDM.FormatNumber(a.damage_taken) .. " (31)")
	ui.dispose(sw)
end

--------------------------------------------------------------------------------
print("== the Valor split: two segments, the support's bar grows by what it gave ==")
do
	local c = MDM:NewCombat(false)
	c:SetStartTime(0)
	local hero = c:DamageContainer():GetOrCreateActor(1, "Hero", nil, true)
	hero.total, hero.grupo = 1000, true
	hero.valor_recv, hero.valor_from = 200, {Bard = 200}
	local bard = c:DamageContainer():GetOrCreateActor(2, "Bard", nil, true)
	bard.total, bard.grupo = 900, true
	bard.valor_given, bard.valor_to = 300, {Hero = 200, Mage = 100}
	local mage = c:DamageContainer():GetOrCreateActor(3, "Mage", nil, true)
	mage.total, mage.grupo = 500, true
	mage.valor_recv, mage.valor_from = 100, {Bard = 100}
	local stranger = c:DamageContainer():GetOrCreateActor(4, "Stranger", nil, true)   -- not in the group
	stranger.total, stranger.valor_given = 2000, 1000
	c:SetEndTime(10)
	local w = meter("VS")
	w:SetCombat(c); w:SetMode(MDM.attributes.damage, 1)

	MDM.valorSplit = false
	local es = MDM.BuildMeterEntries(c, MDM.attributes.damage, 1)
	eq("off: the hero's row is the hero", es[1].name .. "=" .. es[1].value, "Hero=1000")
	eq("off: the bard's row is its total", es[2].name .. "=" .. es[2].value, "Bard=900")
	eq("off: one segment", es[1].own == nil and es[2].own == nil, true)
	w:Refresh()
	eq("off: the row has no split", ui.own(w, 1), nil)

	MDM.valorSplit = true
	local entries, raidTotal = MDM.BuildMeterEntries(c, MDM.attributes.damage, 1)
	eq("on: the bard's bar is total + given, and it leads", entries[1].name .. "=" .. entries[1].value, "Bard=1200")
	eq("on: ...its own share is its total", entries[1].own, 900)
	eq("on: the hero's bar keeps its length", entries[2].name .. "=" .. entries[2].value, "Hero=1000")
	eq("on: ...its own share is total - received", entries[2].own, 800)
	eq("on: the mage's own share", entries[3].own, 400)
	eq("on: the raid total has no given part in it", raidTotal, 2400)
	eq("on: the right text follows the bar", entries[1].right, "1.2K (120)")
	eq("on: a stranger's given part is not counted (group modes)", #entries, 3)
	w:Refresh()
	eq("on: the row's split reaches the bar", ui.own(w, 1), 900)
	eq("on: ...and the hero's", ui.own(w, 2), 800)
	eq("on: the header's total is the real damage", w.header:GetText():find(MDM.FormatNumber(2400), 1, true) ~= nil, true)
	-- the DPS mode: both over the fight's clock
	local dps = MDM.BuildMeterEntries(c, MDM.attributes.damage, 2)
	eq("DPS: the bard's value", dps[1].value, 120)
	eq("DPS: the bard's own share", dps[1].own, 90)
	eq("DPS: the hero's own share", dps[2].own, 80)
	-- the other modes are untouched
	local taken = MDM.BuildMeterEntries(c, MDM.attributes.damage, 3)
	eq("Damage Taken: no split", #taken == 0 or taken[1].own == nil, true)
	-- a split that goes away leaves no stale share on the pooled entry
	hero.valor_recv, hero.valor_from = 0, {}
	entries = MDM.BuildMeterEntries(c, MDM.attributes.damage, 1)
	eq("a share gone: the entry has none", entries[2].name == "Hero" and entries[2].own, nil)
	MDM.valorSplit = false
	ui.dispose(w)
end

--------------------------------------------------------------------------------
print("== always show me: a player below the last row is laid over it ==")
do
	local c = MDM:NewCombat(false)
	c:SetStartTime(0)
	for i = 1, 60 do
		local a = c:DamageContainer():GetOrCreateActor(500 + i, "P" .. i, nil, true)
		a.total = (61 - i) * 100
		a.grupo = true
		a.start_time, a.end_time = 0, 10
	end
	c:SetEndTime(10)
	local w = meter("ME")
	w:SetCombat(c); w:SetMode(MDM.attributes.damage, 1)
	w.meId = 508
	w:Refresh()
	eq("off: the fifth row is the fifth player", ui.name(w, 5), "5. P5")
	eq("off: no row of its own", ui.pin(w), nil)
	w:SetRowOutline(2)
	w.showMe = true
	w:Refresh()
	local pin = ui.pin(w)
	local top = ui.place(w.panel).posY + w.rowTop   -- where the rows start on screen
	eq("on: a row of its own, the player with the rank it earned", pin and pin._nameLabel:GetText(), "8. P8")
	eq("...shown", ui.shown(pin), true)
	eq("new pin inherits thick outline", pin._nameLabel:GetReal()._format, ui.row(w, 1)._nameLabel:GetReal()._format)
	w:SetRowOutline(1)
	eq("pinned name changes immediately", pin._nameLabel:GetReal()._format:match('outline="(%d)"'), "1")
	eq("pinned value changes too", pin._valueLabel:GetReal()._format:match('outline="(%d)"'), "1")
	eq("the pin keeps its name", pin._nameLabel:GetReal()._vals.text.ws, "8. P8")
	eq("...over the last row in sight", ui.place(pin).posY, top + 4 * 19)
	eq("...the rows under it are untouched", ui.name(w, 5), "5. P5")
	eq("...and so is the player's own place", ui.name(w, 8), "8. P8")
	w.meId = 503
	w:Refresh()
	eq("a player already in sight needs no such row", ui.shown(pin), false)
	eq("...it stays where it is", ui.name(w, 3), "3. P3")
	-- by name, as in a fight restored from another session (its actors are keyed by name)
	w.meId, w.meName = nil, "P9"
	w:Refresh()
	eq("told by name", pin._nameLabel:GetText(), "9. P9")
	eq("...shown again", ui.shown(pin), true)
	-- beyond the fifty rows the window shows: still brought in, with its text built
	w.meName = "P58"
	w:Refresh()
	eq("from beyond the row cap", pin._nameLabel:GetText(), "58. P58")
	eq("...with its amount", pin._valueLabel:GetText(), "300 (30)")
	eq("...the list stops at the cap", ui.row(w, MDM.METER_ROWS_MAX + 1), nil)
	-- the height changes: the place follows the last row that fits, at once
	w:Resize(240, 74 + 3 * 19)
	eq("a shorter window: over the third row", ui.place(pin).posY, top + 2 * 19)
	w.showMe = false
	w:Refresh()
	eq("the option off: gone", ui.shown(pin), false)
	ui.dispose(w)
end

--------------------------------------------------------------------------------
print("== a detached row returns with the current outline ==")
do
	local w = meter("Outline")
	local a, b = {name = "A", value = 2}, {name = "B", value = 1}
	w:SetRowOutline(2)
	w:Render({a, b})
	local row = ui.row(w, 2)
	eq("name on the left", row._nameLabel:GetReal()._format:match('alignx="(%a+)"'), "left")
	eq("value on the right", row._valueLabel:GetReal()._format:match('alignx="(%a+)"'), "right")
	eq("header uses its template", w.header:GetReal()._format, nil)
	w:Render({a})
	w:SetRowOutline(0)
	w:Render({a, b})
	eq("pooled row", ui.row(w, 2), row)
	eq("no outline after the row returns", row._nameLabel:GetReal()._format:find("outline"), nil)
	eq("reused row retains its name", row._nameLabel:GetReal()._vals.text.ws, "B")
	eq("reused row retains its value", row._valueLabel:GetReal()._vals.text.ws, row._valueLabel:GetText())
	ui.dispose(w)
end

print("== a fifth list waits for a static container ==")
do
	-- The main meter above already owns one of the four containers.
	local one, two, three, waiting = meter("One"), meter("Two"), meter("Three"), meter("Waiting")
	waiting.redrawGate = true
	waiting:SetCombat(combat)
	waiting:SetMode(MDM.attributes.damage, 1)
	waiting:SetRowOutline(2)
	waiting:Refresh()
	eq("no static container available", waiting.scroll:GetReal(), nil)
	eq("no missing row counted as drawn", waiting.shownCount, 0)
	waiting:SetRowOutline(1)
	ui.dispose(three)
	waiting:Refresh()
	local row = ui.row(waiting, 1)
	eq("the same fight renders when a slot is freed", row._nameLabel:GetReal()._vals.text.ws, "1. Hero")
	eq("the latest selection applies", row._valueLabel:GetReal()._format:match('outline="(%d)"'), "1")
	ui.dispose(waiting); ui.dispose(two); ui.dispose(one)
end

print("== one unavailable label leaves the other column intact ==")
do
	local w = meter("MissingLabel")
	local c = MDM:NewCombat(false)
	c:SetStartTime(0)
	local a = c:DamageContainer():GetOrCreateActor(11, "Name", nil, true)
	a.total, a.grupo = 33, true
	c:SetEndTime(1)
	w.redrawGate = true
	w:SetCombat(c)
	w:SetMode(MDM.attributes.damage, 1)
	local resolve = DF.Backend.TemplateDesc
	function DF.Backend:TemplateDesc(kind)
		if (kind ~= "labelr") then return resolve(self, kind) end
	end
	w:SetRowOutline(2)
	w:Refresh()
	local row = ui.row(w, 1)
	eq("no native value label", row._valueLabel:GetReal(), nil)
	eq("an incomplete row has no applied outline", row._outline, nil)
	eq("the wrapper still holds the amount", row._valueLabel:GetText(), "33 (33)")
	w:SetRowOutline(1)
	eq("the available label keeps its text", row._nameLabel:GetReal()._vals.text.ws, "1. Name")
	eq("the available label gets the new outline", row._nameLabel:GetReal()._format:match('outline="(%d)"'), "1")
	DF.Backend.TemplateDesc = resolve
	boot.mock.resetCalls()
	w:Refresh()
	eq("only the late label gets formatted", boot.mock.calls.SetFormat, 1)
	eq("the late label shows the amount", row._valueLabel:GetReal()._vals.text.ws, "33 (33)")
	eq("the late label has the current outline", row._valueLabel:GetReal()._format:match('outline="(%d)"'), "1")
	eq("the recovered fight is cached again", w._drawnCombat, c)
	ui.dispose(w)
end

print("== a plain row retries missing labels without a setting change ==")
for _, missing in ipairs({"label", "labelr", "both"}) do
	local w = meter("Plain" .. missing)
	w.redrawGate = true
	w:SetCombat(combat)
	w:SetMode(MDM.attributes.damage, 1)
	w:SetRowOutline(0)
	local resolve = DF.Backend.TemplateDesc
	function DF.Backend:TemplateDesc(kind)
		if ((kind == "label" or kind == "labelr") and (kind == missing or missing == "both")) then return nil end
		return resolve(self, kind)
	end
	w:Refresh()
	DF.Backend.TemplateDesc = resolve
	local row = ui.row(w, 1)
	eq("missing name " .. missing, row._nameLabel:GetReal() == nil, missing ~= "labelr")
	eq("missing value " .. missing, row._valueLabel:GetReal() == nil, missing ~= "label")
	eq("incomplete fight stays uncached", w._drawnCombat, nil)
	boot.mock.resetCalls()
	w:Refresh()
	eq("plain name restored", row._nameLabel:GetReal()._vals.text.ws, "1. Hero")
	eq("plain amount restored", row._valueLabel:GetReal()._vals.text.ws, row._valueLabel:GetText())
	eq("no format writes for the default template", boot.mock.calls.SetFormat or 0, 0)
	eq("plain row now complete", row._outline, 0)
	eq("plain fight cached after recovery", w._drawnCombat, combat)
	ui.dispose(w)
end

print("== the meter is built without reading an option ==")
-- Init builds its windows before it reads the saved options (setup); an option read at build time
-- would see the default, whatever the player saved (the meter did so with the old `scroll`)
do
	local saved = rawget(MDM, "_opt")
	local read = {}
	MDM._opt = setmetatable({}, {__index = function(_, k) read[#read + 1] = tostring(k) end})
	local w = MDM.CreateMeterWindow(DF, nil, {name = "OPT", rows = 3, width = 240})
	MDM._opt = saved
	eq("no option read while it is built", table.concat(read, ","), "")
	ui.dispose(w)
end

--------------------------------------------------------------------------------
boot.done(checks, fails)
