-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: tests/core/test_resolvers.lua — what the addon asks the engine about units,
-- spells and buffs (Scripts/core/resolvers.lua), against a mock engine that counts the asks. The
-- apitype dispatch (SpellId / BuffId / AbilityId / MapModifierId) had no headless test before: no
-- other test defines apitype. Run from repo root: luajit tests/core/test_resolvers.lua

--------------------------------------------------------------------------------
-- mock engine: resource ids are tables carrying their apitype; every API call is counted
--------------------------------------------------------------------------------
local calls = {}
local function count(name) calls[name] = (calls[name] or 0) + 1 end
local function ws(s) return {ws = s} end
_G.userMods = {
	ToWString = function(s) return ws(s) end,
	FromWString = function(w) count("FromWString"); if (type(w) == "table") then return w.ws end return w end,
}
_G.apitype = function(v) return (type(v) == "table") and v.kind or nil end
local function id(kind, name) return {kind = kind, name = name} end
local FIREBALL, FIREBALL_PLAIN = id("SpellId", "Fireball"), id("SpellId", "Frost")
local MIGHT, KICK, FOG = id("BuffId", "Might"), id("AbilityId", "Kick"), id("MapModifierId", "Fog")
local GHOST = id("SpellId", "")   -- the engine answers, with no name

local exists = {[1] = true, [2] = true, [3] = true, [10] = true}
local AVATAR = 1
_G.object = {
	IsPlayer = function(u) return u ~= 3 end,
	IsExist = function(u) count("IsExist"); return exists[u] or false end,
	GetName = function(u) count("GetName"); return ({[2] = ws("Bob"), [3] = ws("")})[u] end,
	IsUnit = function(u) return u ~= 10 end,
	IsDead = function(u) count("IsDead"); return u == 3 end,
	IsInCombat = function(u) count("IsInCombat"); return u == 2 or u == AVATAR end,
	GetBuffTooltipInfo = function(r)
		count("GetBuffTooltipInfo")
		if (r == MIGHT) then return {name = ws("Might"), description = ws("<b>Strength</b>   up  "), texture = "tex:Might"} end
		if (r == 900) then return {description = ws("<i>Steady</i>   hands")} end
	end,
	GetBuffInfo = function(inst)
		count("GetBuffInfo")
		if (inst == 7001 or inst == 7002) then
			return {name = ws("Steady"), texture = "tex:Steady", buffId = 900, casterId = (inst == 7001) and 2 or nil}
		end
	end,
	GetBuffProducer = function(inst) count("GetBuffProducer"); return (inst == 7002) and {casterId = 3} or nil end,
	GetBuffs = function(u) count("GetBuffs"); return (u == 2) and {7001, 7002} or nil end,
	GetHealthInfo = function(u) count("GetHealthInfo"); return {limit = (u == 2) and 5000 or 0} end,
}
_G.unit = {
	GetClass = function(u) return (u == 2) and {className = "MAGE"} or "nope" end,
	GetQuality = function(u) count("GetQuality"); return (u == 2) and 104 or nil end,
}
_G.avatar = {
	IsAlive = function() count("IsAlive"); return false end,
	GetAbilityInfo = function(a) count("GetAbilityInfo"); return (a == KICK) and {name = ws("Kick"), image = "img:Kick"} or nil end,
}
_G.spellLib = {
	GetDescription = function(s)
		count("GetDescription")
		if (s == FIREBALL) then
			return {name = ws("Fireball"), texture = "tex:Fireball",
				description = {kind = "ValuedText", ToWString = function() return ws("Burns  for <c>100</c>   fire") end}}
		end
		if (s == FIREBALL_PLAIN) then return {name = ws("Frost")} end   -- no texture: GetIcon answers
		if (s == GHOST) then return {name = ws("")} end
	end,
	GetIcon = function(s) count("GetIcon"); return (s == FIREBALL_PLAIN) and "icon:Frost" or nil end,
}
_G.cartographer = {GetMapModifierInfo = function(m) count("GetMapModifierInfo"); return (m == FOG) and {name = ws("Fog"), texture = "tex:Fog"} or nil end}
-- The client raises an error on GetTexture for an absent key.
local function textureGroup(name, items)
	return {
		HasTexture = function(_, item) count("has:" .. item); return items[item] ~= nil end,
		GetTexture = function(_, item)
			count(name)
			return assert(items[item], "Can't find related texture with key '" .. item .. "'")
		end,
	}
