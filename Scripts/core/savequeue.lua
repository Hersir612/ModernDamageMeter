-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/savequeue.lua — what is saved, and when. The per-character
-- config: the main section (MDM._cfgMain), the fights and the overall (the segment store), the boss
-- journal, the death watch; what marks a section, the second timer's one quiet write a tick, a
-- fight's deferred slot, the overall's quiet write, and the read of it all at login. The
-- overall's state (dirty, how long, a fight just closed) lives here and nowhere else.

local MDM = _G.MDM

local Resolve, Perf = MDM.Resolve, MDM.Perf
local nowStamp, nowHour, spellNameOf = Resolve.nowStamp, Resolve.nowHour, Resolve.spellNameOf
local perfStep, perfCount = Perf.step, Perf.count

-- view-state + data persistence via userMods config. Uses the PER-CHARACTER config
-- (GetAvatarConfigSection) so each character/rebirth keeps its OWN meter history and settings —
-- the GlobalConfigSection is account-wide, which made all characters share one save (and the last
-- to log out overwrote it).
local function addonName() return common.GetAddonName() or "ModernDamageMeter" end
local function loadCfg() return userMods.GetAvatarConfigSection(addonName()) or {} end

-- WHEN the config is written. After any Set*ConfigSection the client writes its whole config file
-- out again — every section of every character, outside Lua — so each write is a hitch the size of
-- that file, whatever the size of the section. A click on a mode, an option, a boss in the journal
-- used to write at once (and read the main section back first); now they only mark their section,
-- and the second timer writes the marked ones when nobody is fighting: one section a tick, each
-- after it has been left alone for QUIET_TICKS. The price is the last change before a logout made
-- within those seconds. A fight's own slot also waits for a quiet tick (see onFightStop).
local QUIET_TICKS = 2
local QUIET_ORDER = {"bosses", "watch", "main", "legacyGlobal"}   -- main after the sections a migration empties it into
---@type table<string, number>
local dirty = {}
local function markDirty(name) dirty[name] = 0 end

-- The main section, as the addon last knew it: read once at setup, changed here, written from here.
-- Nothing else writes the per-character main section (LibDnD keeps the window places in the global
-- one), so there is nothing to read back before a write.
---@type table<string, any>
MDM._cfgMain = {}

