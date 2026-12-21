-- SPDX-License-Identifier: GPL-3.0-or-later
-- A fight after a relog reads the same as before it. The saved form (core/persist.lua) keeps a
-- record's numbers as one row of text, leaves out what nothing reads and rebuilds every record
-- through its constructor — so the proof is not "the fields are equal" (they are not, on purpose)
-- but "everything the windows can show is": every meter mode, every ability's statistics and
-- targets, the taken views, the buffs, the death recap line for line, the graph. And the overall a
-- restored fight is merged into must equal the one the live fight was.
-- Run from repo root:  luajit tests/window/test_restored.lua

local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile(C .. "class_spelldamage.lua")
dofile(C .. "class_spellhealing.lua")
dofile(C .. "container_spells.lua")
dofile(C .. "class_damage.lua")
dofile(C .. "class_heal.lua")
dofile(C .. "class_misc.lua")
dofile(C .. "container_actors.lua")
dofile(C .. "class_combat.lua")
dofile(C .. "merge.lua")
dofile("Scripts/core/segments.lua")
dofile("Scripts/core/persist.lua")
dofile("Scripts/core/fightdetail.lua")
dofile("Scripts/core/pack.lua")
dofile("Scripts/core/parser.lua")
dofile("tests/locale_boot.lua")
dofile("Scripts/window/window.lua")
dofile("Scripts/window/tipdata.lua")
dofile("Scripts/window/breakdown.lua")
local Engine = dofile("tests/mock/engine_mock.lua")

local MDM = _G.MDM
-- the REAL tie-break seed stays on: it is part of what has to survive (an actor's totals carry a
-- fraction far below 0.001 that keeps equal totals in a fixed order)
local Parser = MDM.Parser

