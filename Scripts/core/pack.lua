-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/pack.lua
-- The form a fight is saved in. Load after core/persist.lua (MDM.PackValue, MDM.CfgBytes).
--
-- What it is shaped by: after ANY section write the client writes its whole config file out again
-- — every section of every character, outside Lua — so a saved fight costs the player its BYTES in
-- that file, every time anything is saved. And the file spends them badly: a value is a line of its
-- own, indented one space per level (a fight's ability counters sit sixteen levels deep), a table is
-- two more lines with its key written twice, and a number with a fraction keeps six digits.
--
-- So a fight is written as few lines as it can be:
--   * a record's numbers are ONE string, in the fixed order of a field list, the zeros at the end
--     left off:  "1200 3 2 800 300 500 1 400 400 400"  instead of forty `name=value` lines;
--   * a record that is only numbers and names is one string altogether — its head, its row and its
--     targets joined with ";" — and an actor's abilities are strings joined with "|";
--   * every name (units, abilities, buffs, schools) is written ONCE per fight, in a list at the
--     top, and referred to by its place in it: a raid's abilities each listed the same boss by
--     name, and the overall listed two hundred mobs under every one of them;
--   * a string is exact where the client's numbers are not (a 24 529 412 total came back
--     24 529 400).
-- Names being values has a second use: a config section is said to lose tables keyed by Cyrillic
-- strings (TetraMeter's finding; the client does write such keys, nobody here proved it reads them
-- back), and every name in a fight used to be such a key.
--
-- The field ORDER of a row is the format. A new field goes at the END of its list; a list is never
-- reordered, and a field is never removed from the middle (leave its place, write zero).

local MDM = _G.MDM
local packValue = MDM.PackValue
local Detail = MDM.FightDetail

-- the form PackCombat writes; a section carrying another one is rewritten when its turn comes
-- (1 was every record as a table of named fields, a line of the file per field)
MDM.PACK_VERSION = 3

local ROW_MAX = 120   -- a longer string is cut into several (nothing says how long a line the client takes)
local NAME_SEP = ";"

local DMG_SPELL_ROW = {
	"total", "counter", "n_amt", "n_total", "n_min", "n_max", "c_amt", "c_total", "c_min", "c_max",
	"a_amt", "a_dmg", "mit_amt", "mit_total", "mit_min", "mit_max", "abs_amt", "abs_dmg", "mul_dmg",
	"b_amt", "b_dmg", "bar_amt", "bar_dmg", "DODGE", "MISS", "blk_amt", "blk_dmg", "g_amt", "g_dmg",
	"par_amt", "par_dmg", "res_amt", "res_dmg", "r_amt", "r_dmg", "g_min", "g_max", "g_sample",
}
local HEAL_SPELL_ROW = {
	"total", "counter", "n_amt", "n_total", "n_min", "n_max", "overheal", "c_amt", "c_total", "c_min",
	"c_max", "totalabsorb", "absorbed", "wounds", "totaldenied",
}
-- `dur` is not a field: it is end_time - start_time, the actor's own activity time (Tempo divides
-- by it for an actor outside the group). The two clock readings mean nothing after a relog.
-- valor_recv / valor_given (the Valor split) came after `dur`: a record from before them is shorter,
-- and readRow leaves what it does not reach at the constructor's zero
local DMG_ACTOR_ROW = {"total", "damage_taken", "totalabsorbed", "friendlyfire_total", "dur", "valor_recv", "valor_given"}
local HEAL_ACTOR_ROW = {"total", "healing_taken", "totalover", "totalabsorb", "dur"}
local MISC_ACTOR_ROW = {"dead"}
local COMBAT_ROW = {"start_time", "end_time", "combat_counter", "damage", "healing", "timelineStep", "maxQuality", "timelineGroupOnly"}
local DEATH_ROW = {"tMs", "tFight", "ord", "buffsMore"}
-- one event of a death recap: milliseconds before the death, 1 = damage / 2 = heal, the amount,
-- health left + 1 (0 = unknown), flags (1 crit, 2 killing blow, 4 miss, 8 dodge), then the places of
-- its source, ability and spell key in the fight's list of names (0 = none)
local EVENT_ROW = {"dt", "kind", "amount", "hp", "flags", "source", "ability", "spellId"}
local BOSS_ROW = {"dur", "dps"}
local PACK_GRAPH_BUCKETS = 144   -- a saved fight's graph is folded to this (the Graph tab draws 36 columns)
local PACK_DEATH_BUFFS = 10      -- buffs kept per death recap (the Death tab lists that many, then "+N more")

local function setOf(list, more)
	local set = {}
	for _, k in ipairs(list) do set[k] = true end
	for _, k in ipairs(more or {}) do set[k] = true end
	return set
end
-- What a packed record leaves behind on purpose: fields nothing reads (the Details! shape carries
-- many the port never fills), what is rebuilt on every redraw (last_dps), what only the open fight
-- needs (last_event, on_hold) and the name maps that are only ever written (who hit this actor, the
-- overheal and absorb split by target). Anything NOT named here or in a row is kept as it is, under
-- `x` — a field added later is saved whole until it gets its place in a row.
local DMG_ACTOR_KNOWN = setOf(DMG_ACTOR_ROW, {"nome", "classe", "grupo", "serial", "tipo", "spells",
	"avoidable_damage_spells", "targets", "friendlyfire", "start_time", "end_time", "flag_original",
	"total_extra", "avoidable_damage_taken", "custom", "avoidable_damage", "damage_from_players",
	"raid_targets", "dps_started", "last_dps_realtime", "pets", "last_dps", "last_event", "on_hold",
	"delay", "damage_from", "total_without_pet", "valor_from", "valor_to"})   -- the two maps go as vf / vt
local HEAL_ACTOR_KNOWN = setOf(HEAL_ACTOR_ROW, {"nome", "classe", "grupo", "serial", "tipo", "spells",
	"targets", "start_time", "end_time", "flag_original", "healpotion", "totaldenied",
	"totalover_without_pet", "total_without_pet", "iniciar_hps", "heal_enemy", "heal_enemy_amt", "pets",
	"custom", "last_hps", "last_event", "on_hold", "delay", "healing_from", "targets_overheal",
	"targets_absorbs"})
local MISC_ACTOR_KNOWN = setOf(MISC_ACTOR_ROW, {"nome", "classe", "grupo", "serial", "tipo", "spells",
	"targets", "start_time", "end_time", "flag_original", "deathLog", "total", "custom", "pets",
	"on_hold", "delay"})
local DMG_SPELL_KNOWN = setOf(DMG_SPELL_ROW, {"id", "targets", "school", "nome", "petName",
	"successful_casted", "extra", "isDot"})
local HEAL_SPELL_KNOWN = setOf(HEAL_SPELL_ROW, {"id", "targets", "school", "nome", "petName",
	"targets_overheal", "targets_absorbs"})
