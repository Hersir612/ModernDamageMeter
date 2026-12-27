-- SPDX-License-Identifier: GPL-3.0-or-later
-- Cross-check menu, meter, tooltips and breakdown against live and packed fights.
local boot, ui = require("tests.boot"), require("tests.ui")
local DF, mock = boot.ui()
boot.load({upto = "Scripts/core/parser.lua"})
dofile("tests/locale_boot.lua")
for _, file in ipairs({"window", "menus", "fights", "tipdata", "breakdown"}) do
	dofile("Scripts/window/" .. file .. ".lua")
end
local MDM = _G.MDM
local function has(lines, label)
	for _, line in ipairs(lines) do if (line.label == label) then return true end end
end

local function checkPreview(combat)
	local _, damage = MDM.BuildMeterEntries(combat, 1, 1)
	local _, healing = MDM.BuildMeterEntries(combat, 2, 1)
	local dps = MDM.BossEntry(combat).dps
	assert(damage == 100 and healing == 0 and dps == 100)
	for _, preview in ipairs({MDM.FightPreview(combat), MDM.OverallPreview(combat)}) do
		assert(has(preview, string.format(L.PREV_DAMAGE, MDM.FormatNumber(damage))))
		assert(has(preview, string.format(L.PREV_HEALING, MDM.FormatNumber(healing))))
	end
	assert(has(MDM.FightPreview(combat), string.format(L.PREV_RAID_DPS, MDM.FormatNumber(dps))))
end
local parser = MDM.Parser.New()
parser:SetRoster({"Hero"})
parser:StartFight()
parser:OnDamage({sourceId = 1, targetId = 3, amount = 100})
parser:SetClock(1000)
parser:OnDamage({sourceId = 3, targetId = 1, amount = 800})
parser:OnHeal({sourceId = 4, targetId = 1, heal = 50})
parser:StopFight()
for _, combat in ipairs({parser.combat, parser:GetSegments():GetOverall()}) do
	checkPreview(combat)
	local restored = MDM.RestoreCombat(MDM.PackCombat(combat))
	checkPreview(restored)
	-- A legacy summary includes both sides, or has no graph at all.
	restored.timelineGroupOnly = nil
	restored.timeline = {{[0] = 900}, {[0] = 50}}
	checkPreview(restored)
	restored.timeline = nil
	checkPreview(restored)
end
print("  ok   both previews match group totals and the journal")

local bd = MDM.CreateBreakdownWindow(DF, nil, {name = "CombatView", rows = 10, width = 340})
bd.panel:SetPoint("topleft", 300, -100)
DF.Backend:Open(bd.panel)
parser:StartFight()
for id, amount in ipairs({100, 200, 250}) do
	local target = id == 3 and "Bear" or "Wolf"
	parser:OnDamage({sourceId = 1, targetId = 10 + id, targetName = target, amount = amount, spellId = 101})
	parser:OnHeal({sourceId = 1, targetId = 10 + id, targetName = target, heal = amount, spellId = 102})
