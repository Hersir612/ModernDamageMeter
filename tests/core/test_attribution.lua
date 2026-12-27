-- SPDX-License-Identifier: GPL-3.0-or-later
-- Match the live meter, stored fights and incremental Overall after roster and source changes.
require("tests.boot").load{upto = "Scripts/window/window.lua"}
local MDM = _G.MDM
local function restored(c)
	return MDM.RestoreCombat(MDM.PackCombat(c, nil, true))
end
local function groupTotal(c, attr)
	local _, total = MDM.BuildMeterEntries(c, attr, 1, nil, 0)
	return total
end

print("== membership is determined at event time ==")
for _, startIn in ipairs({true, false}) do
	local p = MDM.Parser.New()
	local function team(joined) p:SetRoster({[1] = "A", [2] = joined and "B" or nil}) end
	local function heal(joined)
		p:OnHeal{sourceId = 2, sourceName = "B", targetId = 1, spellId = joined and 10 or 20, heal = joined and 100 or 50}
	end
	team(startIn)
	p:StartFight()
	heal(startIn)
	p:OnHeal{sourceId = 1, targetId = 2, targetName = "B", heal = 8}
	team(not startIn)
	heal(not startIn)
	p:OnHeal{sourceId = 1, targetId = 2, targetName = "B", heal = 7}
	p:StopFight()
	local fight, overall = p:GetCombat(), p:GetSegments():GetOverall()
	assert(fight.detail.players.B[2][10][0] == 100)
	for _, c in ipairs({fight, overall, restored(fight), restored(overall)}) do
		assert(groupTotal(c, 2) == 115 and c.timeline[2][0] == 115)
		local member = c:GetActor(2, (c == fight) and 2 or "B")
		assert(member.grupo and member.total == 100 and member.healing_taken == 15)
		assert(member.spells:GetSpell(10).total == 100 and not member.spells:GetSpell(20))
		assert(c:GetActor(2, (c == fight) and 1 or "A").healing_taken == 150)
	end

	local q = MDM.Parser.New()
	for _, joined in ipairs({startIn, not startIn, startIn}) do
		q:SetRoster({[1] = "A", [2] = joined and "B" or nil})
		q:StartFight()
		q:OnDamage{sourceId = 2, sourceName = "B", targetId = joined and 3 or 1, amount = joined and 100 or 1000}
		q:StopFight()
		q.segments.overall = restored(q.segments:GetOverall())
	end
	local ov = q.segments:GetOverall()
	assert(groupTotal(ov, 1) == (startIn and 200 or 100))
	assert(ov:GetActor(1, "A").damage_taken == (startIn and 1000 or 2000))
end

print("== an opener keeps the roster and followers present at arrival ==")
do
	local p = MDM.Parser.New()
	p:SetRoster({"A", "B"}, {[19] = 2})
	p:OnHeal{sourceId = 19, sourceName = "Wolf", targetId = 1, heal = 90}
	p:SetRoster({"A", "C"})
	p:StartFight()
	assert(p.combat:GetActor(2, 2).nome == "B" and p.combat:GetActor(2, 2).total == 90)
end

print("== a refinement of a stashed pet heal survives the pull ==")
do
	local p = MDM.Parser.New()
	p:SetRoster({"A", "B"})
	p:OnHeal{targetId = 1, spellId = 7, sequenceId = 8, heal = 77, sourceHasMaster = true}
	p:OnSourceUpdate("heal", {targetId = 1, sequenceId = 8, sourceMasterId = 2, sourceMasterName = "B"})
	p:OnSourceUpdate("heal", {targetId = 1, sequenceId = 8, sourceId = 19, sourceName = "Wolf", isFinalEvent = true})
	p:SetRoster({"A"})
	p:StartFight()
	local b = p.combat:GetActor(2, 2)
	assert(b.total == 77 and b.grupo and b.spells:GetSpell(7).petName == "Wolf")
	assert(not p:HasPendingSourceUpdates(p.combat))
end