local ACTOR_ROW = {DMG_ACTOR_ROW, HEAL_ACTOR_ROW, MISC_ACTOR_ROW, MISC_ACTOR_ROW}
local ACTOR_KNOWN = {DMG_ACTOR_KNOWN, HEAL_ACTOR_KNOWN, MISC_ACTOR_KNOWN, MISC_ACTOR_KNOWN}
-- for the test that holds the live records against these lists (a spell field the pack does not
-- know is NOT saved — see packSpells)
MDM.PACK_KNOWN = {actor = ACTOR_KNOWN, damageSpell = DMG_SPELL_KNOWN, healSpell = HEAL_SPELL_KNOWN}

--------------------------------------------------------------------------------
-- text
--------------------------------------------------------------------------------
-- A number as text. Whole numbers in full (`%.0f`, not `%d`: on the client's Lua that is a 32-bit
-- long, and an evening's total passes it). Fractions use up to three decimals.
-- (A fight's end packs thousands of them, most of them small: those are looked up, not formatted.)
local SMALL = {}
for i = 0, 999 do SMALL[i] = tostring(i) end
local function numText(v)
	local small = SMALL[v]
	if (small) then return small end
	if (type(v) ~= "number" or v ~= v) then return "0" end
	local whole = math.floor(v + 0.5)
	if (math.abs(v - whole) < 0.001) then return SMALL[whole] or string.format("%.0f", whole) end
	return (string.format("%.3f", v):gsub("0+$", ""))
end

-- A string of digits, spaces and separators, cut into pieces no longer than ROW_MAX: one string,
-- or a list of them; nil when there is nothing. A piece neither ends nor starts on a space —
-- nothing says the client keeps one at the edge of a value.
local function cut(s)
	if (s == nil or s == "") then return nil end
	local n = #s
	if (n <= ROW_MAX) then return s end
	local pieces, at = {}, 1
	while (at <= n) do
		local to = math.min(at + ROW_MAX - 1, n)
		while (to < n and to > at and (s:byte(to) == 32 or s:byte(to + 1) == 32)) do to = to - 1 end
		pieces[#pieces + 1] = s:sub(at, to)
		at = to + 1
	end
	return pieces
end
local function glue(v)
	if (type(v) == "table") then return table.concat(v) end
	return (type(v) == "string") and v or ""
end
-- s split at sep into out[1..n] (n returned); an empty s is no parts
local function split(s, sep, out)
	local n = 0
	if (s == "") then return 0 end
	local at = 1
	while (true) do
		local hit = s:find(sep, at, true)
		n = n + 1
		out[n] = s:sub(at, hit and hit - 1 or -1)
		if (not hit) then break end
		at = hit + #sep
	end
	return n
end
local function numbers(s, out)
	local n = 0
	for token in s:gmatch("[^ ]+") do
		n = n + 1
		out[n] = tonumber(token) or 0
	end
	return n
end

-- obj's numbers in the order of `fields`, zeros at the end left off ("" = all zero)
local function rowText(obj, fields)
	local parts, last = {}, 0
	for i = 1, #fields do
		local s = numText(obj[fields[i]])
		parts[i] = s
		if (s ~= "0") then last = i end
	end
	return table.concat(parts, " ", 1, last)
end
-- ...and back. Read into a fresh record whose numeric counters start at zero.
local function readRow(text, fields, obj)
	local values = {}
	for i = 1, math.min(numbers(text, values), #fields) do
		local v = values[i]
		if (v ~= 0) then
			local cur = obj[fields[i]]
			obj[fields[i]] = ((type(cur) == "number") and cur or 0) + v
		end
	end
	return obj
end
function MDM.PackRow(obj, fields) return cut(rowText(obj, fields)) end
function MDM.UnpackRow(row, fields, obj) return readRow(glue(row), fields, obj) end

-- a head of a few numbers, the zeros at the end left off (the first is always written)
local function head(...)
	local n = select("#", ...)
	while (n > 1 and select(n, ...) == 0) do n = n - 1 end
	return table.concat({...}, " ", 1, n)
end
-- up to three sections joined with ";", the empty ones at the end left off
local function composite(a, b, c)
	if (c ~= nil and c ~= "") then return a .. ";" .. (b or "") .. ";" .. c end
	if (b ~= nil and b ~= "") then return a .. ";" .. b end
	return a
end

--------------------------------------------------------------------------------
-- names: once per fight
--------------------------------------------------------------------------------
-- A name that can sit in a joined list. One that cannot — it holds the separator, a quote, a
-- backslash or a control character, and nothing documents how the client escapes those (it hands
-- some buffs a "name" that is markup, quotes and all) — is kept as a table KEY instead, the way
-- every name was kept before, under `NX`.
local function safeName(s)
	return type(s) == "string" and s ~= "" and not s:find('[%c;"\\]')
end
-- parts[1..n] joined with sep, as one string or a list of strings each no longer than ROW_MAX —
-- cut BETWEEN parts (a name is not digits: it must not be cut in the middle of a character)
local function chunked(parts, n, sep)
	if (n == 0) then return nil end
	local chunks, from, len = {}, 1, 0
	for i = 1, n do
		local add = #parts[i] + ((i > from) and #sep or 0)
		if (i > from and len + add > ROW_MAX) then
			chunks[#chunks + 1] = table.concat(parts, sep, from, i - 1)
			from, len = i, #parts[i]
		else
			len = len + add
		end
	end
	chunks[#chunks + 1] = table.concat(parts, sep, from, n)
	if (#chunks == 1) then return chunks[1] end
	return chunks
end
local function unchunk(value, sep, out)
	local n = 0
	local function take(chunk)
		if (type(chunk) ~= "string") then return end
		local at = 1
		while (true) do
			local hit = chunk:find(sep, at, true)
			n = n + 1
			out[n] = chunk:sub(at, hit and hit - 1 or -1)
			if (not hit) then break end
			at = hit + #sep
		end
	end
	if (type(value) == "table") then
		for _, chunk in ipairs(value) do take(chunk) end
	else
		take(value)
	end
	return n
end

local function newDict() return {names = {}, at = {}, effects = {}, resources = {}} end
-- the place of a name in the fight's list (it is added on first sight); 0 = no name
local function place(dict, name)
	if (type(name) ~= "string" or name == "") then return 0 end
	local at = dict.at[name]
	if (not at) then
		at = #dict.names + 1
		dict.names[at], dict.at[name] = name, at
	end
	return at
end
-- Give each buff resource its own dictionary slot even when two labels match.
-- br is an optional list of (slot, persistent ID) pairs. The old rows and
-- dictionaries still work with just a label, including pre-ID settings.
local function effectPlace(dict, key, name)
	local at = dict.effects[key]
	if (at) then return at end
	local id = Detail.effectNumber(key)
	if (type(key) ~= "string") then
		at = #dict.names + 1
		dict.names[at] = name or tostring(id)
		local ids = dict.resources
		ids[#ids + 1], ids[#ids + 2] = at, id or 0
	else
		at = place(dict, name or key)
	end
	dict.effects[key] = at
	return at
end

local function unpackEffects(packed, names)
	local effects, values = {}, {}
	for i = 1, numbers(glue(packed.br), values) - 1, 2 do
		local at = values[i]
		if (names[at]) then
			-- Even the first anonymous slot needs a distinct key. A plain name
			-- belongs to a legacy row and would lose its br slot on the next save.
			effects[at] = Detail.effectResource(values[i + 1]) or {savedName = names[at]}
		end
	end
	return effects
end

local function packDict(packed, dict)
	local n = #dict.names
	if (n == 0) then return end
	local joined, odd = {}, nil
	for i = 1, n do
		local name = dict.names[i]
		if (safeName(name)) then joined[i] = name else
			joined[i] = ""   -- its place is kept; the name itself goes under NX
			odd = odd or {}
			local prev = odd[name]
			if (not prev) then odd[name] = i
			elseif (type(prev) == "number") then odd[name] = {prev, i}
			else prev[#prev + 1] = i end
		end
	end
	packed.N, packed.NX = chunked(joined, n, NAME_SEP), odd
	if (#dict.resources > 0) then packed.br = cut(table.concat(dict.resources, " ")) end
end
local function unpackDict(packed)
	local names = {}
	unchunk(packed.N, NAME_SEP, names)
	for name, at in pairs(packed.NX or {}) do
		if (type(at) == "number") then names[at] = name
		elseif (type(at) == "table") then
			for _, index in ipairs(at) do if (type(index) == "number") then names[index] = name end end
		end
	end
	return names
end

-- a map of name -> number (an actor's targets, a spell's) as "place value place value ..."; nil
-- when it is not that (a key that is not a name, a value that is not a number) — the caller then
-- keeps it as the table it is
local function pairsText(map, dict)
	if (type(map) ~= "table") then return "" end
	local parts, n = {}, 0
	for k, v in pairs(map) do
		if (type(k) ~= "string" or k == "" or type(v) ~= "number") then return nil end
		n = n + 1
		parts[n] = place(dict, k) .. " " .. numText(v)
	end
	return table.concat(parts, " ")
end
local function readPairs(text, names, into)
	local values = {}
	for i = 1, numbers(text, values) - 1, 2 do
		local name = names[values[i]]
		if (name ~= nil) then into[name] = values[i + 1] end
	end
	return into
end

-- the fields of a record that neither a row nor the pack itself accounts for, as they are (nil =
-- none). Defaults are not worth a line: zero, false, an empty table, a seed-sized fraction.
local function packExtras(record, known)
	local extras
	for k, v in pairs(record) do
		if (type(k) == "string" and not known[k]) then
			local pv = packValue(v)
			local t = type(pv)
			local default = pv == nil or pv == false or pv == ""
				or (t == "number" and math.abs(pv) < 0.001) or (t == "table" and next(pv) == nil)
			if (not default) then
				extras = extras or {}
				extras[k] = pv
			end
		end
	end
	return extras
end

--------------------------------------------------------------------------------
-- spells
--------------------------------------------------------------------------------
-- Add one plain spell into another, field by field. Only reached when two live spells resolve to
-- the SAME saved key (two ids sharing a display name — e.g. rank variants). Counts and amounts
-- are sums; the extremes (n_min/c_min/mit_min, *_max) are not — the spell statistics block shows
-- them, and a summed minimum is a number no hit ever had. A zero minimum means "no such hit yet".
local function addPacked(dest, src)
	local hadGlancing = (dest.g_sample or 0) > 0
	local hasGlancing = (src.g_sample or 0) > 0
	for k, v in pairs(src) do
		local dv = dest[k]
		if (k == "g_min") then
			if (hasGlancing and (not hadGlancing or v < dv)) then dest[k] = v end
		elseif (type(v) == "number" and type(k) == "string" and k:sub(-4) == "_min") then
			if (type(dv) ~= "number" or dv == 0) then dest[k] = v
			elseif (v ~= 0 and v < dv) then dest[k] = v end
		elseif (type(v) == "number" and type(k) == "string" and k:sub(-4) == "_max") then
			if (type(dv) ~= "number" or v > dv) then dest[k] = v end
		elseif (type(v) == "number") then
			dest[k] = ((type(dv) == "number") and dv or 0) + v
		elseif (type(v) == "table") then
			if (type(dv) ~= "table") then dv = {}; dest[k] = dv end
			addPacked(dv, v)
		elseif (dv == nil) then
			dest[k] = v
		end
	end
end

-- the school a name key carries ("Strike|ENUM_SubElement_FIRE", see MDM.SpellKey)
local function schoolOfKey(key)
	if (type(key) ~= "string") then return nil end
	local i = key:find(MDM.SPELL_KEY_SEP, 1, true)
	return i and key:sub(i + 1) or nil
end

-- A spell container is a MAP keyed by spell id, and in game that id is ResourceId USERDATA, which a
-- section cannot hold: a saved fight once came back with an EMPTY spell list ("the numbers are
-- there but the abilities are gone"). So the key travels as data: a string or number key as it is;
-- a userdata id as the spell's DISPLAY NAME — the event-carried one when there is one, else whatever
-- the caller's resolver returns. That is the string the breakdown would have printed for it, and the
-- identity restored fights already use for actors. The engine texture behind an id cannot be
-- resolved from a name, so restored fights show ability rows without icons.
--
-- One spell is one string:  "<key> <school> <pet> <id> <name>;<its row>;<its targets>"  — key,
-- school, pet and display name as places in the fight's names (the school is left off when the key
-- already says it, the name when the key is it), <id> a key that is a number (key 0 then). All of
-- an actor's spells are joined with "|" — the first result. A spell that does not fit that (targets
-- that are not a name map, a field the row has no place for) is kept as a table
-- {k, sc, pn, nm, r, t | tp, x} — the second result.
local function packSpells(container, nameOf, isHeal, dict)
	if (not container or type(container._ActorTable) ~= "table") then return nil, nil end
	local fields = isHeal and HEAL_SPELL_ROW or DMG_SPELL_ROW
	local known = isHeal and HEAL_SPELL_KNOWN or DMG_SPELL_KNOWN
	-- two ids under one key are summed first (addPacked), on copies: the live spells stay as they are
	local byKey, keys, shared = {}, {}, {}
	for id, spell in pairs(container._ActorTable) do
		local key = MDM.SpellPackKey(id, spell.nome, nameOf)
		local seen = byKey[key]
		if (not seen) then
			byKey[key] = spell
			keys[#keys + 1] = key
		else
			if (not shared[key]) then
				seen = packValue(seen)
				byKey[key], shared[key] = seen, true
			end
			addPacked(seen, packValue(spell))
		end
	end
	local texts, tables = {}, {}
	for _, key in ipairs(keys) do
		local spell = byKey[key]
		local targets = pairsText(spell.targets, dict)
		-- only a spell summed from two (a plain copy) is searched for stray fields: a live spell
		-- has the fields its constructor and the parser give it, and tests/window/test_restored.lua
		-- holds every one of those against the lists above — forty lookups a spell, thousands of
		-- spells a raid's overall, at every save
		local extras = shared[key] and packExtras(spell, known) or nil
		local nm = spell.nome
		if (nm == MDM.SpellKeyName(key)) then nm = nil end
		local school = spell.school
		local kt = type(key)
		if (((kt == "string" and key ~= "") or (kt == "number" and key ~= 0)) and targets and not extras
			and (school == nil or type(school) == "string") and (nm == nil or type(nm) == "string")) then
			local sc = (school ~= nil and school ~= schoolOfKey(key)) and place(dict, school) or 0
			texts[#texts + 1] = composite(head(place(dict, key), sc, place(dict, spell.petName),
				(kt == "number") and numText(key) or 0, place(dict, nm)), rowText(spell, fields), targets)
		else
			tables[#tables + 1] = {k = key, sc = school, pn = spell.petName, nm = nm,
				r = cut(rowText(spell, fields)), t = targets and cut(targets) or nil,
				tp = (not targets) and packValue(spell.targets) or nil, x = extras}
		end
	end
	return cut(table.concat(texts, "|")), (#tables > 0) and tables or nil
end
local function readSpell(actor, key, fields, row, targets, names)
	local spell = actor.spells:GetOrCreateSpell(key, true)
	spell.id = nil   -- an engine id never survives a section: the key IS the identity
	readRow(row, fields, spell)
	readPairs(targets, names, spell.targets)
	return spell
end
local function unpackSpells(actor, pa, isHeal, names)
	local fields = isHeal and HEAL_SPELL_ROW or DMG_SPELL_ROW
	local texts, sections, hd = {}, {}, {}
	for i = 1, split(glue(pa.s), "|", texts) do
		local n = split(texts[i], ";", sections)
		local h = numbers(sections[1] or "", hd)
		local key = names[hd[1] or 0]
		if (key == nil and h >= 4 and hd[4] ~= 0) then key = hd[4] end
		if (key ~= nil) then
			local spell = readSpell(actor, key, fields, (n >= 2) and sections[2] or "", (n >= 3) and sections[3] or "", names)
			spell.school = (h >= 2 and hd[2] > 0) and names[hd[2]] or schoolOfKey(key)
			spell.petName = (h >= 3 and hd[3] > 0) and names[hd[3]] or nil
			spell.nome = (h >= 5 and names[hd[5]]) or ((type(key) == "string") and MDM.SpellKeyName(key)) or nil
		end
	end
	for _, ps in ipairs(pa.sx or {}) do
		if (type(ps) == "table" and ps.k ~= nil) then
			local spell = readSpell(actor, ps.k, fields, glue(ps.r), glue(ps.t), names)
			for k, v in pairs(ps.tp or {}) do spell.targets[k] = v end
			for k, v in pairs(ps.x or {}) do spell[k] = v end
			spell.school, spell.petName = ps.sc, ps.pn
			spell.nome = ps.nm or ((type(ps.k) == "string") and MDM.SpellKeyName(ps.k)) or nil
		end
	end
end

--------------------------------------------------------------------------------
-- death recaps
--------------------------------------------------------------------------------
-- One death recap is one string:  "<its row>;<the buffs worn>;<event>,<event>,..."  — an event a
-- row of its own (EVENT_ROW). What only ReconstructHP needed (the health delta of each step, the
-- "left at full health" mark) has done its work by now and stays behind.
-- An event that carries only an engine spell id (a heal: the event has no ability name) is given the
-- name that id resolves to NOW — the id itself cannot be saved, and the recap row of a restored
-- fight used to read "?" for it.
local function packDeath(death, nameOf, dict)
	local rows, tmp = {}, {}
	for i, ev in ipairs(death.events or {}) do
		local ability = ev.ability
		if (ability == nil and nameOf and ev.spellId ~= nil and type(ev.spellId) ~= "string") then
			ability = nameOf(ev.spellId)
		end
		tmp.dt = (death.tMs or 0) - (ev.tMs or death.tMs or 0)
		tmp.kind = (ev.kind == "heal") and 2 or 1
		tmp.amount = ev.amount
		tmp.hp = (type(ev.hp) == "number") and (math.floor(ev.hp + 0.5) + 1) or 0
		tmp.flags = (ev.crit and 1 or 0) + (ev.lethal and 2 or 0)
			+ ((ev.miss == "DODGE") and 8 or (ev.miss and 4 or 0))
		tmp.source, tmp.ability, tmp.spellId = place(dict, ev.source), place(dict, ability), place(dict, ev.spellId)
		local row = rowText(tmp, EVENT_ROW)
		rows[i] = (row ~= "") and row or "0"
	end
	local buffs, worn = death.buffs or {}, {}
	for i = 1, math.min(#buffs, PACK_DEATH_BUFFS) do worn[i] = place(dict, buffs[i].name or "?") end
	tmp.tMs, tmp.tFight, tmp.ord = death.tMs, death.tFight, death.ord
	tmp.buffsMore = (death.buffsMore or 0) + #buffs - #worn
	return cut(composite(rowText(tmp, DEATH_ROW), table.concat(worn, " "), table.concat(rows, ",")))
end
local function unpackDeath(value, names)
	local sections, rows, worn, tmp = {}, {}, {}, {}
	local n = split(glue(value), ";", sections)
	local death = readRow(sections[1] or "", DEATH_ROW, {tMs = 0, tFight = 0})
	death.events, death.buffs = {}, {}
	for i = 1, numbers((n >= 2) and sections[2] or "", worn) do
		death.buffs[i] = {name = names[worn[i]] or "?"}
	end
	for i = 1, split((n >= 3) and sections[3] or "", ",", rows) do
		for _, f in ipairs(EVENT_ROW) do tmp[f] = 0 end
		readRow(rows[i], EVENT_ROW, tmp)
		local flags = tmp.flags
		death.events[i] = {
			tMs = death.tMs - tmp.dt,
			kind = (tmp.kind == 2) and "heal" or "dmg",
			amount = tmp.amount,
			hp = (tmp.hp > 0) and (tmp.hp - 1) or nil,
			crit = (flags % 2 >= 1) or nil,
			lethal = (flags % 4 >= 2) or nil,
			miss = (flags % 16 >= 8) and "DODGE" or ((flags % 8 >= 4) and "MISS" or nil),
			source = names[tmp.source], ability = names[tmp.ability], spellId = names[tmp.spellId],
		}
	end
	return death
end

--------------------------------------------------------------------------------
-- actors
--------------------------------------------------------------------------------
-- One actor is  "<name> <class> <in the group>;<its row>;<its targets>"  — and when that is all
-- there is to it (most of the mobs an overall remembers), the actor IS that string. Otherwise a
-- table {a = that string, s / sx = its spells, ff / ffx = friendly fire, dl = death recaps,
-- tp = targets that are not a name map, x = fields the row has no place for}. The serial is
-- session-scoped and stays behind: the name is the restored key.
local function packActor(a, attr, nameOf, dict)
	local fields, tmp = ACTOR_ROW[attr], {}
	for _, f in ipairs(fields) do tmp[f] = a[f] end
	tmp.dur = (a.end_time and a.start_time) and (a.end_time - a.start_time) or 0
	local targets = (attr ~= 4) and pairsText(a.targets, dict) or ""
	local classe = (a.classe ~= "UNKNOW") and a.classe or nil
	local pa = {a = cut(composite(head(place(dict, a.nome), place(dict, classe), a.grupo and 1 or 0),
		rowText(tmp, fields), targets or ""))}
	local bare = type(pa.a) == "string"
	if (not targets) then pa.tp, bare = packValue(a.targets), false end
	if (attr ~= 4) then
		pa.s, pa.sx = packSpells(a.spells, nameOf, attr == 2, dict)
	end
	if (attr == 1 and type(a.friendlyfire) == "table") then
		for friend, t in pairs(a.friendlyfire) do
			if (type(friend) == "string" and type(t) == "table") then
				local byKey = {}
				for id, amount in pairs(t.spells or {}) do
					local key = MDM.SpellPackKey(id, t.spellNames and t.spellNames[id], nameOf)
					byKey[key] = (byKey[key] or 0) + amount
				end
				local spells = pairsText(byKey, dict)
				if (spells and friend ~= "") then
					pa.ff = pa.ff or {}
					pa.ff[#pa.ff + 1] = cut(composite(place(dict, friend) .. " " .. numText(t.total), spells))
				else
					pa.ffx = pa.ffx or {}
					pa.ffx[#pa.ffx + 1] = {f = friend, t = t.total, s = byKey}
				end
			end
		end
	end
	if (attr == 4 and type(a.deathLog) == "table" and #a.deathLog > 0) then
		pa.dl = {}
		for i, death in ipairs(a.deathLog) do pa.dl[i] = packDeath(death, nameOf, dict) end
	end
	-- the Valor split's name maps, as name maps go (places in the fight's list of names): who gave
	-- this actor its share, whom this actor's own buff gave theirs
	if (attr == 1) then
		local vf = pairsText(a.valor_from, dict)
		if (vf ~= nil and vf ~= "") then pa.vf = cut(vf) end
		local vt = pairsText(a.valor_to, dict)
		if (vt ~= nil and vt ~= "") then pa.vt = cut(vt) end
	end
	pa.x = packExtras(a, ACTOR_KNOWN[attr])
	if (bare and pa.s == nil and pa.sx == nil and pa.ff == nil and pa.ffx == nil and pa.dl == nil
		and pa.vf == nil and pa.vt == nil and pa.x == nil) then
		return pa.a
	end
	return pa
end
local function unpackActor(container, entry, attr, names)
	local pa = (type(entry) == "table") and entry or {a = entry}
	local sections, hd = {}, {}
	local n = split(glue(pa.a), ";", sections)
	local h = numbers(sections[1] or "", hd)
	local name = names[hd[1] or 0]
	if (name == nil) then return end
	local actor = container.funcao_de_criacao(nil, nil, name)
	actor.nome = name
	actor.classe = (h >= 2 and names[hd[2]]) or "UNKNOW"
	actor.grupo = (h >= 3 and hd[3] == 1) or nil
	for k, v in pairs(pa.x or {}) do actor[k] = v end
	readRow((n >= 2) and sections[2] or "", ACTOR_ROW[attr], actor)
	if (actor.dur) then
		actor.start_time, actor.end_time, actor.dur = 0, actor.dur, nil
	end
	readPairs((n >= 3) and sections[3] or "", names, actor.targets)
	for k, v in pairs(pa.tp or {}) do actor.targets[k] = v end
	if (attr ~= 4) then unpackSpells(actor, pa, attr == 2, names) end
	for _, value in ipairs(pa.ff or {}) do
		local parts, fh = {}, {}
		local m = split(glue(value), ";", parts)
		numbers(parts[1] or "", fh)
		local friend = names[fh[1] or 0]
		if (friend ~= nil) then
			actor.friendlyfire[friend] = {total = fh[2] or 0, spells = readPairs((m >= 2) and parts[2] or "", names, {})}
		end
	end
	for _, pf in ipairs(pa.ffx or {}) do
		if (type(pf) == "table" and pf.f ~= nil) then
			actor.friendlyfire[pf.f] = {total = pf.t or 0, spells = pf.s or {}}
		end
	end
	if (pa.vf ~= nil) then actor.valor_from = readPairs(glue(pa.vf), names, actor.valor_from or {}) end
	if (pa.vt ~= nil) then actor.valor_to = readPairs(glue(pa.vt), names, actor.valor_to or {}) end
	if (type(pa.dl) == "table") then
		actor.deathLog = {}
		for i, value in ipairs(pa.dl) do actor.deathLog[i] = unpackDeath(value, names) end
	end
	container:AppendActor(actor)
end

--------------------------------------------------------------------------------
-- the graph, the buffs
--------------------------------------------------------------------------------
-- a graph series, {[bucket] = amount} from bucket 0, as one row with every bucket in its place
local function seriesText(series)
	if (type(series) ~= "table") then return "" end
	local last = -1
	for b in pairs(series) do
		if (type(b) == "number" and b > last) then last = b end
	end
	local parts = {}
	for b = 0, last do parts[b + 1] = numText(series[b]) end
	return table.concat(parts, " ")
end
local function readSeries(text)
	local series, values = {}, {}
	for i = 1, numbers(text, values) do
		if (values[i] ~= 0) then series[i - 1] = values[i] end
	end
	return series
end

-- Buff uptime, [unit][buff] = {ms, count, icon}: per unit one string,
-- "<unit>;<buff> <ms> <count> <buff> <ms> <count> ...". WITHOUT the description — the tooltip text is
-- a paragraph per buff, repeated for every unit that carried it; a restored fight shows its buffs
-- without the hover text, the same trade its ability rows make with their icons. An icon that can
-- be saved at all (it is engine userdata in game) is kept once per buff, in `icons`.
local function packBuffUptime(byUnit, dict, icons)
	if (type(byUnit) ~= "table") then return nil end
	local out = {}
	for unitName, byBuff in pairs(byUnit) do
		local parts = {}
		for key, b in pairs(byBuff) do
			local at = effectPlace(dict, key, b.name)
			if (at > 0) then
				parts[#parts + 1] = at .. " " .. numText(b.ms) .. " " .. numText(b.count)
				if (icons[at] == nil) then icons[at] = packValue(b.icon) end
			end
		end
		local unit = place(dict, unitName)
		if (unit > 0 and #parts > 0) then out[#out + 1] = cut(composite(tostring(unit), table.concat(parts, " "))) end
	end
	if (#out == 0) then return nil end
	return out
end
local function unpackBuffUptime(list, names, icons, effects)
	local byUnit, savedKeys = {}, nil
	for _, value in ipairs(list) do
		local sections, values = {}, {}
		local n = split(glue(value), ";", sections)
		local unit = names[tonumber(sections[1]) or 0]
		if (unit ~= nil) then
			local byBuff = byUnit[unit] or {}
			byUnit[unit] = byBuff
			for i = 1, numbers((n >= 2) and sections[2] or "", values) - 2, 3 do
				local buff = names[values[i]]
				if (buff ~= nil) then
					local key = effects[values[i]] or buff
					byBuff[key] = {name = buff, ms = values[i + 1], count = values[i + 2],
						icon = icons and icons[values[i]] or nil}
					-- An overall may see a live BuffId for this slot after login.
					-- Match a missing resource by number, an anonymous one by
					-- name only if the name identifies a single archived slot.
					local lookup = type(key) == "number" and key or (type(key) == "table" and key.savedName)
					if (lookup) then
						savedKeys = savedKeys or {}
						local slots = savedKeys[unit] or {}
						savedKeys[unit] = slots
						slots[lookup] = slots[lookup] == nil and key or false
					end
				end
			end
		end
	end
	return byUnit, savedKeys
end

local DIGITS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_-"
local ENCODE, DECODE = {}, {}
for i = 0, 63 do
	local char = DIGITS:sub(i + 1, i + 1)
	ENCODE[i], DECODE[char:byte()] = char, i
end

-- Five data bits plus a continuation bit, using characters safe in a client config
-- string. Sparse bucket offsets and most amounts then take one to three characters.
local function writeVar(value)
	if (value < 32) then return ENCODE[value] end
	local text = ""
	repeat
		local rest = math.floor(value / 32)
		text = text .. ENCODE[value - rest * 32 + 32]
		value = rest
	until value < 32
	return text .. ENCODE[value]
end

local function readVar(text, index)
	local value, factor = 0, 1
	while (index <= #text and factor <= 2 ^ 50) do
		local digit = DECODE[text:byte(index)]
		if (digit == nil) then return nil, index end
		index = index + 1
		if (digit < 32) then return value + digit * factor, index end
		value = value + (digit - 32) * factor
		factor = factor * 32
	end
	return nil, index
end

-- Each spell has one row. Equal consecutive amounts share one run.
local function packPlayerSeries(series, factor, last, spells, nameOf, dict, job)
	if (not series) then return nil end
	local rows, encoded = {}, {}
	for id, amounts in pairs(series) do
		local spell = spells and spells[id]
		local key = MDM.SpellPackKey(id, spell and spell.nome, nameOf)
		local encodedKey
		if (type(key) == "number" and key >= 0 and key < 2 ^ 52 and key == math.floor(key)) then
			encodedKey = key * 2 + 1
		else
			encodedKey = place(dict, tostring(key)) * 2
		end
		local row = {writeVar(encodedKey)}
		local run, value, previousEnd = 0, nil, 0
		-- A nearly full array is cheaper to sum by range than to reindex every entry.
		local dense = factor > 1 and #amounts >= last * factor
		local buckets = dense and amounts or Detail.foldAmounts(amounts, factor)
		for i = 0, last + 1 do
			local current
			if (not dense) then current = buckets[i]
			elseif (i <= last) then
				local sum, start = 0, i * factor
				for at = start, start + factor - 1 do sum = sum + (amounts[at] or 0) end
				if (sum > 0) then current = sum end
			end
			if (current ~= value) then
				if (value) then
					local length = i - run
					local whole = math.floor(value)
					row[#row + 1] = writeVar((run - previousEnd) * 2 + (length > 1 and 1 or 0))
					if (length > 1) then row[#row + 1] = writeVar(length) end
					if (whole == value and value < 2 ^ 53) then
						local text = encoded[value]
						if (not text) then text = writeVar(value); encoded[value] = text end
						row[#row + 1] = text
					else
						row[#row + 1] = "~" .. numText(value) .. "~"
					end
					previousEnd = i
				end
				run, value = i, current
			end
		end
		rows[#rows + 1] = table.concat(row)
	end
	if (job) then job.left = job.left - #rows end
	return table.concat(rows, "|")
end

local function unpackPlayerSeries(text, names)
	if (not text or text == "") then return nil end
	local rows, series = {}, {}
	for i = 1, split(text, "|", rows) do
		local row = rows[i]
		local key, pos = readVar(row, 1)
		local spell = key and ((key % 2 == 1) and math.floor(key / 2) or names[key / 2])
		if (spell) then
			local bySecond = series[spell] or {}
			series[spell] = bySecond
			local previousEnd = 0
			while (pos <= #row) do
				local offset, length, amount
				offset, pos = readVar(row, pos)
				if (offset == nil) then break end
				local index = previousEnd + math.floor(offset / 2)
				if (offset % 2 == 1) then length, pos = readVar(row, pos) else length = 1 end
				if (row:sub(pos, pos) == "~") then
					local stop = row:find("~", pos + 1, true)
					if (not stop) then break end
					amount, pos = tonumber(row:sub(pos + 1, stop - 1)), stop + 1
				else
					amount, pos = readVar(row, pos)
				end
				if (amount == nil or not length or length < 1 or index + length > PACK_GRAPH_BUCKETS) then break end
				for at = index, index + length - 1 do bySecond[at] = (bySecond[at] or 0) + amount end
				previousEnd = index + length
			end
		end
	end
	return series
end

local function packCoverage(coverage, dict)
	if (not coverage) then return nil end
	local row = {}
	for key, b in pairs(coverage) do
		row[#row + 1] = effectPlace(dict, key, b.name) .. " " .. b.hits .. " " .. b.total
	end
	return table.concat(row, " ")
end

local function unpackCoverage(row, names, effects)
	local out, values = {}, {}
	for i = 1, numbers(row or "", values) - 2, 3 do
		local name = names[values[i]]
		if (name) then out[effects[values[i]] or name] = {name = name, hits = values[i + 1], total = values[i + 2]} end
	end
	return out
end

local function startDetail(combat, detail)
	local factor = Detail.factor(detail.last, PACK_GRAPH_BUCKETS)
	local out = {s = detail.step * factor, l = math.floor(detail.last / factor), p = {}}
	-- Live containers index actors by unit id while the graph keeps rows by player name.
	local spells = {{}, {}}
	for attr = 1, 2 do
		for _, actor in ipairs(combat[attr]._ActorTable) do
			local player = detail.players[actor.nome]
			if (player and player[attr] and (actor.grupo or not spells[attr][actor.nome])) then
				spells[attr][actor.nome] = actor.spells._ActorTable
			end
		end
	end
	return {out = out, spells = spells, factor = factor}
end

local function packDetail(combat, dict, nameOf, job)
	local detail = combat.detail
	if (not detail or not next(detail.players)) then return nil end
	local state = (job and job.detail) or startDetail(combat, detail)
	if (job) then job.detail = state end
	local out, spells, factor = state.out, state.spells, state.factor
	for name, p in next, detail.players, state.lastPlayer do
		Detail.preparePlayer(detail, p)
		local entries = {}
		for effect, spans in pairs(p.effects or {}) do
			entries[#entries + 1] = effectPlace(dict, effect) .. " " .. table.concat(spans, " ")
		end
		local rage = {}
		for index, value in pairs(Detail.foldRage(p.rage, factor) or {}) do
			rage[#rage + 1] = index .. " " .. value
		end
		out.p[#out.p + 1] = cut(table.concat({place(dict, name),
			packPlayerSeries(p[1], factor, out.l, spells[1][name], nameOf, dict, job) or "",
			packPlayerSeries(p[2], factor, out.l, spells[2][name], nameOf, dict, job) or "",
			table.concat(entries, "|"), table.concat(rage, " "),
			(p.coverage and packCoverage(p.coverage[1], dict)) or "",
			(p.coverage and packCoverage(p.coverage[2], dict)) or "",
			p.tags and p.tags.total or "",
			(p.tags and pairsText(p.tags.counts, dict)) or ""}, ";"):gsub(";+$", ""))
		if (job) then
			job.left, state.lastPlayer = job.left - 1, name
			if (job.left <= 0) then return nil end
		end
	end
	return out
end

local function unpackDetail(packed, names, effects)
	if (type(packed) ~= "table" or type(packed.s) ~= "number" or packed.s < 1) then return nil end
	local detail = {step = packed.s, last = packed.l or 0, players = {}}
	for _, row in ipairs(packed.p or {}) do
		local fields = {}
		split(glue(row), ";", fields)
		local name = names[tonumber(fields[1])]
		if (name) then
			local p = Detail.player(detail, name)
			p[1], p[2] = unpackPlayerSeries(fields[2], names), unpackPlayerSeries(fields[3], names)
			if ((fields[6] or "") ~= "" or (fields[7] or "") ~= "") then
				p.coverage = {unpackCoverage(fields[6], names, effects), unpackCoverage(fields[7], names, effects)}
			end
			local tagged = tonumber(fields[8])
			if (tagged) then p.tags = {total = tagged, counts = readPairs(fields[9] or "", names, {})} end
			if ((fields[4] or "") ~= "") then
				local entries = {}
				p.effects = {}
				for i = 1, split(fields[4], "|", entries) do
					local values = {}
					local count = numbers(entries[i], values)
					local effect = effects[values[1]] or names[values[1]]
					if (effect and count >= 3) then
						table.remove(values, 1)
						p.effects[effect] = values
					end
				end
			end
			if ((fields[5] or "") ~= "") then
				local values = {}
				p.rage = {}
				for i = 1, numbers(fields[5], values) - 1, 2 do p.rage[values[i]] = values[i + 1] end
			end
		end
	end
	return detail
end

--------------------------------------------------------------------------------
-- a fight
--------------------------------------------------------------------------------
-- The overall, packed again and again. It is written after every fight, and packing it is the
-- dearest Lua work the addon does — two hundred and fifty actors of a solo session, every spell of
-- every raider of an evening, each a row of thirty numbers formatted, while the fight just closed
-- touched a handful of them. With `reuse` the pack keeps, per combat, the string it wrote for each
-- actor and the fight's list of names, and writes an actor again only when the merge touched it
-- (combat._packDirty, kept by classes/merge.lua). The list of names only ever grows: a name's place
-- never moves, so an old actor string still points right; a name nobody refers to any more costs a
-- few bytes and nothing else (unpackDict reads places, not the list's length). Nothing of the
-- combat itself (its row, the graph, the buffs) is kept: those are small and cheap.
local packCache = setmetatable({}, {__mode = "k"})   -- combat -> {dict, byActor = {[actor] = its packed form}}
local lastStats = {packed = 0, reused = 0}
-- what the last PackCombat did: how many actors it packed, how many it reused (for /mdm perf).
-- ClearPackCombatStats makes both nil until the next PackCombat: /mdm perf clears them before a
-- write, so a section that packs no combat (the boss log, main, watch) reports no actors instead
-- of the last fight's
function MDM.PackCombatStats() return lastStats.packed, lastStats.reused end
function MDM.ClearPackCombatStats() lastStats.packed, lastStats.reused = nil, nil end

local function packHeader(combat, dict)
	local icons = {}
	-- the graph is folded on a copy: the live fight keeps its per-second buckets
	local timeline, step = MDM.FoldTimeline(combat.timeline, combat.timelineStep or 1, PACK_GRAPH_BUCKETS)
	local totals = combat.totals or {}
	local packed = {
		v = MDM.PACK_VERSION,
		r = cut(rowText({start_time = combat.start_time, end_time = combat.end_time,
			combat_counter = combat.combat_counter, damage = totals[1], healing = totals[2],
			timelineStep = (step ~= 1) and step or 0,
			maxQuality = combat.maxQuality and (combat.maxQuality + 1) or 0,   -- 0 = never read
			timelineGroupOnly = (timeline and combat.timelineGroupOnly) and 1 or 0}, COMBAT_ROW)),
		contra = combat.contra,
		isBoss = combat.isBoss and true or nil,
		we = combat.wallEnd,                 -- a fight: the wall clock at its end
		mn = combat.mergedN,                 -- the overall: how many fights are in it,
		ml = combat.mergedNames,             -- and whom the last few were against
		g1 = timeline and cut(seriesText(timeline[1])) or nil,
		g2 = timeline and cut(seriesText(timeline[2])) or nil,
		bu = packBuffUptime(combat.buff_uptime, dict, icons),
		c = {},
	}
	if (next(icons) ~= nil) then packed.bi = icons end
	return packed
end

-- A closed fight can be prepared over several quiet callbacks. Count its
-- player graph rows and actors, finishing the current player before pausing.
-- The overall and direct callers still pack synchronously. A job belongs to
-- one settled fight and shares its dictionary between slices.
local PACK_SLICE = 20
-- A regular call returns plain config data. For incremental packing pass an
-- empty job on the first call and the same job until the result is non-nil.
-- Only synchronous overall writes use reuse to cache unchanged actors.
function MDM.PackCombat(combat, spellNameOf, reuse, job)
	if (not combat) then return nil end
	-- A delayed call may have finished the work before the write tick. Reuse
	-- the result (including its counters for /mdm perf) on that tick or a retry.
	if (job and job.done) then
		lastStats.packed, lastStats.reused = job.count, 0
		return job.packed
	end
	local cache, dirty = nil, nil
	if (reuse) then
		cache = packCache[combat]
		dirty = cache and combat._packDirty or nil
		if (not (cache and dirty)) then
			-- the first pack of this combat (or the record of changes was lost): everything fresh, kept
			cache = {dict = newDict(), byActor = setmetatable({}, {__mode = "k"})}
			packCache[combat] = cache
			dirty = nil
		end
	end
	local dict = (job and job.dict) or (cache and cache.dict) or newDict()
	local packed = (job and job.packed) or packHeader(combat, dict)
	lastStats.packed, lastStats.reused = (job and job.count) or 0, 0
	if (job) then job.dict, job.packed, job.left = dict, packed, PACK_SLICE end
	if (not job or not job.attr) then
		packed.pd = packDetail(combat, dict, spellNameOf, job)
		if (job and job.left <= 0) then return nil end
	end
	for attr = (job and job.attr) or 1, 4 do
		local actors = packed.c[attr] or {}
		local source = combat[attr]._ActorTable
		for i = #actors + 1, #source do
			if (job) then
				if (job.left <= 0) then
					if (#actors > 0) then packed.c[attr] = actors end
					job.attr, job.count = attr, lastStats.packed
					return nil
				end
				job.left = job.left - 1
			end
			local a = source[i]
			local pa = nil
			if (cache and dirty and not dirty[a]) then pa = cache.byActor[a] end
			if (pa == nil) then
				pa = packActor(a, attr, spellNameOf, dict)
				if (cache) then cache.byActor[a] = pa end
				lastStats.packed = lastStats.packed + 1
			else
				lastStats.reused = lastStats.reused + 1
			end
			actors[i] = pa
		end
		if (#actors > 0) then packed.c[attr] = actors end
	end
	packDict(packed, dict)
	if (job) then job.done, job.count = true, lastStats.packed end
	if (cache) then combat._packDirty = {} end   -- from here on the merge records what it touches
	return packed
end

-- a packed fight -> live combat. Every record comes from its real constructor and its row is laid
-- over that: a field the row leaves off is the constructor's zero, never nil — Merge and the
-- breakdown's statistics add these fields up without asking.
function MDM.RestoreRows(packed)
	local combat = MDM:NewCombat(false)
	local names = unpackDict(packed)
	local hd = readRow(glue(packed.r), COMBAT_ROW, {})
	combat.start_time = hd.start_time or 0
	combat.end_time = hd.end_time
	-- NewCombat stamps a fresh counter off the session-global sequence; the packed fight already
	-- has its own identity, so keep it (it is what a segment is labelled/compared by)
	if (hd.combat_counter) then combat.combat_counter = hd.combat_counter end
	combat.totals[1], combat.totals[2] = hd.damage or 0, hd.healing or 0
	combat.timelineStep = hd.timelineStep
	combat.maxQuality = hd.maxQuality and (hd.maxQuality - 1) or nil
	combat.contra = packed.contra
	combat.isBoss = packed.isBoss
	combat.wallEnd = packed.we
	combat.mergedN = packed.mn
	if (type(packed.ml) == "table") then
		combat.mergedNames = {}
		for i, name in ipairs(packed.ml) do combat.mergedNames[i] = name end
	end
	if (packed.g1 ~= nil or packed.g2 ~= nil) then
		combat.timeline = {readSeries(glue(packed.g1)), readSeries(glue(packed.g2))}
		combat.timelineGroupOnly = hd.timelineGroupOnly == 1 or nil
	end
	local effects = unpackEffects(packed, names)
	if (type(packed.bu) == "table") then
		combat.buff_uptime, combat._savedBuffKeys = unpackBuffUptime(packed.bu, names, packed.bi, effects)
	end
	combat.detail = unpackDetail(packed.pd, names, effects)
	for attr = 1, 4 do
		for _, entry in ipairs(packed.c[attr] or {}) do unpackActor(combat[attr], entry, attr, names) end
	end
	return combat
end

--------------------------------------------------------------------------------
-- the boss journal
--------------------------------------------------------------------------------
-- MDM.BossEntry — when, whom, how long, and the damage ranking as it stood — the same way: an
-- entry's ranking was twenty-five little tables of three lines each, and the journal is written
-- whole every time a boss dies. One entry: {when, tgt, r = "dur dps", n = the names, c = their
-- classes, a = their amounts}; names that cannot be joined keep the list they were (nl / cl).
local function packNames(out, key, names)
	local n = #names
	if (n == 0) then return end
	for i = 1, n do
		if (not safeName(names[i])) then out[key .. "l"] = packValue(names) return end
	end
	out[key] = chunked(names, n, NAME_SEP)
end
local function unpackNames(src, key)
	local list = {}
	if (type(src[key .. "l"]) == "table") then
		for i, name in ipairs(src[key .. "l"]) do list[i] = name end
		return list
	end
	unchunk(src[key], NAME_SEP, list)
	return list
end
function MDM.PackBossLog(list)
	local out = {}
	for i, entry in ipairs(list or {}) do
		local names, classes, amounts = {}, {}, {}
		for j, p in ipairs(entry.top or {}) do
			names[j], classes[j], amounts[j] = p.n or "?", p.cl or "?", numText(p.a)
		end
		local pe = {when = entry.when, tgt = entry.tgt, r = cut(rowText(entry, BOSS_ROW)),
			a = cut(table.concat(amounts, " "))}
		packNames(pe, "n", names)
		packNames(pe, "c", classes)
		out[i] = pe
	end
	return {v = 2, list = out}
end
-- the journal back from its section; one written before the rows (v 1, or the main section's
-- `bossLog`) is a list of plain entries and is taken as it is
function MDM.UnpackBossLog(section)
	if (type(section) ~= "table") then return {} end
	local list = (type(section.list) == "table") and section.list or section
	if (section.v ~= 2) then return list end
	local out = {}
	for i, pe in ipairs(list) do
		local entry = readRow(glue(pe.r), BOSS_ROW, {when = pe.when, tgt = pe.tgt, dur = 0, dps = 0, top = {}})
		local names, classes, amounts = unpackNames(pe, "n"), unpackNames(pe, "c"), {}
		numbers(glue(pe.a), amounts)
		for j, name in ipairs(names) do
			local cl = classes[j]
			entry.top[j] = {n = name, cl = (cl ~= "?") and cl or nil, a = amounts[j] or 0}
		end
		out[i] = entry
	end
	return out
end