-- The death watch (TetraMeter's "учёт смертей за вечер"): deaths counted per name across a whole
-- session of play, fights or not, until stopped. Lives in the per-character config, in a section
-- of its own. Stored as a LIST of {n, c}: names are kept as VALUES throughout the config (TetraMeter
-- reports a section losing tables keyed by Cyrillic strings; the client does write such keys to the
-- file, and whether it reads them back was never proven here — as values the question does not arise).
MDM._watch = {active = false, since = nil, counts = {}}
local function loadWatch(w)
	if (type(w) ~= "table") then return end
	MDM._watch.active = w.active and true or false
	MDM._watch.since = w.since
	MDM._watch.counts = {}
	for _, e in ipairs(w.list or {}) do
		if (type(e) == "table" and type(e.n) == "string" and type(e.c) == "number") then
			MDM._watch.counts[e.n] = e.c
		end
	end
end
local function watchSection()
	local list = {}
	for n, c in pairs(MDM._watch.counts) do list[#list + 1] = {n = n, c = c} end
	return {active = MDM._watch.active, since = MDM._watch.since, list = list}
end

-- The boss journal (TetraMeter's "Журнал боссов"): newest first, capped, per character. Entries
-- are plain data (MDM.BossEntry); names stay VALUES, never keys (see the death watch above).
local BOSS_LOG_MAX = 50
MDM._bosses = {}

-- every section write goes through here, so the line counts all of them
local function writeSection(name, section)
	perfCount(section)
	perfStep("writeMs", userMods.SetAvatarConfigSection, name, section)
	return true
end
-- Segment persistence (Details! keeps its segments in SavedVariables the same way): the last fights
-- and the overall survive addon reloads and relogs. Each lives in its OWN config section — see
-- MDM.NewSegmentStore in core/persist.lua for why — named after the addon so two addons cannot meet.
local segStore = MDM.NewSegmentStore({
	get = function(name) return userMods.GetAvatarConfigSection(addonName() .. "_" .. name) end,
	set = function(name, section) return writeSection(addonName() .. "_" .. name, section) end,
})
MDM._segStore = segStore
local savedLimit
local function commitLimit()
	savedLimit = MDM.PersistLimit(MDM._cfgMain.optPersistN)
	segStore:LimitFights(savedLimit)
	-- The committed limit protects a restart now. Keep the discarded stamps
	-- excluded when a later options write raises it again before cleanup.
	if (segStore.retiredSeq and segStore.retiredSeq > (tonumber(MDM._cfgMain.fightResetSeq) or 0)) then
		MDM._cfgMain.fightResetSeq = segStore.retiredSeq
	end
end

-- The overall is NOT written at a fight's end. It is the one thing here that keeps growing, and the
-- end of a fight is the worst moment to pay for it: the player has just been handed control back.
-- A fight's end only marks it dirty; the second timer writes it once things are quiet —
-- OVERALL_IDLE_SEC after the last fight closed — or, when the pulls come back to back and it never
-- gets quiet, in a gap between two fights once it has been dirty for OVERALL_MAX_SEC. There is no
-- logout event to hang a last write on, so the idle wait is kept shorter than a logout takes.
-- Counted in second-timer ticks, not read off a clock: waiting must not cost an engine call.
local OVERALL_IDLE_SEC, OVERALL_MAX_SEC = 10, 300
local OVERALL_MAX_HOURS = 6   -- a longer break since its last fight starts the overall over
local overallDirty, overallDirtyTicks, overallQuietTicks, fightJustClosed = false, 0, 0, false
local resetMessage
local function markOverallDirty()
	if (not overallDirty) then overallDirty, overallDirtyTicks, overallQuietTicks = true, 0, 0 end
end
local function saveOverallNow()
	if (not MDM.parser) then return false end
	-- spellNameOf resolves the userdata spell ids into the display names the restored fights are
	-- keyed by (a ResourceId cannot go into a config section) — see packSpells in core/pack.lua
	local saved = perfStep("saveMs", segStore.SaveOverall, segStore, MDM.parser:GetSegments():GetOverall(), spellNameOf)
	if (saved) then overallDirty = false end
	return saved
end
local function writeMain()
	local saved = writeSection(addonName(), MDM._cfgMain)
	if (saved) then
		commitLimit()
		dirty.main = nil
		if (resetMessage) then chatSay(resetMessage) end
		resetMessage = nil
	end
	return saved
end
local function persistReset(message)
	resetMessage = message or false
	return writeMain()
end
-- the marked sections (see markDirty), as they are written
local QUIET_SECTIONS = {
	bosses = function() return addonName() .. "_bosses", MDM.PackBossLog(MDM._bosses) end,
	watch = function() return addonName() .. "_watch", watchSection() end,
}
-- the account-wide section, down to what LibDnD keeps there (its keys start with "DnD"): read at
-- the moment of the write, so a window moved since setup keeps its place
local function dropLegacyGlobal()
	local section = userMods.GetGlobalConfigSection(addonName())
	if (type(section) ~= "table") then return true end
	local kept = {}
	for k, v in pairs(section) do
		if (type(k) == "string" and k:sub(1, 3) == "DnD") then kept[k] = v end
	end
	perfCount(kept)
	perfStep("writeMs", userMods.SetGlobalConfigSection, addonName(), kept)
	return true
end
-- Commit the removal in memory only after the client call returns.
local function retireMainField(field)
	local nextMain = {}
	for k, v in pairs(MDM._cfgMain) do
		if (k ~= field) then nextMain[k] = v end
	end
	if (not writeSection(addonName(), nextMain)) then return false end
	commitLimit()
	MDM._cfgMain[field] = nil
	dirty.main = nil
	return true
end
local function saveQuietSection(name)
	if (name == "main") then return writeMain() end
	if (name == "legacyGlobal") then return dropLegacyGlobal() end
	if (not writeSection(QUIET_SECTIONS[name]())) then return false end
	local legacyKey = (name == "bosses") and "bossLog" or "deathWatch"
	if (MDM._cfgMain[legacyKey] ~= nil) then
		MDM._cfgMain[legacyKey] = nil
		markDirty("main")
	end
	return true
end
-- Retain only the newest fights that can still fit on disk. A burst can
-- displace an unfinished job but never a boss journal entry or the overall.
local closeQueue = {}   -- oldest first
local function trimQueue(cap)
	while (#closeQueue > cap) do table.remove(closeQueue, 1) end
end
local function dropCloseQueue() trimQueue(0) end

local function journalChanged()
	markDirty("bosses")
	if (MDM.fights and MDM.fights.visible and MDM.fights.view == "bosses") then MDM.fights:Refresh() end
end
local function onFightStop(combat)
	if (not combat) then return end
	-- The journal displays "?" for a missing date. An unknown time needs
	-- neither a field on disk nor an extra line in the fight menu.
	local stamp = nowStamp()
	combat.wallEnd = stamp ~= "?" and stamp or nil
	local cap = MDM.PersistLimit(MDM._opt.persistN)
	if (cap > 0 and (not combat:IsEmpty() or MDM.parser:HasPendingSourceUpdates(combat))) then
		closeQueue[#closeQueue + 1] = {combat = combat}
	end
	trimQueue(cap)
	segStore.overallHour = nowHour() or segStore.overallHour
	if (not overallDirty) then overallDirty, overallDirtyTicks = true, 0 end
	overallQuietTicks, fightJustClosed = 0, true
	if (combat.isBoss and MDM.BossEntry) then
		combat._bossEntry = MDM.BossEntry(combat, combat.wallEnd)
		table.insert(MDM._bosses, 1, combat._bossEntry)
		while (#MDM._bosses > BOSS_LOG_MAX) do table.remove(MDM._bosses) end
		journalChanged()
	end
end

-- An incoming source update can rename the fight. Keep the entry open
-- in the journal and preserve the outgoing ranking captured at close.
local function onFightUpdate(combat)
	local entry = combat._bossEntry
	if (not entry) then return end
	entry.tgt = combat.contra
	journalChanged()
end

-- Prepare one slice now and another after a short delay while still idle.
-- Only the second timer publishes a finished section. It also resumes the
-- job if delayed calls are unavailable or a new fight interrupted the chain.
local function prepare(job)
	local combat = job.combat
	if (not job.pack or job.rev ~= combat.rev) then
		job.pack, job.rev, job.ms = {}, combat.rev, 0
	end
	Perf.stats.fightMs = job.ms
	local packed = perfStep("fightMs", MDM.PackCombat, combat, spellNameOf, false, job.pack)
	job.ms = Perf.stats.fightMs
	if (not packed and not job.waiting and common.DelayedCall) then
		job.waiting = common.DelayedCall(100, function()
			job.waiting = nil
			if (job ~= closeQueue[1] or fightJustClosed or not MDM.parser or MDM.parser:IsCollecting()) then return end
			if (#closeQueue > MDM.PersistLimit(MDM._opt.persistN) or MDM.parser:HasPendingSourceUpdates(combat)) then return end
			prepare(job)
		end)
	end
	return packed
end

local backgroundTurn = false
local function closeStep(job)
	backgroundTurn = true
	local packed = prepare(job)
	if (not packed) then return nil end
	if (Perf.on) then Perf.stats.saveMs = job.ms end
	local combat = job.combat
	local saved, attempted = perfStep("saveMs", segStore.SaveFight, segStore, combat, MDM._opt.persistN, spellNameOf, packed)
	if (not saved) then return "fight", false end
	table.remove(closeQueue, 1)
	if (MDM._seg.combat == combat) then MDM.Selection.saveSegment() end
	if (attempted) then return "fight", true end
	return nil
end

-- At most one section write per quiet second. Check combat before preparing
-- any slot, including one still waiting when another fight started.
local function quietTick()
	if (#closeQueue > 0) then trimQueue(MDM.PersistLimit(MDM._opt.persistN)) end
	local quiet = not fightJustClosed and MDM.parser and not MDM.parser:IsCollecting()
	fightJustClosed = false
	if (not quiet) then
		if (overallDirty) then overallDirtyTicks = overallDirtyTicks + 1 end
		return nil
	end
	if (resetMessage ~= nil) then return "main", writeMain() end
	for name in pairs(dirty) do dirty[name] = dirty[name] + 1 end
	-- Retire the old source before recycling slots that Load could restore from it.
	local job = closeQueue[1]
	local ready = job and not MDM._legacySegments and not MDM._cfgMain.dropSlots
		and not MDM.parser:HasPendingSourceUpdates(job.combat)
	if (ready) then
		-- A restart after a slot write must see the cap used for that slot.
		if (savedLimit ~= MDM.PersistLimit(MDM._cfgMain.optPersistN)) then return "main", writeMain() end
		if (not backgroundTurn) then return closeStep(job) end
	end
	-- Give other sections a turn between slot attempts, including retries.
	-- If nothing is due yet, the slot can still use this tick.
	backgroundTurn = false
	if (segStore.overallDrop) then return "overall", saveOverallNow() end
	if (overallDirty) then
		overallDirtyTicks = overallDirtyTicks + 1
		overallQuietTicks = overallQuietTicks + 1
		if (overallQuietTicks >= OVERALL_IDLE_SEC or overallDirtyTicks >= OVERALL_MAX_SEC) then
			return "overall", saveOverallNow()
		end
	end
	local moved, saved = segStore:MigrateStep(spellNameOf)
	if (moved) then return moved, saved end
	if (MDM._cfgMain.dropSlots) then return "main", retireMainField("dropSlots") end
	if (MDM._legacySegments and not segStore.overallStale) then
		saved = retireMainField("segments")
		if (saved) then MDM._legacySegments = false end
		return "main", saved
	end
	for _, name in ipairs(QUIET_ORDER) do
		if ((dirty[name] or 0) >= QUIET_TICKS) then
			saved = saveQuietSection(name)
			if (saved) then dirty[name] = nil end
			return name, saved
		end
	end
	if (ready) then return closeStep(job) end
	return nil
end
-- drop an overall whose last fight is more than OVERALL_MAX_HOURS old (at load, and at a fight's
-- start — the client can sit open overnight). Its section is not deleted on the spot: that would be
-- a rewrite of the config file at login or, worse, at the first blow of a pull. The overall is
-- marked instead, and the quiet write that follows saves what took its place (or deletes it).
local function expireOverall()
	if (not MDM.parser or not segStore:OverallExpired(nowHour(), OVERALL_MAX_HOURS)) then return end
	MDM.parser:GetSegments().overall = nil
	segStore.overallHour = nil
	overallDirty, overallDirtyTicks, overallQuietTicks = true, 0, 0
end

-- Everything the last session saved, read ONCE and without a single write: the main section (kept
-- as MDM._cfgMain from here on), the fights and the overall, the boss journal, the death watch.
-- What an older version left in an older place or form is taken as it is found and only MARKED —
-- the second timer rewrites it a section a quiet second (quietTick). Returns the main section and
-- the restored segment manager.
local function loadSaved()
	local mainCfg = loadCfg()
	MDM._cfgMain = mainCfg
	-- A section written before the fights moved into their own sections still carries them. They
	-- leave the main section only once the store has written every one of them out: until then the
	-- old copy is the only one on disk.
	local restored, legacy = segStore:Load(mainCfg.segments, {
		fightResetSeq = tonumber(mainCfg.fightResetSeq),
		persistN = mainCfg.optPersistN, dropSlots = mainCfg.dropSlots, segSeq = tonumber(mainCfg.segSeq),
		overallGeneration = tonumber(mainCfg.overallGeneration),
	})
	commitLimit()
	MDM._legacySegments = legacy
	if (segStore.overallStale) then
		-- an overall saved by an older version: brought under today's ceilings now (it used to wait
		-- for the next fight's end, and was shown and saved at its old size until then), and marked
		-- for a write in the current form
		MDM.TrimOverall(restored:GetOverall())
		overallDirty, overallDirtyTicks, overallQuietTicks = true, 0, 0
	end
	-- Before the config became per-character everything lived in the account-wide section, which
	-- LibDnD still uses for the window places. The fights left there are dead weight — nothing has
	-- read them since — in a file the client rewrites whole on every section write.
	local globalCfg = userMods.GetGlobalConfigSection(addonName())
	if (type(globalCfg) == "table" and globalCfg.segments ~= nil) then markDirty("legacyGlobal") end
	-- the boss journal and the death watch used to live in the main section too: each click on a
	-- mode wrote the whole journal out again. They move into their own sections, once.
	local bosses = userMods.GetAvatarConfigSection(addonName() .. "_bosses")
	if (type(bosses) == "table" and type(bosses.list) == "table") then
		MDM._bosses = MDM.UnpackBossLog(bosses)
		if (bosses.v ~= 2) then markDirty("bosses") end   -- written before the rows: rewritten once
		if (mainCfg.bossLog ~= nil) then mainCfg.bossLog = nil; markDirty("main") end
	elseif (type(mainCfg.bossLog) == "table") then
		MDM._bosses = mainCfg.bossLog
		markDirty("bosses")
	end
	local watch = userMods.GetAvatarConfigSection(addonName() .. "_watch")
	if (type(watch) == "table") then
		loadWatch(watch)
		if (mainCfg.deathWatch ~= nil) then mainCfg.deathWatch = nil; markDirty("main") end
	elseif (type(mainCfg.deathWatch) == "table") then
		loadWatch(mainCfg.deathWatch)
		markDirty("watch")
	end
	return mainCfg, restored
end

-- Commit the reset in the main section. The old records can be cleaned up on later ticks.
local function resetOverallData()
	local generation = (segStore.overallGeneration or 0) + 1
	segStore.overallGeneration, MDM._cfgMain.overallGeneration = generation, generation
	segStore.overallHour, segStore.overallStale, segStore.overallDrop = nil, false, true
	overallDirty, overallDirtyTicks, overallQuietTicks = false, 0, 0
end
local function resetFightsData()
	dropCloseQueue()
	MDM._cfgMain.fightResetSeq = segStore:ResetFights()
end
local function resetSegments(message)
	resetFightsData()
	resetOverallData()
	persistReset(message)
end
local function forgetOverall(message)
	resetOverallData()
	persistReset(message)
end
local function forgetFights(message)
	resetFightsData()
	persistReset(message)
end

MDM.SaveQueue = {
	addonName = addonName, loadCfg = loadCfg, markDirty = markDirty, writeSection = writeSection,
	loadWatch = loadWatch, watchSection = watchSection, loadSaved = loadSaved, segStore = segStore,
	saveOverallNow = saveOverallNow, markOverallDirty = markOverallDirty, quietTick = quietTick, expireOverall = expireOverall,
	onFightStop = onFightStop, onFightUpdate = onFightUpdate, dropCloseQueue = dropCloseQueue,
	resetSegments = resetSegments,
	forgetOverall = forgetOverall, forgetFights = forgetFights,
}
