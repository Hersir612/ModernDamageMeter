-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the Graph tab (per-second timeline -> bottom-aligned histogram
-- columns) and the Buffs tab (uptime % of the fight from combat.buff_uptime).
-- Run from repo root:  luajit tests/window/test_graphbuffs.lua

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
dofile("Scripts/core/fightdetail.lua")
dofile("Scripts/window/window.lua")
dofile("Scripts/window/tipdata.lua")
dofile("Scripts/window/breakdown.lua")

local MDM = _G.MDM


local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-42s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-42s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- the window as Init builds it: placed and opened, so its rows land on screen
local function newBreakdown(opts)
	local w = MDM.CreateBreakdownWindow(DF, nil, opts)
	w.panel:SetPoint("topleft", 300, -100)
	DF.Backend:Open(w.panel)
	return w
end

--------------------------------------------------------------------------------
-- fixture: a 10s fight, damage spikes at 0s (100), 5s (1000), 9s (500); Hero had
-- 8s of "Haste" (80%) and 2s of "Shield" (20%)
local combat = MDM:NewCombat(false)
combat:SetStartTime(0); combat:SetEndTime(10)
combat.timeline = {{[0] = 100, [5] = 1000, [9] = 500}, {}}
-- Haste carries a pre-resolved icon (set at BUFF_ADDED); Shield has none (slot stays hidden)
combat.buff_uptime = {Hero = {Haste = {ms = 8000, count = 2, icon = "tex:Haste", desc = "Increases haste."},
	Shield = {ms = 2000, count = 1}}}
local hero = combat:DamageContainer():GetOrCreateActor(1, "Hero", nil, true)

local bd = newBreakdown({name = "BD", rows = 10, width = 300})
bd:SetActor(hero)
bd:SetCombat(combat)

--------------------------------------------------------------------------------
print("== graph tab: histogram from the timeline ==")
ui.press(bd._tabs.graph)
eq("bmode", bd.bmode, "graph")
eq("bar rows cleared", bd.shownCount, 0)
local shown, maxH = 0, 0
for _, c in ipairs(bd._graphCols) do
	if (ui.shown(c)) then shown = shown + 1 end
	if (ui.height(c) and ui.height(c) > maxH) then maxH = ui.height(c) end
end
eq("all columns shown", shown, 36)
local plotH = 10 * (18 + 1) - 2
eq("peak column fills the plot", maxH, plotH)
-- the peak (1000 @5s of 10s) lands mid-plot; bucket 0 (100) is 10% of the peak
local firstH = ui.height(bd._graphCols[1])
eq("first column ~10% of the peak", math.abs(firstH - math.floor(plotH * 0.1)) <= 1, true)
eq("header has peak/avg", bd.header:GetText():find("peak", 1, true) ~= nil, true)
eq("legacy timeline is labeled a fight summary", bd._headerText:find(L.GRAPH_FIGHT_SUMMARY, 1, true) ~= nil, true)
-- 1600 damage over buckets 0..9 at one second each: 160/s
eq("average over the span in seconds", bd.header:GetText():find("avg 160/s", 1, true) ~= nil, true)
-- the overall widens its buckets as it grows: the same ten buckets at 4 s each are 40 s of fighting
combat.timelineStep = 4
bd:Refresh()
eq("wide buckets: same columns", ui.height(bd._graphCols[1]), firstH)
eq("wide buckets: the average divides by real seconds", bd.header:GetText():find("avg 40/s", 1, true) ~= nil, true)
combat.timelineStep = nil
bd:Refresh()

print("== other tabs hide the histogram ==")
ui.press(bd._tabs.spells)
local visible = 0
for _, c in ipairs(bd._graphCols) do if (ui.shown(c)) then visible = visible + 1 end end
eq("columns hidden on tab switch", visible, 0)

print("== graph with no data ==")
local empty = MDM:NewCombat(false)
bd:SetCombat(empty)
ui.press(bd._tabs.graph)
eq("no-data header", bd.header:GetText():find("no data", 1, true) ~= nil, true)
bd:SetCombat(combat)

