-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/persist.lua
-- Segment persistence (Details! keeps its segments in SavedVariables; Allods gives us
-- userMods.{Get,Set}AvatarConfigSection — Init writes the PER-CHARACTER section, so each
-- character keeps its own history). Combats are method-bearing object graphs — actors carry a
-- metatable, spell containers carry a creation function — so packing strips everything non-data
-- and restoring rebuilds live objects through the real class constructors.
--
-- A config section holds string/number/boolean keys and plain values only. Two engine identities
-- therefore cannot travel as themselves, and both become NAMES on the way out:
--   * actor serials (unit ids) are dropped — session-scoped ObjectId userdata, meaningless after a
--     reload. Restored actors are keyed by name, which is also how Merge keys the overall (the
--     Details! actor identity).
--   * spell ids (ResourceId userdata) are resolved to the ability's display name when the fight is
--     packed. Restored ability rows therefore read correctly but carry no icon, since an engine
--     texture cannot be resolved back from a name.
--
-- This file: what a section weighs on disk, the reader of the form older versions wrote, and the
-- segment store (which section holds what, and when it is written). The form a fight is saved in
-- today is core/pack.lua.

local MDM = _G.MDM

-- deep copy keeping only data: functions/userdata/threads (and such keys) are dropped,
-- metatables are not carried over. `skip` names top-level keys the caller handles itself.
local function packValue(v, skip)
	local t = type(v)
	if (t == "function" or t == "userdata" or t == "thread") then return nil end
	if (t ~= "table") then return v end
	local out = {}
	for k, vv in pairs(v) do
		local kt = type(k)
		if ((kt == "string" or kt == "number" or kt == "boolean") and not (skip and skip[k])) then
			local pv = packValue(vv)
			if (pv ~= nil) then out[k] = pv end
		end
	end
	return out
end
MDM.PackValue = packValue

--------------------------------------------------------------------------------
-- what a section weighs on disk
--------------------------------------------------------------------------------
-- The client keeps every section of every character in ONE text file and writes the whole file out
-- again after any Set*ConfigSection — outside Lua, where no clock of ours can see it. So what a
-- section costs is its BYTES in that file, and the file's format is plain enough to count them here:
--   a leaf is one line     <indent>key=value\r\n      value: a number, true/false, or l"text"
--   a table is two         <indent>t_b key\r\n ... <indent>t_e key\r\n     (the key written twice)
--   its integer keys sit one level deeper, inside   i_k_b key ... i_k_e key
-- and the indent is one space per level. Depth is where the bytes go: at the eighth level, where a
-- character's section starts, a line like `c_amt=0` is two thirds indentation.
local SECTION_DEPTH = 8
local function leafBytes(v)
	local t = type(v)
	if (t == "string") then return #v + 3 end
	if (t == "boolean") then return v and 4 or 5 end
	if (t ~= "number") then return 0 end
	-- whole numbers are written out in full; anything with a fraction gets six significant digits
	if (v == math.floor(v) and v > -1e15 and v < 1e15) then return #string.format("%.0f", v) end
	return #string.format("%.6g", v)
