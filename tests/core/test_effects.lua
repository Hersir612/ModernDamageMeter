-- SPDX-License-Identifier: GPL-3.0-or-later
-- Two distinct resources can have the same localized label. Use real Lua
-- userdata with a persistent number, and new handles after a simulated login.
local boot = require("tests.boot")
boot.load({upto = "Scripts/core/parser.lua"})
local MDM = _G.MDM
MDM.SaveQueue = {markDirty = function() end}
dofile("Scripts/core/settings.lua")

local numbers, handles = {}, {}
local function resource(id)
	local handle = newproxy(true)
	getmetatable(handle).__index = {GetIntId = function() return id end}
	numbers[handle], handles[id] = id, handle
	return handle
end
_G.common = {GetResourceFromIntId = function(id) return handles[id] end}
_G.apitype = function(key) return numbers[key] and "BuffId" end
local first, second = resource(101), resource(102)
local settings = MDM.Settings
MDM._cfgMain = {trackedEffects = {"Old"}, hiddenEffects = {"Hidden"}}
settings.loadOptions()
local scan = {{key = 1, name = "Haste", resourceId = first}}
local live = {1}
local p = MDM.Parser.New({avatarId = 1, buffScanner = function() return scan end,
	buffIdsScanner = function() return live end})
MDM.parser = p
p:SetClock(0)
p:SetRoster({[1] = "Hero"})
p:StartFight()
local function hit(t)
	p:SetClock(t)
	p:OnDamage({sourceId = 1, targetId = 2, amount = 100, ability = "Strike"})
end
local function add(id, key, name)
	p:OnBuffAdded({objectId = 1, buffId = id, resourceId = key, buffName = name or "Haste"})
end
local function remove(id) p:OnBuffRemoved({objectId = 1, buffId = id}) end
hit(100)
assert(not p._activeEffects, "no index for standing buffs before enabling tracking")
settings.toggleEffect("tracked", first, "Haste")
assert(p._activeEffects[1][first] == 1 and not p._activeEffects[1].Haste)
settings.toggleEffect("tracked", second, "Haste")
settings.toggleEffect("hidden", second, "Haste")
hit(200)
add(1, first)   -- a repeat of the standing buff
add(2, first)
remove(1)
hit(1000)
add(3, second)
remove(2)
hit(2000)
p:OnHeal({sourceId = 1, targetId = 1, heal = 90})
local combat = p:GetCombat()
local buffs = p:BuffUptime(combat, "Hero")
assert(buffs[first].ms == 1000 and buffs[first].count == 2)
assert(buffs[second].ms == 1000 and buffs[second].count == 1)
remove(3)
add(4, resource(103), "Old")
hit(3000)
p:StopFight()
local coverage = combat.detail.players.Hero.coverage
assert(coverage[1][first].hits == 2 and coverage[1][first].total == 4)
assert(coverage[1][second].hits == 1 and coverage[1][second].total == 4)
assert(coverage[2][first].hits == 0 and coverage[2][second].hits == 1)
assert(coverage[1].Old.hits == 1, "legacy settings match resources by name")
local overall = p:GetSegments():GetOverall()
assert(overall.buff_uptime.Hero[first].name == "Haste" and overall.buff_uptime.Hero[second].ms == 1000)
local packed = MDM.PackValue(MDM.PackCombat(combat))
local packedOverall = MDM.PackValue(MDM.PackCombat(overall, nil, true))
MDM._cfgMain = MDM.PackValue(MDM._cfgMain)
first, second = resource(101), resource(102)
settings.loadOptions()
assert(settings.effects.tracked[first] and settings.effects.tracked[second] and settings.effects.tracked.Old)
assert(not settings.effects.hidden[first] and settings.effects.hidden[second] and settings.effects.hidden.Hidden)
local restored = MDM.RestoreCombat(packed)
local hero = restored.detail.players.Hero
assert(restored.buff_uptime.Hero[first].count == 2 and restored.buff_uptime.Hero[second].name == "Haste")
assert(hero.coverage[1][first].hits == 2 and hero.coverage[2][second].hits == 1)
assert(hero.effects[first][1] == 0 and hero.effects[second][1] == 1)
assert(MDM.RestoreCombat(packedOverall).buff_uptime.Hero[first].ms == 1000)