end
local classes = {WarriorIcon = "cls:WarriorIcon", UnknownIcon = "cls:UnknownIcon"}
local groups = {
	classicons = textureGroup("classicons", classes),
	uiicons = textureGroup("uiicons", {CloseIcon = "ui:Close"}),
}
_G.group = {GetMembers = function() return { {id = 2, name = ws("")}, {id = 99, name = ws("")}, {id = 3, name = ws("Tank")} } end}
_G.common = {
	GetLocalDateTime = function() return {d = 25, m = 9, h = 21, min = 5} end,
	GetLocalDateTimeMs = function() return 7200000 end,
	GetAddonRelatedTextureGroup = function(name) count("group:" .. name); return groups[name] end,
}
_G.UNIT_QUALITY_COMMON, _G.UNIT_QUALITY_BOSS, _G.UNIT_QUALITY_RAID_BOSS = 101, 104, 105

dofile("Scripts/Utils.lua")
dofile("Scripts/classes/Core.lua")
dofile("Scripts/core/resolvers.lua")
dofile("Scripts/core/roster.lua")
local MDM = _G.MDM
MDM._avatarId = AVATAR
local R = MDM.Resolve

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-60s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-60s = %s (want %s)", label, tostring(got), tostring(want))) end
end
local function asked(name) local n = calls[name] or 0; calls[name] = 0; return n end

print("== units: names, classes, death, combat ==")
eq("a name the engine has", R.nameOf(2), "Bob")
eq("an object gone: nothing, GetName not asked", tostring(R.nameOf(99)) .. "/" .. asked("GetName"), "nil/1")
eq("an empty name: nothing (the caller picks the stand-in)", R.nameOf(3), nil)
eq("no id at all: nothing", R.nameOf(nil), nil)
eq("a player's class", R.classOf(2), "MAGE")
eq("not a player: no class", R.classOf(3), nil)
eq("not a unit: no class", R.classOf(10), nil)
eq("gone: no class", R.classOf(99), nil)
eq("the avatar's death is avatar.IsAlive's", tostring(R.deadOf(AVATAR)) .. "/" .. asked("IsAlive") .. "/" .. asked("IsDead"), "true/1/0")
eq("another unit: object.IsDead", R.deadOf(3), true)
eq("...alive", R.deadOf(2), false)
eq("gone: cannot tell", R.deadOf(99), nil)
eq("in combat: the avatar, not gated", R.inCombatOf(AVATAR), true)
eq("a member in combat", R.inCombatOf(2), true)
asked("IsInCombat")
eq("gone: not in combat, IsInCombat not asked", tostring(R.inCombatOf(99)) .. "/" .. asked("IsInCombat"), "false/0")

print("== spell names: the apitype dispatch, cached ==")
eq("a SpellId: spellLib.GetDescription", R.spellNameOf(FIREBALL), "Fireball")
eq("...asked once", R.spellNameOf(FIREBALL) .. "/" .. asked("GetDescription"), "Fireball/1")
eq("a BuffId: object.GetBuffTooltipInfo", R.spellNameOf(MIGHT), "Might")
eq("an AbilityId: avatar.GetAbilityInfo", R.spellNameOf(KICK), "Kick")
eq("a MapModifierId: cartographer.GetMapModifierInfo", R.spellNameOf(FOG), "Fog")
eq("an id with an empty name: spell <id>", R.spellNameOf(GHOST):sub(1, 6), "spell ")
eq("melee (1, no apitype)", R.spellNameOf(1), "Melee")
eq("a name key is the name, its school cut off", R.spellNameOf("Bite|ENUM_SubElement_FIRE"), "Bite")
eq("nothing", R.spellNameOf(nil), "?")

print("== spell tooltips: name and description, tags and runs of spaces cleaned ==")
local tip = R.spellTipInfo(FIREBALL)
eq("a spell's name", tip and tip.name, "Fireball")
eq("its ValuedText description, as a WString, cleaned", tip and tip.description, "Burns for 100 fire")
local buffTip = R.spellTipInfo(MIGHT)
eq("a buff resource's WString description", buffTip and buffTip.description, "Strength up")
eq("an id-less name key: the name alone", R.spellTipInfo("Bite").name, "Bite")
asked("GetMapModifierInfo")
eq("nothing to show: nil", R.spellTipInfo(id("MapModifierId", "?")), nil)
eq("...and that answer is kept", tostring(R.spellTipInfo(id("MapModifierId", "?"))) .. "/" .. asked("GetMapModifierInfo"), "nil/2")
asked("GetDescription")
local ghostTip = {R.spellTipInfo(GHOST), R.spellTipInfo(GHOST)}
eq("an empty name comes back as the engine gave it", ghostTip[1] and ghostTip[1].name, "")
eq("...resolved once", (ghostTip[1] == ghostTip[2]) and asked("GetDescription"), 1)

