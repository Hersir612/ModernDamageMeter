-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/parser.lua
-- The Allods combat-data producer — replaces Details!'s WoW combat-log parser, feeding the
-- ported Details! classes (Scripts/classes). Built on the UniverseMeter model (first proven
-- offline by a throwaway prototype, in git history) and cross-checked against UniverseMeter-src
-- (the native Allods meter):
--   * damage  <- EVENT_UNIT_DAMAGE_RECEIVED  (params.sourceId/.targetId/.amount/.isCritical/.absorb...)
--   * heal    <- EVENT_UNIT_HEAL_RECEIVED    (params.sourceId/.targetId/.heal/.overload...)
--     Client 18.0 gave all damage/heal events one header (sequenceId, sourceId/Name,
--     sourceHasMaster, sourceMasterId/Name, targetId/Name, targetMasterId/Name) and split
--     EVENT_HEALING_RECEIVED into unit and device heal; device events are not counted (device
--     damage never was). The *_UPDATE events refine a source that was incomplete when the main
--     event left: they patch the recap and settle unresolved outgoing credit (OnSourceUpdate).
--   * Combat streams match the roster or a known follower by sourceId, a roster owner by
--     sourceMasterId, or a roster target by targetId. Other filters follow each member's
--     combat status, buffs and death status.
--   * per-unit subscription (filter key == params field), CompareArrays resub on roster change
--   * fight segmentation: combat-status + first hit -> start; off-battle timeout -> stop (trim to last hit)
-- Actor/spell accumulation matches Details!'s parser: bump actor.total/.targets/.damage_taken +
-- combat.totals, then call the cached class Add function on the spell table.

local MDM = _G.MDM
local Detail = MDM.FightDetail
local recordDetail = Detail.record
local Parser = {}
Parser.__index = Parser
MDM.Parser = Parser

-- cache the spell Add class-functions (Details! pattern: local _spell_damage_func = habilidade_dano.Add)
local addDamageSpell = MDM.spellDamageClass.Add
local addDamageMiss = MDM.spellDamageClass.AddMiss
local addDamageMitigation = MDM.spellDamageClass.AddMitigation
local addHealSpell = MDM.spellHealClass.Add
local floor, max = math.floor, math.max
local getTimeMs = MDM.GetTimeMs

--------------------------------------------------------------------------------
-- per-unit filter diff (UniverseMeter CompareArrays) — single-key filter tables
--------------------------------------------------------------------------------
local function filterId(f)
	local _, v = next(f)
	return v
end