end
local function nodeBytes(v, depth, keyLen)
	if (type(v) ~= "table") then return depth + keyLen + 1 + leafBytes(v) + 2 end
	local n = 2 * (depth + 4 + keyLen + 2)
	local hasIndex = false
	for k, vv in pairs(v) do
		if (type(k) == "number") then
			hasIndex = true
			n = n + nodeBytes(vv, depth + 2, #string.format("%.0f", k))
		else
			n = n + nodeBytes(vv, depth + 1, #tostring(k))
		end
	end
	if (hasIndex) then n = n + 2 * (depth + 1 + 6 + keyLen + 2) end
	return n
end
-- the bytes a section's contents take in the file (nil = a deleted section = none)
function MDM.CfgBytes(section)
	if (type(section) ~= "table") then return 0 end
	-- the section's own wrapper lines are there whether it is empty or not
	return nodeBytes(section, SECTION_DEPTH - 1, 4) - 2 * (SECTION_DEPTH - 1 + 4 + 4 + 2)
end

--------------------------------------------------------------------------------
-- the form before the rows: every record a table of named fields
--------------------------------------------------------------------------------
-- A name key written before the school became part of it (MDM.SpellKey) is plain "Strike". A live
-- fight now keys the same id-less ability "Strike|ENUM_SubElement_FIRE", and the overall merges by
-- key — so a restored overall would carry the ability twice, its total split between two rows that
-- both read "Strike". Re-key such a spell by the school it recorded; one without a school (a
-- name-keyed heal, "Fall") keeps its key, which is exactly what a live fight uses for it too.
local function migrateSpellKey(key, spell)
	if (type(key) ~= "string" or type(spell) ~= "table" or type(spell.school) ~= "string") then return key end
	if (key:find(MDM.SPELL_KEY_SEP, 1, true)) then return key end
	return MDM.SpellKey(key, spell.school)
end

-- plain data table -> live combat (real constructors: metatables, containers). Reads the
-- current form (core/pack.lua) and the one before it — named fields under `containers`: what an
-- older version saved is shown as it was and rewritten when its turn comes (the segment store).
local function isPackedCombat(packed)
	return type(packed) == "table" and (type(packed.c) == "table" or type(packed.containers) == "table")
end
function MDM.RestoreCombat(packed)
	if (not isPackedCombat(packed)) then return nil end
	if (type(packed.c) == "table") then return MDM.RestoreRows(packed) end
	local combat = MDM:NewCombat(false)
	combat.start_time = packed.start_time or 0
	combat.end_time = packed.end_time
	combat.contra = packed.contra
	combat.isBoss = packed.isBoss
	combat.maxQuality = packed.maxQuality
	-- NewCombat stamps a fresh counter off the session-global sequence; the packed fight already
	-- has its own identity, so keep it (it is what a segment is labelled/compared by)
	if (packed.combat_counter) then combat.combat_counter = packed.combat_counter end
	if (type(packed.totals) == "table") then combat.totals = packed.totals end
	if (type(packed.timeline) == "table") then combat.timeline = packed.timeline end
	combat.timelineStep = packed.timelineStep
	if (type(packed.buff_uptime) == "table") then combat.buff_uptime = packed.buff_uptime end
	for attr = 1, 4 do
		local container = combat[attr]
		for _, pa in ipairs(packed.containers[attr] or {}) do
			if (type(pa) == "table" and pa.nome) then
				-- a fresh actor from the real class constructor, then the packed data over
				-- it (the live spell containers are kept aside and re-attached)
				local actor = container.funcao_de_criacao(nil, nil, pa.nome)
				local spells = actor.spells
				local avoidable = actor.avoidable_damage_spells
				for k, v in pairs(pa) do
					if (k ~= "spells_packed") then actor[k] = v end
				end
				actor.spells = spells
				actor.avoidable_damage_spells = avoidable
				if (spells and type(pa.spells_packed) == "table") then
					for id, sp in pairs(pa.spells_packed) do
						-- {k, v} entries are the list form; a bare table under its own key is a
						-- section written by a still older version (spell tables are plain by design)
						local key, spell = id, sp
						if (type(sp) == "table" and sp.k ~= nil and type(sp.v) == "table") then
							key, spell = sp.k, sp.v
						end
						spells._ActorTable[migrateSpellKey(key, spell)] = spell
					end
				end
				container:AppendActor(actor)
			end
		end
	end
	return combat
end

-- segment manager -> plain data (the last maxFights fights + the overall), all in one table. This
-- is the layout a config written before the segment store (below) holds; the addon no longer writes
-- it, Load takes it over once, and the tests use it as that fixture.
function MDM.PackSegments(segments, maxFights, spellNameOf)
	local packed = {v = 1, fights = {}}
	-- `or 5` only fires on nil: ZERO is a real value here (the option's minimum is 0 = "keep no
	-- fights"), and zero is truthy in Lua, so the old `maxFights or 5` kept it — but the limit was
	-- checked only INSIDE the history loop, after `current` had already been packed. A cap of 0
	-- therefore still saved one fight. Resolve the cap first, then honour it from the first fight on.
	local cap = tonumber(maxFights) or 5
	-- the just-finished fight is still `current` (rotation into history happens on the
	-- NEXT fight start) — it is the most recent one, so it packs first
	local cur = segments:GetCurrent()
	if (#packed.fights < cap and cur and not (cur.IsEmpty and cur:IsEmpty())) then
		packed.fights[#packed.fights + 1] = MDM.PackCombat(cur, spellNameOf)
	end
	for i = 1, segments:GetSegmentCount() do
		if (#packed.fights >= cap) then break end
		packed.fights[#packed.fights + 1] = MDM.PackCombat(segments:GetSegment(i), spellNameOf)
	end
	packed.overall = MDM.PackCombat(segments:GetOverall(), spellNameOf)
	return packed
end

-- plain data -> a segment manager pre-seeded with restored history + overall (current
-- stays nil until the first live fight rotates one in)
function MDM.RestoreSegments(packed, opts)
	local mgr = MDM.NewSegmentManager(opts)
	if (type(packed) == "table") then
		for _, pf in ipairs(packed.fights or {}) do
			local combat = MDM.RestoreCombat(pf)
			if (combat) then mgr.segments[#mgr.segments + 1] = combat end
		end
		mgr.overall = MDM.RestoreCombat(packed.overall)
	end
	return mgr
end

--------------------------------------------------------------------------------
-- the segment store: one config section per thing that changes on its own
--------------------------------------------------------------------------------
-- Everything used to live in ONE section — the options, the boss journal, the death watch, the
-- last fights and the overall — and a section is read and written whole. So the end of every fight
-- read all of it back, packed every saved fight again although a finished fight never changes, and
-- wrote all of it out; flipping an option or switching the mode dragged the fights along too.
--
-- The store splits it by lifetime:
--   fight<slot>   ONE finished fight, written once when it ends and never touched again
--   overall       the cumulative segment, with the hour its last fight ended
-- A fight's end costs that fight and NOTHING else — one section write. That matters more than its
-- size: the client writes its whole config file out again after every section write, so two
-- sections at a fight's end were two rewrites of the file. There used to be a third section, an
-- index of the slots (newest first); the order now travels in the fights themselves, each stamped
-- with `seq`, a number that only grows. Slots are a ring: the fight that falls off the end of the
-- cap gives its slot to the new one, so nothing is deleted on the way.
--
-- What an older version left behind is taken over as it is found (Load) and rewritten a section at
-- a time when nothing else is going on (MigrateStep): fights without a `seq` or in an older form,
-- the index section, a slot nothing points at, the single section of the oldest layout.
--
-- io.get(name) -> table or nil, io.set(name, table or nil): the two config calls, with the names
-- already made the addon's own (Init); nil deletes a section. A false result means the
-- write failed and the store must retain the work for retry.
MDM.FIGHT_SLOTS = 10   -- the Saved fights option goes up to this

function MDM.PersistLimit(value)
	return math.max(0, math.min(math.floor(tonumber(value) or 5), MDM.FIGHT_SLOTS))
end

function MDM.NewSegmentStore(io)
	local store = {
		order = {},        -- slots of the saved fights, newest first
		seq = 0,           -- the newest fight's stamp
		seqOf = {},        -- [slot] = its fight's stamp
		onDisk = {},       -- [slot] = true: a section exists under that name
		stale = {},        -- [slot] = the live combat of a fight still to be rewritten (MigrateStep)
		orphans = {},      -- slots holding a section nothing orders: to be deleted (one per quiet tick)
		legacyIndex = false,   -- the index section of the previous layout is still there
		overallStale = false,  -- the overall was read in an older form: the caller marks it for a write
	}

	local function freeSlot()
		for slot = 1, MDM.FIGHT_SLOTS do
			if (store.seqOf[slot] == nil) then return slot end
		end
		return nil
	end
	local function writeFight(slot, combat, seq, spellNameOf, prepared)
		local packed = prepared or MDM.PackCombat(combat, spellNameOf)
		packed.seq = seq
		if (io.set("fight" .. slot, packed) == false) then return false end
		store.onDisk[slot] = true
		store.stale[slot] = nil
		for i = #store.orphans, 1, -1 do
			if (store.orphans[i] == slot) then table.remove(store.orphans, i) end
		end
		return true
	end
	-- A fight leaves its slot: the section on disk is NOT deleted here — a deletion is a section
	-- write, and the client rewrites its whole config file after each; a Reset dropped ten slots and
	-- the overall in one tick, eleven rewrites back to back. The slot joins the orphans instead, and
	-- MigrateStep removes one per quiet tick (a slot given to a new fight before its turn is simply
	-- written over: writeFight takes it off the list).
	local function dropFight(slot)
		if (store.onDisk[slot]) then
			local orphaned = false
			for _, s in ipairs(store.orphans) do if (s == slot) then orphaned = true end end
			if (not orphaned) then store.orphans[#store.orphans + 1] = slot end
		end
		store.stale[slot], store.seqOf[slot] = nil, nil
	end
	-- A smaller limit can be committed before any of the excess slots have been
	-- deleted. Rebuild that same cleanup queue on every login.
	function store:LimitFights(cap)
		cap = MDM.PersistLimit(cap)
		-- An increase before cleanup must not bring these slots back. Keep the
		-- highest discarded stamp for the next write of the main section.
		local excess = self.order[cap + 1]
		if (excess) then self.retiredSeq = self.seqOf[excess] end
		while (#self.order > cap) do dropFight(table.remove(self.order)) end
	end

	-- The oldest layout reserved slot i and sequence n - i + 1 when it began to migrate.
	-- Finish copying any missing slots after a restart. A separate section wins for its slot.
	function store:Load(legacy, opts)
		local mgr = MDM.NewSegmentManager(opts)
		local cutoff = (opts and opts.fightResetSeq) or 0
		-- An expired pin may be the only trace of a deleted slot. Do not assign
		-- its identity to another fight before the main section is updated.
		self.seq = math.max(cutoff, (opts and opts.segSeq) or 0)
		self.overallGeneration = (opts and opts.overallGeneration) or 0
		-- the previous layout's index: slots newest first. It orders the fights that carry no stamp.
		local index = io.get("fights")
		local rank = {}
		if (type(index) == "table" and type(index.order) == "table") then
			self.legacyIndex = true
			local n = #index.order
			for p, slot in ipairs(index.order) do rank[slot] = n - p + 1 end
		end
		local found, foundBySlot = {}, {}
		local function candidate(slot, seq, section, stale)
			local record = {slot = slot, seq = seq, section = section, stale = stale}
			found[#found + 1], foundBySlot[slot] = record, record
		end
		for slot = 1, MDM.FIGHT_SLOTS do
			local section = io.get("fight" .. slot)
			if (type(section) == "table") then
				self.onDisk[slot] = true
				local seq = section.seq or rank[slot]
				if (type(seq) == "number") then self.seq = math.max(self.seq, seq) end
				if (type(seq) == "number" and seq > cutoff and isPackedCombat(section)) then
					candidate(slot, seq, section, section.seq == nil or section.v ~= MDM.PACK_VERSION)
				else
					self.orphans[#self.orphans + 1] = slot
				end
			end
		end
		local hasLegacy = type(legacy) == "table" and not self.legacyIndex
		if (hasLegacy and type(legacy.fights) == "table") then
			local n = math.min(#legacy.fights, MDM.FIGHT_SLOTS)
			for slot = 1, n do
				local seq = n - slot + 1
				if (seq > cutoff and not foundBySlot[slot] and isPackedCombat(legacy.fights[slot])) then
					candidate(slot, seq, legacy.fights[slot], true)
				end
			end
		end
		table.sort(found, function(a, b) return a.seq > b.seq end)
		for i, f in ipairs(found) do
			self.order[i] = f.slot
			self.seqOf[f.slot] = f.seq
			if (f.seq > self.seq) then self.seq = f.seq end
		end
		-- Older reset markers list slots to skip. Apply them before counting
		-- the newest fights, otherwise a deleted slot could displace a valid one.
		if (opts and type(opts.dropSlots) == "table") then self:DropSlots(opts.dropSlots) end
		self:LimitFights(opts and opts.persistN)
		-- Skip reconstruction of graphs and actors for slots awaiting removal.
		for i, slot in ipairs(self.order) do
			local record = foundBySlot[slot]
			local combat = MDM.RestoreCombat(record.section)
			combat.seq = record.seq
			mgr.segments[i] = combat
			if (record.stale) then self.stale[slot] = combat end
		end
		local overall = io.get("overall")
		if (type(overall) == "table") then
			if ((overall.generation or 0) == self.overallGeneration) then
				self.overallStale = type(overall.combat) == "table" and overall.combat.v ~= MDM.PACK_VERSION
				mgr.overall = MDM.RestoreCombat(overall.combat)
				self.overallHour = overall.hour
			else
				self.overallDrop = true
			end
		end
		if (not mgr.overall and hasLegacy and self.overallGeneration == 0) then
			mgr.overall = MDM.RestoreCombat(legacy.overall)
			self.overallHour = nil
			self.overallStale = mgr.overall ~= nil
		end
		return mgr, hasLegacy
	end

	-- is anything still waiting to be rewritten or removed (an older version's leftovers, a reset's)?
	function store:HasWork()
		return next(self.stale) ~= nil or #self.orphans > 0 or self.legacyIndex
	end
	-- The slots whose sections wait to be deleted.
	function store:PendingDrops()
		local out = {}
		for i, slot in ipairs(self.orphans) do out[i] = slot end
		return out
	end
	-- Compatibility with an older reset marker, which identified records by slot instead of stamp.
	function store:DropSlots(slots, mgr)
		local drop = {}
		for _, slot in ipairs(slots) do drop[slot] = true end
		local kept, segments = {}, {}
		for i, slot in ipairs(self.order) do
			if (drop[slot]) then
				dropFight(slot)
			else
				kept[#kept + 1] = slot
				if (mgr) then segments[#segments + 1] = mgr.segments[i] end
			end
		end
		self.order = kept
		if (mgr) then mgr.segments = segments end
	end

	-- One step of the deferred writes, ONE section write: a fight rewritten in the current form with
	-- its stamp (an older layout's), then a section nothing orders removed (an older layout's, or a
	-- reset's), then the old index. Returns the section's name, nil when there is nothing left. The
	-- caller picks the moment (a quiet second, one attempt a tick). Keep the job on failure.
	function store:MigrateStep(spellNameOf)
		local slot, combat = next(self.stale)
		if (slot) then
			return "fight" .. slot, writeFight(slot, combat, self.seqOf[slot], spellNameOf)
		end
		slot = self.orphans[#self.orphans]
		if (slot) then
			if (io.set("fight" .. slot, nil) == false) then return "fight" .. slot, false end
			table.remove(self.orphans)
			self.onDisk[slot] = nil
			return "fight" .. slot, true
		end
		if (self.legacyIndex) then
			if (io.set("fights", nil) == false) then return "fights", false end
			self.legacyIndex = false
			return "fights", true
		end
		return nil
	end

	-- a fight ended: write it into a slot, at most `cap` fights kept (0 = keep none)
	function store:SaveFight(combat, cap, spellNameOf, prepared)
		cap = MDM.PersistLimit(cap)
		local keep = (combat and not (combat.IsEmpty and combat:IsEmpty())) and cap > 0
		local retain = keep and cap - 1 or cap
		local slot
		if (keep) then
			slot = self.order[cap] or freeSlot()
			if (not slot) then return false, false end
			local seq = self.seq + 1
			if (not writeFight(slot, combat, seq, spellNameOf, prepared)) then return false, true end
			self.seq, self.seqOf[slot], combat.seq = seq, seq, seq
		end
		while (#self.order > retain) do
			local old = table.remove(self.order)
			if (old ~= slot) then dropFight(old) end
		end
		if (slot) then
			table.insert(self.order, 1, slot)
		end
		return true, slot ~= nil
	end

	-- hour: the wall clock, in hours, of the overall's last fight (see OverallExpired)
	function store:SaveOverall(combat, spellNameOf, hour)
		local section
		if (combat) then
			local generation = self.overallGeneration
			section = {v = 2, hour = hour or self.overallHour, generation = generation ~= 0 and generation or nil,
				combat = MDM.PackCombat(combat, spellNameOf, true)}
		end
		if (io.set("overall", section) == false) then return false end
		self.overallHour = hour or self.overallHour
		self.overallStale, self.overallDrop = false, false
		return true
	end

	-- Has the overall outlived its evening? It is "everything since I last reset", and nobody
	-- resets: left alone it is every mob the character ever fought. A break longer than maxHours
	-- since its last fight starts it over. Hours, not milliseconds: the stamp has to survive a config
	-- section, and nothing says how wide a number that keeps.
	function store:OverallExpired(nowHour, maxHours)
		local last = self.overallHour
		if (type(last) ~= "number" or type(nowHour) ~= "number") then return false end
		return (nowHour - last) > maxHours or nowHour < last - 1   -- or the clock went backwards
	end

	-- every saved fight, and the overall untouched. Nothing is deleted on the spot: the slots and
	-- the old index go one per quiet tick (MigrateStep) — see dropFight.
	function store:ResetFights()
		for slot = 1, MDM.FIGHT_SLOTS do dropFight(slot) end
		self.order = {}
		return self.seq
	end

	-- Low-level cleanup. The addon persists reset markers via SaveQueue before deleting records.
	function store:Reset()
		self:ResetFights()
		self.overallHour = nil
		return self:SaveOverall(nil)
	end

	return store
end