-- (MDM.SpellStatRows and MDM.DeathRecapRows are there from breakdown.lua's load)

local fails, checks = 0, 0
local function ok(label, cond, detail)
	checks = checks + 1
	if (cond) then print(string.format("  ok   %-58s %s", label, detail or ""))
	else fails = fails + 1; print(string.format("  FAIL %-58s %s", label, detail or "")) end
end

-- the config's round trip: a section comes back as a fresh table, without metatables
local function deepCopy(v)
	if (type(v) ~= "table") then return v end
	local out = {}
	for k, vv in pairs(v) do out[deepCopy(k)] = deepCopy(vv) end
	return out
end

local CS, DMG, HEAL = "EVENT_OBJECT_COMBAT_STATUS_CHANGED", "EVENT_UNIT_DAMAGE_RECEIVED", "EVENT_UNIT_HEAL_RECEIVED"

-- A pull with everything in it: three players and a pet-less boss, crits, glancing hits, misses,
-- dodges, every kind of defence, a shield, friendly fire, overheal, wound difficulty, buffs, an
-- id-less enemy ability with a school, a death with a recap, and totals past 2^31.
local function pull(seed)
	local engine = Engine.new()
	local parser = Parser.New({engine = engine, avatarId = 1,
		classResolver = function(id) return ({"WARRIOR", "PRIEST", "MAGE"})[id] end,
		healthLimitResolver = function() return 20000 end,
		combatResolver = function() return true end,
		-- the Valor split on: the priest's Valor on the warrior and the mage, now and then
		valorSplit = true, valorName = "Доблесть",
		buffCasterResolver = function(instId) return (instId < 9500) and 2 or nil end})
	parser:SetRoster({[1] = "Герой", [2] = "Лекарь", [3] = "Маг"})
	parser:SetClock(0)
	engine:Fire(CS, {inCombat = true, objectId = 1})
	local t = 0
	for round = 1, 40 do
		t = t + 700
		parser:SetClock(t)
		local r = round + seed
		engine:Fire(DMG, {sourceId = 1, targetId = 50, amount = 9000 + r * 13, spellId = 100, targetName = "Босс",
			isCritical = (r % 4 == 0), shieldBlock = (r % 5 == 0) and 400 or nil, parry = (r % 7 == 0) and 150 or nil})
		engine:Fire(DMG, {sourceId = 1, targetId = 50, amount = (r % 6 == 0) and 0 or 5200, spellId = 101, targetName = "Босс",
			isMiss = (r % 6 == 0) and (r % 12 ~= 0), isDodge = (r % 12 == 0), isGlancing = (r % 9 == 0)})
		engine:Fire(DMG, {sourceId = 3, targetId = 50, amount = 150000000 + r, spellId = 300, targetName = "Босс",
			resist = (r % 3 == 0) and 900 or nil, barrier = (r % 8 == 0) and 2500 or nil,
			absorb = (r % 10 == 0) and 700 or nil, multipliersAbsorb = (r % 11 == 0) and -350 or nil})
		engine:Fire(DMG, {sourceId = 50, targetId = 1 + (r % 3), amount = 2400 + r, ability = "Удар бездны",
			sysSubElement = "ENUM_SubElement_ASTRAL", sourceName = "Босс", absorb = (r % 4 == 0) and 600 or nil,
			toMount = (r % 13 == 0) and 200 or nil})
		if (r % 5 == 0) then
			engine:Fire(DMG, {sourceId = 3, targetId = 1, amount = 310, spellId = 300})   -- friendly fire
		end
		engine:Fire(HEAL, {sourceId = 2, targetId = 1 + (r % 3), heal = 3100 + r, spellId = 200,
			overload = (r % 3 == 0) and 1200 or nil, isCritical = (r % 5 == 0),
			resisted = (r % 6 == 0) and 240 or nil})
		if (r % 9 == 0) then
			engine:Fire("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 7000 + r, buffName = "Ярость"})
			engine:Fire("EVENT_OBJECT_BUFF_ADDED", {objectId = 2, buffId = 8000 + r, buffName = "Сыворотка жизни"})
		end
		if (r % 9 == 4) then
			engine:Fire("EVENT_OBJECT_BUFF_REMOVED", {objectId = 1, buffId = 7000 + r - 4, buffName = "Ярость"})
		end
		-- Valor for six rounds in nine: the priest's on the warrior, a stranger's (no caster) on the mage
		if (r % 9 == 1) then
			engine:Fire("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 9000 + r, resourceId = 4242, buffName = "Доблесть"})
			engine:Fire("EVENT_OBJECT_BUFF_ADDED", {objectId = 3, buffId = 9500 + r, resourceId = 4242, buffName = "Доблесть"})
		end
		if (r % 9 == 7) then
			engine:Fire("EVENT_OBJECT_BUFF_REMOVED", {objectId = 1, buffId = 9000 + r - 6, resourceId = 4242, buffName = "Доблесть"})
			engine:Fire("EVENT_OBJECT_BUFF_REMOVED", {objectId = 3, buffId = 9500 + r - 6, resourceId = 4242, buffName = "Доблесть"})
		end
	end
	-- the mage dies to a killing blow, eight seconds of events behind it
	parser:SetClock(t + 300)
	engine:Fire(DMG, {sourceId = 50, targetId = 3, amount = 26000, ability = "Казнь", sourceName = "Босс", lethal = true})
	parser:SetClock(t + 4000)
	parser:StopFight()
	return parser:GetSegments():GetCurrent(), parser
end

-- everything a window can show of a fight, as lines of text
local function everything(combat, nameOf)
	local lines = {}
	local function add(...) lines[#lines + 1] = table.concat({...}, " | ") end
	add("time", string.format("%.3f", combat:GetCombatTime()), tostring(combat.contra), tostring(combat.isBoss and true or false))
	for attr, subs in pairs(MDM.MODES) do
		for sub in pairs(subs) do
			local entries, total = MDM.BuildMeterEntries(combat, attr, sub)
			local rows = {}
			for i, e in ipairs(entries) do rows[i] = e.name .. "=" .. string.format("%.0f", e.value) .. " " .. tostring(e.right) end
			table.sort(rows)
			add("mode " .. attr .. "." .. sub, string.format("%.0f", total), table.concat(rows, "; "))
		end
	end
	for attr = 1, 2 do
		for _, a in ipairs(combat[attr]._ActorTable) do
			local targets = {}
			for name, v in pairs(a.targets) do targets[#targets + 1] = name .. "=" .. v end
			table.sort(targets)
			add("targets " .. attr, a.nome, tostring(a.classe), tostring(a.grupo and true or false), table.concat(targets, "; "))
			add("tempo " .. attr, a.nome, string.format("%.3f", a.end_time and a:Tempo() or -1))
			if (attr == 1) then   -- the Valor split: the two shares and who gave / was given
				local from, to = {}, {}
				for who, v in pairs(a.valor_from or {}) do from[#from + 1] = who .. "=" .. string.format("%.3f", v) end
				for who, v in pairs(a.valor_to or {}) do to[#to + 1] = who .. "=" .. string.format("%.3f", v) end
				table.sort(from); table.sort(to)
				add("valor", a.nome, string.format("%.3f", a.valor_recv or 0), string.format("%.3f", a.valor_given or 0),
					table.concat(from, "; "), table.concat(to, "; "))
			end
			local spells = {}
			for key, sp in pairs(a.spells._ActorTable) do
				local stat = {}
				for i, row in ipairs(MDM.SpellStatRows(sp, attr == 2)) do stat[i] = row.name .. " " .. row.right .. " " .. string.format("%.2f", row.value) end
				local st = {}
				for name, v in pairs(sp.targets) do st[#st + 1] = name .. "=" .. v end
				table.sort(st)
				-- the name as the breakdown prints it: the event-carried one, else the key's
				spells[#spells + 1] = table.concat({sp.nome or nameOf(key), tostring(sp.school), tostring(sp.petName),
					string.format("%.0f", sp.total), table.concat(stat, " / "), table.concat(st, ",")}, " ~ ")
			end
			table.sort(spells)
			for _, s in ipairs(spells) do add("spell " .. attr, a.nome, s) end
			for friend, ff in pairs(a.friendlyfire or {}) do
				local sp = {}
				for key, v in pairs(ff.spells or {}) do sp[#sp + 1] = nameOf(key) .. "=" .. v end
				table.sort(sp)
				add("ff", a.nome, friend, tostring(ff.total), table.concat(sp, ","))
			end
		end
	end
	for _, a in ipairs(combat[4]._ActorTable) do
		for i, death in ipairs(a.deathLog or {}) do
			add("death", a.nome, tostring(a.dead), tostring(i), string.format("%.3f", death.tFight), tostring(#(death.buffs or {})))
			for _, row in ipairs(MDM.DeathRecapRows(death, nameOf)) do add("recap", row.text, row.right) end
			for _, b in ipairs(death.buffs or {}) do add("deathbuff", b.name) end
		end
	end
	local units = {}
	for unit, byBuff in pairs(combat.buff_uptime or {}) do
		for buff, b in pairs(byBuff) do units[#units + 1] = unit .. ":" .. buff .. "=" .. b.ms .. "x" .. b.count end
	end
	table.sort(units)
	add("buffs", table.concat(units, "; "))
	for i = 1, 2 do
		local series, sum, last = (combat.timeline or {})[i] or {}, 0, -1
		for b, v in pairs(series) do sum = sum + v; if (b > last) then last = b end end
		add("graph " .. i, string.format("%.0f", sum), tostring((last + 1) * (combat.timelineStep or 1)))
	end
	return lines
end
local function sameLines(label, got, want)
	local n = math.max(#got, #want)
	local firstDiff
	for i = 1, n do
		if (got[i] ~= want[i]) then firstDiff = i; break end
	end
	ok(label, firstDiff == nil, firstDiff and ("line " .. firstDiff .. ":\n    got  " .. tostring(got[firstDiff])
		.. "\n    want " .. tostring(want[firstDiff])) or (#want .. " lines"))
end
-- a restored spell is keyed by the name its id resolved to; a live one by the id
local spellNames = {[100] = "Рассечение", [101] = "Удар щитом", [300] = "Огненный шар", [200] = "Исцеление"}
local function nameOf(key)
	if (type(key) == "string") then return MDM.SpellKeyName(key) end
	return spellNames[key] or ("spell " .. tostring(key))
end
-- in game a spell id is userdata and is packed as its name; here ids are numbers, which a section
-- can hold, so the test packs through names the way the client has to
local function packByName(combat)
	local saved = {}
	for attr = 1, 2 do
		for _, a in ipairs(combat[attr]._ActorTable) do
			local t = a.spells._ActorTable
			local renamed = {}
			for key, sp in pairs(t) do renamed[(type(key) == "number") and nameOf(key) or key] = sp end
			saved[a], a.spells._ActorTable = t, renamed
		end
	end
	local packed = MDM.PackCombat(combat, nameOf)
	for a, t in pairs(saved) do a.spells._ActorTable = t end
	return packed
end

print("== a fight, saved and read back, shows what it showed ==")
local live = pull(0)
local packed = packByName(live)
local restored = MDM.RestoreCombat(deepCopy(packed))
do
	sameLines("every mode, ability, target, recap line, buff and the graph", everything(restored, nameOf), everything(live, nameOf))
	ok("the saved form is the current one", packed.v == MDM.PACK_VERSION)
	-- the form before the rows went through the client's six significant digits for any number
	-- with a fraction — and an actor's total has one (the seed): 6 000 000 820 came back 6e+09
	local mageLive, mageBack = live:DamageContainer():GetActor(3).total, restored:DamageContainer():GetActor("Маг").total
	ok("a total past 2^31 is exact", mageLive > 2 ^ 32 and math.abs(mageBack - mageLive) < 0.001,
		string.format("%.0f", mageBack))
	local n = 0
	for _, a in ipairs(restored[1]._ActorTable) do
		for _ in pairs(a.spells._ActorTable) do n = n + 1 end
	end
	ok("abilities came back", n >= 5, tostring(n))
	ok("it weighs a fraction of the fight it is", MDM.CfgBytes(packed) < 6000, MDM.CfgBytes(packed) .. " bytes")
end

print("== every field of a live record is one the saved form knows ==")
-- A field the pack has no place for is kept whole on an actor (under `x`) but NOT on a spell: the
-- pack does not search each spell for strays at every save. So a field added to a spell has to be
-- added to its row (or to the fields left behind on purpose) in core/pack.lua — this is where
-- forgetting that fails.
do
	local strays = {}
	for attr = 1, 2 do
		local known = (attr == 2) and MDM.PACK_KNOWN.healSpell or MDM.PACK_KNOWN.damageSpell
		for _, a in ipairs(live[attr]._ActorTable) do
			for _, sp in pairs(a.spells._ActorTable) do
				for field in pairs(sp) do
					if (not known[field]) then strays[(attr == 2 and "heal spell " or "damage spell ") .. tostring(field)] = true end
				end
			end
		end
	end
	local list = {}
	for s in pairs(strays) do list[#list + 1] = s end
	table.sort(list)
	ok("no spell field the pack does not know", #list == 0, table.concat(list, ", "))
	-- an actor's stray field is saved as it is
	local probe = MDM:NewCombat(false)
	local pa = probe:DamageContainer():GetOrCreateActor(1, "Hero", nil, true)
	pa.total, pa.someNewField = 500, 42
	probe:SetStartTime(0); probe:SetEndTime(3)
	local back = MDM.RestoreCombat(deepCopy(MDM.PackCombat(probe))):DamageContainer():GetActor("Hero")
	ok("an actor's stray field survives as it is", back.someNewField == 42)
end

print("== saved twice, it is the same section ==")
do
	local again = MDM.PackCombat(MDM.RestoreCombat(deepCopy(packed)))
	ok("a restored fight packs to the same weight", MDM.CfgBytes(again) == MDM.CfgBytes(packed),
		MDM.CfgBytes(again) .. " vs " .. MDM.CfgBytes(packed))
	sameLines("...and reads the same again", everything(MDM.RestoreCombat(deepCopy(again)), nameOf), everything(live, nameOf))
end

print("== the overall a restored fight is merged into ==")
do
	local second = pull(3)
	-- live: both fights merged as they ended
	local liveOverall = MDM:NewCombat(false)
	liveOverall:Merge(live); liveOverall:Merge(second)
	-- after a relog: the overall of the first fight comes from the config, then the second ends
	local first = MDM:NewCombat(false)
	first:Merge(live)
	local back = MDM.RestoreCombat(deepCopy(packByName(first)))
	back:Merge(MDM.RestoreCombat(deepCopy(packByName(second))))
	sameLines("restored + merged = merged live", everything(back, nameOf), everything(liveOverall, nameOf))
end

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