print("== departed targets keep only the pending UPDATE subscription ==")
for _, stashed in ipairs({true, false}) do
	local engine = require("tests.mock.engine_mock").new()
	local p = MDM.Parser.New({avatarId = 1, engine = engine})
	local heal = "EVENT_UNIT_HEAL_RECEIVED"
	local update = heal .. "_UPDATE"
	p:SetRoster({"A", "B", "C"})
	if (not stashed) then p:StartFight() end
	assert(engine:Fire(heal, {targetId = 3, heal = 77, spellId = 10, sequenceId = 7, sourceHasMaster = true}) == 1)
	assert(engine:Fire(update, {targetId = 3, sequenceId = 7, sourceMasterId = 2, sourceMasterName = "B"}) == 1)
	p:SetRoster({"A", "B"})
	assert(engine:Fire(heal, {targetId = 3, heal = 111}) == 0)
	if (stashed) then p:StartFight() end
	p:StopFight()
	local final = {targetId = 3, sequenceId = 7, sourceId = 19, sourceName = "Wolf", isFinalEvent = true}
	assert(engine:Fire(update, final) == 1)
	local b = p.combat:GetActor(2, 2)
	assert(b.total == 77 and b.spells:GetSpell(10).petName == "Wolf")
	p:Tick(1000)
	assert(engine:Fire(update, final) == 0 and not p._holdingUpdates)
	p:SetRoster({"A", "B", "C"})
	assert(not engine.dupRejects and not next(engine.peFails))
end

print("== a late heal alone can push Overall past its graph limit ==")
do
	local p = MDM.Parser.New()
	p:SetRoster({"A", "B"})
	p:StartFight()
	p:SetClock(901000)
	p:OnHeal{targetId = 1, heal = 250, sequenceId = 5, spellId = 10, sourceHasMaster = true}
	p:StopFight()
	p:OnSourceUpdate("heal", {targetId = 1, sequenceId = 5, sourceId = 19, sourceName = "Wolf", sourceMasterId = 2, isFinalEvent = true})
	local ov = p.segments:GetOverall()
	assert(ov.timelineStep == 8 and ov.timeline[2][112] == 250)
	assert(p.combat.detail.step == 2 and p.combat.detail.players.B[2][10][450] == 250)
end

print("== source updates apply to the original fight, exactly once ==")
for _, closed in ipairs({false, true}) do
	local p = MDM.Parser.New()
	p:SetRoster({"A", "B"})
	p:StartFight()
	p:SetClock(3000)
	p:OnDamage{sourceId = 1, targetId = 11, amount = 100}
	p:StopFight()
	p:StartFight()
	p:SetClock(4200)
	local c = p:GetCombat()
	p:OnHeal{targetId = 1, spellId = 10, heal = 250, overload = 9, sequenceId = 7, sourceHasMaster = true}
	p:OnDamage{targetId = 1, amount = 60, spellId = 11, sequenceId = 7, sourceHasMaster = true, sourceId = 19, sourceName = "Wolf"}
	assert(c:GetActor(2, 1).healing_taken == 250 and c:GetActor(1, 1).damage_taken == 60)
	p:OnSourceUpdate("heal", {targetId = 1, sequenceId = 7, sourceId = 19, sourceName = "Wolf"})
	if (closed) then
		p:StopFight()
		restored(p.segments:GetOverall())  -- prime the incremental pack
		p:StartFight()
	end
	p:SetClock(5300)
	p:SetRoster({"A"})
	for _, kind in ipairs({"heal", "dmg"}) do
		local update = {targetId = 1, sequenceId = 7, sourceMasterId = 2, sourceMasterName = "B", isFinalEvent = true}
		p:OnSourceUpdate(kind, update)
		p:OnSourceUpdate(kind, update)
	end
	assert(c.detail.players.B[2][10][1] == 250 and c.timeline[2][1] == 250)
	assert(c:GetActor(2, 2).spells:GetSpell(10).petName == "Wolf")
	if (closed) then
		assert(not p.combat:GetActor(2, 2) and not p.combat:GetActor(1, 2))
	else p:StopFight() end
	local ov = p.segments:GetOverall()
	assert(ov.timeline[2][4] == 250 and ov.mergedN == 2)
	for _, data in ipairs({restored(c), restored(ov)}) do
		local healer = data:GetActor(2, "B")
		assert(healer.total == 250 and healer.totalover == 9)
		assert(healer.spells:GetSpell(10).counter == 1 and not data:GetActor(2, "Environment"))
		assert(data:GetActor(2, "A").healing_taken == 250)
		assert(data:GetActor(1, "B").friendlyfire_total == 60 and data:GetActor(1, "A").damage_taken == 60)
		assert(data.totals[1] == (data.mergedN and 100 or 0))
	end