-- A missed removal, an instance ID reused for another resource, and a
-- roster exit must clear the same counts as normal REMOVED events.
live = {}
p:_syncBuffs(1)
assert(not next(p._activeEffects[1]))
add(7, first, "Ускорение")
add(7, second, "Ускорение")
assert(not p._activeEffects[1][first] and p._activeEffects[1][second] == 1)
p:StartFight()
hit(4000)
local changed = p:GetCombat().detail.players.Hero.coverage[1]
assert(changed[second].hits == 1 and changed[first].hits == 0, "selection survives a language change")
p:SetRoster({})
assert(not p._activeEffects[1] and not p._buffOpen[1])
settings.toggleEffect("tracked", first, "Ускорение")
settings.toggleEffect("tracked", second, "Ускорение")
settings.toggleEffect("tracked", "Old")
assert(not p.trackedEffects and not p._activeEffects, "release the index after disabling the last selection")

-- A resource without a persistent number stays distinct in the live fight.
-- Its label can be saved even if the dictionary has to escape it twice.
local unknown = newproxy(true)
getmetatable(unknown).__index = {GetIntId = function() return nil end}
local another = newproxy(unknown)
local unsafe = 'Effect; "temporary"'
settings.toggleEffect("tracked", unknown, unsafe)
assert(MDM._cfgMain.trackedEffects[1] == unsafe)
settings.loadOptions()
assert(settings.effects.tracked[unsafe])
local sample = MDM:NewCombat(false)
sample.buff_uptime = {Hero = {
	[unknown] = {name = unsafe, ms = 100, count = 1},
	[another] = {name = unsafe, ms = 200, count = 2},
}}
local function reload(c, reuse)
	return MDM.RestoreCombat(MDM.PackValue(MDM.PackCombat(c, nil, reuse)))
end
sample.detail = MDM.FightDetail.new()
local owner = MDM.FightDetail.player(sample.detail, "Hero")
owner.effects = {[unknown] = {0, 1}, [another] = {2, 3}}
owner.coverage = {{[unknown] = {hits = 1, total = 3}, [another] = {hits = 2, total = 3}}}
for pass = 1, 3 do
	sample = reload(sample)
	local counts = {}
	local detail = sample.detail.players.Hero
	for key, b in pairs(sample.buff_uptime.Hero) do
		assert(b.name == unsafe and detail.coverage[1][key].hits == b.count)
		assert(detail.effects[key][1] == 2 * (b.count - 1))
		counts[b.count] = b.ms
	end
	assert(counts[1] == 100 and counts[2] == 200, "anonymous slots on pass " .. pass)
end

local combined = MDM:NewCombat(false)
local function addSession(key)
	local fight = MDM:NewCombat(false)
	fight.buff_uptime = {Hero = {[key] = {name = unsafe, ms = 300, count = 1}}}
	combined:Merge(fight)
	combined = reload(combined, true)
end
for pass = 1, 3 do
	addSession(newproxy(unknown))
	local key, b = next(combined.buff_uptime.Hero)
	assert(not next(combined.buff_uptime.Hero, key) and b.ms == pass * 300 and b.count == pass)
end
-- A genuine legacy name must not take over a resource's archive slot.
addSession(unsafe)
local mixed = combined.buff_uptime.Hero
assert(mixed[unsafe].ms == 300)
local total = 0
for _, b in pairs(mixed) do total = total + b.ms end
assert(total == 1200)