print("== a healer charts the HEALING series, not the damage one ==")
-- the parser fills timeline[2] on every heal (and persists it), but the tab only ever read
-- timeline[1] — a healer's graph showed the raid's damage curve, or "no data" in a fight where
-- nobody in the group dealt damage.
combat.timeline[2] = {[1] = 400, [6] = 1200}
local medic = combat:HealContainer():GetOrCreateActor(2, "Medic", nil, true)
bd:SetActor(medic)
ui.press(bd._tabs.graph)
eq("healing header", bd.header:GetText():find(L.HDR_HEALING_GRAPH, 1, true) ~= nil, true)
local healPeak = 0
for _, c in ipairs(bd._graphCols) do if (ui.height(c) and ui.height(c) > healPeak) then healPeak = ui.height(c) end end
eq("healing peak fills the plot", healPeak, plotH)
-- Healing ends early, but the columns cover the same ten seconds as the damage graph.
local healSpan = 10
local col400 = math.min(36, math.floor(1 / healSpan * 36) + 1)
eq("column follows the healing series",
	math.abs(ui.height(bd._graphCols[col400]) - math.floor(plotH * (400 / 1200))) <= 1, true)
bd:SetActor(hero)
ui.press(bd._tabs.graph)
eq("a damage actor is back on the damage header",
	bd.header:GetText():find(L.HDR_DAMAGE_GRAPH, 1, true) ~= nil, true)

--------------------------------------------------------------------------------
print("== buffs tab: uptime % of the fight ==")
ui.press(bd._tabs.buffs)
eq("bmode", bd.bmode, "buffs")
eq("rows", bd.shownCount, 2)
eq("top buff by uptime", ui.name(bd, 1), "Haste")
eq("uptime % + applications", ui.value(bd, 1), "80.0% (2)")
eq("top buff icon shown", ui.icon(bd, 1), "tex:Haste")
eq("top buff icon visible", ui.shown(ui.row(bd, 1)._icon), true)
-- the hover tooltip data: buff name + the description resolved at BUFF_ADDED
eq("buff tip name", ui.entry(bd, 1)._tip.name, "Haste")
eq("buff tip description", ui.entry(bd, 1)._tip.description, "Increases haste.")
eq("second buff", ui.name(bd, 2), "Shield")
eq("second %", ui.value(bd, 2), "20.0% (1)")
eq("second buff icon hidden (no icon)", ui.shown(ui.row(bd, 2)._icon), false)

print("== buffs tab without data ==")
local nobuff = combat:DamageContainer():GetOrCreateActor(2, "Fresh", nil, true)
bd:SetActor(nobuff)
bd:Refresh()
eq("placeholder row", ui.name(bd, 1), "no buffs recorded")

print("== interactive player graph and effects ==")
local filters = {hidden = {}, tracked = {}}
local personal = newBreakdown({name = "Personal", rows = 10, width = 340, effects = filters,
	toggleEffect = function(kind, name) filters[kind][name] = not filters[kind][name] or nil end})
