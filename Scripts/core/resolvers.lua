-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/resolvers.lua — what the addon asks the engine about units,
-- spells and buffs: names, classes, death and combat state, spell names / tooltips / icons, buff
-- data, unit quality, health, the wall clock. Every one of them is guarded the way the live client
-- needs (a stale or despawned id logs a client error, so IsExist goes first), and the answers that
-- cannot change are cached here for the session. Init hands them to the parser and the windows.

local MDM = _G.MDM

local function nameOf(id)
	-- object.GetName on a despawned/out-of-range object logs "interactive object not found"
	-- and bumps ErrorStatistics::errorCounter — once
	-- per damage event for every transient mob target, which is what spammed the log. IsExist
	-- is the non-throwing gate: only call GetName for objects the engine still tracks.
	-- nil when the engine cannot name it now (out of range, not loaded yet): the caller picks its
	-- stand-in, and the parser's name cache never keeps one (it used to keep "unit:<id>" for the
	-- whole fight, the real name arriving a second later notwithstanding)
	if (id == nil or not object.IsExist(id)) then return nil end
	local ws = object.GetName(id)
	local s = ws and FromWS(ws) or nil
	if (s and s ~= "") then return s end
	return nil
end

-- unit class name (e.g. "WARRIOR") for bar colours. The parser only asks for roster ids,
-- but a roster member can still leave range/despawn — guard with the UniverseMeter
-- IsExistPlayer chain (IsExist -> IsUnit -> IsPlayer) before unit.GetClass: on anything
-- else GetClass logs a client error and bumps the handler error counter.
local function classOf(id)
	if (id == nil or not object.IsExist(id)) then return nil end
	if (not object.IsUnit(id) or not object.IsPlayer(id)) then return nil end
	local c = unit.GetClass(id)
	return (type(c) == "table") and c.className or nil
end

-- is a unit dead? true / false / nil = cannot tell. The parser asks when the engine reports a
-- death-status change (EVENT_UNIT_DEAD_CHANGED) and in its rare fallback sweep — not every tick.
-- The AVATAR's OWN death is NOT reliably reported by object.IsDead: that API is for an
-- "interactive object" in the world (a corpse/mob), and reads stale/false for your own avatar —
-- the same self-unreliability as object.IsInCombat. avatar.IsAlive() is the correct self check
-- (false = dead or in purgatory). This is why self-deaths never recorded. UniverseMeter only ever
-- calls object.IsDead on OTHER players, never on the avatar.
-- For other roster members object.IsDead works (UM uses it for other players); guard with
-- object.IsExist first — object.IsDead on a stale objectId (a member who left range / despawned)
-- logs "LuaObjectIsDead ... not found". Repeated calls caused
-- 1632 lines and tripped the EVENT_SECOND_TIMER error counter in one raid. A unit that does not
-- exist here is UNKNOWN, not alive: read as alive, a member who died out of range came back as a
-- second death, and one who got up out of range stayed dead.
local function deadOf(id)
	if (id == nil) then return nil end
	if (id == MDM._avatarId) then return avatar.IsAlive() == false end
	if (not object.IsExist(id)) then return nil end
	return object.IsDead(id) and true or false
end

-- is a unit currently in combat? The parser polls this (avatar + roster + pets) to decide whether
-- a fight starts/continues — the UniverseMeter ShouldCollectData model, which calls
-- object.IsInCombat DIRECTLY. NON-avatar ids MUST be gated behind the non-throwing object.IsExist:
-- a stale objectId (a despawned pet/totem still in petOwners, a member gone out of range) makes
-- object.IsInCombat C-log "LuaObjectIsInCombat ... not an InteractiveObject" on every damage/heal
-- event. Repeated calls flooded the log and increased the
-- EVENT_UNIT_DAMAGE_RECEIVED / EVENT_HEALING_RECEIVED handlers' error counter toward the 100-error
-- auto-disable (mods.txt: out-of-combat healer top-offs while pets had despawned). Same class as
-- deadOf() above and object.GetName. The avatar stays UNGATED: it's the primary short-circuit and
-- always valid, and object.IsExist could read false for the avatar -> poll always false -> fights
-- never start -> no damage rows.
local function inCombatOf(id)
	if (id == nil) then return false end
	if (id == MDM._avatarId) then return object.IsInCombat(id) and true or false end
	if (not object.IsExist(id)) then return false end
	return object.IsInCombat(id) and true or false
