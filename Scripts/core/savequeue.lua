-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/savequeue.lua — what is saved, and when. The per-character
-- config: the main section (MDM._cfgMain), the fights and the overall (the segment store), the boss
-- journal, the death watch; what marks a section, the second timer's one quiet write a tick, a
-- fight's close in two ticks, the overall's quiet write, and the read of it all at login. The
-- overall's state (dirty, how long, a fight just closed) lives here and nowhere else.

local MDM = _G.MDM

local Resolve, Perf = MDM.Resolve, MDM.Perf
local nowStamp, nowHour, spellNameOf = Resolve.nowStamp, Resolve.nowHour, Resolve.spellNameOf
local perfStep, perfCount = Perf.step, Perf.count

-- view-state + data persistence via userMods config. Uses the PER-CHARACTER config
-- (GetAvatarConfigSection) so each character/rebirth keeps its OWN meter history and settings —
-- the GlobalConfigSection is account-wide, which made all characters share one save (and the last
-- to log out overwrote it). safeCall-guarded so it's a no-op headless (no config API there).
local function addonName() return safeCall(common.GetAddonName) or "ModernDamageMeter" end
local function loadCfg() return safeCall(userMods.GetAvatarConfigSection, addonName()) or {} end

-- WHEN the config is written. After any Set*ConfigSection the client writes its whole config file
-- out again — every section of every character, outside Lua — so each write is a hitch the size of
-- that file, whatever the size of the section. A click on a mode, an option, a boss in the journal
-- used to write at once (and read the main section back first); now they only mark their section,
-- and the second timer writes the marked ones when nobody is fighting: one section a tick, each
-- after it has been left alone for QUIET_TICKS. The price is the last change before a logout made
-- within those seconds. Only a fight's own slot is written at its end (see onFightStop).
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
	return perfStep("writeMs", pcall, userMods.SetAvatarConfigSection, name, section) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end
-- Segment persistence (Details! keeps its segments in SavedVariables the same way): the last fights
-- and the overall survive addon reloads and relogs. Each lives in its OWN config section — see
-- MDM.NewSegmentStore in core/persist.lua for why — named after the addon so two addons cannot meet.
local segStore = MDM.NewSegmentStore({
	get = function(name) return safeCall(userMods.GetAvatarConfigSection, addonName() .. "_" .. name) end,
	set = function(name, section) return writeSection(addonName() .. "_" .. name, section) end,
})
MDM._segStore = segStore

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
	local read, section = pcall(userMods.GetGlobalConfigSection, addonName()) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	if (not read) then return false end
	if (type(section) ~= "table") then return true end
	local kept = {}
	for k, v in pairs(section) do
		if (type(k) == "string" and k:sub(1, 3) == "DnD") then kept[k] = v end
	end
	perfCount(kept)
	return perfStep("writeMs", pcall, userMods.SetGlobalConfigSection, addonName(), kept) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end
-- On failure keep the old field so a reset can still write the main section safely.
local function retireMainField(field)
	local old = MDM._cfgMain[field]
	MDM._cfgMain[field] = nil
	if (writeMain()) then return true end
	MDM._cfgMain[field] = old
	return false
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
-- Once per second-timer tick, after the parser's own: AT MOST ONE section is written, and none
-- while a fight is on or in the tick that closed one. The overall goes first (it has waited the
-- longest), then a section an older version left to be rewritten, then the marked ones. Returns
-- the name of what was written, for /mdm perf.
local function quietTick()
	if (overallDirty) then overallDirtyTicks = overallDirtyTicks + 1 end
	if (fightJustClosed) then fightJustClosed = false return nil end
	if (not MDM.parser or MDM.parser:IsCollecting()) then return nil end
	if (resetMessage ~= nil) then return "main", writeMain() end
	if (segStore.overallDrop) then return "overall", saveOverallNow() end
	if (overallDirty) then
		overallQuietTicks = overallQuietTicks + 1
		if (overallQuietTicks >= OVERALL_IDLE_SEC or overallDirtyTicks >= OVERALL_MAX_SEC) then
			return "overall", saveOverallNow()
		end
	end
	for name in pairs(dirty) do dirty[name] = dirty[name] + 1 end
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

