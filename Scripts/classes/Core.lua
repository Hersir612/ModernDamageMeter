-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/classes/Core.lua
-- Namespace + enums + helpers for the ported Details! data model (classes/).
-- MDM is the Details222/_detalhes analog. Class tables are pre-created here so each
-- per-class file can attach its methods (the engine shares state via globals + the
-- AddonDesc load order, exactly like Details!'s boot.lua pre-creating the classes).

-- Allods sandbox forbids implicit global *variables* (functions are exempt), so the
-- namespace must be declared via Global() — a plain `_G.MDM = {}` is rejected by the
-- runtime ("Can't write to undeclared global variable"). Headless (luajit tests) has no
-- Global(); fall back to a plain assignment. Same idiom as fw.lua's LibStub bootstrap.
local MDM = rawget(_G, "MDM")
if (not MDM) then
	MDM = {}
	-- a plain read of Global: client 18.0 puts a client global into _G on its first read, so rawget sees nil until then
	if (type(Global) == "function") then Global("MDM", MDM) else _G.MDM = MDM end
end

MDM.VERSION = "0.1.0-dev"

-- actor.tipo / container-type codes — faithful to Details! (atributos: dano/cura/recurso/misc = 1..4)
MDM.attributes = {damage = 1, heal = 2, energy = 3, misc = 4}
MDM.container_type = {
	CONTAINER_DAMAGE_CLASS = 1, CONTAINER_HEAL_CLASS = 2,
	CONTAINER_ENERGY_CLASS = 3, CONTAINER_MISC_CLASS = 4,
}

-- pcall wrapper (DF:Dispatch analog)
function MDM:Dispatch(func, ...)
	if (type(func) ~= "function") then return end
	local ok, a, b, c, d = pcall(func, ...) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	if (ok) then return a, b, c, d end
end

-- The key a spell is saved under (core/pack.lua): an id-less spell's own key (a name, melee's 1),
-- else the name its event carried, else the resolver's name for its id, else "spell <id>". A fight
-- restored from the config keys its spells by it, and so a live spell finds its restored row by it
-- (classes/merge.lua).
function MDM.SpellPackKey(id, name, nameOf)
	local t = type(id)
	if (t == "string" or t == "number") then return id end
	return name or (nameOf and nameOf(id)) or ("spell " .. tostring(id))
end

-- Sort tiebreaker: Details! seeds actor.total/etc. with a tiny number so equal-total
-- actors keep a deterministic order. Upstream uses math.random(1000,9000)/1e6; we use a
-- deterministic counter (reproducible). Tests override this to return 0 for exact asserts.
MDM._orderSeq = 0
function MDM:GetOrderNumber()
	MDM._orderSeq = MDM._orderSeq + 1
	return MDM._orderSeq / 1000000
end

-- The parser works in client milliseconds. Views use the same clock in seconds.
-- The engine's table is looked up once it exists (headless it may appear after this file loads).
local commonApi
local function getTimeMs()
	local c = commonApi
	if (c == nil) then
		c = common
		if (type(c) ~= "table") then return 0 end
		commonApi = c
	end
	local clock = c.GetAbsTimeMs
	if (clock) then return clock() end
	return 0
end
MDM.GetTimeMs = getTimeMs
function MDM:GetTime() return getTimeMs() / 1000 end

-- Spell keys. An event with a resource id keys its spell by that id (userdata). An id-less event
-- (most enemy abilities) keys it by NAME, and the name alone merged two different abilities that
-- share it — "Удар" in fire and "Удар" in physical landed in one row with one school colour. The
-- school is therefore part of a name key: "<name>|<ENUM_SubElement_...>". The display name is
-- everything before the first "|".
MDM.SPELL_KEY_SEP = "|"
-- the keys made so far, [school][name]: an id-less ability arrives with the same name and school on
-- every hit, and the concatenation is a fresh string each time; the kinds are few, so they are kept
local spellKeys = {}
function MDM.SpellKey(name, school)
	if (name == nil) then return nil end
	if (school == nil or school == "") then return name end
	local bySchool = spellKeys[school]
	if (not bySchool) then bySchool = {}; spellKeys[school] = bySchool end
	local key = bySchool[name]
	if (not key) then
		key = name .. MDM.SPELL_KEY_SEP .. school
		bySchool[name] = key
	end
	return key
end
function MDM.SpellKeyName(key)
	if (type(key) ~= "string") then return key end
	local i = key:find(MDM.SPELL_KEY_SEP, 1, true)
	return i and key:sub(1, i - 1) or key
end

-- pre-create the class tables (each becomes the metatable of its instances)
local function newClass()
	local c = {}
	c.__index = c
	return c
end
MDM.spellDamageClass    = MDM.spellDamageClass    or newClass()   -- Details.habilidade_dano
MDM.spellHealClass      = MDM.spellHealClass      or newClass()   -- Details.habilidade_cura
MDM.spellContainerClass = MDM.spellContainerClass or newClass()   -- Details.container_habilidades
MDM.damageClass         = MDM.damageClass         or newClass()   -- damage actor class
MDM.healingClass        = MDM.healingClass        or newClass()   -- heal actor class
MDM.miscClass           = MDM.miscClass           or newClass()   -- minimal energy/misc actor
MDM.actorContainer      = MDM.actorContainer      or newClass()   -- Details.container_combatentes
MDM.combatClass         = MDM.combatClass         or newClass()   -- Details.combate (classCombat)

return MDM