-- A valid number which is not currently resolvable remains an exact
-- selection. A subsequent edit or save must not widen it to a name.
MDM._cfgMain = {trackedEffects = {{id = 501, name = "Haste"}}, hiddenEffects = {{id = 501, name = "Haste"}}}
settings.loadOptions()
for _, choices in pairs(settings.effects) do assert(not choices.Haste and not choices[second]) end
settings.toggleEffect("hidden", second, "Haste")
settings.toggleEffect("tracked", second, "Haste")
for _, list in pairs(MDM._cfgMain) do
	assert(#list == 2 and list[1].id == 102 and list[2].id == 501)
end
local missing = MDM:NewCombat(false)
missing.buff_uptime = {Hero = {[501] = {name = "Haste", ms = 600, count = 1}}}
missing = reload(missing)
local available = resource(501)
settings.loadOptions()
assert(settings.effects.hidden[available] and settings.effects.tracked[available])
assert(reload(missing).buff_uptime.Hero[available].ms == 600, "retry missing IDs on the next load")
local returned = MDM:NewCombat(false)
returned.buff_uptime = {Hero = {[available] = {name = "Ускорение", ms = 200, count = 1}}}
missing:Merge(returned)
local merged = reload(missing, true).buff_uptime.Hero[available]
assert(merged.ms == 800 and merged.count == 2, "rebind an unavailable ID before merging the next fight")

-- Selecting a legacy name covers both IDs from the first eligible event,
-- even when the second resource first appears halfway through the fight.
p = MDM.Parser.New({avatarId = 1})
MDM.parser = p
p:SetClock(0)
p:SetRoster({[1] = "Hero"})
p:StartFight()
add(11, first)
add(12, first)
add(13, resource(503), "Ignored")
assert(not p._activeEffects)
p:SetTrackedEffects({Haste = true})
assert(p._activeEffects[1][first] == 2 and not p._activeEffects[1][handles[503]])
remove(11)
local function heal() p:OnHeal({sourceId = 1, targetId = 1, heal = 90}) end
hit(1000)
heal()
remove(12)
p:SetTrackedEffects(nil)
hit(1100)
p:SetTrackedEffects({Haste = true})
add(14, second)
hit(2000)
heal()
p:StopFight()
local function checkSplit(c)
	for _, stats in ipairs(c.detail.players.Hero.coverage) do
		assert(stats.Haste.hits == 2 and stats.Haste.total == 2)
		for _, key in ipairs({first, second}) do
			assert(stats[key].hits == 1 and stats[key].total == 2)
		end
	end
end
checkSplit(p:GetCombat())
checkSplit(reload(p:GetCombat()))
p:SetTrackedEffects({})
remove(14)
add(15, first)
assert(not p._activeEffects)
p:SetTrackedEffects({[first] = "Haste"})
assert(p._activeEffects[1][first] == 1 and not p._activeEffects[1][second])

-- A choice from another fight may concern a resource which has not
-- appeared yet. Switching between ID and name must not lose misses.
remove(15)
p:StartFight()
hit(3000)
p:SetTrackedEffects({Haste = true})
hit(4000)
p:SetTrackedEffects({[first] = "Haste", [second] = "Haste"})
add(16, second)
hit(5000)
local toggled = p:GetCombat().detail.players.Hero.coverage[1]
assert(toggled[first].hits == 0 and toggled[first].total == 3)
assert(toggled[second].hits == 1 and toggled[second].total == 2)

-- A saved ID comes into view after the opener and one live hit. Its
-- denominator, both choices and the active index now share one key.
MDM._cfgMain = {trackedEffects = {{id = 601, name = "Haste"}}, hiddenEffects = {{id = 601, name = "Haste"}}}
MDM.parser = nil
settings.loadOptions()
p = MDM.Parser.New({avatarId = 1, trackedEffects = settings.effects.tracked})
MDM.parser = p
p:SetRoster({"Hero"})
hit(0)
p:StartFight()
heal()
local late = resource(601)
add(101, late)
hit(500)
heal()
assert(not MDM.FightDetail.pendingEffectIds and p._activeEffects[1][late] == 1)
for attr = 1, 2 do
	local counts = p:GetCombat().detail.players.Hero.coverage[attr]
	assert(counts[late].hits == 1 and counts[late].total == 2 and not counts[601])
end
for _, kind in ipairs({"hidden", "tracked"}) do
	local choices = settings.effects[kind]
	assert(choices[late] == "Haste" and not choices[601])
	settings.toggleEffect(kind, late, "Haste")
	assert(#MDM._cfgMain[kind .. "Effects"] == 0)
	settings.toggleEffect(kind, late, "Haste")
	local list = MDM._cfgMain[kind .. "Effects"]
	assert(#list == 1 and list[1].id == 601)
	settings.toggleEffect(kind, 601, "Haste") -- numeric row from history
end
settings.loadOptions()
assert(not p._activeEffects and not settings.effects.hidden[late] and not settings.effects.tracked[late])

-- Hidden-only settings also recover from a newcomer scan. Once all
-- pending IDs are resolved, an unrelated resource needs no integer lookup.
MDM._cfgMain = {hiddenEffects = {{id = 602, name = "Haste"}}}
settings.loadOptions()
local standing = resource(602)
p = MDM.Parser.New({avatarId = 1, buffScanner = function()
	return {{key = 102, resourceId = standing, name = "Haste"}}
end})
MDM.parser = p
p:SetRoster({"Hero"})
assert(settings.effects.hidden[standing] and not settings.effects.hidden[602] and not p._activeEffects)
add(103, newproxy(true), "No integer access")

-- A pair of aliases in the input must never serialize twice.
settings.effects.hidden[602] = "Haste"
settings.toggleEffect("hidden", "Other")
assert(#MDM._cfgMain.hiddenEffects == 2 and MDM._cfgMain.hiddenEffects[2].id == 602)
print("  ok   effect instances, resource identity, overlapping effects, coverage, settings and history")