end
local function nowStamp()
	local t = common.GetLocalDateTime and common.GetLocalDateTime()
	if (type(t) ~= "table") then return "?" end
	return string.format("%02d.%02d %02d:%02d", t.d or 0, t.m or 0, t.h or 0, t.min or 0)
end

-- The engine's info table for a resource id, chosen by its apitype: the one dispatch the name,
-- the tooltip and the icon of a spell go through. It is what keeps a BuffId away from
-- spellLib.GetDescription — that C-errors ("unexpected type [BuffId]") on every call.
-- Returns the apitype and the table (nil when the id is none of the four or nothing answers).
local function resourceInfo(id)
	local info
	local t = (type(apitype) == "function") and apitype(id) or nil
	if (t == "SpellId") then info = spellLib.GetDescription(id)
	elseif (t == "BuffId") then info = object.GetBuffTooltipInfo(id)
	elseif (t == "AbilityId") then info = avatar.GetAbilityInfo(id)
	elseif (t == "MapModifierId") then info = cartographer.GetMapModifierInfo(id)
	end
	return t, info
end

-- A tooltip description as plain text: a ValuedText (a spell's or an ability's, its params filled
-- in) goes through ToWString first (UniverseMeter GetDescriptionFromID), a WString (a buff
-- resource's, the ModernBossMod buffTooltip path) as it is; HTML-ish <...> tags and runs of spaces
-- go. nil when nothing is left.
local function descText(v)
	if (v == nil) then return nil end
	if ((type(apitype) == "function") and apitype(v) == "ValuedText") then
		v = v:ToWString()   -- ValuedText -> WString
	end
	local s = v and FromWS(v) or nil
	if (type(s) ~= "string") then return nil end
	s = s:gsub("<[^>]+>", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
	return (s ~= "") and s or nil
end

-- spell/ability name for the breakdown rows (resourceInfo). Names are cached by id (resolve once).
-- Falls back to "Melee"/"spell <id>". String keys ARE the name: id-less events (enemy abilities,
-- Fall, Heal) key spells by name.
local _spellNameCache = {}
local function spellNameOf(id)
	if (id == nil) then return "?" end
	if (type(id) == "string") then return MDM.SpellKeyName(id) end   -- a name key may carry the school
	local cached = _spellNameCache[id]
	if (cached ~= nil) then return cached end
	local _, info = resourceInfo(id)
	local nm = (type(info) == "table" and info.name) and FromWS(info.name) or nil
	if (not nm or nm == "") then nm = (id == 1) and "Melee" or ("spell " .. tostring(id)) end
	_spellNameCache[id] = nm
	return nm
end

-- the wall clock in hours (the overall's age is measured across sessions; GetAbsTimeMs is not)
local function nowHour()
	local ms = common.GetLocalDateTimeMs and common.GetLocalDateTimeMs()
	return (type(ms) == "number") and ms / 3600000 or nil
end

-- unit.GetQuality -> a rank the parser compares (0 critter, 1 common, 2 elite, 3 mini-boss,
-- 4 boss / raid elite, 5 raid boss). The UNIT_QUALITY_* values are engine constants; the table is
-- built from whichever of them exist. The parser only asks about targets of EVENT_UNIT_DAMAGE_
-- RECEIVED — units by definition (devices have their own event) — so the one gate is IsExist (the
-- target may already be gone, and a stale id logs a client error). Once per target per fight.
local QUALITY_RANK
local function qualityOf(id)
	if (not QUALITY_RANK) then
		QUALITY_RANK = {}
		-- _G[name], not rawget: client 18.0 puts a client constant into _G on its first read, so
		-- rawget saw none of them and the boss verdict fell back to the fight's length
		local function q(name, rank) local v = _G[name]; if (v ~= nil) then QUALITY_RANK[v] = rank end end
		q("UNIT_QUALITY_CRITTER", 0); q("UNIT_QUALITY_COMMON", 1)
		q("UNIT_QUALITY_ELITE", 2); q("UNIT_QUALITY_FLAVOR_ELITE", 2)
		q("UNIT_QUALITY_MINI_BOSS", 3)
		q("UNIT_QUALITY_BOSS", 4); q("UNIT_QUALITY_RAID_ELITE", 4)
		q("UNIT_QUALITY_RAID_BOSS", 5)
	end
	if (id == nil or not object.IsExist(id)) then return nil end
	if (not object.IsUnit(id)) then return nil end
	local v = unit.GetQuality(id)
	return (v ~= nil) and QUALITY_RANK[v] or nil
end

-- spell/ability tooltip info {name, description} for the icon-hover tooltip (the native ability
-- tooltip): resourceInfo's table, its description through descText. Cached by id; string keys
-- (id-less) carry only the name; nil when nothing resolves.
local _spellTipCache = {}
local function spellTipInfo(id)
	if (id == nil) then return nil end
	if (type(id) == "string") then return {name = MDM.SpellKeyName(id)} end
	local cached = _spellTipCache[id]
	if (cached ~= nil) then return cached or nil end
	local _, info = resourceInfo(id)
	-- false = looked up, nothing to show; the cache keeps that answer too
	---@type table|false
	local out = false
	if (type(info) == "table") then
		local nm = info.name and FromWS(info.name) or nil
		local desc = descText(info.description)
		if (nm or desc) then out = {name = nm, description = desc} end
	end
	_spellTipCache[id] = out
	return out or nil
end

-- spell/ability/buff ICON for the breakdown rows (UniverseMeter GetTextureFromID model):
-- resourceInfo's table carries .texture/.image for buff/ability/map-modifier ids, and a SpellId
-- whose GetDescription carries none gets spellLib.GetIcon. Returns an engine texture object
-- (DF:SetTexture -> SetBackgroundTexture) or nil.
-- String keys (id-less enemy abilities, "Heal"/"Fall") have no icon. Cached by id; a resolved
-- miss is cached as `false` so we never re-query a textureless id.
local _spellIconCache = {}
local function spellIconOf(id)
	-- ids are ResourceId USERDATA (SpellId/AbilityId/BuffId/MapModifierId), NOT Lua numbers —
	-- that's why apitype() classifies them. Only STRING keys (id-less enemy abilities, "Heal"/
	-- "Fall") and nil have no icon; everything else goes through the apitype dispatch (the melee
	-- fallback 1 is a plain number -> apitype nil -> no icon, which is correct).
	if (id == nil or type(id) == "string") then return nil end
	local cached = _spellIconCache[id]
	if (cached ~= nil) then return cached or nil end   -- false sentinel => resolved, no icon
	local t, info = resourceInfo(id)
	local tex = (type(info) == "table") and (info.texture or info.image) or nil
	if (not tex and t == "SpellId") then tex = spellLib.GetIcon(id) end
	_spellIconCache[id] = tex or false
	return tex
end

-- The client raises an error on a missing key before GetTexture can return nil.
local function textureIfPresent(group, key)
	if (group and group:HasTexture(key)) then return group:GetTexture(key) end
	return nil
end

-- class icon for the meter bar rows (the 11 classes + Unknown), from the "classicons" texture
-- group declared in AddonDesc (assets from OLDodin's Universe). className from unit.GetClass is
-- UPPERCASE ("WARRIOR"); the texture item names are TitleCase + "Icon" ("WarriorIcon"). The group
-- loads lazily once; results cached by className; nil headless (no texture group API). Exposed as
-- MDM.ClassIcon so the window's BuildMeterEntries can stamp entry.icon.
local _classIconGroup, _classIconGroupTried, _classIconCache = nil, false, {}
local function classIconOf(className)
	-- Both new actors and restored fights use the Details sentinel "UNKNOW".
	if (type(className) ~= "string" or className == "" or className == "UNKNOW") then className = "UNKNOWN" end
	local cached = _classIconCache[className]
	if (cached ~= nil) then return cached or nil end
	if (not _classIconGroupTried) then
		_classIconGroupTried = true
		_classIconGroup = common.GetAddonRelatedTextureGroup and common.GetAddonRelatedTextureGroup("classicons", true)
	end
	local item = className:sub(1, 1):upper() .. className:sub(2):lower() .. "Icon"
	local tex = textureIfPresent(_classIconGroup, item)
	if (not tex and item ~= "UnknownIcon") then
		tex = textureIfPresent(_classIconGroup, "UnknownIcon")
	end
	_classIconCache[className] = tex or false
	return tex
end
MDM.ClassIcon = classIconOf

-- window icon by name ("Close", "Lock", "Grip", ...) from the "uiicons" texture group declared in
-- AddonDesc (Widgets/Textures/Icons.xdb, built by scripts/gen-icons.py). Same lazy group + cache as
-- the class icons; nil headless or for an unknown name — the windows then keep their text captions.
local _uiIconGroup, _uiIconGroupTried, _uiIconCache = nil, false, {}
local function uiIconOf(name)
	if (type(name) ~= "string" or name == "") then return nil end
	local cached = _uiIconCache[name]
	if (cached ~= nil) then return cached or nil end
	if (not _uiIconGroupTried) then
		_uiIconGroupTried = true
		_uiIconGroup = common.GetAddonRelatedTextureGroup and common.GetAddonRelatedTextureGroup("uiicons", true)
	end
	local tex = textureIfPresent(_uiIconGroup, name .. "Icon")
	_uiIconCache[name] = tex or false
	return tex
end
MDM.UiIcon = uiIconOf

-- buff icon AND description, resolved at BUFF_ADDED time. params.buffId from EVENT_OBJECT_BUFF_ADDED
-- is the buff INSTANCE id (an ObjectId), not a resource BuffId — apitype won't classify it, so
-- spellIconOf/spellTipInfo can't be used; object.GetBuffInfo(instanceId).texture is the renderable
-- icon, and the description comes from the RESOURCE buff (GetBuffInfo().buffId ->
-- GetBuffTooltipInfo(resId).description, a WString — the ModernBossMod buffTooltip path). MUST be
-- called while the instance is alive (on remove the engine logs "Buff not found" + bumps the error
-- counter) — the parser calls this from OnBuffAdded. Returns (icon, desc, resourceId).
-- Keyed by the buff's RESOURCE id, which EventObjectBuffAdded carries as params.resourceId —
-- stable across instances, unlike params.buffId, which is the live instance's ObjectId. A buff
-- resource's icon and description do not change at runtime, so one resolve per buff KIND lasts
-- the session; before this, every proc and every HoT re-tick re-ran GetBuffInfo +
-- GetBuffTooltipInfo + apitype + FromWS + four gsubs, for every roster member.
local _buffInfoCache = {}
local function buffInfoOf(buffInstanceId, resourceId, info)
	local hit = (resourceId ~= nil) and _buffInfoCache[resourceId] or nil
	if (hit) then return hit.icon, hit.desc, resourceId end
	if (buffInstanceId == nil) then return nil, nil, resourceId end
	info = info or object.GetBuffInfo(buffInstanceId)
	if (type(info) ~= "table") then return nil, nil, resourceId end
	-- no resourceId on the event (older client): fall back to the one GetBuffInfo reports, which
	-- still saves the tooltip chain on every repeat
	local key = resourceId or info.buffId
	hit = (key ~= nil) and _buffInfoCache[key] or nil
	if (hit) then return hit.icon, hit.desc, key end
	local icon = info.texture or info.image
	local desc
	if (info.buffId) then   -- the resource BuffId carries the tooltip description (WString)
		local tip = object.GetBuffTooltipInfo(info.buffId)
		desc = descText(tip and tip.description)
	end
	if (key ~= nil) then _buffInfoCache[key] = {icon = icon, desc = desc} end
	return icon, desc, key
end

-- The instance ids of the buffs a unit carries NOW — object.GetBuffs alone, no GetBuffInfo: what the
-- parser's sweep over open stretches (_syncBuffs) holds its set against, one unit a few seconds.
-- The same gate as standingBuffsOf below; nil = cannot read (out of range: the parser tries later).
local function buffIdsOf(unitId)
	if (unitId == nil) then return nil end
	if (unitId ~= MDM._avatarId and not object.IsExist(unitId)) then return nil end
	if (object.HasBuffManager and not object.HasBuffManager(unitId)) then return nil end
	local ids = object.GetBuffs(unitId, true)
	return (type(ids) == "table") and ids or nil
end

-- The buffs a unit ALREADY carries, for the parser's _primeBuffs (buff events only report changes).
-- object.GetBuffs(id, true) skips the needVisualize == false ones, the same filter OnBuffAdded
-- applies. It wants an existing object with a buff manager, so a stranger is gated behind the
-- non-throwing object.IsExist (the avatar is not: IsExist can read false for it, see inCombatOf).
-- nil = could not read (the parser retries on a later roster); a table = the buffs, maybe none.
-- A reconciliation already has the live IDs. Only new instances need
-- reading, and their localized names share the ADDED event's cache.
local function standingBuffsOf(unitId, ids, open, names)
	ids = ids or buffIdsOf(unitId)
	if (not ids) then return nil end
	names = names or {}
	local out = {}
	for _, instanceId in ipairs(ids) do
		local info = not (open and open[instanceId]) and object.GetBuffInfo(instanceId)
		if (type(info) == "table" and info.name ~= nil) then
			local name = names[info.buffId] or FromWS(info.name)
			if (type(name) == "string" and name ~= "") then
				if (info.buffId) then names[info.buffId] = name end
				local icon, desc = buffInfoOf(instanceId, info.buffId, info)
				-- the caster rides along for free (the Valor split wants it; see buffCasterOf)
				out[#out + 1] = {key = instanceId, resourceId = info.buffId, name = name,
					icon = icon, desc = desc, caster = info.casterId}
			end
		end
	end
	return out
end

-- Who put a buff on a unit: BuffInfo.casterId (client 18.0 dropped the producer table from
-- BuffInfo). On 17.x the producer was nil on some stack refreshes; whether 18.0's casterId can be
-- nil the same way is not proven in game, so GetBuffProducer is asked when it is (ModernUI's lesson).
-- Read at BUFF_ADDED while the instance is alive, and only for the one buff the parser splits
-- damage by (Valor): every instance has its own caster, so a resource-keyed cache cannot hold it.
-- nil when the client cannot tell ("если его можно получить").
local function buffCasterOf(buffInstanceId)
	if (buffInstanceId == nil) then return nil end
	local info = object.GetBuffInfo(buffInstanceId)
	local caster = (type(info) == "table") and info.casterId or nil
	if (caster ~= nil) then return caster end
	local producer = object.GetBuffProducer(buffInstanceId)
	return (type(producer) == "table") and producer.casterId or nil
end

-- a unit's max health, asked once per death so the recap can show health as percentages (see
-- Parser.ReconstructHP). A dead unit still exists; a stranger is gated behind object.IsExist.
local function healthLimitOf(unitId)
	if (unitId == nil) then return nil end
	if (unitId ~= MDM._avatarId and not object.IsExist(unitId)) then return nil end
	local info = object.GetHealthInfo(unitId)
	local limit = (type(info) == "table") and info.limit or nil
	return (type(limit) == "number" and limit > 0) and limit or nil
end

local function rageOf(id)
	if (id == nil) then return nil end
	if (id ~= MDM._avatarId and not object.IsExist(id)) then return nil end
	if (not object.IsUnit(id)) then return nil end
	local value = unit.GetRage(id)
	if (type(value) == "number" and value >= 0 and value <= 100) then return value end
end

local tagInfo = setmetatable({}, {__mode = "k"})
local function combatTagOf(tag)
	local info = tagInfo[tag]
	if (info == nil) then
		local t = type(tag)
		if (t ~= "userdata" and t ~= "table") then return nil end
		if (t == "userdata" and apitype(tag) ~= "CombatTagId") then return nil end
		local data = tag.GetInfo and tag:GetInfo()
		if (type(data) == "table" and data.name) then
			info = {name = FromWS(data.name), helpful = data.isHelpful}
		else
			info = false
		end
		tagInfo[tag] = info
	end
	if (info) then return info.name, info.helpful end
end

MDM.Resolve = {
	nameOf = nameOf, classOf = classOf, deadOf = deadOf, inCombatOf = inCombatOf,
	nowStamp = nowStamp, nowHour = nowHour, qualityOf = qualityOf, healthLimitOf = healthLimitOf,
	spellNameOf = spellNameOf, spellTipInfo = spellTipInfo, spellIconOf = spellIconOf,
	buffInfoOf = buffInfoOf, buffIdsOf = buffIdsOf, standingBuffsOf = standingBuffsOf,
	buffCasterOf = buffCasterOf, rageOf = rageOf, combatTagOf = combatTagOf,
}