end
parser:StopFight()
for _, combat in ipairs({parser.combat, MDM.RestoreCombat(MDM.PackCombat(parser.combat))}) do
	for attr = 1, 2 do
		local sub = attr == 1 and 3 or 4
		local entries, total = MDM.BuildMeterEntries(combat, attr, sub)
		assert(#entries == 2 and total == 550)
		assert(entries[1].name == "Wolf" and entries[1].value == 300 and entries[2].name == "Bear")
		local actor = entries[1].actor
		local tip = MDM.BuildTipBlocks({combat = combat, attr = attr, sub = sub, actor = actor})
		assert(tip[1].rows[1].amount == "300" and tip[1].rows[1].pct == "100.0%")
		assert(tip[2].rows[1].pct == "100.0%")
		bd:SetTakenView(actor, combat, attr)
		bd:Refresh()
		assert(ui.name(bd, 1) == "Hero" and ui.value(bd, 1) == "300 100.0%")
		ui.click(bd, 1)
		assert(ui.value(bd, 1) == "300 100.0%")
		assert(MDM.BuildMeterEntries(combat, attr, sub)[1].value == 300, "a redraw added the same target twice")
	end
end
local tied = MDM:NewCombat(false)
for i, name in ipairs({"Zed", "Amy", "Amy"}) do
	local actor = tied[1]:GetOrCreateActor(i, name, nil, true, true)
	actor.total, actor.damage_taken = 80, i
end
for _, combat in ipairs({tied, MDM.RestoreCombat(MDM.PackCombat(tied))}) do
	local entries = MDM.BuildMeterEntries(combat, 1, 1)
	assert(#entries == 3 and entries[3].name == "Zed")
	assert(entries[1].actor.damage_taken == 2 and entries[2].actor.damage_taken == 3)
end
print("  ok   taken amounts share the spell targets' name scope, outgoing actors retain their order")

parser:StartFight()
for i = 1, 2 do
	parser:OnDamage({sourceId = 10 + i, sourceName = "Wolf", targetId = 1, amount = i * 100, spellId = 42})
end
parser:OnHeal({sourceId = 2, sourceName = "Bob", targetId = 1, heal = 100, spellId = 43})
parser:SetRoster({"Hero", "Bob"})
parser:OnHeal({sourceId = 2, sourceName = "Bob", targetId = 1, heal = 200, spellId = 43})
parser:StopFight()
for _, combat in ipairs({parser.combat, MDM.RestoreCombat(MDM.PackCombat(parser.combat))}) do
	for attr, name in ipairs({"Wolf", "Bob"}) do
		local sub = attr == 1 and 3 or 4
		local hero = MDM.BuildMeterEntries(combat, attr, sub)[1].actor
		local tip = MDM.BuildTipBlocks({combat = combat, attr = attr, sub = sub, actor = hero})
		assert(tip[1].count == 1 and tip[1].rows[1].pct == "100.0%")
		assert(tip[2].count == 1 and tip[2].rows[1].pct == "100.0%")
		bd:SetTakenView(hero, combat, attr)
		bd:Refresh()
		assert(bd.shownCount == 1 and ui.name(bd, 1) == name and ui.value(bd, 1) == "300 100.0%")
		ui.click(bd, 1)
		assert(bd.shownCount == 1 and ui.value(bd, 1) == "300 100.0%")
	end
	local _, groupHeal = MDM.BuildMeterEntries(combat, 2, 1)
	assert(groupHeal == 200)
end
print("  ok   repeated sources have one row and a matching drill-down")

local detailApi = MDM.FightDetail
local fight = MDM:NewCombat(false)
local detail = detailApi.new()
fight.detail = detail
local hero = fight[1]:GetOrCreateActor(1, "Hero", nil, true)
local ally = fight[1]:GetOrCreateActor(2, "Ally", nil, true)
local healer = fight[2]:GetOrCreateActor(1, "Hero", nil, true)
for second = 0, 599 do
	for id = 1, 3 do detailApi.record(detail, "Hero", 1, second, id, 100) end
end
detailApi.record(detail, "Ally", 1, 0, 1, 600)
detailApi.record(detail, "Hero", 2, 0, 1, 1200)
bd:SetCombat(fight)
bd:SetActor(hero)
ui.press(bd._tabs.graph)
assert(bd._headerText:find("avg 300/s", 1, true))
local graph = detail._graph
mock.resetCalls()
bd:RefreshIfChanged(true)
assert(mock.callsTotal() == 0)
detailApi.record(detail, "Hero", 1, 599, 4, 600)
assert(graph.firstDirty == 599)
bd:RefreshIfChanged(true)
assert(detail._graph == graph and bd._headerText:find("avg 301/s", 1, true))
detailApi.record(detail, "Hero", 1, 0, 4, 600)
bd:RefreshIfChanged(true)
assert(detail._graph == graph and bd._headerText:find("avg 302/s", 1, true))
bd:SetActorView(ally)
bd:Refresh()
assert(bd._headerText:find("avg 1/s", 1, true))
bd:SetActorView(healer)
bd:Refresh()
assert(bd._headerText:find("avg 2/s", 1, true))
bd:SetActorView(hero)
bd:Refresh()
detailApi.markTime(detail, 900)
bd:RefreshIfChanged(true)
assert(detail._graph.step == 2 and detail._graph.prefix[451] == 181200)
ui.press(bd._graphHits[1])
assert(bd._graphRange.first == 0 and bd._graphRange.last == 25)
assert(ui.amount(bd, 2) == 2600)
ui.press(bd._graphNext)
assert(ui.amount(bd, 2) == 600, "the selected second reads the folded interval")
ui.press(bd._tabs.buffs)
fight:SetStartTime(0)
fight:SetEndTime(10)
fight.buff_uptime = {Hero = {Haste = {ms = 1000, count = 1}}}
bd:RefreshIfChanged(true)
assert(ui.value(bd, 1) == "10.0% (1)")
fight.buff_uptime.Hero.Haste.ms = 2000
bd:RefreshIfChanged(true)
assert(ui.value(bd, 1) == "20.0% (1)")
print("  ok   personal graph updates the affected suffix and keeps live effects moving")