combat.timelineGroupOnly = true
combat.detail = MDM.FightDetail.new()
local player = MDM.FightDetail.record(combat.detail, "Hero", 1, 0, "Strike", 100)
MDM.FightDetail.record(combat.detail, "Hero", 1, 50, "Strike", 200)
player.effects = {Haste = {0, 5}}
player.rage = {[0] = 42}
player.coverage = {{Haste = {hits = 1, total = 2}}}
local dead = combat:MiscContainer():GetOrCreateActor(hero.serial, hero.nome, nil, true)
dead.deathLog = {{tFight = 0.1}}
personal:SetActor(hero)
personal:SetCombat(combat)
ui.press(personal._tabs.graph)
eq("player graph names its actor", personal._headerText:find("Hero", 1, true) ~= nil, true)
eq("a live death is marked by actor ID", personal._graphCols[1]._deathMark, true)
ui.press(personal._graphHits[1])
eq("click selects the first column", personal._graphRange.first, 0)
eq("rage shown in the clicked interval", ui.value(personal, 1), "42 / 100")
eq("effects shown in the clicked interval", personal._shownEntries[3].name, "Haste")
eq("the strongest spell sets the bar scale", personal._topValue, 100)
ui.press(personal._graphNext)
eq("can step into the interval by second", personal._graphSecond, 0)
ui.press(personal._context)
ui.press(personal._context)
eq("switch to the raid graph", personal._headerText:find(L.GRAPH_GROUP, 1, true) ~= nil, true)
ui.press(personal._tabs.buffs)
eq("hit coverage shown alongside uptime", ui.value(personal, 1), "80.0% (2)  50.0% of hits")
personal:OnRowClick(personal._shownEntries[1])
personal:OnRowClick(personal._shownEntries[2])
eq("hidden effect excluded from uptime", ui.name(personal, 1), "Shield")
ui.press(personal._context)
eq("exclusions list is accessible", ui.name(personal, 1), "Haste")
personal:OnRowClick(personal._shownEntries[1])
eq("effect restored", filters.hidden.Haste, nil)

print("== same label, distinct resources ==")
do
	local old = combat.buff_uptime.Hero
	combat.buff_uptime.Hero = {
		[701] = {name = "Haste", ms = 8000, count = 1},
		[702] = {name = "Haste", ms = 2000, count = 1},
	}
	player.coverage = {{[701] = {hits = 1, total = 4}, [702] = {hits = 3, total = 4}}}
	player.effects = {[701] = {0, 3}, [702] = {0, 1}}
	local selected = {hidden = {}, tracked = {}}
	local window = newBreakdown({name = "Distinct", rows = 10, width = 340, effects = selected,
		toggleEffect = function(kind, key, label)
			if (selected[kind][key]) then selected[kind][key] = nil else selected[kind][key] = label end
		end})
	window:SetActor(hero)
	window:SetCombat(combat)
	ui.press(window._tabs.buffs)
	eq("identical names show first ID", ui.name(window, 1), "Haste [701]")
	eq("identical names show second ID", ui.name(window, 2), "Haste [702]")
	eq("separate coverage", ui.value(window, 2), "20.0% (1)  75.0% of hits")
	player.coverage = {{Haste = {hits = 2, total = 2}, [701] = {hits = 1, total = 2}}}
	window:Refresh()
	eq("use the resource share", ui.value(window, 1), "80.0% (1)  50.0% of hits")
	eq("no group percentage on the other ID", ui.value(window, 2), "20.0% (1)")
	window:OnRowClick(window._shownEntries[1])
	window:OnRowClick(window._shownEntries[3])
	eq("tracking has raw key and plain display name", selected.tracked[701], "Haste")
	eq("the other buff remains untracked", selected.tracked[702], nil)
	window:OnRowClick(window._shownEntries[1])
	window:OnRowClick(window._shownEntries[2])
	eq("hidden by resource", selected.hidden[701], "Haste")
	eq("other resource still visible", window._shownEntries[1]._effect, 702)
	ui.press(window._tabs.graph)
	ui.press(window._graphHits[1])
	eq("graph respects resource filter", window._shownEntries[3]._effect, 702)
	eq("hidden namesake still disambiguates the graph", window._shownEntries[3].name, "Haste [702]")
	ui.press(window._tabs.buffs)
	ui.press(window._context)
	eq("exclusions show the label", ui.name(window, 1), "Haste")
	window:OnRowClick(window._shownEntries[1])
	eq("restored by resource", selected.hidden[701], nil)
	player.effects = {[701] = {0, 1}, [702] = {2, 3}}
	ui.press(window._tabs.graph)
	ui.press(window._graphHits[1])
	eq("first interval keeps its ID", window._shownEntries[3].name, "Haste [701]")
	ui.press(window._graphHits[2])
	eq("second interval keeps its ID", window._shownEntries[3].name, "Haste [702]")
	combat.buff_uptime.Hero = old