-- Queue the journal entry and fight slot once the parser has merged the fight into the overall.
-- A later tick packs and writes the slot to spread the cost of closing a fight. The overall
-- still waits for the quiet write above.
local closeQueue = {}   -- fights closed and not yet written, oldest first
local function onFightStop(combat)
	if (not combat) then return end
	combat.wallEnd = nowStamp()   -- when it ended, by the wall clock: the segment menu shows it
	closeQueue[#closeQueue + 1] = combat
	segStore.overallHour = nowHour() or segStore.overallHour
	if (not overallDirty) then overallDirty, overallDirtyTicks = true, 0 end
	overallQuietTicks, fightJustClosed = 0, true
end
-- Write a closed fight on a later tick, once its combat event updates have settled.
local function closeStep()
	if (fightJustClosed) then return nil end
	local combat = closeQueue[1]
	if (not combat) then return nil end
	-- Retire the old source before recycling slots that Load could restore from it.
	if (resetMessage ~= nil or MDM._legacySegments or MDM._cfgMain.dropSlots) then return nil end
	if (MDM.parser:HasPendingSourceUpdates(combat)) then return nil end
	local saved, attempted = perfStep("saveMs", segStore.SaveFight, segStore, combat, MDM._opt.persistN, spellNameOf)
	if (not saved) then return "fight", false end
	table.remove(closeQueue, 1)
	local isBoss = combat.isBoss and MDM.BossEntry
	if (isBoss) then
		table.insert(MDM._bosses, 1, MDM.BossEntry(combat, combat.wallEnd or nowStamp()))
		while (#MDM._bosses > BOSS_LOG_MAX) do table.remove(MDM._bosses) end
		markDirty("bosses")
	end
	if (isBoss and MDM.fights and MDM.fights.visible) then MDM.fights:Refresh() end
	if (attempted) then return "fight", true end
	return nil
end
-- the fights waiting for their slot are gone with the data they belonged to
local function dropCloseQueue()
	for i = #closeQueue, 1, -1 do closeQueue[i] = nil end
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
		overallGeneration = tonumber(mainCfg.overallGeneration),
	})
	MDM._legacySegments = legacy
	-- Older resets marked slot numbers; honor that marker until cleanup finishes.
	if (type(mainCfg.dropSlots) == "table") then segStore:DropSlots(mainCfg.dropSlots, restored) end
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
	local globalCfg = safeCall(userMods.GetGlobalConfigSection, addonName())
	if (type(globalCfg) == "table" and globalCfg.segments ~= nil) then markDirty("legacyGlobal") end
	-- the boss journal and the death watch used to live in the main section too: each click on a
	-- mode wrote the whole journal out again. They move into their own sections, once.
	local bosses = safeCall(userMods.GetAvatarConfigSection, addonName() .. "_bosses")
	if (type(bosses) == "table" and type(bosses.list) == "table") then
		MDM._bosses = MDM.UnpackBossLog(bosses)
		if (bosses.v ~= 2) then markDirty("bosses") end   -- written before the rows: rewritten once
		if (mainCfg.bossLog ~= nil) then mainCfg.bossLog = nil; markDirty("main") end
	elseif (type(mainCfg.bossLog) == "table") then
		MDM._bosses = mainCfg.bossLog
		markDirty("bosses")
	end
	local watch = safeCall(userMods.GetAvatarConfigSection, addonName() .. "_watch")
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
	onFightStop = onFightStop, closeStep = closeStep, dropCloseQueue = dropCloseQueue,
	resetSegments = resetSegments,
	forgetOverall = forgetOverall, forgetFights = forgetFights,
}