end

print("== late damage names only the fight it belongs to ==")
do
	local p = MDM.Parser.New()
	p:SetRoster({"A"})
	p:StartFight()
	p:OnDamage{targetId = 1, amount = 100, sequenceId = 20}
	p:OnDamage{targetId = 1, amount = 30, sourceId = 99, sourceName = "Add"}
	p:StopFight()
	local old = p.combat
	p:StartFight()
	p:OnDamage{targetId = 51, targetName = "Second", amount = 8, sourceId = 1}
	p:StopFight()
	p:OnSourceUpdate("dmg", {targetId = 1, sequenceId = 20, sourceId = 98, sourceName = "Boss", isFinalEvent = true})
	local ov = p.segments:GetOverall()
	assert(old.contra == "Boss" and ov.mergedNames[2] == "Boss" and ov.mergedNames[1] == "Second")
	assert(old:GetActor(1, 1).damage_taken == 130 and ov:GetActor(1, "Boss").total == 100)
end

print("== timeout, history reset and overall reset ==")
do
	local p = MDM.Parser.New()
	p:SetRoster({"A", "B"})
	p:StartFight()
	p:OnHeal{targetId = 1, heal = 11, sequenceId = 1}
	p:OnHeal{targetId = 1, heal = 12, sequenceId = 2}
	p:StopFight()
	p:ResetFights()
	p:OnSourceUpdate("heal", {targetId = 1, sequenceId = 1, sourceId = 2, isFinalEvent = true})
	local ov = p.segments:GetOverall()
	assert(ov:GetActor(2, "B").total == 11)
	p:Tick(5001)
	p:OnSourceUpdate("heal", {targetId = 1, sequenceId = 2, sourceId = 2, isFinalEvent = true})
	assert(ov:GetActor(2, "Environment").total == 12 and ov:GetActor(2, "B").total == 11)
	p:StartFight()
	p:OnHeal{targetId = 1, heal = 99, sequenceId = 3}
	p:StopFight()
	p:ResetOverall()
	p:OnSourceUpdate("heal", {targetId = 1, sequenceId = 3, sourceId = 2, isFinalEvent = true})
	assert(not p.segments:GetOverall() and p.combat:GetActor(2, 2).total == 99)
end

print("== a miss with a barrier contributes one application in Overall ==")
do
	local p = MDM.Parser.New()
	p:SetRoster({"A"})
	p:StartFight()
	p:OnDamage{sourceId = 2, sourceName = "Enemy", targetId = 1, spellId = 100, amount = 0, isMiss = true, barrier = 120}
	p:StopFight()
	p.segments.overall = restored(p.segments:GetOverall())
	p:StartFight()
	p:OnDamage{sourceId = 2, sourceName = "Enemy", targetId = 1, spellId = 100, amount = 12}
	p:StopFight()
	local ov = restored(p.segments:GetOverall())
	local spell = ov:GetActor(1, "Enemy").spells:GetSpell(100)
	assert(spell.counter == 2 and spell.n_amt == 1 and spell.MISS == 1)
	assert(spell.bar_dmg == 120 and spell.mit_total == 120 and ov:GetActor(1, "A").totalabsorbed == 120)
end

print("== exact counters and equal totals across 320 fights ==")
do
	local p, roster = MDM.Parser.New(), {}
	for i = 1, 20 do roster[i] = "Hero" .. i end
	p:SetRoster(roster)
	for _ = 1, 320 do
		p:StartFight()
		for i = 20, 1, -1 do p:OnDamage{sourceId = i, targetId = 30, amount = 10} end
		p:StopFight()
	end
	local ov = p.segments:GetOverall()
	for _, c in ipairs({ov, restored(ov)}) do
		local rows, total = MDM.BuildMeterEntries(c, 1, 1)
		assert(#rows == 20 and total == 64000 and rows[1].name == "Hero1")
		for _, row in ipairs(rows) do
			assert(row.value == 3200 and row.actor.totalabsorbed == 0 and row.actor.damage_taken == 0)
		end
	end
end
