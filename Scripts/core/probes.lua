-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/probes.lua — /mdm probe: in-game inventories of what the docs
-- promise but nobody has seen (event fields, tags, the modifier bits of a reaction, the chat API,
-- the Valor buff's caster), written to the chat and to mods.txt, each unhooking itself when done.

local MDM = _G.MDM

-- /mdm probe [n]: an in-game field inventory for what the docs promise but nobody has seen yet.
-- Hooks the parser (no second registration: the client rejects a duplicate (event, params) pair)
-- for the next n damage and n healing events of the group, and writes to the chat AND to mods.txt
-- (common.LogInfo "common"):
--   * once per kind, every params key with its type — which fields the live client really sends;
--   * per event, sourceTags / targetTags: each CombatTagId's GetInfo name, isHelpful, and whether
--     the same-named tag from an earlier event compares equal (==, tostring, IsEqual) — can a tag
--     be a cache key.
-- Then it unhooks itself. Diagnostics only; nothing is recorded.
local function probeOut(s)
	chatSay("[probe] " .. s)
	common.LogInfo("common", "[MDM probe] " .. s)
end
local function probeKeys(p)
	local keys = {}
	for k, v in pairs(p) do
		local t = type(v)
		if (t == "userdata" and type(apitype) == "function") then t = tostring(apitype(v) or t) end
		keys[#keys + 1] = tostring(k) .. ":" .. t
	end
	table.sort(keys)
	return table.concat(keys, " ")
end
-- a method of an engine userdata, or nil: indexing a userdata that has no such method is a Lua error
local function probeMethod(obj, name)
	if (obj == nil) then return nil end
	if (type(obj) ~= "table" and (type(obj) ~= "userdata" or apitype(obj) ~= "CombatTagId")) then return nil end
	local m = obj[name]
	return (type(m) == "function") and m or nil
end
local function probeTag(st, tag)
	local t = (type(apitype) == "function") and apitype(tag) or nil
	local getInfo = probeMethod(tag, "GetInfo")
	local info = getInfo and getInfo(tag) or nil
	local nm = (type(info) == "table" and info.name ~= nil) and FromWS(info.name) or "?"
	local s = nm .. "[" .. tostring(t or type(tag)) .. (type(info) == "table" and (info.isHelpful and ",+" or ",-") or "") .. "]"
	local prev = st.firstTag[nm]
	if (prev == nil) then
		st.firstTag[nm] = tag
	else
		local isEqual = probeMethod(prev, "IsEqual")
		local isEq = isEqual and isEqual(prev, tag)
		s = s .. string.format("{==%s str==%s IsEqual=%s}", tostring(prev == tag),
			tostring(tostring(prev) == tostring(tag)), tostring(isEq))
	end
	return s
end
local function probeEvent(kind, p)
	local st = MDM._probe
	if (not st) then return end
	-- a death: the killing blow (a damage event flagged lethal) and the engine's own death-status
	-- event, each with the wall clock — which arrives first, and how far apart, is what decides
	-- whether the parser may record on the event or must wait for the blow (parser.lua _deadEdge)
	if (kind == "dead") then
		local what = (p.lethal ~= nil) and "lethal blow" or (p.alive ~= nil) and ("avatar alive=" .. tostring(p.alive)) or "dead changed"
		probeOut(string.format("dead: %s unit=%s at %s ms", what, tostring(p.unitId or p.targetId or "self"),
			tostring(common.GetLocalDateTimeMs and common.GetLocalDateTimeMs() or "?")))
		return
	end
	-- a source refinement ("upd", client 18.0 *_UPDATE) spends the damage budget
	local left = (kind == "heal") and "healLeft" or "dmgLeft"
	if ((st[left] or 0) <= 0) then return end
	st[left] = st[left] - 1
	if (not st.keysDone[kind]) then
		st.keysDone[kind] = true
		probeOut(kind .. " keys: " .. probeKeys(p))
	end
	local head = kind .. " " .. tostring(p.amount or p.heal or 0)
	if (p.ability ~= nil) then head = head .. " " .. tostring(FromWS(p.ability)) end
	-- client 18.0 header: is a sequenceId per target and per kind, and do refinements arrive
	if (p.sequenceId ~= nil or kind == "upd") then
		probeOut(string.format("%s seq=%s target=%s source=%s master=%s final=%s", head, tostring(p.sequenceId),
			tostring(p.targetId), tostring(p.sourceId), tostring(p.sourceMasterId), tostring(p.isFinalEvent)))
	end
	for _, field in ipairs({"sourceTags", "targetTags"}) do
		local tags = p[field]
		if (type(tags) == "table") then
			local parts = {}
			for _, tag in ipairs(tags) do parts[#parts + 1] = probeTag(st, tag) end
			probeOut(head .. " " .. field .. "(" .. #tags .. "): " .. table.concat(parts, ", "))
		elseif (tags ~= nil) then
			probeOut(head .. " " .. field .. ": " .. type(tags))
		end
	end
	if (st.dmgLeft <= 0 and st.healLeft <= 0) then
		if (MDM.parser) then MDM.parser.probe = nil end
		MDM._probe = nil
		probeOut("done")
	end
end
local function startProbe(n)
	n = math.max(1, math.min(tonumber(n) or 20, 100))
	MDM._probe = {dmgLeft = n, healLeft = n, keysDone = {}, firstTag = {}}
	if (MDM.parser) then MDM.parser.probe = probeEvent end
	probeOut("started: next " .. n .. " damage and " .. n .. " healing events of the group")
end

-- /mdm probe keys: what the live client puts in a row reaction's params — the modifier bits
-- (kbFlags) on left click, right click, hover enter and hover leave. The KBF_* globals are nil in
-- the addon sandbox, so the Ctrl and Alt bits are only knowable by pressing them. Twelve of each
-- kind, then it unhooks itself. MDM._probeRow is called from the meter row handlers in setup().
local PROBE_KEYS_N = 12
local function probeRow(kind, p)
	local st = MDM._probeKeys
	if (not st) then return end
	if ((st[kind] or 0) <= 0) then return end
	st[kind] = st[kind] - 1
	p = (type(p) == "table") and p or {}
	if (not st.keysDone[kind]) then
		st.keysDone[kind] = true
		probeOut(kind .. " keys: " .. probeKeys(p))
	end
	probeOut(string.format("%s kbFlags=%s at %s ms", kind, tostring(p.kbFlags), tostring(common.GetAbsTimeMs() or "?")))
	if (st.click <= 0 and st.rclick <= 0 and st.enter <= 0 and st.leave <= 0) then
		MDM._probeKeys = nil
		probeOut("keys done")
	end
end
MDM._probeRow = probeRow
local function startProbeKeys()
	local consts = {}
	for _, name in ipairs({"KBF_NONE", "KBF_SHIFT", "KBF_CTRL", "KBF_ALT", "KBF_ANY"}) do
		consts[#consts + 1] = name .. "=" .. tostring(_G[name])   -- a plain read (client 18.0 caches on read)
	end
	probeOut("keys: " .. table.concat(consts, " ") .. " bit=" .. type(bit))
	MDM._probeKeys = {click = PROBE_KEYS_N, rclick = PROBE_KEYS_N, enter = PROBE_KEYS_N, leave = PROBE_KEYS_N, keysDone = {}}
	probeOut("keys started: on a meter bar, left click then right click, each plain / Shift / Ctrl / Alt / Ctrl+Shift;"
		.. " then hover a bar and press and release Shift, Ctrl, Alt without moving the mouse")
end

-- /mdm probe chat: is there any way to say something to the group. Lists the functions of the
-- chat-capable namespaces whose name looks like a send, and what the chat input reports. With
-- "fill" it only PREFILLS the chat input line — the probe never sends a message by itself.
local function startProbeChat(what)
	if (what == "fill") then
		local set = type(mission) == "table" and mission.SetChatInputText
		if (type(set) ~= "function") then probeOut("chat fill: no mission.SetChatInputText"); return end
		set(ToWS("MDM probe"), 9)
		probeOut("chat fill: asked; is \"MDM probe\" in the chat input line?")
		return
	end
	for _, ns in ipairs({"userMods", "mission", "group", "raid", "common", "avatar"}) do
		local t = _G[ns]
		local names = {}
		if (type(t) == "table") then
			for k, v in pairs(t) do
				if (type(k) == "string" and type(v) == "function") then
					local low = k:lower()
					if (low:find("chat", 1, true) or low:find("send", 1, true) or low:find("say", 1, true)) then
						names[#names + 1] = k
					end
				end
			end
		end
		table.sort(names)
		probeOut("chat " .. ns .. " (" .. type(t) .. "): " .. ((#names > 0) and table.concat(names, " ") or "-"))
	end
	local get = type(mission) == "table" and mission.GetChatInput
	local input = (type(get) == "function") and get() or nil
	probeOut("chat input: " .. ((type(input) == "table") and probeKeys(input) or type(input)))
	probeOut("chat done; \"/mdm probe chat fill\" prefills the input line (sends nothing)")
end

-- /mdm probe valor [n]: the Valor split's two unknowns on the live client — is the buff the split
-- follows (L.BUFF_VALOR) what BUFF_ADDED carries, with which keys, and does its instance tell its
-- caster (GetBuffInfo().casterId since client 18.0; GetBuffProducer beside it). For the next n
-- applications on the group: the event's fields, what the resolver gave the parser, and both
-- caster reads in full; the key inventory of a buff event once. Then it unhooks itself. Diagnostics only.
local function probeTable(t)
	if (type(t) ~= "table") then return tostring(t) end
	local keys = {}
	for k in pairs(t) do keys[#keys + 1] = k end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	local parts = {}
	for _, k in ipairs(keys) do
		local v = t[k]
		if (type(v) == "table") then v = "{" .. probeTable(v) .. "}" end
		parts[#parts + 1] = tostring(k) .. "=" .. tostring(v)
	end
	return table.concat(parts, " ")
end
local function probeBuffEvent(p, isValor, caster)
	local st = MDM._probeValor
	if (not st) then return end
	if (not st.keysDone) then
		st.keysDone = true
		probeOut("buff keys: " .. probeKeys(p))
	end
	if (not isValor) then return end
	st.left = st.left - 1
	local info = object.GetBuffInfo(p.buffId)
	local infoCaster = (type(info) == "table") and info.casterId or nil
	local direct = object.GetBuffProducer(p.buffId)
	local roster = MDM.parser and MDM.parser.roster or {}
	probeOut(string.format("valor on %s: name=%s sys=%s res=%s vis=%s -> caster=%s (%s); info.casterId=%s; GetBuffProducer={%s}",
		tostring(p.objectId), tostring(p.buffName and FromWS(p.buffName)), tostring(p.sysName), tostring(p.resourceId),
		tostring(p.isNeedVisualize), tostring(caster), (caster ~= nil and roster[caster]) or "not in the roster",
		tostring(infoCaster), probeTable(direct)))
	if (st.left <= 0) then
		if (MDM.parser) then MDM.parser.probe_buff = nil end
		MDM._probeValor = nil
		probeOut("valor done")
	end
end
local function startProbeValor(n)
	n = math.max(1, math.min(tonumber(n) or 5, 50))
	MDM._probeValor = {left = n}
	if (MDM.parser) then MDM.parser.probe_buff = probeBuffEvent end
	probeOut("valor started: the next " .. n .. " applications of \"" .. tostring(L.BUFF_VALOR)
		.. "\" on the group (the option is " .. (MDM._opt.valorSplit and "on" or "off") .. ")")
end

local function startProbeRage(n)
	local p = MDM.parser
	if (not p or not p.rageResolver) then probeOut("rage: API unavailable"); return end
	local left = math.max(1, math.min(math.floor(tonumber(n) or 20), 100))
	local selfEvents, groupEvents = 0, 0
	local function report(name, isSelf, value)
		left = left - 1
		if (isSelf) then selfEvents = selfEvents + 1 else groupEvents = groupEvents + 1 end
		probeOut(string.format("rage %s (%s): %s", name, isSelf and "avatar" or "group", tostring(value)))
		if (left <= 0) then
			p.probe_rage = nil
			probeOut(string.format("rage done: avatar=%d group=%d", selfEvents, groupEvents))
		end
	end
	p.probe_rage = report
	common.DelayedCall(60000, function()
		if (p.probe_rage ~= report) then return end
		p.probe_rage = nil
		probeOut(string.format("rage done: avatar=%d group=%d", selfEvents, groupEvents))
	end)
	probeOut("rage started: next " .. left .. " roster events for 60 s")
end

MDM.Probes = {start = startProbe, keys = startProbeKeys, chat = startProbeChat, valor = startProbeValor, rage = startProbeRage}