print("== spell icons ==")
eq("a SpellId's own texture", R.spellIconOf(FIREBALL), "tex:Fireball")
eq("a SpellId without one: spellLib.GetIcon", R.spellIconOf(FIREBALL_PLAIN), "icon:Frost")
eq("a BuffId", R.spellIconOf(MIGHT), "tex:Might")
eq("an AbilityId's image", R.spellIconOf(KICK), "img:Kick")
eq("a MapModifierId", R.spellIconOf(FOG), "tex:Fog")
eq("a name key has none", R.spellIconOf("Bite"), nil)
asked("GetIcon"); asked("GetDescription")
eq("a miss is resolved once", tostring(R.spellIconOf(GHOST)) .. tostring(R.spellIconOf(GHOST)) .. "/" .. asked("GetDescription") .. "/" .. asked("GetIcon"), "nilnil/1/1")

print("== class and window icons: one texture group each, cached ==")
eq("a class icon by its TitleCase name", MDM.ClassIcon("WARRIOR"), "cls:WarriorIcon")
eq("the actor container's default class", MDM.ClassIcon("UNKNOW"), "cls:UnknownIcon")
eq("no class: the Unknown icon", MDM.ClassIcon(nil), "cls:UnknownIcon")
eq("the sentinel shares the default cache entry", asked("has:UnknownIcon"), 1)
eq("a class without its own: Unknown", MDM.ClassIcon("PALADIN"), "cls:UnknownIcon")
MDM.ClassIcon("PALADIN")
eq("a missing class is checked once", asked("has:PaladinIcon"), 1)
classes.UnknownIcon = nil
eq("no fallback texture either", MDM.ClassIcon("FUTURE"), nil)
classes.UnknownIcon = "cls:UnknownIcon"
MDM.ClassIcon("WARRIOR")
eq("the group asked for once", asked("group:classicons"), 1)
eq("a window icon", MDM.UiIcon("Close"), "ui:Close")
eq("an unknown one: none", MDM.UiIcon("Nope"), nil)
asked("uiicons")
eq("...and not asked again", tostring(MDM.UiIcon("Nope")) .. "/" .. asked("uiicons"), "nil/0")
eq("a missing window icon is checked once", asked("has:NopeIcon"), 1)

print("== buffs ==")
local icon, desc = R.buffInfoOf(7001, 900)
eq("an instance's icon", icon, "tex:Steady")
eq("its resource's description, cleaned", desc, "Steady hands")
asked("GetBuffInfo"); asked("GetBuffTooltipInfo")
R.buffInfoOf(7002, 900)
eq("another instance of the same resource: nothing asked", asked("GetBuffInfo") + asked("GetBuffTooltipInfo"), 0)
eq("no resource id on the event: GetBuffInfo's buffId is the key", select(2, R.buffInfoOf(7002, nil)), "Steady hands")
eq("the ids a unit carries", #(R.buffIdsOf(2) or {}), 2)
eq("a unit gone: cannot read", R.buffIdsOf(99), nil)
asked("GetBuffInfo"); asked("FromWString")
local names = {}
local standing = R.standingBuffsOf(2, nil, nil, names)
eq("what a unit already carries, named", standing and standing[1].name, "Steady")
eq("standing effect instance", standing[1].key, 7001)
eq("standing effect resource", standing[1].resourceId, 900)
eq("each standing instance read once", asked("GetBuffInfo"), 2)
eq("one name conversion for both instances", asked("FromWString"), 1)
asked("GetBuffs")
local delta = R.standingBuffsOf(2, {7001, 7002}, {[7001] = standing[1]}, names)
eq("scan reuses a list already read", asked("GetBuffs"), 0)
eq("one read for one missing instance", asked("GetBuffInfo"), 1)
eq("an existing resource needs no conversion", asked("FromWString"), 0)
eq("only the new instance returned", #delta == 1 and delta[1].key, 7002)
eq("...with the caster the instance names", standing and standing[1].caster, 2)
eq("a caster from the instance", R.buffCasterOf(7001), 2)
eq("no caster on the instance: GetBuffProducer answers", R.buffCasterOf(7002), 3)

print("== the roster: a member's own name, else the engine's, else the stand-in ==")
local roster = MDM.Roster.build(AVATAR)
eq("a member the group names", roster[3], "Tank")
eq("a member named by the engine", roster[2], "Bob")
eq("a member the engine cannot name: the stand-in, never dropped", roster[99], "unit:99")
eq("the avatar is in it whatever it is called", roster[AVATAR] ~= nil, true)

print("== quality, health, the clock ==")
eq("a boss", R.qualityOf(2), 4)
eq("gone: nil, GetQuality not asked", tostring(R.qualityOf(99)) .. "/" .. asked("GetQuality"), "nil/1")
eq("a unit's max health", R.healthLimitOf(2), 5000)
eq("a zero limit is no limit", R.healthLimitOf(3), nil)
eq("the wall clock stamp", R.nowStamp(), "25.09 21:05")
eq("the wall clock in hours", R.nowHour(), 2)
common.GetLocalDateTime = nil
eq("no clock: ?", R.nowStamp(), "?")

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