end

print("== peak respects different column durations ==")
combat.detail = MDM.FightDetail.new()
MDM.FightDetail.record(combat.detail, "Hero", 1, 0, "Strike", 100)
MDM.FightDetail.record(combat.detail, "Hero", 1, 1, "Strike", 100)
MDM.FightDetail.record(combat.detail, "Hero", 1, 2, "Strike", 80)
MDM.FightDetail.record(combat.detail, "Hero", 1, 36, "Strike", 1)
ui.press(personal._tabs.graph)
ui.press(personal._context)
eq("a two-second column of 200 peaks at 100/s", personal._headerText:find("peak 100/s", 1, true) ~= nil, true)
eq("height represents rate for the one-second column",
	ui.height(personal._graphCols[2]), math.floor(plotH * 0.8))
ui.press(personal._graphHits[2])
eq("before folding the selection measures one second", ui.value(personal, 1), "2 s")
local selected = combat.detail.players.Hero[1]
selected.Strike = MDM.FightDetail.foldAmounts(selected.Strike, 2)
combat.detail.step, combat.detail.last = 2, 18
personal:Refresh()
eq("after folding the selection reports the stored period", ui.value(personal, 1), "2-3 s")

do
	local sparse = MDM:NewCombat(false)
	sparse.timeline, sparse.timelineGroupOnly = {{[0] = 100}, {}}, true
	sparse.detail = MDM.FightDetail.new()
	MDM.FightDetail.record(sparse.detail, "Hero", 1, 0, "Strike", 100)
	MDM.FightDetail.markTime(sparse.detail, 99)  -- a late incoming hit
	sparse:SetStartTime(0); sparse:SetEndTime(99)
	local graph = newBreakdown({name = "SparseGraph", rows = 10, width = 300})
	graph:SetActor(sparse:DamageContainer():GetOrCreateActor(1, "Hero", nil, true))
	graph:SetCombat(sparse)
	ui.press(graph._tabs.graph)
	eq("player average includes the incoming-only tail", graph._headerText:find("avg 1/s", 1, true) ~= nil, true)
	ui.press(graph._context)
	eq("group average uses the same 100 seconds", graph._headerText:find("avg 1/s", 1, true) ~= nil, true)
end

print("== a legacy selection discovers a resource after the last damage hit ==")
do
	dofile(C .. "merge.lua")
	dofile("Scripts/core/segments.lua")
	dofile("Scripts/core/persist.lua")
	dofile("Scripts/core/pack.lua")
	dofile("Scripts/core/parser.lua")
	local p = MDM.Parser.New({avatarId = 1, trackedEffects = {Haste = true}})
	p:SetRoster({"Hero"})
	p:SetClock(0)
	p:StartFight()
	p:OnDamage({sourceId = 1, targetId = 3, amount = 100})
	p:OnBuffAdded({objectId = 1, buffId = 9, buffName = "Haste", resourceId = 701})
	p:SetClock(500)
	p:OnHeal({sourceId = 1, targetId = 1, heal = 50})
	p:StopFight()
	local function checkZero(c, id)
		local count = c.detail.players.Hero.coverage[1][701]
		eq("the late resource missed one hit", count and count.total, 1)
		local window = newBreakdown({name = "Late" .. id, rows = 10, width = 340})
		window:SetActor(c:GetActor(1, id))
		window:SetCombat(c)
		ui.press(window._tabs.buffs)
		eq("show the measured zero in the buff row", window._shownEntries[1].right, "100.0% (1)  0.0% of hits")
	end
	checkZero(p:GetCombat(), 1)
	checkZero(MDM.RestoreCombat(MDM.PackValue(MDM.PackCombat(p:GetCombat()))), "Hero")
end

boot.done(checks, fails)