-- the ids of a list, as a set: the diff below is a lookup per entry, not a walk of the other list
-- per entry (seven such diffs run on every roster change, over a raid's thirty units each)
local function idSet(list)
	local set = {}
	for _, f in ipairs(list) do set[filterId(f)] = true end
	return set
end

function Parser.CompareArrays(oldList, newList)
	local deleted, added = {}, {}
	local oldIds, newIds = idSet(oldList), idSet(newList)
	for _, f in ipairs(oldList) do
		if (not newIds[filterId(f)]) then deleted[#deleted + 1] = f end
	end
	for _, f in ipairs(newList) do
		if (not oldIds[filterId(f)]) then added[#added + 1] = f end
	end
	return deleted, added
end

--------------------------------------------------------------------------------
-- normalisation: Allods event params -> Details! schema (as the first prototype had it)
--------------------------------------------------------------------------------
-- engine value -> Lua string at the parser boundary. Headless mocks pass plain strings
-- (or WS-shaped tables); in-game params.ability / sourceName / buffName are WStrings
-- (userdata; FromWS is the Utils global) while other userdata (ObjectId) must NOT become
-- a display string. Check the API type before conversion.
local function asString(v)
	if (type(v) == "string") then return (v ~= "") and v or nil end
	if ((type(v) == "userdata" and apitype(v) == "WString") or type(v) == "table") then
		local fromWS = rawget(_G, "FromWS")
		if (fromWS) then
			local s = fromWS(v)
			if (type(s) == "string" and s ~= "") then return s end
		end
	end
	return nil
end

-- The normalised event is ONE table per kind, filled anew for every event: it is read inside
-- OnDamage / OnHeal. Only a pending unknown source takes ownership of that buffer. A
-- fresh twenty-field table per hit was a kilobyte of garbage per hit — most of what a raid pull
-- allocated. The stash replays before the fight's own event is normalised, so no two fills overlap.
local DMG_EV, HEAL_EV = {}, {}

-- abilityNames: id -> display name, the parser's per-fight cache (see Parser.New)
local function normDamage(p, abilityNames)
	local amount = (p.amount or 0) + (p.absorb or 0)   -- Details! counts absorbed into recorded damage
	-- spell identity: an id when the event carries one; otherwise the ability NAME becomes
	-- the spell key — enemy abilities often arrive id-less, which is why UniverseMeter keys
	-- spells by name. 1 == melee/auto when there is neither.
	local spellId = p.buffId or p.spellId or p.abilityId or p.mapModifierId
	-- the ability's display name arrives as a WString on EVERY event, and it is the same text every
	-- time for the same id: convert it once per id (a FromWString is a C call and a fresh Lua string
	-- — 1500 of them in a minute of raid for five distinct abilities). An id-less ability is KEYED by
	-- that name, so it has to be converted to be looked up at all.
	local ability
	if (spellId ~= nil) then
		ability = abilityNames[spellId]
		if (ability == nil) then
			ability = asString(p.ability)
			if (ability ~= nil) then abilityNames[spellId] = ability end
		end
	else
		ability = asString(p.ability)
	end
	-- id-less engine specials (UniverseMeter GetSpellInfoFromParamsDD)
	local damageSource = p.damageSource
	if (damageSource and damageSource == ENUM_DamageSource_DAMAGEPOOL) then ability = "Damage Pool"
	elseif (damageSource and damageSource == ENUM_DamageSource_BARRIER) then ability = "Barrier"
	elseif (p.isFall and not ability) then ability = "Fall"
	elseif (p.isExploit and not ability) then ability = "Exploit"
	end
	local absorb = p.absorb or 0
	local toMount = p.toMount or 0
	local barrier = p.barrier or 0
	local r = DMG_EV
	r.sourceId, r.targetId = p.sourceId, p.targetId
	r.sourceMasterId = p.sourceMasterId
	-- sourceName/targetName are resolved by OnDamage, not here: for a roster member the name
	-- is already known and converting the event's WString would be a C call and a fresh Lua
	-- string per event to arrive at the same text
	r.sourceName, r.targetName = nil, nil
	-- a NAME key carries the school (MDM.SpellKey): two id-less abilities that share a name but
	-- not a school are two spells
	r.spellId = spellId or MDM.SpellKey(ability, p.sysSubElement) or 1
	r.ability = ability
	r.school = p.sysSubElement   -- "ENUM_SubElement_FIRE" etc.; colours the breakdown rows
	r.amount = amount
	r.isCrit = p.isCritical and true or false
	r.isGlancing = p.isGlancing and true or false
	-- a miss or a dodge is its own outcome (EVENT_UNIT_DAMAGE_RECEIVED isMiss/isDodge), not a
	-- zero-damage normal hit: counted as one it deflated the normal-hit average. Only when nothing
	-- landed at all — an amount means the hit connected whatever the flag says.
	r.missType = (amount <= 0) and ((p.isDodge and "DODGE") or (p.isMiss and "MISS")) or nil
	r.resisted = p.resist or 0
	r.blocked = (p.shieldBlock or 0) + (p.parry or 0) + barrier
	r.absorbed = absorb + (p.runesAbsorb or 0)
	-- the same defence split per kind, for the breakdown's "reduced" line (AddMitigation)
	r.block, r.parry, r.barrier = p.shieldBlock or 0, p.parry or 0, barrier
	r.shieldAbsorb = absorb + (p.runesAbsorb or 0) + toMount
	r.multipliers = p.multipliersAbsorb or 0
	-- what the target's SHIELDS soaked up (the documented overallAbsorbedDamage = absorb + barrier
	-- + toMount). Credited to the victim: the event does not say whose shield it was.
	r.shielded = absorb + barrier + toMount
	r.lethal = p.lethal and true or false
	r.token = nil
	return r
end

local function normHeal(p)
	-- The client reports health actually restored in heal and overflow in overload.
	local spellId = p.buffId or p.spellId or p.abilityId or "Heal"
	local r = HEAL_EV
	r.sourceId, r.targetId = p.sourceId, p.targetId
	r.sourceMasterId = p.sourceMasterId
	-- the names are resolved by OnHeal (roster, the per-fight cache, then the event's WString):
	-- the header's sourceName may be absent, and targetName is available even out of range
	r.sourceName, r.targetName = nil, nil
	r.spellId = spellId
	r.effective, r.overheal, r.absorbed = p.heal or 0, p.overload or 0, p.absorbed or 0
	-- healing the target's wound difficulty ate ("сложность ран")
	r.wounds = (p.resisted or 0) + (p.runeResisted or 0)
	r.isCrit = p.isCritical and true or false
	return r
end

--------------------------------------------------------------------------------
-- construction
--------------------------------------------------------------------------------
local function hasSourceFilter(self, id)
	return self.roster[id] or self.petOwners[id]
end

local function hasOutgoingFilter(self, p)
	return hasSourceFilter(self, p.sourceId) or self.roster[p.sourceMasterId]
end

function Parser.New(opts)
	opts = opts or {}
	local self = setmetatable({
		avatarId = opts.avatarId or 1,
		engine = opts.engine,
		segments = opts.segments or MDM.NewSegmentManager(),
		clockMs = 0,
		rev = 0,                            -- model revision (see Parser:_touch)
		tickSeq = 0,                        -- bumped by Tick; scopes the _anyInCombat roster sweep
		collecting = false,
		shouldCollect = false,
		offBattleMs = 0,
		-- off-battle window (UniverseMeter MaxOffBattleTime, default 3s): the fight stops this long
		-- after nobody is in combat (object.IsInCombat re-polled each Tick, the UM ShouldCollectData
		-- model) — the small grace catches events arriving just after a fight (UM's note).
		maxOffBattleMs = (opts.maxOffBattleSec or 3) * 1000,
		combat = nil,
		fightStartMs = 0,
		lastHitMs = 0,
		roster = {},
		petOwners = {},                     -- petId -> owner unit id; pet damage/heal lands on the owner
		nameResolver = opts.nameResolver,   -- in-game: object.GetName(id)->string; nil headless
		spellNameResolver = opts.spellNameResolver,   -- a spell id's name (the merge into the overall, as the pack names it)
		classResolver = opts.classResolver, -- in-game: unit.GetClass(id).className; nil headless
		deadResolver = opts.deadResolver,   -- in-game: unit id -> true (dead) / false (alive) / nil (out of range:
			-- unknown). Asked when the engine reports a death-status change and by the fallback sweep
		-- The fallback sweep's cadence, in ticks. EVENT_UNIT_DEAD_CHANGED carries every death and revive of
		-- a loaded unit, so the sweep only has to cover what no event reaches: a member out of range when
		-- it happened. Polling IsExist + IsDead over the whole roster EVERY tick was 43% of a raid's engine
		-- calls, and ~50 calls a second for merely standing in a raid group.
		deadSweepTicks = opts.deadSweepTicks or 10,
		combatResolver = opts.combatResolver, -- in-game: object.IsInCombat(id)->bool; the fight-ongoing poll
			-- (UniverseMeter ShouldCollectData). nil headless -> Tick falls back to combat-status events
		buffIconResolver = opts.buffIconResolver, -- in-game: object.GetBuffInfo(buffInstanceId).texture, called
			-- at BUFF_ADDED while the instance is ALIVE (calling it on remove logs "Buff not found"); nil headless
		buffScanner = opts.buffScanner,     -- in-game: unitId -> { {key=instanceId, name, icon, desc}, ... } of the
			-- buffs ALREADY on the unit (object.GetBuffs), or nil when it cannot be read; see _primeBuffs
		_buffPrimed = {},                   -- unitId -> true once its standing buffs were read
		qualityResolver = opts.qualityResolver, -- in-game: unitId -> rank (0 critter .. 5 raid boss) from
			-- unit.GetQuality, or nil when unreadable; asked once per target per fight (see _noteQuality)
		_quality = {},                      -- targetId -> rank | false, per fight
		healthLimitResolver = opts.healthLimitResolver, -- in-game: unitId -> max health (object.GetHealthInfo(id)
			-- .limit), asked ONCE per death to turn the recap's HP deltas into percentages; nil headless
		recapWindowMs = opts.recapWindowMs or 8000, -- how far back a death recap reaches (see _recapPush)
		onDeath = opts.onDeath,             -- callback({name, ability, spellId, source, amount}) on an in-fight death
		onDeathEdge = opts.onDeathEdge,     -- callback(name, inFight) on EVERY alive->dead edge (the death watch)
		onFightUpdate = opts.onFightUpdate, -- a pending source was resolved after the fight closed
		onFightStop = opts.onFightStop,     -- callback(combat) after a fight settles (persistence)
		onFightStart = opts.onFightStart,   -- callback() when a segment opens (drives the live refresh)
		onOverallRecapUpdate = opts.onOverallRecapUpdate,
		_nameCache = {},                    -- non-roster id -> name (see Parser:NameOf, _eventName); per fight
		_nameMiss = {},                     -- id -> the tick its name was asked in vain; per fight
		_abilityName = {},                  -- spell id -> display name (see normDamage); per fight, like the
			-- names: a damage event's buffId is the live INSTANCE of a DoT, so the keys would otherwise
			-- grow with every application all session long
		_deadState = {},                    -- last known alive/dead per roster unit (death-edge dedup)
		_pendingDeath = {},                 -- unitId -> {t, edge}: a death the engine reported, recorded on the
			-- next Tick unless the killing blow records it first (see _deadEdge)
		_deadUnknown = {},                  -- unitId -> true: a newcomer whose alive/dead state is not read yet
		_classById = {},                    -- roster id -> class name (see ClassOf); pruned with the roster
		_recap = {},                        -- targetId -> ring of last incoming hits/heals (death recap)
		_buffOpen = {},                     -- unitId -> buff instance -> open stretch
		_buffNameByRes = {},                -- resourceId -> the buff's name (converted once per kind, not per application)
		tagResolver = opts.tagResolver,
		rageResolver = opts.rageResolver,
		buffIdsScanner = opts.buffIdsScanner,   -- in-game: unitId -> {instanceId, ...} of the buffs on the unit now
			-- (object.GetBuffs alone), or nil when unreadable; what _syncBuffs holds the open set against
		_buffPE = {},                       -- unitId -> true (personal buff events enabled)
		-- the Valor split (see _creditValor): the support buff that raises a group member's damage by
		-- MDM.VALOR_BONUS. With the split off, keep the source supplied with the
		-- uptime record, but never look it up or calculate shares.
		valorSplit = opts.valorSplit or false,
		valorName = opts.valorName,
		buffCasterResolver = opts.buffCasterResolver,
		_valorRes = nil,                    -- the buff's resourceId once seen beside its name: the cheap match
		_valorKey = {},                     -- unitId -> key of its open Valor in _buffOpen (nil: none on it)
		_valorCaster = {},                  -- unitId -> the last casterId its Valor came with (a re-apply may
			-- come without one: on 17.x GetBuffInfo's producer was nil on some stack refreshes; kept as a guard)
		_stash = {},                        -- roster events that arrived before the fight opened (see _stashEvent)
		_srcPending = {dmg = {}, heal = {}}, -- kind -> targetId -> sequenceId -> source chain
		dpsFilters = {},
		hpsFilters = {},
		masterFilters = {},
		takenFilters = {},
		updateFilters = {},
		healTakenFilters = {},
		combatFilters = {},                 -- {objectId=id}: avatar + roster (combat status)
		buffFilters = {},                   -- {objectId=id}: roster (both buff events)
		deadFilters = {},                   -- {unitId=id}: avatar + roster (death status)
	}, Parser)

	if (opts.trackedEffects) then self:SetTrackedEffects(opts.trackedEffects) end
	self._onDamage = function(p) self:OnDamage(p) end
	self._onHeal = function(p) self:OnHeal(p) end
	-- The same event can match all three filters. Prefer the direct source, then its owner,
	-- then the target. Each handler has its own identity so the order of delivery is immaterial.
	self._onDamageByMaster = function(p)
		if (not hasSourceFilter(self, p.sourceId)) then self:OnDamage(p) end
	end
	self._onHealByMaster = function(p)
		if (not hasSourceFilter(self, p.sourceId)) then self:OnHeal(p) end
	end
	self._onDamageTaken = function(p)
		if (not hasOutgoingFilter(self, p)) then self:OnDamage(p) end
	end
	self._onHealTaken = function(p)
		if (not hasOutgoingFilter(self, p)) then self:OnHeal(p) end
	end
	-- Only roster targets have death recap lines, so updates use the incoming filters.
	self._onDamageUpdate = function(p) self:OnSourceUpdate("dmg", p) end
	self._onHealUpdate = function(p) self:OnSourceUpdate("heal", p) end
	self._onCombat = function(p) self:OnCombatStatus(p) end
	self._onBuffAdded = function(p) self:OnBuffAdded(p) end
	self._onBuffRemoved = function(p) self:OnBuffRemoved(p) end
	self._onDeadChanged = function(p) self:OnDeadChanged(p) end
	self._onAvatarAlive = function(p) self:OnAvatarAlive(p) end
	self._onRageChanged = function(p) self:OnRageChanged(p) end

	-- Combat status and the two buff events are subscribed PER UNIT in SetRoster, not here.
	-- Unfiltered they are a firehose: EVENT_OBJECT_COMBAT_STATUS_CHANGED is an ordinary event
	-- the client sends for EVERY interactive object around (every mob and player entering or
	-- leaving combat in the open world), and the buff pair is personal but its enable table is
	-- GLOBAL to the interface — an unfiltered registration also receives whatever any OTHER
	-- addon enabled. All three handlers already drop non-roster ids; the filter moves that
	-- decision to the C side, before the engine walks into our Lua.
	return self
end

-- Model revision: bumped by everything that can change what the meter shows. The window's 1 Hz
-- floor reads it to skip a redraw that would repeat the previous one — out of a fight nothing
-- moves, and RefreshAmounts + table.sort + Render over every row is not free. Every VIEW change
-- (mode, segment, options, resize, breakdown tab) draws itself, so the floor only has to cover a
-- live fight's clock and model changes.
-- A source update can also revise a recap in a recently closed fight.
function Parser:_touch(combat)
	self.rev = self.rev + 1
	local c = combat or self.combat
	if (c) then c.rev = (c.rev or 0) + 1 end
end

local function touchDeath(combat)
	combat.deathRevision = (combat.deathRevision or 0) + 1
end
function Parser:Revision() return self.rev end

function Parser:SetClock(ms) self.clockMs = ms end
function Parser:GetCombat() return self.combat end
function Parser:GetSegments() return self.segments end
function Parser:IsCollecting() return self.collecting end

-- Resolve a unit id to its class name (unit.GetClass(id).className in-game) for bar colours;
-- nil when unknown so the window falls back to its palette. ROSTER-GATED: unit.GetClass is
-- only valid for player ids — on mobs/nil it C-errors ("Can't get Game::ID") and
-- bumps the engine's handler error counter on every combat event (the LuaObjectIsDead
-- lesson again). Enemies/environment never have a class anyway.
-- Cached per roster id (a class does not change; the id leaves the cache with the roster, so a
-- recycled ObjectId cannot inherit a class): the chain is four engine calls, and every pull asked it
-- again for every member — 140 calls per boss pull in a 25-man raid. nil is not cached: a member
-- out of range answers nil until the engine knows them.
function Parser:ClassOf(id)
	if (not self.roster[id]) then return nil end
	local c = self._classById[id]
	if (c ~= nil) then return c end
	if (self.classResolver) then
		c = self.classResolver(id)
		if (type(c) == "string" and c ~= "") then self._classById[id] = c; return c end
	end
	return nil
end

-- UniverseMeter ShouldCollectData: a fight is "ongoing" only while someone in the group is
-- actually in combat — the avatar, any roster unit, or a roster pet. This is the live engine
-- truth (object.IsInCombat), re-checked each Tick, NOT a sticky flag. Headless (no resolver)
-- falls back to the combat-status-event-driven shouldCollect the tests drive.
-- The avatar is probed LIVE on every call: it is one engine call, it is the common case, and it
-- must never lag (a stale "false" would delay the fight opening).
-- The roster/pet sweep is the expensive half — one object.IsExist + object.IsInCombat per member,
-- i.e. ~60 C calls in a 25-man raid — and it runs to completion exactly when nobody is in combat.
-- OnDamage/OnHeal ask on EVERY event while no fight is open (a lingering DoT, a healer topping the
-- group off after a pull), so the sweep was paid per event: measured at 31 probes per event with
-- 25 members + 5 pets. Every one of those is a C call whose failures count toward the engine's
-- 100-errors-per-handler auto-disable. Sweep at most once per Tick (1 Hz — the same rate
-- UniverseMeter polls at) and reuse the answer for the events in between; SetRoster and a
-- teammate's combat-status event both drop the cache so a real change is never missed.
-- The avatar's own answer is cached per tick only when it is FALSE: out of a fight every DoT tick
-- and every top-off asked it again (100 events, 100 calls), and an idle avatar stays idle for the
-- rest of the tick — its combat-status event (OnCombatStatus) drops the cache the moment that stops
-- being true. A true answer is never cached: it short-circuits anyway, and must not outlive the fight.
function Parser:_anyInCombat()
	local r = self.combatResolver
	if (not r) then return self.shouldCollect end
	if (self.avatarId and self._avatarIdleTick ~= self.tickSeq) then
		if (r(self.avatarId)) then return true end
		self._avatarIdleTick = self.tickSeq
	end
	if (self._sweepTick ~= nil and self._sweepTick == self.tickSeq) then return self._sweepValue end
	self._sweepTick = self.tickSeq
	local found = false
	for id in pairs(self.roster) do
		if (r(id)) then found = true; break end
	end
	if (not found) then
		for petId, ownerId in pairs(self.petOwners) do
			if (self.roster[ownerId] and r(petId)) then found = true; break end
		end
	end
	self._sweepValue = found
	return found
end

-- Record a death for a roster unit: bump the misc actor's death counter and snapshot the
-- incoming-event ring into actor.deathLog (the breakdown's Death tab renders it). Reached
-- from the killing-blow flag (exact moment), from the engine's death-status event, and from the
-- fallback sweep (see _deadEdge);
-- _deadState dedups the two paths until the unit is seen alive again.
-- HP after each recap event, as a percentage, rebuilt from the events themselves. Asking the engine
-- for the health on every incoming hit (TetraMeter's way) is an object.GetHealthInfo — plus the
-- IsExist gate — per hit per member, +40% engine calls in the raid scenario. The events already
-- carry every HP change (hpd: -damage that reached the health bar, +effective heal), so two anchors
-- are enough:
--   * a heal that OVERHEALED left the unit at exactly full health (hpd > 0, full = true);
--   * the death itself: after the last event the unit has none.
-- Forward from the latest full-health anchor, backward before it; with no anchor in the window,
-- backward from the death. Clamped to [0, limit] (overkill on the killing blow is invisible to us,
-- so without an anchor the steps before it read as high as the blow was big). Needs the unit's
-- max health, asked once per death. Events are updated in place (ev.hp); nothing when the limit
-- is unknown.
function Parser.ReconstructHP(events, limit)
	local n = #events
	if (n == 0 or type(limit) ~= "number" or limit <= 0) then return end
	local function clamp(v) if (v < 0) then return 0 elseif (v > limit) then return limit end return v end
	local hp = {}
	local anchor
	for i = n, 1, -1 do
		if (events[i].full) then anchor = i; break end
	end
	if (anchor) then
		hp[anchor] = limit
		for i = anchor + 1, n do hp[i] = clamp(hp[i - 1] + (events[i].hpd or 0)) end
	else
		anchor = n
		hp[n] = 0
	end
	for i = anchor - 1, 1, -1 do hp[i] = clamp(hp[i + 1] - (events[i + 1].hpd or 0)) end
	if (events[n].lethal) then hp[n] = 0 end
	for i = 1, n do events[i].hp = hp[i] / limit * 100 end
end

-- Only the engine's lethal flag identifies the killing blow.
local function killingBlow(events)
	for i = #events, 1, -1 do
		local e = events[i]
		if (e.lethal) then return e end
	end
end

-- atMs: the moment of death (the event's, or the blow's); nil = now. edge: proven alive->dead (a
-- killing blow, an engine event); otherwise only a unit SEEN alive counts for the watch (nil = never
-- read: joined dead, or the addon reloaded over a corpse).
function Parser:_recordDeath(id, name, atMs, edge)
	local wasAlive = edge or (self._deadState[id] == false)
	if (self._deadState[id]) then return end
	self._deadState[id] = true
	self._pendingDeath[id] = nil
	if (wasAlive and self.onDeathEdge) then self.onDeathEdge(name, self.collecting and true or false) end
	if (not self.combat) then return end
	local a, aNew = self.combat:MiscContainer():GetOrCreateActor(id, name, nil, true)
	if (aNew) then a.classe = self:ClassOf(id) or a.classe end   -- deaths-view bar colour
	a.dead = (a.dead or 0) + 1
	a.grupo = true
	a.nome = name
	local now = atMs or self:_now()
	local cutoff = now - self.recapWindowMs
	local ring = self._recap[id]
	local events = {}
	if (ring) then
		for i = ring.first, #ring do
			local ev = ring[i]
			local t = ev.tMs or now
			if (t >= cutoff and t <= now) then
				events[#events + 1] = ev
				local bySequence = self._srcPending[ev.kind][id]
				local chain = bySequence and bySequence[ev._sourceSequence]
				if (chain and chain.entry == ev) then chain.deathName = name end
			end
		end
	end
	local limit = self.healthLimitResolver and self.healthLimitResolver(id) or nil
	Parser.ReconstructHP(events, limit)
	-- what the unit wore when it died: the open buff set, names + icons (already resolved)
	local buffs = {}
	for _, b in pairs(self._buffOpen[id] or {}) do
		buffs[#buffs + 1] = {name = b.name, icon = b.icon}
	end
	table.sort(buffs, function(x, y) return x.name < y.name end)
	a.deathLog = a.deathLog or {}
	a.deathLog[#a.deathLog + 1] = {
		tMs = now,
		-- seconds into the fight: what the Death tab clock shows (tMs is the wall clock)
		tFight = max(0, now - self.fightStartMs) / 1000,
		events = events,
		buffs = buffs,
	}
	touchDeath(self.combat)
	if (self.combat.detail) then
		Detail.player(self.combat.detail, name)
		Detail.markTime(self.combat.detail, floor(max(0, now - self.fightStartMs) / 1000))
	end
	if (now > self.lastHitMs) then self.lastHitMs = now end
	self._recap[id] = nil
	self:_touch()
	if (self.onDeath and self.collecting) then
		local k = killingBlow(events)
		self.onDeath({name = name, ability = k and k.ability, spellId = k and k.spellId,
			source = k and k.source, amount = k and k.amount})
	end
end

-- Death status, three ways in. (1) EVENT_UNIT_DEAD_CHANGED / EVENT_AVATAR_ALIVE_CHANGED: the engine
-- says a roster unit's status flipped; one IsExist + IsDead (or IsAlive) tells which way. (2) The
-- killing blow: a damage event flagged lethal records the death on the spot. (3) The fallback sweep,
-- every deadSweepTicks: the whole roster, for what no event reached (out of range). The first two
-- can arrive in either order — the emulator sends the blow first, the live client is not documented
-- — so a death the EVENT reports is held in _pendingDeath until the next Tick: a blow that follows
-- records it with itself in the recap, otherwise the Tick records it at the event's time. State is
-- tracked even off-fight (a corpse from BETWEEN fights must not count as a new death on the next
-- pull); deaths are only RECORDED during a fight, the death watch counts the edge either way.
function Parser:_deadEdge(id, dead, fromEvent)
	if (dead == nil) then return end   -- not readable (out of range): no news
	if (not dead) then
		local pd = self._pendingDeath[id]
		if (pd) then self:_settleDeath(id, pd) end   -- died and got up inside one tick: still a death
		self._deadState[id] = false
		return
	end
	if (self._deadState[id]) then return end   -- known dead: the blow (or the other event) got here first
	-- a real alive->dead edge: the engine said so (an event), or the sweep saw this unit alive before
	local edge = fromEvent or (self._deadState[id] == false)
	if (fromEvent) then
		if (not self._pendingDeath[id]) then self._pendingDeath[id] = {t = self:_now(), edge = edge} end
	else
		self:_settleDeath(id, {t = nil, edge = edge})
	end
end

-- record a death (in a fight) or count its edge (between fights); pd.t = the engine's moment, nil =
-- now. A sweep-found death in a fight is stamped with the last thing that happened to the unit —
-- the sweep runs seconds after the fact, and a recap window measured from the sweep would be empty.
function Parser:_settleDeath(id, pd)
	self._pendingDeath[id] = nil
	local name = self.roster[id]
	if (name == nil) then return end
	if (self.combat and self.collecting) then
		local t = pd.t
		if (t == nil) then
			local ring = self._recap[id]
			local last = ring and ring[#ring]
			t = (last and #ring >= ring.first) and last.tMs or nil
		end
		self:_recordDeath(id, name, t, pd.edge)
	else
		if (pd.edge and self._deadState[id] ~= true and self.onDeathEdge) then
			self.onDeathEdge(name, false)
		end
		self._deadState[id] = true
	end
end

function Parser:OnDeadChanged(p)
	local id = p and p.unitId
	if (id == nil or not (self.roster[id] or id == self.avatarId)) then return end
	if (self.probe) then self.probe("dead", p) end   -- /mdm probe: when, relative to the killing blow
	if (not self.deadResolver) then return end
	self:_deadEdge(id, self.deadResolver(id), true)
end

function Parser:OnAvatarAlive(p)
	if (type(p) ~= "table" or type(p.alive) ~= "boolean" or self.avatarId == nil) then return end
	if (self.probe) then self.probe("dead", p) end
	self:_deadEdge(self.avatarId, not p.alive, true)
end

-- A lethal opener already supplies the recap for its target.
function Parser:_flushPendingDeaths(lethalTarget)
	for id, pd in pairs(self._pendingDeath) do
		if (id ~= lethalTarget) then self:_settleDeath(id, pd) end
	end
end

-- a newcomer's state, read once: whoever is alive now dies with a real edge later; a corpse that
-- joined is not a death. Out of range stays unknown — the sweep reads it when it can.
function Parser:_resolveUnknownDead()
	if (not self.deadResolver) then return end
	for id in pairs(self._deadUnknown) do
		self._deadUnknown[id] = nil
		if (self._deadState[id] == nil) then
			local d = self.deadResolver(id)
			if (d ~= nil) then self._deadState[id] = d and true or false end
		end
	end
end

function Parser:_sweepDeaths()
	if (not self.deadResolver) then return end
	for id in pairs(self.roster) do
		local dead = self.deadResolver(id)
		local previous = self._deadState[id]
		if (previous == nil) then
			-- A member may have been out of range since joining. Its first reading is the baseline.
			self._deadState[id] = dead
		elseif (dead ~= nil and dead ~= previous) then
			self:_deadEdge(id, dead, false)
		end
	end
end

-- The same client clock as the meter, kept in milliseconds for exact graph boundaries.
function Parser:_now()
	local now = getTimeMs()
	return (now > 0) and now or self.clockMs
end

-- Resolve a unit id to a display name: roster first (pre-resolved), then the injected
-- resolver (object.GetName in-game), then a labelled fallback. Never returns a raw userdata.
-- A nil id is source-less engine action (fall damage, zone effects).
function Parser:NameOf(id)
	if (id == nil) then return "Environment" end
	local n = self.roster[id]
	if (n ~= nil and n ~= "") then return n end
	-- Non-roster ids (every mob, every boss) have no pre-resolved name, and an event does not
	-- always carry one: since client 18.0 every damage/heal event has sourceName/targetName in
	-- its header (nil when the client does not know it), and they are tried by OnDamage/OnHeal
	-- before this. So this ran object.IsExist + object.GetName
	-- + FromWString on EVERY event — three C calls to re-derive a string that had not changed
	-- since the last hit on the same boss a fraction of a second earlier.
	local hit = self._nameCache[id]
	if (hit ~= nil) then return hit end
	-- the resolver answers nil while an object is out of range or not yet loaded: that is asked
	-- again, but once a tick at most (an unnamed unit can hit or be healed on every event)
	if (self.nameResolver and self._nameMiss[id] ~= self.tickSeq) then
		local r = self.nameResolver(id)
		if (type(r) == "string" and r ~= "") then
			self._nameCache[id] = r
			if (self._nameMiss[id]) then self:_renameStandIn(id, r) end
			self._nameMiss[id] = nil
			return r
		end
		self._nameMiss[id] = self.tickSeq
	end
	return "unit:" .. tostring(id)
end

-- The actors of the open fight a unit opened while it could not be named carry the stand-in
-- "unit:<id>"; once the name is known, it replaces the stand-in (the live actors are keyed by their
-- serial, so nothing has to be re-indexed). What OTHER actors keyed by the stand-in in the meantime —
-- a target, a source in a map — stays under it for this fight.
function Parser:_renameStandIn(id, name)
	local c = self.combat
	if (not c) then return end
	local standIn = "unit:" .. tostring(id)
	for attr = 1, 4 do
		local a = c[attr] and c[attr]:GetActor(id)
		if (a and a.nome == standIn) then a.nome = name end
	end
end

-- A name the EVENT carries (sourceName / targetName, WStrings), as a Lua string: the roster first
-- (already strings), then the per-fight cache, and only then the conversion — whose result goes
-- into the same cache NameOf fills from the engine. A boss hit 1500 times in a minute used to cost
-- 1500 FromWString calls and 1500 fresh strings to arrive at the same text; now one. nil when the
-- event names nobody (the caller falls back to NameOf).
function Parser:_eventName(id, ws)
	if (id == nil) then return nil end
	local n = self.roster[id]
	if (n ~= nil and n ~= "") then return n end
	n = self._nameCache[id]
	if (n ~= nil) then return n end
	n = asString(ws)
	if (n ~= nil) then self._nameCache[id] = n end
	return n
end

--------------------------------------------------------------------------------
-- roster + per-unit (re)subscription
--------------------------------------------------------------------------------
function Parser:_retireSources()
	for _, byTarget in pairs(self._srcPending) do
		for id in pairs(byTarget) do
			if (not self.roster[id]) then
				-- Discard recap-only waits. Unknown outgoing sources still need
				-- the original roster until their final update or deadline.
				local sequences = byTarget[id]
				for seq, chain in pairs(sequences) do
					if (not chain.pending) then sequences[seq] = nil end
				end
				if (not next(sequences)) then byTarget[id] = nil end
			end
		end
	end
end

-- UPDATE inherits the main event's personal filter. Ordinary target filters
-- must still match even if the victim leaves between that event and its update.
-- Keep no base-event subscription for a departed unit.
function Parser:_syncUpdateFilters()
	if (not self.engine) then return end
	local targets, added = {}, {}
	for _, f in ipairs(self.takenFilters) do targets[#targets + 1] = f end
	local function retain(id)
		if (not self.roster[id] and not added[id]) then
			targets[#targets + 1] = {targetId = id}
			added[id] = true
		end
	end
	for _, byTarget in pairs(self._srcPending) do
		for id in pairs(byTarget) do retain(id) end
	end
	for _, event in ipairs(self._stash) do
		if (event.p._sourceChain and event.p.sequenceId) then retain(event.p.targetId) end
	end
	local del, add = Parser.CompareArrays(self.updateFilters, targets)
	self.engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", self._onDamageUpdate, del, false)
	self.engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_HEAL_RECEIVED_UPDATE", self._onHealUpdate, del, false)
	self.engine:RegisterEventHandlerWithParams("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", self._onDamageUpdate, add, false)
	self.engine:RegisterEventHandlerWithParams("EVENT_UNIT_HEAL_RECEIVED_UPDATE", self._onHealUpdate, add, false)
	self.updateFilters = targets
	self._holdingUpdates = #targets > #self.takenFilters
end

function Parser:SetRoster(map, petOwners)
	local previous = self.roster
	for id, name in pairs(previous) do
		if (not (map and map[id])) then
			local pending = self._pendingDeath[id]
			if (pending) then self:_settleDeath(id, pending) end
			self._recap[id] = nil
			if (self.collecting) then
				local now = self:_now()
				for _, b in pairs(self._buffOpen[id] or {}) do self:_accumBuff(id, b, now) end
				if (self.rageResolver) then self:_recordRage(name, now, nil) end
			end
		end
	end
	self.roster = map or {}
	self.petOwners = petOwners or {}

	-- a unit is never its own pet, and one roster member is never another's pet: the engine
	-- sometimes lists the queried unit among unit.GetFollowers(id), so buildRoster can hand us
	-- petOwners[memberId] = ownerId for an id that is ALSO a roster member. Left in, that id
	-- gets a SECOND {sourceId=id} outgoing filter below — the live client rejects the
	-- duplicate (event,params) registration with a console error (the
	-- EVENT_UNIT_DAMAGE_RECEIVED / EVENT_HEALING_RECEIVED "same params already registered" spam)
	-- — and OnDamage would re-attribute that member's own damage to the bogus owner. Roster
	-- subscription already covers these ids; drop them from the pet set.
	for pid in pairs(self.petOwners) do
		if (self.roster[pid]) then self.petOwners[pid] = nil end
	end

	-- The roster's personal events also cover its followers. Match the owner in the header
	-- to catch followers missing from GetFollowers, and keep direct filters for known followers
	-- when the header has no owner. Incoming streams cover roster targets.
	local newDps, newHps, newTaken, newHTaken, newMaster = {}, {}, {}, {}, {}
	for id in pairs(self.roster) do
		newDps[#newDps + 1] = {sourceId = id}   -- DPS scoped by params.sourceId
		newHps[#newHps + 1] = {sourceId = id}   -- HPS likewise (the heal event's own field)
		newTaken[#newTaken + 1] = {targetId = id}
		newHTaken[#newHTaken + 1] = {targetId = id}
		newMaster[#newMaster + 1] = {sourceMasterId = id}
	end
	for id in pairs(self.petOwners) do
		newDps[#newDps + 1] = {sourceId = id}
		newHps[#newHps + 1] = {sourceId = id}
	end

	-- combat status is scoped to exactly what OnCombatStatus reacts to (avatar + roster); the
	-- buff pair to exactly what OnBuffAdded/OnBuffRemoved keep state for (roster). Pets are
	-- deliberately absent from both: a pet's own combat flag is read by the _anyInCombat POLL,
	-- not by this event, and buff uptime is a roster feature.
	local newCombat, newBuff, newDead = {}, {}, {}
	if (self.avatarId ~= nil and not self.roster[self.avatarId]) then
		newCombat[#newCombat + 1] = {objectId = self.avatarId}
		newDead[#newDead + 1] = {unitId = self.avatarId}
	end
	for id in pairs(self.roster) do
		newCombat[#newCombat + 1] = {objectId = id}
		newBuff[#newBuff + 1] = {objectId = id}
		newDead[#newDead + 1] = {unitId = id}
	end

	if (self.engine) then
		local del, add = Parser.CompareArrays(self.dpsFilters, newDps)
		self.engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_DAMAGE_RECEIVED", self._onDamage, del)
		self.engine:RegisterEventHandlerWithParams("EVENT_UNIT_DAMAGE_RECEIVED", self._onDamage, add)

		del, add = Parser.CompareArrays(self.hpsFilters, newHps)
		self.engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_HEAL_RECEIVED", self._onHeal, del)
		self.engine:RegisterEventHandlerWithParams("EVENT_UNIT_HEAL_RECEIVED", self._onHeal, add)

		-- The sourceId filters already own the personal enables for these members.
		del, add = Parser.CompareArrays(self.masterFilters, newMaster)
		self.engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_DAMAGE_RECEIVED", self._onDamageByMaster, del, false)
		self.engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_HEAL_RECEIVED", self._onHealByMaster, del, false)
		self.engine:RegisterEventHandlerWithParams("EVENT_UNIT_DAMAGE_RECEIVED", self._onDamageByMaster, add, false)
		self.engine:RegisterEventHandlerWithParams("EVENT_UNIT_HEAL_RECEIVED", self._onHealByMaster, add, false)

		del, add = Parser.CompareArrays(self.takenFilters, newTaken)
		self.engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_DAMAGE_RECEIVED", self._onDamageTaken, del)
		self.engine:RegisterEventHandlerWithParams("EVENT_UNIT_DAMAGE_RECEIVED", self._onDamageTaken, add)

		del, add = Parser.CompareArrays(self.healTakenFilters, newHTaken)
		self.engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_HEAL_RECEIVED", self._onHealTaken, del)
		self.engine:RegisterEventHandlerWithParams("EVENT_UNIT_HEAL_RECEIVED", self._onHealTaken, add)

		del, add = Parser.CompareArrays(self.combatFilters, newCombat)
		self.engine:UnRegisterEventHandlerWithParams("EVENT_OBJECT_COMBAT_STATUS_CHANGED", self._onCombat, del)
		self.engine:RegisterEventHandlerWithParams("EVENT_OBJECT_COMBAT_STATUS_CHANGED", self._onCombat, add)

		-- registerPersonal = false: the manual EnablePersonalEvent below already owns the enable
		-- for these pairs. Letting the filter auto-enable a SECOND reference would double the
		-- per-pair refcount for no benefit. The unregister
		-- opts out too: with the default it disabled the manual reference itself, and the manual
		-- DisablePersonalEvent below then failed twice per leaving member (mods.txt 27.09).
		del, add = Parser.CompareArrays(self.buffFilters, newBuff)
		self.engine:UnRegisterEventHandlerWithParams("EVENT_OBJECT_BUFF_ADDED", self._onBuffAdded, del, false)
		self.engine:UnRegisterEventHandlerWithParams("EVENT_OBJECT_BUFF_REMOVED", self._onBuffRemoved, del, false)
		self.engine:RegisterEventHandlerWithParams("EVENT_OBJECT_BUFF_ADDED", self._onBuffAdded, add, false)
		self.engine:RegisterEventHandlerWithParams("EVENT_OBJECT_BUFF_REMOVED", self._onBuffRemoved, add, false)

		-- death status: an ordinary event (EventUnitDeadChanged; not in the personal list, so no 4th
		-- argument and no pair budget), scoped like combat status. The avatar's own death also comes as
		-- EVENT_AVATAR_ALIVE_CHANGED (EventAvatarAliveChanged) — subscribed once, it names no unit — and
		-- the emulator reports it through the unit event instead; both paths meet in _deadEdge, which
		-- dedups them.
		del, add = Parser.CompareArrays(self.deadFilters, newDead)
		self.engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_DEAD_CHANGED", self._onDeadChanged, del)
		self.engine:RegisterEventHandlerWithParams("EVENT_UNIT_DEAD_CHANGED", self._onDeadChanged, add)
		if (self.rageResolver) then
			self.engine:UnRegisterEventHandlerWithParams("EVENT_UNIT_RAGE_CHANGED", self._onRageChanged, del)
			self.engine:RegisterEventHandlerWithParams("EVENT_UNIT_RAGE_CHANGED", self._onRageChanged, add)
		end
		if (not self._aliveSub) then
			self._aliveSub = true
			self.engine:RegisterEventHandler(self._onAvatarAlive, "EVENT_AVATAR_ALIVE_CHANGED")
		end
	end

	self.dpsFilters, self.hpsFilters = newDps, newHps
	self.takenFilters, self.healTakenFilters = newTaken, newHTaken
	self.masterFilters = newMaster
	self.combatFilters, self.buffFilters, self.deadFilters = newCombat, newBuff, newDead

	-- the death state is keyed by unit id and only ever WRITTEN for roster members, but it was
	-- never pruned when one left — across a session of raid/group churn it kept an entry per unit
	-- ever grouped with. Prune it with the roster, like the buff state below. A newcomer's state is
	-- unknown until the next Tick reads it once (_resolveUnknownDead): a corpse that joins is not a
	-- death, and whoever is alive now is a real edge when they die.
	for id in pairs(self._deadState) do
		if (not self.roster[id]) then self._deadState[id] = nil end
	end
	for id in pairs(self._pendingDeath) do
		if (not self.roster[id]) then self._pendingDeath[id] = nil end
	end
	for id in pairs(self._deadUnknown) do
		if (not self.roster[id]) then self._deadUnknown[id] = nil end
	end
	for id in pairs(self._classById) do
		if (not self.roster[id]) then self._classById[id] = nil end
	end
	self:_retireSources()
	self:_syncUpdateFilters()
	for id in pairs(self.roster) do
		if (self._deadState[id] == nil) then self._deadUnknown[id] = true end
	end
	-- a roster change can bring a teammate into combat: drop the cached in-combat sweep so the
	-- next probe re-reads the engine (see _anyInCombat)
	self._sweepTick = nil

	-- buff uptime: personal buff events per roster unit (UniverseMeter PlayerBuffs —
	-- EnablePersonalEvent gates delivery of the global BUFF_ADDED/REMOVED handlers)
	if (self.engine and self.engine.EnablePersonalEvent) then
		for id in pairs(self._buffPE) do
			if (not self.roster[id]) then
				self.engine:DisablePersonalEvent("EVENT_OBJECT_BUFF_ADDED", id)
				self.engine:DisablePersonalEvent("EVENT_OBJECT_BUFF_REMOVED", id)
				self._buffPE[id] = nil
			end
		end
		for id in pairs(self.roster) do
			if (not self._buffPE[id]) then
				self.engine:EnablePersonalEvent("EVENT_OBJECT_BUFF_ADDED", id)
				self.engine:EnablePersonalEvent("EVENT_OBJECT_BUFF_REMOVED", id)
				self._buffPE[id] = true
			end
		end
	end

	-- a newcomer's standing buffs: the personal events above only report what changes FROM NOW ON
	for id in pairs(self._buffPrimed) do
		if (not self.roster[id]) then self._buffPrimed[id] = nil end
	end
	for id in pairs(self._buffOpen) do
		if (not self.roster[id]) then
			self._buffOpen[id] = nil
			if (self._activeEffects) then self._activeEffects[id] = nil end
			self._valorKey[id], self._valorCaster[id] = nil, nil
		end
	end
	for id in pairs(self.roster) do
		if (not self._buffPrimed[id]) then self:_primeBuffs(id) end
		if (self.collecting and self.rageResolver and not previous[id]) then self:OnRageChanged({unitId = id}) end
	end
	self._buffSyncList = nil   -- the round of _syncNextBuffs starts over on the new roster
end

-- Count overlapping instances only for selected resources. A legacy name
-- selects every matching resource, each with its own coverage counter.
local function adjustActive(active, key, delta)
	local n = (active[key] or 0) + delta
	active[key] = n > 0 and n or nil
end

local function indexEffect(self, unitId, b, delta)
	local resource, name = b.resourceId, b.name
	local group = self._trackedByName and self._trackedByName[name]
	if (not group and not self.trackedEffects[resource]) then return end
	local active = self._activeEffects[unitId]
	if (not active) then active = {}; self._activeEffects[unitId] = active end
	if (group) then
		adjustActive(active, name, delta)
		if (resource and resource ~= name and not group[resource]) then
			Detail.discoverEffect(self.collecting and self.combat.detail, group, name, resource)
		end
	end
	if (resource and resource ~= name) then adjustActive(active, resource, delta) end
end

-- The first live instance binds its saved choices before indexEffect
-- sees it. Earlier events may already have counted misses under the ID.
function Parser:BindEffect(resource)
	local id = Detail.bindEffect(resource)
	if (not id) then return end
	if (self.collecting) then
		for _, player in pairs(self.combat.detail.players) do
			if (player.coverage) then
				for _, counts in pairs(player.coverage) do
					if (counts[id]) then counts[resource], counts[id] = counts[id], nil end
				end
			end
		end
	end
	for _, entry in ipairs(self._stash) do
		local snapshot = entry.p._effectSnapshot
		local tracked = snapshot and snapshot.tracked
		if (tracked and tracked[id]) then tracked[resource], tracked[id] = tracked[id], nil end
	end
end

-- A selection can change in mid-fight. Rebuild once from the open
-- instances, without reading the engine or restarting uptime stretches.
function Parser:SetTrackedEffects(tracked)
	if (Detail.pendingEffectIds) then
		for _, open in pairs(self._buffOpen) do
			for _, b in pairs(open) do
				if (not Detail.pendingEffectIds) then break end
				self:BindEffect(b.resourceId)
			end
		end
	end
	local selected = tracked and next(tracked) and tracked or nil
	self.trackedEffects, self._trackedByName, self._activeEffects = selected, nil, nil
	if (not selected) then return end
	self._activeEffects = {}
	for key in pairs(selected) do
		if (type(key) == "string") then
			self._trackedByName = self._trackedByName or {}
			self._trackedByName[key] = {}
		end
	end
	if (self.collecting) then Detail.updateCoverageSelection(self.combat.detail, selected, self._trackedByName) end
	-- Include expired buffs when a legacy selection is enabled mid-fight.
	if (self._trackedByName and self.collecting) then
		for _, buffs in pairs(self.combat.buff_uptime) do
			for key, b in pairs(buffs) do
				local group = self._trackedByName[b.name]
				if (group and key ~= b.name) then Detail.discoverEffect(self.combat.detail, group, b.name, key) end
			end
		end
	end
	for unitId, open in pairs(self._buffOpen) do
		for _, b in pairs(open) do indexEffect(self, unitId, b, 1) end
	end
end

-- Open an uptime stretch for every buff the unit ALREADY carries. Buff events only say what changes
-- after we subscribe, so a buff put up before the unit joined the roster (or before the addon loaded)
-- — a long self-buff, food, an aspect — stayed invisible until it happened to be refreshed. One read
-- per unit when it joins (not per fight: from then on the events keep the open set current).
function Parser:_primeBuffs(unitId, ids)
	if (not self.buffScanner) then return end
	local open = self._buffOpen[unitId]
	local list = self.buffScanner(unitId, ids, open, self._buffNameByRes)
	if (type(list) ~= "table") then return end   -- out of range / unreadable: try again on the next roster
	self._buffPrimed[unitId] = true
	if (not open) then open = {}; self._buffOpen[unitId] = open end
	local now = self:_now()
	for i = 1, #list do
		local b = list[i]
		if (b.key ~= nil and b.name and open[b.key] == nil) then
			if (Detail.pendingEffectIds) then self:BindEffect(b.resourceId) end
			local o = {name = b.name, resourceId = b.resourceId, sinceMs = now, icon = b.icon, desc = b.desc}
			open[b.key] = o
			if (self.trackedEffects) then indexEffect(self, unitId, o, 1) end
			-- a Valor already on a newcomer: its caster rides along from the same GetBuffInfo
			if (self.valorSplit or b.caster ~= nil) and self:_isValor(b.resourceId, b.name) then
				self:_valorOn(unitId, b.key, o, b.caster)
			end
		end
	end
end

--------------------------------------------------------------------------------
-- fight segmentation
--------------------------------------------------------------------------------
-- death recap: roll the incoming events of the last recapWindowMs per roster unit (a TIME window:
-- "what happened in the last 8 seconds" reads right whether it was two big hits or forty ticks),
-- capped at RECAP_MAX so a DoT storm cannot grow it without bound. The ring holds resolved names +
-- spell ids; only the death edge copies it out.
-- The ring is an array with a moving head: the live entries are ring[ring.first .. #ring]. The old
-- ones are left behind the head (removing the front of an array shifts everything after it, on
-- every hit a member takes once the ring is full) and dropped in one go when they outnumber it.
local RECAP_MAX = 40
-- Who a pet-like source belongs to: the roster's own follower list first (unit.GetFollowers), else
-- the master the client 18.0 header names - an assistant or a summon GetFollowers did not list.
-- One roster member is never another's pet (the SetRoster rule), whatever the header says.
local function attributeSource(self, r, event, roster, pets)
	local id = r.sourceId
	if (roster[id]) then
		r.sourceName = roster[id]
		return
	end
	local owner = pets[id] or r.sourceMasterId
	local updated = event._sourceChain and event._sourceChain.name
	local name = updated or self._nameCache[id] or self:_eventName(id, event.sourceName) or self:NameOf(id)
	if (roster[owner]) then
		r.sourceId, r.sourceName = owner, roster[owner]
		return id and name, owner
	end
	r.sourceName = name
end

-- Updates carry the same target and sequence, with a five-second timeout from the main
-- event. Keep the two names separately so partial updates can arrive in either order.
local SRC_WAIT_MS = 5000

local function refineHeader(chain, p)
	if (p.sourceId) then chain.id = p.sourceId end
	if (p.sourceMasterId) then chain.owner = p.sourceMasterId end
	if (p.sourceName) then chain.name = asString(p.sourceName) or chain.name end
	if (p.sourceMasterName) then chain.master = asString(p.sourceMasterName) or chain.master end
end

local function newSourceChain(p, atMs)
	local chain = {deadline = atMs + SRC_WAIT_MS}
	refineHeader(chain, p)
	return chain
end

local function sourceText(chain)
	local name, master = chain.name, chain.master
	if (name and master) then return name .. " (" .. master .. ")" end
	return name or master
end

function Parser:_recordRecap(kind, p, ev)
	local targetId, sequenceId = p.targetId, p.sequenceId
	self:_recapPush(targetId, ev)
	local chain = p._sourceChain
	if (chain == nil and sequenceId == nil) then return end
	chain = chain or newSourceChain(p, ev.tMs)
	ev.source = sourceText(chain) or ev.source
	if (sequenceId == nil or ev.tMs > chain.deadline) then return end
	chain.entry, chain.combat = ev, self.combat
	ev._sourceSequence = sequenceId
	local byTarget = self._srcPending[kind]
	local bySequence = byTarget[targetId]
	if (not bySequence) then bySequence = {}; byTarget[targetId] = bySequence end
	if (bySequence[sequenceId]) then self:_settleSource(bySequence[sequenceId]) end
	bySequence[sequenceId] = chain
	return chain
end

function Parser:_expireSourceChains()
	local pending = self._srcPending
	if (next(pending.dmg) == nil and next(pending.heal) == nil) then return end
	local now = self:_now()
	for _, byTarget in pairs(pending) do
		for targetId, bySequence in pairs(byTarget) do
			for seq, chain in pairs(bySequence) do
				if (now > chain.deadline) then
					bySequence[seq] = nil
					self:_settleSource(chain)
				end
			end
			if (next(bySequence) == nil) then byTarget[targetId] = nil end
		end
	end
end

function Parser:HasPendingSourceUpdates(combat)
	for _, byTarget in pairs(self._srcPending) do
		for _, bySequence in pairs(byTarget) do
			for _, chain in pairs(bySequence) do
				if (chain.combat == combat) then return true end
			end
		end
	end
	return false
end

function Parser:OnSourceUpdate(kind, p)
	if (self.probe) then self.probe("upd", p) end
	local targetId, sequenceId = p.targetId, p.sequenceId
	if (targetId == nil or sequenceId == nil) then return end
	local byTarget = self._srcPending[kind]
	local bySequence = byTarget[targetId]
	local chain = bySequence and bySequence[sequenceId]
	if (not chain) then
		self:_updateStashedSource(kind, p)
		return
	end
	local expired = self:_now() > chain.deadline
	if (expired or p.isFinalEvent) then
		bySequence[sequenceId] = nil
		if (next(bySequence) == nil) then byTarget[targetId] = nil end
	end
	if (expired) then self:_settleSource(chain); return end
	refineHeader(chain, p)
	local entry, source = chain.entry, sourceText(chain)
	if (source and source ~= entry.source) then
		entry.source = source
		self:_touch(chain.combat)
		if (chain.deathName) then self:_touchRecap(chain, entry) end
	end
	if (p.isFinalEvent or (chain.owner and chain.name) or (chain.roster and chain.roster[chain.id])) then
		self:_settleSource(chain)
	end
end

function Parser:_touchRecap(chain, entry)
	touchDeath(chain.combat)
	local overall = self.segments:GetOverall()
	local actor = overall and overall:GetActor(MDM.attributes.misc, chain.deathName)
	for _, death in ipairs(actor and actor.deathLog or {}) do
		for _, ev in ipairs(death.events) do
			if (ev == entry) then
				if (overall._packDirty) then overall._packDirty[actor] = true end
				touchDeath(overall)
				if (not chain.pending) then
					self:_touch(overall)
					if (self.onOverallRecapUpdate) then self.onOverallRecapUpdate() end
				end
				return
			end
		end
	end
end

-- An opener can receive the owner before the combat flag arrives. Preserve
-- its original roster and timing, applying refinements only to the local copy.
function Parser:_updateStashedSource(kind, p)
	local s = self._stash
	for i = #s, 1, -1 do
		local c = s[i].p
		local chain = c._sourceChain
		if (chain and s[i].kind == kind and c.targetId == p.targetId and c.sequenceId == p.sequenceId) then
			if (self:_now() <= chain.deadline) then
				refineHeader(chain, p)
				c.sourceId, c.sourceMasterId = chain.id, chain.owner
			end
			if (p.isFinalEvent) then c.sequenceId = nil end
			return
		end
	end
end

function Parser:_recapPush(targetId, ev)
	if (not self.roster[targetId]) then return end
	local ring = self._recap[targetId]
	if (not ring) then ring = {first = 1}; self._recap[targetId] = ring end
	local n = #ring + 1
	ring[n] = ev
	local cutoff = (ev.tMs or 0) - self.recapWindowMs
	local first = ring.first
	while (n - first + 1 > RECAP_MAX or (ring[first].tMs or 0) < cutoff) do first = first + 1 end
	if (first > RECAP_MAX) then
		-- more dead entries than the ring holds live ones: compact
		local fresh = {first = 1}
		for i = first, n do fresh[#fresh + 1] = ring[i] end
		self._recap[targetId] = fresh
	else
		ring.first = first
	end
end

-- A fight is a BOSS fight when the toughest thing the group hit was at least a mini-boss
-- (TetraMeter's rule: unit.GetQuality, ranked). When no quality could be read at all, a long fight
-- (>= BOSS_MIN_SEC) stands in for one.
MDM.BOSS_RANK_MIN = 3        -- mini-boss
MDM.BOSS_MIN_SEC = 60

-- the rank of what the group is hitting, once per target per fight (an ObjectId is recycled after
-- its object despawns, so the cache does not outlive the fight)
function Parser:_noteQuality(targetId)
	if (not self.qualityResolver or targetId == nil) then return end
	if (self._quality[targetId] ~= nil) then return end
	local rank = self.qualityResolver(targetId)
	self._quality[targetId] = rank or false
	if (type(rank) == "number" and self.combat) then
		self.combat.qualitySeen = true
		if (rank > (self.combat.maxQuality or -1)) then self.combat.maxQuality = rank end
	end
end

-- The fight's name: the enemy the group hurt most. Failing that (a fight that was all taking
-- hits), the one that hurt the group most.
function Parser.MainTarget(combat)
	local byName = {}
	local container = combat:DamageContainer()
	for _, a in ipairs(container._ActorTable) do
		if (a.grupo) then
			for tname, v in pairs(a.targets or {}) do byName[tname] = (byName[tname] or 0) + v end
		end
	end
	local best, bestV = nil, 0
	for tname, v in pairs(byName) do
		if (v > bestV or (v == bestV and best and tname < best)) then best, bestV = tname, v end
	end
	if (best) then return best end
	for _, a in ipairs(container._ActorTable) do
		if (not a.grupo and (a.total or 0) >= 1 and (a.total or 0) > bestV) then best, bestV = a.nome, a.total end
	end
	return best, bestV
end

function Parser:StartFight(lethalTarget)
	self:_flushPendingDeaths(lethalTarget)
	self._recap = {}                             -- recap rings are per-fight context
	self._quality = {}
	self._ragePending = nil
	-- names are cached per fight: the engine recycles an ObjectId once its object despawns, so a
	-- name kept across fights could label a new mob with a dead one's name (and the table would
	-- grow for the whole session)
	self._nameCache = {}
	self._nameMiss = {}   -- id -> the tick its name was last asked in vain (see NameOf)
	self._abilityName = {}
	if (self.traffic) then self.traffic = {hits = 0, peak = 0, shares = 0} end
	self.combat = self.segments:StartSegment()   -- rotates the previous fight into history
	self.fightStartMs = self:_now()
	self.combat:SetStartTime(self.fightStartMs / 1000)
	self.combat.timeline = {{}, {}}              -- per-second outgoing group damage and healing
	self.combat.timelineGroupOnly = true
	self.combat.buff_uptime = {}                 -- [unitName][resource or legacy name] = {name, ms, count}
	self.combat.detail = Detail.new()
	self.collecting = true
	self.offBattleMs = 0
	self.lastHitMs = self.fightStartMs
	if (self.rageResolver) then
		for id, name in pairs(self.roster) do
			local value = self.rageResolver(id)
			if (value ~= nil) then self:_recordRage(name, self.lastHitMs, value) end
		end
	end
	self:_touch()
	self:_replayStash()
	if (self.onFightStart) then self.onFightStart() end
end

function Parser:StopFight()
	if (self.combat and self.collecting) then
		self:_flushPendingDeaths()
		self.combat:SetEndTime(self.lastHitMs / 1000)
		self:_commitRage()
		self._ragePending = nil
		-- close the uptime stretch of every still-open buff at the fight's end; the buff
		-- itself stays open (it carries into the next fight, clamped to its start)
		for unitId, open in pairs(self._buffOpen) do
			for _, b in pairs(open) do
				self:_accumBuff(unitId, b, self.lastHitMs)
			end
		end
		self:_finishBuffs(self.lastHitMs - self.fightStartMs)
		self.combat:RefreshAmounts()
		self.combat.contra, self.combat._incomingMax = Parser.MainTarget(self.combat)
		if (self.combat.qualitySeen) then
			self.combat.isBoss = (self.combat.maxQuality or 0) >= MDM.BOSS_RANK_MIN
		else
			self.combat.isBoss = self.combat:GetCombatTime() >= MDM.BOSS_MIN_SEC
		end
		local previous = self.segments:GetOverall()
		local offset = floor(previous and previous.end_time or 0)
		local overall = self.segments:MergeIntoOverall(self.combat, self.spellNameResolver)
		-- Only pending sources need the destination and original timeline offset.
		for _, byTarget in pairs(self._srcPending) do
			for _, bySequence in pairs(byTarget) do
				for _, chain in pairs(bySequence) do
					if (chain.combat == self.combat and chain.pending) then
						chain.overall, chain.offset, chain.ordinal = overall, offset, overall.mergedN
					end
				end
			end
		end
		self.collecting = false
		-- the model moved: the fight closed, the overall took it in. A meter showing the overall is
		-- redrawn for this (wantSecondDraw), not at the next event that happens to come along.
		self:_touch()
		-- fight-end hook (Init persists the segment history here); after `collecting`
		-- flips so the callback sees a settled state
		if (self.onFightStop) then self.onFightStop(self.combat) end
		return
	end
	self.collecting = false
end

--------------------------------------------------------------------------------
-- buff uptime (Details! buff uptime; events per the UniverseMeter PlayerBuffs model)
--------------------------------------------------------------------------------
-- accumulate one open stretch into the CURRENT combat, clamped to the fight window
function Parser:_accumBuff(unitId, open, untilMs)
	if (not (self.combat and self.combat.buff_uptime)) then return end
	local name = self.roster[unitId]
	if (not name) then return end
	local fromMs = max(0, open.sinceMs - self.fightStartMs)
	local endMs = untilMs - self.fightStartMs
	if (endMs <= fromMs) then return end
	local byUnit = self.combat.buff_uptime[name]
	if (not byUnit) then byUnit = {}; self.combat.buff_uptime[name] = byUnit end
	local effect = open.resourceId or open.name
	local b = byUnit[effect]
	if (not b) then b = {name = open.name, ms = 0, count = 0, _spans = {}}; byUnit[effect] = b end
	b.ms = b.ms + Detail.addSpan(b._spans, fromMs, endMs)
	b.count = b.count + 1
	b.icon = b.icon or open.icon   -- the icon, resolved at BUFF_ADDED, for the Buffs tab
	b.desc = b.desc or open.desc   -- the description (resolved at BUFF_ADDED) for the hover tooltip
	if (fromMs >= self.lastHitMs - self.fightStartMs) then
		local starts = b._pendingStarts
		if (not starts) then starts = {}; b._pendingStarts = starts end
		starts[#starts + 1] = fromMs
	end
	self:_touch()
end

function Parser:_finishBuffs(bound)
	for name, buffs in pairs(self.combat.buff_uptime) do
		local effects = {}
		for effect, b in pairs(buffs) do
			local seconds, ms = Detail.finishSpans(b._spans, bound)
			if (ms > 0) then
				effects[effect] = seconds
				for _, fromMs in ipairs(b._pendingStarts or {}) do
					if (fromMs >= bound) then b.count = b.count - 1 end
				end
				b.ms, b._spans, b._pendingStarts = ms, nil, nil
			else
				buffs[effect] = nil
			end
		end
		if (next(effects)) then Detail.player(self.combat.detail, name).effects = effects
		else self.combat.buff_uptime[name] = nil end
	end
end

function Parser:BuffUptime(combat, name)
	if (not self.collecting or combat ~= self.combat) then return nil end
	local closed = combat.buff_uptime[name]
	local out
	local now = self:_now() - self.fightStartMs
	for id, member in pairs(self.roster) do
		if (member == name) then
			for _, b in pairs(self._buffOpen[id] or {}) do
				local from = max(0, b.sinceMs - self.fightStartMs)
				if (from < now) then
					if (not out) then out = {} end
					local effect = b.resourceId or b.name
					local stat = out[effect]
					if (not stat) then
						stat = {name = b.name, from = from, count = 0, icon = b.icon, desc = b.desc}
						out[effect] = stat
					end
					stat.count = stat.count + 1
					stat.from = math.min(stat.from, from)
				end
			end
		end
	end
	if (not out) then return closed end
	for effect, stat in pairs(out) do
		local previous = closed and closed[effect]
		stat.ms = now - stat.from
		if (previous) then
			stat.ms = previous.ms + stat.ms - Detail.durationAfter(previous._spans, stat.from)
			stat.count = previous.count + stat.count
			stat.icon, stat.desc = previous.icon or stat.icon, previous.desc or stat.desc
		end
		stat.from = nil
	end
	for effect, b in pairs(closed or {}) do
		if (not out[effect]) then out[effect] = b end
	end
	return out
end

function Parser:ActiveEffectsAt(combat, name, first, last, into)
	if (not self.collecting or combat ~= self.combat) then return end
	local start = self.fightStartMs
	local firstMs, endMs = first * 1000, (last + 1) * 1000
	if (self:_now() - start < firstMs) then return end
	for effect, b in pairs(combat.buff_uptime[name] or {}) do
		if (Detail.spanIntersects(b._spans, firstMs, endMs)) then into[effect] = true end
	end
	for id, member in pairs(self.roster) do
		if (member == name) then
			for _, b in pairs(self._buffOpen[id] or {}) do
				if (b.sinceMs - start < endMs) then into[b.resourceId or b.name] = b end
			end
		end
	end
end

function Parser:_writeRage(name, now, value)
	local detail = self.combat.detail
	local p = detail.players[name]
	if (value == nil and not (p and p.rage)) then return end
	p = p or Detail.player(detail, name)
	Detail.recordRage(detail, p, floor(max(0, now - self.fightStartMs) / 1000), value)
end

-- A grace period can receive changes after the last combat event. Hold these
-- readings until an event confirms their time so that they cannot extend or fold the chart.
function Parser:_recordRage(name, now, value)
	if (now <= self.lastHitMs) then self:_writeRage(name, now, value); return end
	local pending = self._ragePending
	if (not pending) then pending = {}; self._ragePending = pending end
	pending[#pending + 1] = {name = name, time = now, value = value}
end

function Parser:_commitRage()
	local pending = self._ragePending
	if (not pending) then return end
	self._ragePending = nil
	for _, sample in ipairs(pending) do
		if (sample.time <= self.lastHitMs) then self:_writeRage(sample.name, sample.time, sample.value)
		elseif (not self._ragePending) then self._ragePending = {sample}
		else self._ragePending[#self._ragePending + 1] = sample end
	end
end

function Parser:OnRageChanged(p)
	local id = p and p.unitId
	local name = id and self.roster[id]
	if (not (name and self.rageResolver and (self.collecting or self.probe_rage))) then return end
	local value = self.rageResolver(id)
	if (self.probe_rage) then self.probe_rage(name, id == self.avatarId, value) end
	if (self.collecting) then self:_recordRage(name, self:_now(), value); self:_touch() end
end

function Parser:_recordHitEffects(p, attr, sourceId, tags, snapshot)
	if (snapshot and snapshot.tracked) then
		Detail.recordCoverage(p, attr, snapshot.tracked, snapshot.active, snapshot.groups)
	elseif (snapshot == nil and self.trackedEffects) then
		Detail.recordCoverage(p, attr, self.trackedEffects, self._activeEffects[sourceId], self._trackedByName)
	end
	if (type(tags) == "table" and self.tagResolver) then Detail.recordTags(p, tags, self.tagResolver) end
end

-- the key an open stretch is filed under. The instance id is the precise key, but BUFF_ADDED can
-- arrive without one — and then ADD filed under the name while REMOVE looked up `open[nil]`, so the
-- stretch never closed: its uptime was lost (only StopFight swept it) and the entry leaked until
-- the unit left the roster. Both sides now derive the key the same way.
local function buffName(p)
	return asString(p.buffName) or ("buff " .. tostring(p.buffId))
end
function Parser:OnBuffAdded(p)
	if (not (p and self.roster[p.objectId])) then return end
	-- UniverseMeter gates on isNeedVisualize: internal/hidden buffs are noise
	if (p.isNeedVisualize == false) then return end
	-- the name is the same text for every application of the same resource: converted once per
	-- resource id (the icon and the description are cached by it already, in the resolver)
	local res = p.resourceId
	local name = (res ~= nil) and self._buffNameByRes[res] or nil
	if (name == nil) then
		name = buffName(p)
		if (res ~= nil) then self._buffNameByRes[res] = name end
	end
	local open = self._buffOpen[p.objectId]
	if (not open) then open = {}; self._buffOpen[p.objectId] = open end
	-- resolve the icon AND description NOW, while the buff instance is alive (params.buffId is the
	-- instance ObjectId, not a resource BuffId — apitype won't classify it, and on remove the engine
	-- logs "Buff not found"). The resolver also supplies the resource if the event omitted it.
	-- params.resourceId is the buff's RESOURCE id (EventObjectBuffAdded), stable across instances;
	-- the resolver keys its cache on it so a re-applied buff costs no engine calls at all
	local icon, desc, resolved
	if (self.buffIconResolver) then icon, desc, resolved = self.buffIconResolver(p.buffId, res) end
	res = res or resolved
	if (Detail.pendingEffectIds) then self:BindEffect(res) end
	local key = p.buffId or buffName(p)
	local o = open[key]
	if (o and (o.name ~= name or (res ~= nil and o.resourceId ~= res))) then
		self:_closeStretch(p.objectId, open, key, o)
		o = nil
	end
	if (not o) then
		o = {name = name, resourceId = res, sinceMs = self:_now(), icon = icon, desc = desc}
		open[key] = o
		if (self.trackedEffects) then indexEffect(self, p.objectId, o, 1) end
	end
	-- While disabled, only record a source already present in the event.
	if not self.valorSplit and not self.probe_buff and p.casterId == nil then return end
	-- Valor: its caster is read now too, from the instance (nothing of it survives the removal)
	local caster
	local isValor = self:_isValor(res, name)
	if (isValor) then
		if (res ~= nil) then self._valorRes = res end
		caster = p.casterId
		if (caster == nil and self.buffCasterResolver) then caster = self.buffCasterResolver(p.buffId) end
		self:_valorOn(p.objectId, key, o, caster)
	end
	if (self.probe_buff) then self.probe_buff(p, isValor, caster) end   -- /mdm probe valor (Init)
end

-- an open stretch ends: its uptime is counted while a fight is on, and the Valor key moves on to
-- another open application if there is one (ADDED before the old one's REMOVED)
function Parser:_closeStretch(unitId, open, key, b)
	if (self.collecting) then self:_accumBuff(unitId, b, self:_now()) end
	open[key] = nil
	if (self.trackedEffects) then indexEffect(self, unitId, b, -1) end
	if (self._valorKey[unitId] == key) then
		local other
		for k, ob in pairs(open) do
			if (ob.valor) then other = k; break end
		end
		self._valorKey[unitId] = other
	end
end

function Parser:OnBuffRemoved(p)
	if (not (p and self.roster[p.objectId])) then return end
	local open = self._buffOpen[p.objectId]
	if (not open) then return end
	local key = p.buffId or buffName(p)   -- same derivation as OnBuffAdded, so an id-less pair still matches
	local b = open[key]
	if (not b) then return end
	self:_closeStretch(p.objectId, open, key, b)
end

-- A stretch that never closes. A buff that wore off while its bearer was out of range sends no
-- REMOVED here, and nothing else ever closed it: the stretch stayed open for as long as the unit
-- stayed in the roster — counted as worn through every later fight, and swept (an _accumBuff each)
-- at every fight's close, a raid evening's worth of them. The open set is therefore held against
-- what the unit carries NOW (object.GetBuffs, instance ids alone — one engine call): an instance
-- that is gone closes its stretch; one that is up and has no stretch gets one, as a newcomer's
-- standing buffs do (_primeBuffs). Out of a fight, one roster unit every BUFF_SYNC_TICKS ticks, in
-- turn; a unit that cannot be read (out of range) is left for its next turn.
local BUFF_SYNC_TICKS = 3
function Parser:_syncBuffs(unitId)
	local ids = self.buffIdsScanner(unitId)
	if (type(ids) ~= "table") then return end
	local present = {}
	for i = 1, #ids do present[ids[i]] = true end
	local open = self._buffOpen[unitId]
	if (open) then
		for key, b in pairs(open) do
			-- a stretch keyed by an instance id whose instance is gone (a name-keyed one has no id to check)
			if (type(key) ~= "string" and not present[key]) then
				self:_closeStretch(unitId, open, key, b)
			elseif (b.pendingValor and present[key]) then
				self:_valorOn(unitId, key, b, self.buffCasterResolver(key))
			end
		end
	end
	for i = 1, #ids do
		if (not (open and open[ids[i]])) then
			self._buffPrimed[unitId] = nil   -- something is up that no stretch is open for: read them
			self:_primeBuffs(unitId, ids)
			return
		end
	end
end
function Parser:_syncNextBuffs()
	local list = self._buffSyncList
	if (not list) then
		list = {}
		for id in pairs(self.roster) do list[#list + 1] = id end
		self._buffSyncList, self._buffSyncAt = list, 0
	end
	if (#list == 0) then return end
	local at = (self._buffSyncAt or 0) % #list + 1
	self._buffSyncAt = at
	self:_syncBuffs(list[at])
end

--------------------------------------------------------------------------------
-- the Valor split: a support's group buff raises a member's damage by this share (the talent's
-- +25 %, the same at every rank — the ranks change its length). The client gives no number to read,
-- so it is a constant of the addon.
--------------------------------------------------------------------------------
MDM.VALOR_BONUS = 0.25

-- is this buff the Valor? By its resourceId once that was seen beside the name (stable across
-- instances, compared by value), else by the name the client sends (the sysName is a
-- panel slot shared with other procs, not an identity). nil resourceId: by name only.
function Parser:_isValor(resourceId, name)
	if (resourceId ~= nil and self._valorRes ~= nil and resourceId == self._valorRes) then return true end
	return (self.valorName ~= nil and name == self.valorName) or false
end

-- A switch during a fight must not restart uptime or use a stale caster.
-- Read only live instances, since the event cache may contain expired ids.
function Parser:SetValorSplit(enabled)
	if self.valorSplit == enabled then return end
	self.valorSplit = enabled
	self._valorKey, self._valorCaster = {}, {}
	for id, open in pairs(self._buffOpen) do
		local needsScan = false
		for key, b in pairs(open) do
			b.valor, b.casterId, b.pendingValor = nil, nil, nil
			if enabled and self.buffCasterResolver and type(key) ~= "string" and self:_isValor(b.resourceId, b.name) then
				-- Leave the instance pending until a live list confirms it.
				b.pendingValor, needsScan = true, true
			end
		end
		local ids = needsScan and self.buffIdsScanner and self.buffIdsScanner(id)
		if ids then
			for _, key in ipairs(ids) do
				local active = open[key]
				if active and active.pendingValor then
					self:_valorOn(id, key, active, self.buffCasterResolver(key))
				end
			end
			-- A readable list proves that any still-pending instance has expired.
			for key, b in pairs(open) do
				if b.pendingValor then self:_closeStretch(id, open, key, b) end
			end
		end
	end
end

-- a Valor opened on `unitId` under `key` in _buffOpen: mark the stretch, remember its caster
function Parser:_valorOn(unitId, key, open, caster)
	-- A missing read must not erase a caster observed on this live instance.
	-- Never promote the unit-wide reapplication guess to an observation.
	if caster ~= nil and type(key) ~= "string" then open.knownCaster = caster end
	if not self.valorSplit then return end
	caster = caster or open.knownCaster
	if caster == nil and not open.pendingValor then
		-- Only a new application after the previous one ended may use the
		-- last caster. A refresh must not borrow a concurrent buff's source.
		caster = open.casterId
		if not self._valorKey[unitId] then caster = self._valorCaster[unitId] end
	end
	open.valor, open.pendingValor = true, nil
	open.casterId = caster
	if (caster ~= nil) then self._valorCaster[unitId] = caster end
	self._valorKey[unitId] = key
end

-- a hit of `src` (OnDamage, the non-friendly branch): under a support's Valor and with the option
-- on, its share goes to _creditValor. A pet is its own unit and the buff is on the owner; the
-- caster's own Valor on itself is nobody's gift.
function Parser:_valorHit(src, r, key, container, nowSec, snapshot)
	local casterId, casterName
	if (snapshot) then
		casterId, casterName = snapshot.casterId, snapshot.casterName
	else
		local b = self._buffOpen[r.sourceId][key]
		casterId, casterName = b.casterId, self.roster[b.casterId]
	end
	if (casterId ~= r.sourceId) then self:_creditValor(src, r, casterId, container, nowSec, casterName) end
end

-- A hit of `src` under a support's Valor was raised by VALOR_BONUS: the share above the base is
-- the support's. Recorded on both actors and NEVER moved out of total (the member's bar keeps its
-- length; the window draws the share as a second segment, and the support's bar grows by what it
-- gave). The caster unknown or not one of ours: the member's share is still marked, nobody is
-- credited.
function Parser:_creditValor(src, r, casterId, container, nowSec, casterName)
	if (self.traffic) then self.traffic.shares = self.traffic.shares + 1 end
	local bonus = r.amount - r.amount / (1 + MDM.VALOR_BONUS)
	src.valor_recv = (src.valor_recv or 0) + bonus
	local from = src.valor_from
	if (not from) then from = {}; src.valor_from = from end
	local label = casterName or "?"
	from[label] = (from[label] or 0) + bonus
	if (not casterName) then return end
	local sup, supNew = container:GetOrCreateActor(casterId, casterName, nil, true, true)
	if (supNew) then sup.classe = self:ClassOf(casterId) or sup.classe end
	sup.last_event = nowSec
	if (sup.start_time == 0) then sup.start_time = nowSec end
	sup.end_time = nowSec
	sup.valor_given = (sup.valor_given or 0) + bonus
	local to = sup.valor_to
	if (not to) then to = {}; sup.valor_to = to end
	to[r.sourceName] = (to[r.sourceName] or 0) + bonus
end

--------------------------------------------------------------------------------
-- the pre-fight stash
--------------------------------------------------------------------------------
-- A pull's first hits routinely arrive BEFORE the engine raises anyone's combat flag: the opener
-- lands, and object.IsInCombat / EVENT_OBJECT_COMBAT_STATUS_CHANGED follow a moment later. The
-- start gate (in combat, or a killing blow) is right to refuse to open a fight on such a hit — a
-- lingering DoT or a passer-by would open empty fights otherwise — but the refused hit was simply
-- dropped, so every fight lost its opener. Keep the refused roster events for a second instead, and
-- replay them the moment a fight does open (TetraMeter's Stash/Replay). Out of a fight nothing
-- opens, and they expire.
local STASH_MAX = 64
-- An entry lives through the tick it arrived in and the next one (one to two seconds): the stash is
-- stamped with the tick counter, not the clock — a clock read is an engine call, and out of a fight
-- every stashed DoT tick and top-off paid one just to be thrown away a second later.
local STASH_TTL_TICKS = 1

local function copyFields(source)
	local copy = {}
	for key, value in pairs(source) do copy[key] = value end
	return copy
end

-- nil means a live event. false records that nothing was being tracked,
-- even if the player switches tracking on before the pull starts.
local function snapshotEffects(self, kind, sourceId)
	local valor = kind == "dmg" and self.valorSplit and self._valorKey[sourceId]
	if (not valor and not self.trackedEffects) then return false end
	local snapshot = {}
	if (self.trackedEffects) then
		local active = self._activeEffects[sourceId]
		snapshot.tracked = copyFields(self.trackedEffects)
		snapshot.active = active and copyFields(active)
		-- Each selection has its own name groups. Resources discovered later
		-- still need this event in their denominator, with no added hit.
		snapshot.groups = self._trackedByName
	end
	if (valor) then
		local caster = self._buffOpen[sourceId][valor].casterId
		snapshot.valor, snapshot.casterId, snapshot.casterName = true, caster, self.roster[caster]
	end
	return snapshot
end

function Parser:_stashEvent(kind, p)
	local s = self._stash
	if (#s >= STASH_MAX) then
		-- full: keep the newer half (a shift per event is O(n) for every event of a long tail)
		local keep = {}
		for i = math.floor(STASH_MAX / 2) + 1, #s do keep[#keep + 1] = s[i] end
		s = keep
		self._stash = s
	end
	-- a COPY of the fields: the table is the engine's, and nothing says it stays as it was
	local c = copyFields(p)
	if (type(c.targetTags) == "table") then c.targetTags = copyFields(c.targetTags) end
	c._roster, c._pets = self.roster, self.petOwners
	c._effectSnapshot = snapshotEffects(self, kind, c.sourceId)
	if (c.sequenceId ~= nil and self.roster[c.targetId]) then
		c._sourceChain = newSourceChain(p, self:_now())
	end
	s[#s + 1] = {kind = kind, seq = self.tickSeq, p = c}
end

function Parser:_expireStash()
	local s = self._stash
	if (#s == 0) then return end
	local cutoff = self.tickSeq - STASH_TTL_TICKS
	if (s[#s].seq >= cutoff and s[1].seq >= cutoff) then return end   -- nothing to expire
	local keep = {}
	for i = 1, #s do
		if (s[i].seq >= cutoff) then keep[#keep + 1] = s[i] end
	end
	self._stash = keep
end

-- called by StartFight once the segment is open (collecting), so each replayed event is recorded
-- in arrival order, ahead of the event that opened the fight
function Parser:_replayStash()
	local s = self._stash
	if (#s == 0) then return end
	self._stash = {}
	local cutoff = self.tickSeq - STASH_TTL_TICKS
	for i = 1, #s do
		local e = s[i]
		if (e.seq >= cutoff) then
			if (e.kind == "dmg") then self:OnDamage(e.p) else self:OnHeal(e.p) end
		end
	end
end

-- EVENT_OBJECT_COMBAT_STATUS_CHANGED: tracks shouldCollect (the headless fall-back for _anyInCombat
-- when there is no IsInCombat poll) and opens a fight when the AVATAR enters combat (UM opens on the
-- first hit; we also open here so a boss that engages first starts the segment). A group member's
-- flag does not open one: it goes up for a fall or a zone effect somewhere else on the map, and that
-- used to start the clock for the whole group — the group's fight opens on its first hit (OnDamage).
-- In-game the live IsInCombat poll (_anyInCombat) drives the decay, re-checked each tick — not this
-- sticky flag.
function Parser:OnCombatStatus(p)
	if (p.inCombat) then
		if (p.objectId == self.avatarId or self.roster[p.objectId]) then
			self.shouldCollect = true
			self._sweepTick = nil   -- someone just entered combat: the cached sweep is stale
			if (p.objectId == self.avatarId) then
				self._avatarIdleTick = nil   -- ...and so is "the avatar is idle"
				if (not self.collecting) then self:StartFight() end
			end
		end
	else
		if (p.objectId == self.avatarId) then
			self.shouldCollect = false
		end
	end
end

-- "Reset data" (the Details! reset): wipe history/overall/current. Mid-fight the
-- combat-status flag is still up, so the very next event opens a fresh segment.
function Parser:ResetData()
	self:_flushPendingDeaths()
	self.segments = MDM.NewSegmentManager()
	self.combat = nil
	self.collecting = false
	self._recap = {}
	self._stash = {}
	self._srcPending = {dmg = {}, heal = {}}
	if (self._holdingUpdates) then self:_syncUpdateFilters() end
	self._ragePending = nil
	self:_touch()
end

-- the partial resets (Details! "reset overall data" / "remove common segments"). A fight that is
-- still on is not cut short by dropping the finished ones: it stays the current segment and is
-- merged into the overall when it ends, as usual.
function Parser:ResetFights()
	local live = self:IsCollecting()
	self.segments:ClearFights(live)
	if (not live) then
		self.combat = nil   -- pending sources can still belong to Overall and the journal
	end
	self:_touch()
end
function Parser:ResetOverall()
	self.segments:ClearOverall()
	self:_touch()
end

function Parser:Tick(dtMs)
	self.clockMs = self.clockMs + dtMs
	self.tickSeq = self.tickSeq + 1   -- new tick -> the cached roster in-combat sweep expires
	self:_expireStash()
	self:_expireSourceChains()
	if (self._holdingUpdates) then self:_syncUpdateFilters() end
	-- deaths: first what the engine reported since the last tick, then the newcomers' first read, then
	-- (rarely) the whole roster — all BEFORE the off-battle check, so a death lands in its fight
	self:_flushPendingDeaths()
	self:_resolveUnknownDead()
	if (self.tickSeq % self.deadSweepTicks == 0) then self:_sweepDeaths() end
	-- UniverseMeter's combat-decay model (TUMeter SecondTick + ShouldCollectData): while ANYONE is in
	-- combat (the avatar / a roster unit / a roster pet — object.IsInCombat, RE-POLLED every tick) the
	-- off-battle timer resets; once nobody is, it accrues and the fight stops after maxOffBattleMs.
	-- Damage/heal events do NOT reset it (UM doesn't) — only the live combat state does — so a fight
	-- ends promptly when combat genuinely ends and a stray post-fight hit can't hold it open. Headless
	-- (no combatResolver) falls back to the combat-status-event flag (_anyInCombat). StopFight trims
	-- the segment to the last hit and freezes it.
	if (self.collecting) then
		if (self:_anyInCombat()) then
			self.offBattleMs = 0
		else
			self.offBattleMs = self.offBattleMs + dtMs
			if (self.offBattleMs > self.maxOffBattleMs) then self:StopFight() end
		end
	elseif (self.buffIdsScanner and self.tickSeq % BUFF_SYNC_TICKS == 0) then
		self:_syncNextBuffs()   -- out of a fight: the open buff stretches of one unit, held against the engine
	end
end

--------------------------------------------------------------------------------
-- the two combat-event handlers (each is param-scoped to roster units in-game), feeding
-- the real ported classes exactly as Details!'s parser does
--------------------------------------------------------------------------------
-- Start on a roster-involved hit between distinct units once combat is flagged, or on a
-- killing blow. An incoming hit waiting for its source can be replayed as a pull opener.
function Parser:_openForDamage(p)
	local incoming = self.roster[p.targetId]
	local involved = hasOutgoingFilter(self, p) or (p.sourceId ~= nil and incoming)
	if (involved and p.sourceId ~= p.targetId and (self:_anyInCombat() or p.lethal)) then
		self:StartFight(p.lethal and p.targetId or nil)
		return true
	end
	if (involved or (incoming and p.sequenceId ~= nil)) then self:_stashEvent("dmg", p) end
	return false
end

function Parser:_graphSecond()
	local second = floor(max(0, self.lastHitMs - self.fightStartMs) / 1000)
	local detail = self.combat.detail
	if (second >= (detail.last + 1) * detail.step) then Detail.markTime(detail, second) end
	if (self._ragePending) then self:_commitRage() end
	return second
end

local function sourceActor(self, container, r, roster)
	local src, created = container:GetOrCreateActor(r.sourceId, r.sourceName, nil, true, roster[r.sourceId] ~= nil)
	if (created) then src.classe = self:ClassOf(r.sourceId) or src.classe end
	return src
end

local function writeDamage(src, r, petName, ownerId, nowSec, friendly)
	if (not src.end_time or nowSec < src.start_time) then src.start_time = nowSec end
	if (not src.end_time or nowSec >= src.end_time) then src.last_event, src.end_time = nowSec, nowSec end

	if (friendly) then
		-- friendly fire / self-damage (Details! parser, the is_friendly_fire branch):
		-- friendlyfire_total + the per-friend table — NOT total/spells/targets/combat totals
		src.friendlyfire_total = (src.friendlyfire_total or 0) + r.amount
		local friend = src.friendlyfire[r.targetName]
		if (not friend) then friend = {total = 0, spells = {}}; src.friendlyfire[r.targetName] = friend end
		friend.total = friend.total + r.amount
		MDM.damageClass.AddFriendlySpell(friend, r.spellId, r.amount, r.ability)
	else
		src.total = src.total + r.amount
		if (not ownerId) then src.total_without_pet = src.total_without_pet + r.amount end
		src.targets[r.targetName] = (src.targets[r.targetName] or 0) + r.amount

		local spell = src.spells:GetOrCreateSpell(r.spellId, true, r.token)
		if (spell.nome == nil and r.ability) then spell.nome = r.ability end   -- event-carried display name
		if (spell.school == nil and r.school) then spell.school = r.school end
		if (petName and spell.petName == nil) then spell.petName = petName end
		-- spell tables are plain data (no metatable: they must survive the config round-trip), so
		-- the class functions are called directly, Details!-style
		if (r.missType) then
			addDamageMiss(spell, r.targetId, r.targetName, nil, r.sourceName, r.missType)
		else
			addDamageSpell(spell, r.targetId, r.targetName, nil, r.amount, r.sourceName, r.resisted, r.blocked, r.absorbed, r.isCrit, r.isGlancing, r.token)
		end
		if (r.blocked ~= 0 or r.resisted ~= 0 or r.shieldAbsorb ~= 0 or r.multipliers ~= 0) then
			addDamageMitigation(spell, r.block, r.parry, r.resisted, r.barrier, r.shieldAbsorb, r.multipliers)
		end
	end
end

local function writeHeal(src, r, petName, nowSec)
	src.total = src.total + r.effective
	src.totalover = src.totalover + r.overheal
	src.targets[r.targetName] = (src.targets[r.targetName] or 0) + r.effective
	if (not src.end_time or nowSec < src.start_time) then src.start_time = nowSec end
	if (not src.end_time or nowSec >= src.end_time) then src.last_event, src.end_time = nowSec, nowSec end

	local spell = src.spells:GetOrCreateSpell(r.spellId, true)
	if (petName and spell.petName == nil) then spell.petName = petName end
	addHealSpell(spell, r.targetId, r.targetName, nil, r.effective, r.sourceName, r.absorbed, r.isCrit, r.overheal, false)
	if (r.wounds > 0) then spell.wounds = (spell.wounds or 0) + r.wounds end
end

-- Only incoming events can be refined by the subscribed UPDATE filters.
-- A delayed group hit is therefore friendly fire. The victim, incoming total,
-- shields, death and recap have already been recorded on the original event.
local function unresolved(p, r, roster, ownerId)
	return not p.sourceId or (not ownerId and not roster[r.sourceId] and p.sourceHasMaster and not r.sourceMasterId)
end

local function holdSource(self, chain, r, ev, roster, pets, bucket)
	local expired = not chain
	chain = chain or {entry = ev, combat = self.combat, id = r.sourceId, owner = r.sourceMasterId}
	chain.pending, chain.roster, chain.pets, chain.bucket = r, roster, pets, bucket
	if (expired) then self:_settleSource(chain) end
end

function Parser:_settleSource(chain)
	local r = chain.pending
	if (not r) then return end
	chain.pending = nil
	local roster, combat = chain.roster, chain.combat
	local id = chain.id
	local candidate = chain.pets[id] or chain.owner
	local owner, petName
	if (not roster[id] and roster[candidate]) then
		owner = candidate
		petName = chain.name or (id and r.sourceId and r.sourceName)
		r.sourceId, r.sourceName = owner, roster[owner]
	else
		r.sourceName = roster[id] or chain.name or (id and not r.sourceId and ("unit:" .. tostring(id))) or r.sourceName
		r.sourceId = id
	end
	local attr = (chain.entry.kind == "dmg") and 1 or 2
	local src = sourceActor(self, combat[attr], r, roster)
	local second, bucket = chain.entry.tMs / 1000, chain.bucket
	local function apply(actor)
		if (attr == 1) then writeDamage(actor, r, petName, owner, second, src.grupo)
		else writeHeal(actor, r, petName, second) end
	end
	apply(src)
	if (src.grupo) then
		if (attr == 1) then
			combat.totals[1] = combat.totals[1] - r.amount
		else
			local tl = combat.timeline[2]
			tl[bucket] = (tl[bucket] or 0) + r.effective
			if (r.effective > 0) then recordDetail(combat.detail, src.nome, 2, bucket, r.spellId, r.effective) end
		end
	end
	self:_touch(combat)
	local overall = chain.overall
	-- Incoming credit can change the name only on a fight with no outgoing damage.
	-- No group DPS changes here, so most updates need no journal refresh.
	local renamed = false
	if (attr == 1 and not src.grupo and combat._incomingMax and src.total > combat._incomingMax) then
		renamed = combat.contra ~= src.nome
		combat.contra, combat._incomingMax = src.nome, src.total
	end
	if (overall and overall == self.segments:GetOverall()) then
		-- Merge only this source, never the whole fight, its duration or its
		-- victim a second time. An explicit overall reset severs this link.
		local delta = combat[attr].funcao_de_criacao(nil, nil, src.nome)
		delta.nome, delta.grupo, delta.classe = src.nome, src.grupo, src.classe
		apply(delta)
		overall:MergeSource(attr, delta, self.spellNameResolver)
		if (renamed) then
			local position = overall.mergedN - chain.ordinal + 1
			if (position <= #overall.mergedNames) then overall.mergedNames[position] = src.nome end
		end
		if (src.grupo and attr == 1) then overall.totals[1] = overall.totals[1] - r.amount end
		if (src.grupo and attr == 2) then
			local i = floor((chain.offset + bucket) / (overall.timelineStep or 1))
			local tl = overall.timeline[2]
			tl[i] = (tl[i] or 0) + r.effective
			if (i >= MDM.OVERALL_GRAPH_BUCKETS) then
				overall.timeline, overall.timelineStep = MDM.FoldTimeline(overall.timeline, overall.timelineStep or 1, MDM.OVERALL_GRAPH_BUCKETS)
			end
		end
		self:_touch(overall)
		if (self.onOverallRecapUpdate) then self.onOverallRecapUpdate() end
	end
	if (renamed and self.onFightUpdate) then self.onFightUpdate(combat) end
end

function Parser:OnDamage(p)
	if (self.probe) then self.probe("dmg", p) end   -- /mdm probe: the field inventory (Init)
	if (not self.collecting and not self:_openForDamage(p)) then return end
	if (self.traffic) then self.traffic.hits = self.traffic.hits + 1 end

	local r = normDamage(p, self._abilityName)
	-- name resolution, cheapest source first: the roster (already a Lua string), then the per-fight
	-- cache, then the name the event carries (one FromWString, cached), then NameOf (the engine:
	-- IsExist + GetName + FromWS).
	local roster, pets = p._roster or self.roster, p._pets or self.petOwners
	local member = roster[r.targetId]
	r.targetName = member or self._nameCache[r.targetId] or self:_eventName(r.targetId, p.targetName) or self:NameOf(r.targetId)
	self.lastHitMs = self:_now()
	local nowSec = self.lastHitMs / 1000
	local bucket = self:_graphSecond()

	-- A pet's damage lands on its owner. Keep its name for the spell row when available.
	local petName, ownerId = attributeSource(self, r, p, roster, pets)
	local wait = p.sequenceId ~= nil and member and unresolved(p, r, roster, ownerId)

	local container = self.combat[1]

	if (wait) then
		self.combat.totals[1] = self.combat.totals[1] + r.amount
		DMG_EV = {}
	else
		local src = sourceActor(self, container, r, roster)
		local friendly = src.grupo and member
		writeDamage(src, r, petName, ownerId, nowSec, friendly)
		if (not friendly) then self.combat.totals[1] = self.combat.totals[1] + r.amount end
		if (src.grupo and not friendly) then
			local snapshot = p._effectSnapshot
			local valor = self.valorSplit and self._valorKey[r.sourceId]
			if (snapshot ~= nil) then valor = snapshot and snapshot.valor end
			if (valor and not ownerId and r.amount > 0) then self:_valorHit(src, r, valor, container, nowSec, snapshot) end
			if (not pets[r.targetId]) then self:_noteQuality(r.targetId) end
			local tl = self.combat.timeline[1]
			tl[bucket] = (tl[bucket] or 0) + r.amount
			if (r.amount > 0) then
				local detail = recordDetail(self.combat.detail, src.nome, 1, bucket, r.spellId, r.amount)
				if (not (ownerId or r.missType) and (self.trackedEffects or snapshot or p.targetTags)) then
					self:_recordHitEffects(detail, 1, r.sourceId, p.targetTags, snapshot)
				end
			end
		end
	end

	-- roster actors are often CREATED by an incoming hit (the boss engages first), so the
	-- class must resolve on the target path too — srcNew alone left those bars colourless
	local tgt, tgtNew = container:GetOrCreateActor(r.targetId, r.targetName, nil, true, member and true)
	if (tgtNew) then tgt.classe = self:ClassOf(r.targetId) or tgt.classe end
	tgt.damage_taken = tgt.damage_taken + r.amount
	-- (damage_from — who hit this actor — is a Details! field nothing here reads; it is not written)
	-- the Shields mode: what a group member's shields absorbed, on the member (roster victims only —
	-- a boss's barrier is not the group's business)
	if (r.shielded > 0 and member) then
		tgt.totalabsorbed = tgt.totalabsorbed + r.shielded
	end

	-- the recap ring exists for ROSTER targets only (it is what the Death tab replays), and most
	-- damage in a fight lands on the boss: building the entry first meant allocating a table per
	-- event just to have _recapPush drop it
	if (member) then
		-- hpd: what reached the health bar (params.amount — the absorbed part never did), for
		-- ReconstructHP; a miss changes nothing
		local ev = { tMs = self.lastHitMs, kind = "dmg", spellId = r.spellId,
			ability = r.ability, source = r.sourceName, amount = r.amount, lethal = r.lethal or nil,
			crit = r.isCrit or nil, miss = r.missType, hpd = -(p.amount or 0) }
		local chain = self:_recordRecap("dmg", p, ev)
		if (wait) then holdSource(self, chain, r, ev, roster, pets, bucket) end
	end

	-- the event marks the killing blow (UniverseMeter params.lethal): record the death at the exact
	-- moment, with the blow in the recap — whether or not EVENT_UNIT_DEAD_CHANGED got here first. A
	-- blow is proof of an alive->dead edge.
	if (r.lethal and member) then
		if (self.probe) then self.probe("dead", p) end
		self:_recordDeath(r.targetId, member, self.lastHitMs, true)
	end
	self:_touch()
end

function Parser:OnHeal(p)
	if (self.probe) then self.probe("heal", p) end
	-- A heal never opens a fight: a hit does (OnDamage). A top-off after the fight, or the
	-- regeneration of somebody who took a fall, would otherwise rotate a finished segment into
	-- history. A heal just ahead of the first hit is kept and replayed (the stash). Once collecting,
	-- the live combat state (Tick) drives the decay; a recorded heal does not reset the idle window.
	if (not self.collecting) then
		-- every heal reaching us is roster business (healer or target is on a roster filter)
		self:_stashEvent("heal", p)
		return
	end

	local r = normHeal(p)
	local roster, pets = p._roster or self.roster, p._pets or self.petOwners
	local member = roster[r.targetId]
	r.targetName = member or self._nameCache[r.targetId] or self:_eventName(r.targetId, p.targetName) or self:NameOf(r.targetId)
	self.lastHitMs = self:_now()
	local nowSec = self.lastHitMs / 1000
	local bucket = self:_graphSecond()

	local petName, ownerId = attributeSource(self, r, p, roster, pets)
	local wait = p.sequenceId ~= nil and member and unresolved(p, r, roster, ownerId)

	local container = self.combat[2]

	local src
	if (wait) then
		HEAL_EV = {}
	else
		src = sourceActor(self, container, r, roster)
		writeHeal(src, r, petName, nowSec)
	end

	local tgt, tgtNew = container:GetOrCreateActor(r.targetId, r.targetName, nil, true, member and true)
	if (tgtNew) then tgt.classe = self:ClassOf(r.targetId) or tgt.classe end
	tgt.healing_taken = tgt.healing_taken + r.effective
	-- (healing_from, like damage_from, is read by nobody and not written)

	if (member) then
		-- an overheal means the heal hit the health cap: the unit was at FULL health after it —
		-- the anchor ReconstructHP counts from
		local ev = { tMs = self.lastHitMs, kind = "heal",
			spellId = r.spellId, source = r.sourceName, amount = r.effective,
			crit = r.isCrit or nil, hpd = r.effective, full = (r.overheal > 0) or nil }
		local chain = self:_recordRecap("heal", p, ev)
		if (wait) then holdSource(self, chain, r, ev, roster, pets, bucket) end
	end

	self.combat.totals[2] = self.combat.totals[2] + r.effective
	if (src and src.grupo) then
		local tl = self.combat.timeline[2]
		tl[bucket] = (tl[bucket] or 0) + r.effective
		if (r.effective > 0) then
			local detail = recordDetail(self.combat.detail, src.nome, 2, bucket, r.spellId, r.effective)
			if (not ownerId and (self.trackedEffects or p._effectSnapshot)) then
				self:_recordHitEffects(detail, 2, r.sourceId, nil, p._effectSnapshot)
			end
		end
	end
	self:_touch()
end

return Parser
