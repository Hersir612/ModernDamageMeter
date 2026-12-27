-- SPDX-License-Identifier: GPL-3.0-or-later
-- Sessions share only copies of the config sections. Each login recreates
-- the store, dirty flags, parser, options and selection as Init does.
local boot = require("tests.boot")
boot.load{upto = "Scripts/core/perfstat.lua", skip = {["Scripts/Esc.lua"] = true}}
local MDM = _G.MDM
local disk, writes, delayed, checks = {}, {}, {}, 0
_G.common = {GetAddonName = function() return "MDM" end}
_G.userMods = {
	GetGlobalConfigSection = function() end,
	GetAvatarConfigSection = function(name) return MDM.PackValue(disk[name]) end,
	SetAvatarConfigSection = function(name, section)
		writes[#writes + 1] = name
		disk[name] = MDM.PackValue(section)
	end,
}
local function eq(label, got, want)
	checks = checks + 1
	assert(got == want, label .. ": got " .. tostring(got) .. ", expected " .. tostring(want))
end
local function login()
	writes, delayed, MDM.parser = {}, {}, nil
	boot.load{from = "Scripts/core/savequeue.lua", upto = "Scripts/core/selection.lua"}
	local cfg, mgr = MDM.SaveQueue.loadSaved()
	MDM.Settings.loadOptions()
	MDM.parser = MDM.Parser.New({avatarId = 1, segments = mgr, onFightStop = MDM.SaveQueue.onFightStop,
		onFightUpdate = MDM.SaveQueue.onFightUpdate})
	MDM.Settings.applyOptions()
	MDM.parser:SetRoster({[1] = "Hero"})
	MDM.Selection.restoreSegment(cfg)
	eq("no writes at login", #writes, 0)
	return mgr
end
local function pull(amount)
	local p = MDM.parser
	p:StartFight()
	p:OnDamage({sourceId = 1, targetId = 99, amount = amount, spellId = 101})
	p:StopFight()
	return p:GetCombat()
end
local function tick(n)
	for _ = 1, n do
		local before = #writes
		MDM.SaveQueue.quietTick()
		assert(#writes <= before + 1, "more than one section per quiet tick")
	end
end

print("== a pinned fight survives rotation, two logins and a slot retry ==")
login()
local pinned = pull(100)
pull(200)
MDM.SelectSegmentIndex(1)
MDM.Selection.saveView()
eq("pending pin has no stamp", MDM._cfgMain.segSeq, nil)
tick(1)
local write = userMods.SetAvatarConfigSection
userMods.SetAvatarConfigSection = function() error("slot rejected") end
eq("the slot write failed", pcall(tick, 1), false)
eq("the pin is still pending", pinned.seq, nil)
userMods.SetAvatarConfigSection = write
tick(6)
eq("the selected fight was stamped first", pinned.seq, 1)
eq("an unavailable clock leaves out the date", disk.MDM_fight1.we, nil)
eq("the pin has the same stamp on disk", disk.MDM.segSeq, pinned.seq)
eq("no index on disk", disk.MDM.segIndex, nil)
login()
eq("after login 1", MDM.Selection.activeCombat().totals[1], 100)
pull(300)
tick(5)
local mgr = login()
eq("after login 2", MDM.Selection.activeCombat().totals[1], 100)
eq("the newest fight is different", mgr:GetSegment(1).totals[1], 300)
disk.MDM.segIndex, disk.MDM.segSeq = 3, nil
login()
tick(2)
eq("legacy index converted to the restored stamp", disk.MDM.segSeq, 1)
eq("legacy index retired", disk.MDM.segIndex, nil)

print("== restart before cleanup, with and without a fight on the new limit ==")
pull(400)
tick(3)
MDM._opt.persistN = 2
MDM.Settings.saveOptions()
pull(500)
tick(3)
eq("limit saved before recycling a slot", disk.MDM.optPersistN, 2)
eq("oldest slot still on disk", disk.MDM_fight1.seq, 1)
mgr = login()
eq("only two restored", mgr:GetSegmentCount(), 2)
eq("both excess slots queued", #MDM._segStore:PendingDrops(), 2)
eq("expired pin falls back to current", MDM._seg.kind, "current")
eq("current after the pin expired", MDM.Selection.activeCombat().totals[1], 500)
eq("second newest retained", mgr:GetSegment(2).totals[1], 400)
tick(6)
eq("expired pin cleared on disk", disk.MDM.segSeq, nil)
MDM._opt.persistN = 0
MDM.Settings.saveOptions()
tick(2)
mgr = login()
eq("nothing restored with limit zero", mgr:GetSegmentCount(), 0)
eq("restart resumes the remaining cleanup", #MDM._segStore:PendingDrops(), 2)
tick(3)
eq("cleanup complete", MDM._segStore:HasWork(), false)

print("== a late boss name reaches the journal even when no history is saved ==")
MDM.parser:SetClock(0)
MDM.parser:StartFight()
MDM.parser:SetClock(MDM.BOSS_MIN_SEC * 1000)
MDM.parser:OnDamage({targetId = 1, amount = 100, sequenceId = 50})
MDM.parser:StopFight()
local boss = MDM._bosses[1]
tick(3)
eq("the journal was written independently", #disk.MDM_bosses.list, 1)
eq("no invented date in the journal", disk.MDM_bosses.list[1].when, nil)
MDM.parser:OnSourceUpdate("dmg", {targetId = 1, sequenceId = 50, sourceId = 7, sourceName = "Dragon", isFinalEvent = true})
tick(3)
eq("the journal selection was preserved", MDM._bosses[1], boss)
eq("the saved title was updated", MDM.UnpackBossLog(disk.MDM_bosses)[1].tgt, "Dragon")
eq("still no slot", #MDM._segStore.order, 0)

print("== increasing the cap before deferred cleanup cannot revive dropped slots ==")
disk = {}
login()
for i = 1, 5 do pull(i * 100) end
tick(8)
MDM._opt.persistN = 2
MDM.Settings.saveOptions()
tick(2)
eq("the smaller limit reached disk", disk.MDM.optPersistN, 2)
eq("old slots are still physically present", disk.MDM_fight1.seq, 1)
login()
MDM._opt.persistN = 5
MDM.Settings.saveOptions()
pull(600)
tick(3)
eq("the larger limit reached disk", disk.MDM.optPersistN, 5)
mgr = login()
eq("old slots did not come back", mgr:GetSegmentCount(), 3)
eq("oldest retained", mgr:GetSegment(3).totals[1], 400)

print("== a zero-amount hit still waiting for its source can become a nonempty fight ==")
disk = {}
login()
MDM.parser:StartFight()
MDM.parser:OnDamage({targetId = 1, sequenceId = 3, amount = 0, isMiss = true, spellId = 88})
MDM.parser:StopFight()
tick(4)
eq("no slot before the source update", disk.MDM_fight1, nil)
MDM.parser:OnSourceUpdate("dmg", {targetId = 1, sequenceId = 3, sourceId = 99, sourceName = "Wolf", isFinalEvent = true})
tick(2)
local miss = login():GetSegment(1)
eq("the miss was saved with the resolved source", miss and miss:GetActor(1, "Wolf").spells:GetSpell(88).MISS, 1)

print("== a burst keeps only the last nonempty fights, in order, and all boss results ==")
disk = {MDM = {optPersistN = 2}}
login()
MDM.parser.qualityResolver = function() return MDM.BOSS_RANK_MIN end
common.GetLocalDateTime = function() return {d = 8, m = 10, h = 21, min = 40} end
for i = 1, 12 do pull(100 * i) end
common.GetLocalDateTime = nil
MDM.parser:StartFight()
tick(4)
eq("no writes during the next fight", #writes, 0)
eq("bosses already in memory", #MDM._bosses, 12)
MDM.parser:StopFight()   -- empty, must not push another fight off the queue
tick(8)
eq("only two slots written", MDM._segStore.seq, 2)
eq("first retained fight", MDM.RestoreCombat(disk.MDM_fight1).totals[1], 1100)
eq("second retained fight", MDM.RestoreCombat(disk.MDM_fight2).totals[1], 1200)
mgr = login()
eq("newest first on reload", mgr:GetSegment(1).totals[1], 1200)
eq("all boss results on disk", #MDM._bosses, 12)
eq("the journal keeps the original close date", MDM._bosses[1].when, "08.10 21:40")
eq("the fight keeps the same close date", mgr:GetSegment(1).wallEnd, "08.10 21:40")
eq("first pull is still in the journal", MDM._bosses[12].top[1].a, 100)

print("== a blocked slot cannot hold up the journal, death watch, options or overall ==")
disk = {MDM = {optPersistN = 10}}
login()
MDM.parser.qualityResolver = function() return MDM.BOSS_RANK_MIN end
for i = 1, 10 do pull(i * 100) end
MDM._watch.counts.Hero = 2
MDM.SaveQueue.markDirty("watch")
MDM._opt.showMe = false
MDM.Settings.saveOptions()
local retries = 0
userMods.SetAvatarConfigSection = function(name, section)
	if (name:match("_fight%d+$")) then
		eq("all retries target the same first slot", name, "MDM_fight1")
		retries = retries + 1
		error("slot rejected")
	end
	write(name, section)
end
for _ = 1, 20 do
	local ok, err = pcall(tick, 1)
	if (not ok) then assert(tostring(err):match("slot rejected"), err) end
end
assert(retries > 1)
eq("no stamp after failed slot attempts", MDM._segStore.seq, 0)
eq("journal was still written", #disk.MDM_bosses.list, 10)
eq("watch was still written", disk.MDM_watch.list[1].c, 2)
eq("options were still written", disk.MDM.optShowMe, false)
eq("overall was still written", MDM.RestoreCombat(disk.MDM_overall.combat).totals[1], 5500)
userMods.SetAvatarConfigSection = write
tick(12)
mgr = login()
eq("retry saved every queued fight", mgr:GetSegmentCount(), 10)
for i = 1, 10 do eq("retry order " .. i, mgr:GetSegment(i).totals[1], (11 - i) * 100) end
eq("no duplicate boss entries after retries", #MDM._bosses, 10)

print("== a large fight pauses between slices and only the timer can publish it ==")
local slices = 0
local pack = MDM.PackCombat
MDM.PackCombat = function(...)
	slices = slices + 1
	return pack(...)
end
common.DelayedCall = function(_, fn)
	delayed[#delayed + 1] = fn
	return #delayed
end
local function resume()
	local before = #writes
	table.remove(delayed, 1)()
	assert(#writes == before, "a delayed call wrote a section")
end
local function raid()
	local p, roster = MDM.parser, {}
	for i = 1, 24 do roster[i] = "Player" .. i end
	p:SetRoster(roster)
	p:SetClock(0)
	p:StartFight()
	for s = 0, 599 do
		p:SetClock(s * 1000)
		for i = 1, 24 do
			p:OnDamage({sourceId = i, targetId = 99, amount = 100 + s + i, spellId = 300 + s % 12})
		end
	end
	p:StopFight()
	return p:GetCombat()
end
disk = {}
login()
local large = raid()
MDM.parser:StartFight()
tick(4)
eq("no pack calls in combat", slices, 0)
MDM.parser:StopFight()
tick(2)
eq("one slice", slices, 1)
eq("a continuation is scheduled", #delayed, 1)
eq("no partial slot", disk.MDM_fight1, nil)
MDM.parser:StartFight()
resume()
tick(2)
eq("a queued continuation pauses in combat", slices, 1)
MDM.parser:StopFight()
tick(3)
while (#delayed > 0) do
	assert(slices < 32, "the encoder did not finish")
	resume()
end
eq("only the timer may publish the complete slot", disk.MDM_fight1, nil)
tick(1)
local saved = MDM.RestoreCombat(disk.MDM_fight1)
eq("all actors survived", #saved[1]._ActorTable, #large[1]._ActorTable)
eq("all amounts survived", saved.totals[1], large.totals[1])
local direct = pack(large, MDM.Resolve.spellNameOf)
local function same(a, b)
	if (type(a) ~= "table" or type(b) ~= "table") then return a == b end
	for k, v in pairs(a) do if (not same(v, b[k])) then return false end end
	for k in pairs(b) do if (a[k] == nil) then return false end end
	return true
end
direct.seq = 1
eq("identical to a synchronous pack", same(disk.MDM_fight1, direct), true)
raid()
tick(2)
MDM.parser:ResetFights()
MDM.SaveQueue.forgetFights()
local before = slices
resume()
eq("reset discards a pending continuation", slices, before)
tick(6)
eq("no stale slot after reset", disk.MDM_fight1, nil)
eq("no second slot after reset", disk.MDM_fight2, nil)
eq("both boss entries survived reset", #disk.MDM_bosses.list, 2)
boot.done(checks, 0)
