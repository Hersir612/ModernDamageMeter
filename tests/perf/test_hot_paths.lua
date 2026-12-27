-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: tests/perf/test_hot_paths.lua
--
-- WHAT THIS MEASURES: the ENGINE-FACING cost of the addon — how many C calls it makes, and how
-- many events the engine has to deliver into its Lua handlers, per scenario. Deliberately NOT
-- wall clock: LuaJIT on a dev box says nothing about the client's frame budget, but "how often
-- do we ask the engine something" transfers directly, and that is exactly what the frame-handler
-- budget (3 ms, see FunctionCommonRegisterFrameHandler) and the per-handler error counter are
-- spent on. Widget writes (SetPlacementPlain / SetVal / Show) are counted in the sibling
-- DetailsFramework-Allods repo, where the real backend lives.
--
-- The budgets below are ASSERTED so a regression fails CI. The historical notes give the
-- costs before saved player timelines. The event, close and config caps include that data.

--------------------------------------------------------------------------------
-- instrumented mock engine (same shape as tests/addon/test_addon.lua, plus counters)
--------------------------------------------------------------------------------
local EC = {}   -- engine-call counters, by API name
local function bump(k) EC[k] = (EC[k] or 0) + 1 end

local clockMs = 5000
local regs = {}
local regsByEvent = {}   -- event -> its registrations, in order (what FIRE walks)
local NO_REGS = {}       -- the walk over an event nobody registered: no table per fire
local ev = {delivered = 0, fired = 0}

-- What the live client refuses or logs, and this harness must therefore count as a defect rather
-- than a call: a second registration of the same (handler, event, params) ("Handler ... with same
-- params already registered!"), and an unregister whose 4th argument (unregisterPersonal) is not the
-- one the registration used — on a personal event that eats the manual EnablePersonalEvent reference
-- and the manual Disable then fails ("Fail disable standalone personal event", mods.txt 27.09).
local audit = {dupRejects = 0, asymmetricUnreg = 0}

local function filterKV(f)
	if (f == nil) then return "" end
	local k, v = next(f)
	return tostring(k) .. "=" .. tostring(v)
end
-- registrations of one event that carry a filter: how many units a per-unit stream is scoped to
local function filteredRegs(event)
	local n = 0
	for _, r in ipairs(regs) do if (r.e == event and r.f ~= nil) then n = n + 1 end end
	return n
end

-- delayed calls: a virtual queue, so this harness drives the addon the same way before and
-- after the refresh ticker moves off the per-frame handler
local dcSeq, dcQueue = 0, {}

_G.common = {
	RegisterEventHandler = function(handler, event, filter, registerPersonal)
		bump("RegisterEventHandler")
		local kv = filterKV(filter)
		for _, r in ipairs(regs) do
			if (r.h == handler and r.e == event and filterKV(r.f) == kv) then
				audit.dupRejects = audit.dupRejects + 1
				return
			end
		end
		local r = {h = handler, e = event, f = filter, rp = registerPersonal}
		regs[#regs + 1] = r
		local list = regsByEvent[event]
		if (not list) then list = {}; regsByEvent[event] = list end
		list[#list + 1] = r
	end,
	UnRegisterEventHandler = function(handler, event, filter, unregisterPersonal)
		bump("UnRegisterEventHandler")
		local kv = filterKV(filter)
		for i = #regs, 1, -1 do
			local r = regs[i]
			if (r.h == handler and r.e == event and filterKV(r.f) == kv) then
				if (r.rp ~= unregisterPersonal) then audit.asymmetricUnreg = audit.asymmetricUnreg + 1 end
				table.remove(regs, i)
				local list = regsByEvent[event]
				for j = #list, 1, -1 do if (list[j] == r) then table.remove(list, j); break end end
			end
		end
	end,
	EnablePersonalEvent = function() bump("EnablePersonalEvent") end,
	DisablePersonalEvent = function() bump("DisablePersonalEvent") end,
	RegisterFrameHandler = function() bump("RegisterFrameHandler") end,
	UnRegisterFrameHandler = function() bump("UnRegisterFrameHandler") end,
	RegisterReactionHandler = function() end,
	GetAbsTimeMs = function() bump("GetAbsTimeMs"); return clockMs end,
	-- the wall clock, for what is measured across sessions (the overall's age); virtual, like the
	-- rest of time here, and counted so a handler that reads it shows up
	GetLocalDateTimeMs = function() bump("GetLocalDateTimeMs"); return 1700000000000 + clockMs end,
	GetAddonName = function() return "MDM" end,
	DelayedCall = function(delayMs, fn, ...)
		bump("DelayedCall")
		dcSeq = dcSeq + 1
		dcQueue[dcSeq] = {at = clockMs + (delayMs or 0), fn = fn, args = {...}}
		return dcSeq
	end,
	CancelDelayedCall = function(ref)
		bump("CancelDelayedCall")
		if (ref and dcQueue[ref]) then dcQueue[ref] = nil; return true end
		return false
	end,
}

-- Engine-side delivery, exactly as the client does it: a registration with no filter receives
-- EVERY instance of the event (that is the whole point of this harness — an unfiltered
-- subscription makes the engine walk into our Lua on traffic that is none of our business),
-- a registration with a filter receives only params that are a superset of it.
local function matches(filter, params)
	for k, v in pairs(filter or NO_REGS) do
		if (params[k] ~= v) then return false end
	end
	return true
end

function FIRE(event, params)
	ev.fired = ev.fired + 1
	for _, r in ipairs(regsByEvent[event] or NO_REGS) do
		if (matches(r.f, params)) then ev.delivered = ev.delivered + 1; r.h(params) end
	end
end

-- The config store, the way the client charges for it. It used to keep the section BY REFERENCE and
-- count a write as one call whatever its payload, which made the costliest thing the addon does —
-- serialising fights into the config at a fight's end — free and invisible. A write now walks the
-- payload (every table and every leaf is a node the engine has to serialise) and stores a copy; a
-- read hands back a copy too, the way a deserialised section is a fresh table every time.
local cfgStore = {}
-- ...and its BYTES: the client rewrites the whole config file after every section write, so what a
-- write costs the player is the size of the file, and what a section adds to it is MDM.CfgBytes
-- (the file's own format, held against a real file in tests/core/test_cfgbytes.lua).
local cfg = {writes = 0, nodes = 0, bytes = 0, reads = 0, readNodes = 0, byName = {}}
local function cfgCopy(v, count)
	if (type(v) ~= "table") then count.n = count.n + 1; return v end
	count.n = count.n + 1
	local out = {}
	for k, vv in pairs(v) do out[k] = cfgCopy(vv, count) end
	return out
end
-- The harness's own walks over a section (the copy, the byte count) are the engine's work in the
-- client, not the addon's: they step out of the instruction count below (see pauseCount).
local pauseCount, resumeCount
local function cfgGet(name)
	local section = cfgStore[name]
	if (section == nil) then return nil end
	local count = {n = 0}
	local paused = pauseCount()
	local copy = cfgCopy(section, count)
	resumeCount(paused)
	cfg.reads = cfg.reads + 1
	cfg.readNodes = cfg.readNodes + count.n
	return copy
end
local function cfgSet(name, section)
	bump("SetAvatarConfigSection")
	local count = {n = 0}
	local paused = pauseCount()
	cfgStore[name] = (section ~= nil) and cfgCopy(section, count) or nil
	local bytes = _G.MDM.CfgBytes(section)
	resumeCount(paused)
	cfg.writes = cfg.writes + 1
	cfg.nodes = cfg.nodes + count.n
	cfg.bytes = cfg.bytes + bytes
	local by = cfg.byName[name]
	if (not by) then by = {writes = 0, nodes = 0, bytes = 0}; cfg.byName[name] = by end
	by.writes = by.writes + 1
	by.nodes = by.nodes + count.n
	by.bytes = by.bytes + bytes
	by.last = count.n
	by.lastBytes = bytes
end
_G.userMods = {
	ToWString = function(s) bump("ToWString"); return {ws = s} end,
	FromWString = function(w) bump("FromWString"); if (type(w) == "table") then return w.ws end return w end,
	SendSelfChatMessage = function() end,
	-- the account-wide section is its own store (LibDnD keeps the window places there); a write to
	-- it rewrites the same file, so it counts as one
	GetGlobalConfigSection = function(name) return cfgGet("global:" .. name) end,
	SetGlobalConfigSection = function(name, section) return cfgSet("global:" .. name, section) end,
	GetAvatarConfigSection = cfgGet,
	SetAvatarConfigSection = cfgSet,
}

local AVATAR = 1
local inCombatIds = {}          -- id -> true while that unit is in combat
local deadIds = {}
_G.avatar = {
	GetId = function() return AVATAR end,
	IsExist = function() return true end,
	IsAlive = function() bump("avatar.IsAlive"); return not deadIds[AVATAR] end,
}
_G.object = {
	IsPlayer = function() bump("object.IsPlayer"); return true end,
	GetName = function(id) bump("object.GetName"); return {ws = "unit" .. tostring(id)} end,
	IsExist = function() bump("object.IsExist"); return true end,
	IsInCombat = function(id) bump("object.IsInCombat"); return inCombatIds[id] and true or false end,
	IsDead = function(id) bump("object.IsDead"); return deadIds[id] and true or false end,
	IsUnit = function() bump("object.IsUnit"); return true end,
	-- a buff instance resolves to its resource (instance id -> kind), and the kind carries a
	-- tooltip the length of a real one: the description is what a saved fight used to drag along
	GetBuffInfo = function(instanceId)
		bump("object.GetBuffInfo")
		if (type(instanceId) ~= "number" or instanceId < 900000) then return nil end
		-- instances from 950000 are the Valor scenario's: cast by raider 25, and the instance says so
		return {buffId = "buffres" .. (instanceId % 100), texture = "tex" .. (instanceId % 100),
			casterId = (instanceId >= 950000) and 125 or nil}
	end,
	GetBuffProducer = function() bump("object.GetBuffProducer"); return {casterId = 125} end,
	GetBuffTooltipInfo = function(resId)
		bump("object.GetBuffTooltipInfo")
		return {description = {ws = "Increases the damage of " .. tostring(resId) .. " by 12% for 30 sec. "
			.. "Stacks up to five times; the effect is lost when the bearer leaves the fight."}}
	end,
}
local raidMembers = nil         -- nil = solo/group; set for the raid scenario
_G.group = {GetMembers = function() bump("group.GetMembers"); return {} end}
_G.raid = {
	IsExist = function() return raidMembers ~= nil end,
	GetMembers = function() bump("raid.GetMembers"); return raidMembers end,
}
_G.UNIT_QUALITY_COMMON, _G.UNIT_QUALITY_BOSS = 101, 104
_G.unit = {
	GetClass = function() bump("unit.GetClass"); return {className = "WARRIOR"} end,
	GetFollowers = function() bump("unit.GetFollowers"); return {} end,
	-- ids 5000..5999 are the raid scenarios' bosses: their pulls go into the boss journal
	GetQuality = function(id)
		bump("unit.GetQuality")
		return (type(id) == "number" and id >= 5000 and id < 6000) and UNIT_QUALITY_BOSS or UNIT_QUALITY_COMMON
	end,
}
-- the standing-buff scan (a unit joining the roster) and the once-per-death health limit
_G.object.GetBuffs = function() bump("object.GetBuffs"); return {} end
_G.object.GetHealthInfo = function() bump("object.GetHealthInfo"); return {limit = 10000, value = 10000, valuePercents = 100} end

-- A unit dies or gets up, the way the client tells it: the IsDead/IsAlive answer flips AND the
-- engine raises EVENT_UNIT_DEAD_CHANGED {unitId} (an ordinary event, EventUnitDeadChanged; the avatar
-- has its own EVENT_AVATAR_ALIVE_CHANGED {alive}, EventAvatarAliveChanged). Whether the addon polls
-- the answer or subscribes to the edge is exactly what the death budgets below measure.
local function setDead(id, dead)
	deadIds[id] = dead or nil
	if (id == AVATAR) then FIRE("EVENT_AVATAR_ALIVE_CHANGED", {alive = not dead})
	else FIRE("EVENT_UNIT_DEAD_CHANGED", {unitId = id}) end
end

--------------------------------------------------------------------------------
-- mock DetailsFramework (widget writes are the sibling repo's business; here the widgets
-- only need to exist so Init builds a real window and the refresh path runs for real)
--------------------------------------------------------------------------------
local mockDF = {Backend = {}}
function mockDF.Backend:SetHost() end
function mockDF.Backend:RegisterReactions() end
function mockDF.Backend:EnableTick() end
function mockDF.Backend:Open() end
function mockDF:CreatePanel()
	return {_shown = true, SetPoint = function() end, SetBackgroundColor = function() end,
		SetSize = function() end, SetScript = function(self, n, fn) self["_on" .. n] = fn end,
		Show = function(self) self._shown = true end, Hide = function(self) self._shown = false end}
end
function mockDF:CreateButton(p, cb)
	return {_cb = cb, SetPoint = function() end, Show = function() end, Hide = function() end,
		SetScript = function(self, n, fn) self["_on" .. n] = fn end,
		SetText = function(self, t) self._text = t end, GetText = function(self) return self._text end}
end
function mockDF:CreateBar()
	local b = {_value = 0, _min = 0, _max = 1}
	function b:SetPoint() end
	function b:SetMinMaxValues(mn, mx) self._min = mn; self._max = mx end
	function b:SetValue(v) self._value = v end
	function b:SetMinMaxAndValue(mn, mx, v) self._min, self._max, self._value = mn, mx, v end
	function b:GetValue() return self._value end
	function b:GetPercent() local r = self._max - self._min; return (r > 0) and (self._value - self._min) / r or 0 end
	function b:SetStatusBarColor() end
	function b:Show() end
	function b:Hide() end
	return b
end
function mockDF:CreateLabel(parent, text)
	local l = {_text = text or ""}
	function l:SetPoint() end
	function l:SetText(t) self._text = t end
	function l:GetText() return self._text end
	function l:Show() end
	function l:Hide() end
	return l
end
-- The scroll path is what the live client runs (scroll defaults ON); without CreateScrollBox the
-- window silently fell back to the flat 30-row pool and this harness never saw a list grow. Same
-- row lifetime as the real scrollbox: one row widget per DATA row, the pool only grows, every row
-- refilled on every SetData.
local rows = {built = 0, filled = 0, peak = 0}
function mockDF:CreateScrollBox(_, name, opts)
	local sb = {_pool = {}, _df_rows = {}}
	function sb:SetData(data)
		data = data or {}
		local shown = {}
		for i = 1, #data do
			local row = self._pool[i]
			if (not row) then
				row = opts.rowBuilder(self, name .. "Row" .. i, i)
				self._pool[i] = row
				rows.built = rows.built + 1
			end
			opts.fill(row, data[i], i)
			rows.filled = rows.filled + 1
			shown[i] = row
		end
		self._df_rows = shown
		if (#data > rows.peak) then rows.peak = #data end
	end
	function sb:Clear() self._pool = {}; self._df_rows = {} end
	function sb:GetRow(i) return self._df_rows[i] end
	function sb:Show() end
	function sb:Hide() end
	function sb:SetPoint() end
	return sb
end
_G.LibStub = function() return mockDF end
local launcher = {GetChildChecked = function() return {SetVal = function() end} end, Show = function() end}
_G.mainForm = {GetChildUnchecked = function(_, name)
	if (name == "MDMLauncher") then return launcher end
	return {}
end}
_G.mainForm.GetChildChecked = _G.mainForm.GetChildUnchecked

--------------------------------------------------------------------------------
-- load the addon chain in AddonDesc order. LibDnD and Esc stay out: the budgets below were measured
-- without them (drag wiring needs real widgets anyway, and Esc registers three handlers at load).
--------------------------------------------------------------------------------
require("tests.boot").load{skip = {["Scripts/LibDnD.lua"] = true, ["Scripts/Esc.lua"] = true}}

local MDM = _G.MDM

--------------------------------------------------------------------------------
-- drive helpers: advance virtual time the way the client does
--------------------------------------------------------------------------------
local FRAME_MS = 33   -- ~30 FPS worth of frames; the addon must not care how many there are
local secondAccum = 0

--------------------------------------------------------------------------------
-- VM instructions: the Lua-side WORK of one entry into the addon, by the count hook. The same code
-- over the same virtual fight gives the same number on any machine and under any Lua 5.1 VM
-- (checked: LuaJIT with the JIT on and off, PUC Lua 5.1 — the counts agree). Wall clock on a dev
-- box says nothing about the client's 5 ms budget; this transfers, up to the client's constant.
-- The hook costs ~30x while it is set, so only the windows a scenario asks for (instr.track) are
-- counted — and inside them every second-timer tick and every delayed call ON ITS OWN, so the
-- worst single entry is known: that is the number the client's per-handler limit is spent on.
-- A scenario also learns what the parts of a tick cost (instrParts, see partOf below).
--------------------------------------------------------------------------------
-- The JIT is OFF for this file: a compiled trace runs no hook, so with it on the count missed
-- whatever had been compiled by the time a window opened — five to fifty times too low, and
-- different from run to run. The client has no JIT either.
if (rawget(_G, "jit")) then jit.off() end
local instr = {track = false, hooked = false, n = 0}
local instrParts = {}      -- the parts of the entry being counted (cleared per entry, see counted)
local instrPartsSum = {}   -- ...and summed since reset()
local instrTick = {n = 0, max = 0, sum = 0, parts = {}}   -- EVENT_SECOND_TIMER handlers; parts: of the dearest one
local instrDraw = {n = 0, max = 0, sum = 0, parts = {}}   -- delayed calls (the live-display chain)
local instrEvent = {n = 0, max = 0, sum = 0, parts = {}}  -- combat events (damage / heal, through the helpers below)
local function instrHook() instr.n = instr.n + 1 end
local function counted(stat, fn, ...)
	for k in pairs(instrParts) do instrParts[k] = nil end
	local n0 = instr.n
	instr.hooked = true
	debug.sethook(instrHook, "", 1)
	fn(...)
	debug.sethook()
	instr.hooked = false
	local d = instr.n - n0
	stat.n = stat.n + 1
	stat.sum = stat.sum + d
	if (d > stat.max) then
		stat.max = d
		local parts = {}
		for k, v in pairs(instrParts) do parts[k] = v end
		stat.parts = parts
	end
	return d
end
pauseCount = function()
	if (not instr.hooked) then return false end
	debug.sethook()
	return true
end
resumeCount = function(paused)
	if (paused) then debug.sethook(instrHook, "", 1) end
end
-- fn wrapped so that, while a count is on, what it cost lands in instrParts[name] (nested parts
-- overlap: the merge includes the trim it ends with). The wrapper hands back exactly what fn
-- returned, as many values as it returned: a caller like table.insert(t, 1, f()) counts them.
local function partOf(name, fn)
	return function(...)
		if (not instr.hooked) then return fn(...) end
		local n0 = instr.n
		local res = {fn(...)}
		local d = instr.n - n0
		instrParts[name] = (instrParts[name] or 0) + d
		instrPartsSum[name] = (instrPartsSum[name] or 0) + d
		return unpack(res, 1, table.maxn(res))
	end
end
-- the parts of a stat's dearest entry, as text
local function partsLine(stat)
	local keys = {}
	for k in pairs(stat.parts) do keys[#keys + 1] = k end
	table.sort(keys)
	local out = {}
	for _, k in ipairs(keys) do out[#out + 1] = string.format("%s %d", k, stat.parts[k]) end
	return table.concat(out, ", ")
end
local function avgOf(stat) return (stat.n > 0) and math.floor(stat.sum / stat.n) or 0 end
local function avgPart(name, stat) return (stat.n > 0) and math.floor((instrPartsSum[name] or 0) / stat.n) or 0 end

local function runDelayedCalls()
	for ref, c in pairs(dcQueue) do
		if (clockMs >= c.at) then
			dcQueue[ref] = nil
			if (instr.track) then counted(instrDraw, c.fn, unpack(c.args)) else c.fn(unpack(c.args)) end
		end
	end
end

-- one frame of client time: the per-frame handler (if the addon still owns one), then any
-- delayed call that came due, then the 1 Hz second timer on the second boundary
local function frame()
	clockMs = clockMs + FRAME_MS
	local panel = MDM.window and MDM.window.panel
	local tick = panel and panel._onOnUpdate
	if (tick) then tick(panel, FRAME_MS / 1000) end
	runDelayedCalls()
	secondAccum = secondAccum + FRAME_MS
	if (secondAccum >= 1000) then
		secondAccum = secondAccum - 1000
		if (instr.track) then counted(instrTick, FIRE, "EVENT_SECOND_TIMER", {}) else FIRE("EVENT_SECOND_TIMER", {}) end
	end
end

local function seconds(n) for _ = 1, math.floor(n * 1000 / FRAME_MS) do frame() end end

local draws = 0
do
	local rawBuild = MDM.BuildMeterEntries
	MDM.BuildMeterEntries = function(...) draws = draws + 1; return rawBuild(...) end
end

-- the parts of a fight's close, each counted on its own while a count is on (see partOf): the
-- merge into the overall (which ends with the trim), the trim itself, the boss journal's entry, the
-- packing of the fight for its config slot. The write itself is the engine's (cfgSet pauses the count).
MDM.combatClass.Merge = partOf("merge", MDM.combatClass.Merge)
MDM.TrimOverall = partOf("trim", MDM.TrimOverall)
MDM.BossEntry = partOf("bossEntry", MDM.BossEntry)
MDM.PackCombat = partOf("pack", MDM.PackCombat)
-- ...and, of StopFight's own work, the sweep over every open buff stretch (one call per stretch);
-- of a redraw, the entries (the sort and the strings) apart from the row fills
local rawAccumBuff = MDM.Parser._accumBuff
MDM.Parser._accumBuff = partOf("accumBuff", rawAccumBuff)
MDM.BuildMeterEntries = partOf("entries", MDM.BuildMeterEntries)

-- table.remove, counted: a ring trimmed from its front shifts every element behind it, which no
-- engine-call counter sees (harness calls — the registry's own — are few and constant)
local removes = 0
do
	local rawRemove = table.remove
	table.remove = function(...) removes = removes + 1; return rawRemove(...) end
end

local function reset()
	EC = {}
	ev.delivered, ev.fired = 0, 0
	audit.dupRejects, audit.asymmetricUnreg = 0, 0
	draws = 0
	instrTick.n, instrTick.max, instrTick.sum, instrTick.parts = 0, 0, 0, {}
	instrDraw.n, instrDraw.max, instrDraw.sum, instrDraw.parts = 0, 0, 0, {}
	instrEvent.n, instrEvent.max, instrEvent.sum, instrEvent.parts = 0, 0, 0, {}
	for k in pairs(instrPartsSum) do instrPartsSum[k] = nil end
	removes = 0
	cfg.writes, cfg.nodes, cfg.bytes, cfg.reads, cfg.readNodes, cfg.byName = 0, 0, 0, 0, 0, {}
	rows.built, rows.filled, rows.peak = 0, 0, 0
end
local function get(k) return EC[k] or 0 end

-- Scheduling is counted apart from probing. They are not the same cost and must not be summed:
-- a probe asks the game a question inside an event handler, while DelayedCall books one future
-- call. The live-display chain trades ~30-150 per-frame Lua dispatches per second for ONE
-- DelayedCall per redraw, so folding them together would read as a regression when the per-frame
-- side is what the client actually charges for. (That side is proven in the DetailsFramework-Allods
-- repo: this harness mocks the DF backend, so no frame handler exists here to count.)
local SCHEDULING = {DelayedCall = true, CancelDelayedCall = true}
local function engineCalls()
	local n = 0
	for k, v in pairs(EC) do if (not SCHEDULING[k]) then n = n + v end end
	return n
end
local function schedulingCalls()
	local n = 0
	for k, v in pairs(EC) do if (SCHEDULING[k]) then n = n + v end end
	return n
end

--------------------------------------------------------------------------------
-- scoreboard
--------------------------------------------------------------------------------
local fails, checks = 0, 0
local function budget(label, got, max)
	checks = checks + 1
	if (got <= max) then print(string.format("  ok   %-46s %6d  (budget %d)", label, got, max))
	else fails = fails + 1; print(string.format("  FAIL %-46s %6d  (budget %d)", label, got, max)) end
end
local function report(title)
	local keys = {}
	for k in pairs(EC) do keys[#keys + 1] = k end
	table.sort(keys)
	print("  · " .. title .. ": " .. ev.delivered .. " event deliveries, " .. draws .. " redraws, "
		.. engineCalls() .. " engine probes, " .. schedulingCalls() .. " scheduled calls")
	for _, k in ipairs(keys) do
		if (EC[k] > 0) then print(string.format("      %-28s %6d", k, EC[k])) end
	end
end

--------------------------------------------------------------------------------
-- world noise: what the OPEN WORLD hands the client every second and the addon has no
-- business seeing. Foreign objects (ids >= 1000) enter and leave combat, and buffs land on
-- them — the personal-event table is global to the whole interface, so an unfiltered
-- registration receives buff traffic enabled by OTHER addons too (see
-- FunctionCommonEnablePersonalEvent: "может приходить для объектов которые данный аддон не
-- активировал").
local function worldNoise(objects)
	for i = 1, objects do
		local id = 1000 + i
		FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {objectId = id, inCombat = true})
		FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = id, buffId = 7000 + i, buffName = {ws = "Foreign"}})
		FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = id, buffId = 7000 + i, buffName = {ws = "Foreign"}})
		FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {objectId = id, inCombat = false})
		FIRE("EVENT_UNIT_FOLLOWERS_LIST_CHANGED", {id = id})
	end
end

--------------------------------------------------------------------------------
print("== scenario 1: idle in the open world (no fight, window open) ==")
-- The user-reported case. Nothing of ours is happening: no fight, the model is frozen. Every
-- engine call and every Lua dispatch here is pure waste.
do
	seconds(2)   -- settle: roster built, first fight never opened
	reset()
	for _ = 1, 10 do
		worldNoise(20)   -- 20 nearby objects churning, ten times over ten seconds
		seconds(1)
	end
	report("idle + world noise (10 s, 200 objects)")
	-- Ф1 scoped combat status, the buff pair and the followers event to the roster: 1000 of
	-- 1000 foreign events used to be delivered into our Lua, now none are.
	budget("idle: foreign events delivered into Lua", ev.delivered - 10, 0)   -- Ф0: 1000 → Ф1: 0
	-- Ф3 lowers this: the 1 Hz timer redraws unconditionally even though nothing changed.
	budget("idle: redraws in 10 idle seconds", draws, 0)             -- Ф0 baseline: 0
	budget("idle: engine probes", engineCalls(), 5)                   -- Ф0: 10 (avatar.IsAlive per tick) → death-event Ф1: 1 → the sweep over open buff stretches (one object.GetBuffs every three ticks, the avatar being the roster): 4
end

--------------------------------------------------------------------------------
-- Select the combat handlers outside the counter, like the client's native dispatcher.
-- Count the matched handlers together: the addon's own duplicate checks are part of the cost.
local combatHandlers = {}
local function deliverCombat(params, count)
	for i = 1, count do combatHandlers[i](params) end
end

local function fireEvent(event, params)
	if (not instr.track) then FIRE(event, params); return end
	local count = 0
	for _, r in ipairs(regsByEvent[event] or NO_REGS) do
		if (matches(r.f, params)) then
			count = count + 1
			combatHandlers[count] = r.h
		end
	end
	ev.fired = ev.fired + 1
	ev.delivered = ev.delivered + count
	if (count > 0) then counted(instrEvent, deliverCombat, params, count) end
	return count
end

-- Every name here is a WString and the target name agrees with object.GetName ("unit<id>").
_G.ENUM_DamageSource_DAMAGEPOOL, _G.ENUM_DamageSource_BARRIER = 7, 11
local DAMAGE_SOURCE_SPELL, DAMAGE_SOURCE_DOT = 1, 2
local function damage(src, dst, amount, spellId, srcName)
	fireEvent("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = src, targetId = dst, amount = amount,
		spellId = spellId, sourceName = {ws = srcName}, targetName = {ws = "unit" .. tostring(dst)},
		ability = {ws = "Spell" .. spellId},
		sysSubElement = "ENUM_SubElement_FIRE", damageSource = DAMAGE_SOURCE_SPELL})
end
-- the same hit without an id: most enemy abilities arrive so (the ability is then KEYED by its
-- name, which has to be converted to be looked up at all)
local function damageIdless(src, dst, amount, abilityName, srcName, school)
	fireEvent("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = src, targetId = dst, amount = amount,
		sourceName = {ws = srcName}, targetName = {ws = "unit" .. tostring(dst)},
		ability = {ws = abilityName},
		sysSubElement = school or "ENUM_SubElement_PHYSICAL", damageSource = DAMAGE_SOURCE_SPELL})
end
local function heal(healer, target, amount, spellId)
	fireEvent("EVENT_UNIT_HEAL_RECEIVED", {sourceId = healer, targetId = target, heal = amount,
		sourceName = {ws = "unit" .. tostring(healer)}, targetName = {ws = "unit" .. tostring(target)},
		spellId = spellId, overload = 0})   -- client 18.0: the header names both sides
end

--------------------------------------------------------------------------------
print("== scenario 2: open-world grind (30 mobs, one at a time) ==")
-- Solo questing: pull, hit, kill, move on. Every new target becomes an actor, so the refresh
-- pass grows across the session; every non-roster name costs IsExist + GetName + FromWString.
do
	reset()
	for m = 1, 30 do
		local mob = 2000 + m
		inCombatIds[AVATAR] = true
		FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {objectId = AVATAR, inCombat = true})
		for _ = 1, 8 do
			damage(AVATAR, mob, 500, 100, "Hero")
			damage(mob, AVATAR, 50, 200, "Mob" .. m)
		end
		seconds(1)
		inCombatIds[AVATAR] = false
	end
	seconds(6)   -- the off-battle timeout closes the fight
	report("grind: 30 mobs, 480 combat events")
	-- Ф5 lowers this: NameOf has no id -> name cache, so every hit on the same mob re-asks
	-- the engine (IsExist + GetName + FromWString).
	budget("grind: object.GetName", get("object.GetName"), 35)       -- Ф0: 240 → Ф5: 30 → 0 (the event names the target, as live)
	budget("grind: FromWString", get("FromWString"), 40)             -- death-event Ф0: 960 (ability + the mob's name, per hit) → Ф2: 32 (once per mob, once per ability per fight)
	budget("grind: GetAbsTimeMs", get("GetAbsTimeMs"), 590)          -- Ф0: 732 → death-event Ф3: 606 (one clock read per redraw, not two) → window-leaks Ф4: 573 (fewer redraws)
	budget("grind: engine probes", engineCalls(), 760)                -- Ф0: 2491 → Ф5: 1619 → Ф6: 1679 (+2 per new target: boss verdict) → 1832 (targetName in the event, as live) → death-event Ф1: 1799 → Ф2: 871 → Ф3: 747
	budget("grind: unit.GetQuality once per target", get("unit.GetQuality"), 30)
end

--------------------------------------------------------------------------------
print("== scenario 3: idle right after that grind (the frozen model) ==")
-- "Maybe after a fight" — the reported case. The fight is closed, the model cannot change, and
-- the meter keeps 30-odd mob actors from the last pulls. Every redraw here is by definition
-- redundant: the same numbers, re-sorted and re-rendered.
do
	reset()
	for _ = 1, 10 do
		worldNoise(20)
		seconds(1)
	end
	report("idle after a fight (10 s, 200 objects)")
	-- Ф3 lowers this: the 1 Hz second timer redraws unconditionally.
	budget("post-fight idle: redraws in 10 s", draws, 0)             -- Ф0: 10 → Ф3: 0
	-- Ф5 lowers this: RefreshAmounts asks the clock once PER ACTOR instead of once per pass.
	budget("post-fight idle: GetAbsTimeMs", get("GetAbsTimeMs"), 0)  -- Ф0 baseline: 0 (a closed fight has end_time)
	budget("post-fight idle: engine probes", engineCalls(), 7)        -- Ф0: 10 (avatar.IsAlive per tick) → death-event Ф1: 2 → the sweep over open buff stretches: 6
end

--------------------------------------------------------------------------------
print("== scenario 4: 25-man raid boss (60 s) ==")
do
	raidMembers = {{}}
	for i = 1, 25 do
		raidMembers[1][i] = {id = 100 + i, name = {ws = "Raider" .. i}}
	end
	FIRE("EVENT_RAID_CHANGED", {})
	seconds(2)
	reset()
	-- Lua-side cost, as a report: what the 60 s allocate with the collector held off. LuaJIT's
	-- numbers do not transfer to the client, their DIRECTION does.
	collectgarbage("stop")
	local kb0 = collectgarbage("count")
	inCombatIds[AVATAR] = true
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {objectId = AVATAR, inCombat = true})
	local boss = 5000
	instr.track = true   -- every redraw of the chain and every second-timer tick of the pull, counted
	for s = 1, 60 do
		for i = 1, 25 do
			local id = 100 + i
			damage(id, boss, 900 + i, 300 + (i % 5), "Raider" .. i)
			if (i % 5 == 0) then
				heal(id, 100 + ((i + 1) % 25) + 1, 400, 400)
			end
		end
		worldNoise(4)   -- the raid instance is not empty either
		seconds(1)
		if (s == 60) then inCombatIds[AVATAR] = false end
	end
	instr.track = false
	local kb = collectgarbage("count") - kb0
	collectgarbage("restart")
	report("raid: 60 s, 25 attackers")
	print(string.format("  · raid: %.0f KB allocated, %.1f KB per 1000 delivered events", kb, kb * 1000 / ev.delivered))
	budget("raid: KB allocated per 1000 delivered events", math.floor(kb * 1000 / ev.delivered), 1000)   -- Ф0 baseline: 1638 (a fresh 22-key table per hit, among others) → the normalised event reused: 977
	-- the Lua work of a live redraw (the headless window: entries, sort, strings, row fills on a mock
	-- that writes nothing) and of a second-timer tick during the pull, in VM instructions
	print(string.format("  · raid: a redraw costs %d VM instructions on average, %d at most (%d redraws; the entries %d of the average); a second-timer tick %d at most; a combat event %d on average",
		avgOf(instrDraw), instrDraw.max, instrDraw.n, avgPart("entries", instrDraw), instrTick.max, avgOf(instrEvent)))
	budget("raid: VM instructions per redraw, average", avgOf(instrDraw), 6150)   -- Ф0 baseline: 6531 (the entries 3892 of them; a mock library — the row fills write nothing) → the rate fields computed in the rate modes only, the class colour and icon kept on the entry, a text rebuilt when its digits move: 6050
	budget("raid: VM instructions per redraw, worst", instrDraw.max, 12400)        -- Ф0 baseline: 11755 → 12289 (the first draw of a pull: the entries born, their labels made)
	budget("raid: VM instructions in a second-timer tick, worst", instrTick.max, 2700)   -- Ф0 baseline: 3577 → 2628 once FIRE walks only the event's own registrations (client 18.0 milestone: the harness loop was billed to the addon)
	budget("raid: VM instructions per combat event, average", avgOf(instrEvent), 515)    -- measured after the native filter simulation
	budget("raid: engine probes", engineCalls(), 2510)                -- Ф0: 12956 → Ф5: 6957 → 8457 (targetName in the event, as live) → death-event Ф1: 5754 → Ф2: 2760 → Ф3: 2538 → Ф4: 2498
	budget("raid: FromWString", get("FromWString"), 10)               -- death-event Ф0: 3000 (ability + targetName per hit) → Ф2: 6 (five abilities + the boss, once each)
	budget("raid: GetAbsTimeMs", get("GetAbsTimeMs"), 1980)           -- Ф0: 2246 → death-event Ф3: 2024 (one clock read per redraw, not two) → window-leaks Ф4: 1965 (fewer redraws)
	budget("raid: death status (IsExist + IsDead)", get("object.IsExist") + get("object.IsDead"), 350)   -- Ф0: 1512 + 1475 (every member, every tick) → Ф1: 336 (6 sweeps + the events)
	budget("raid: redraws", draws, 170)                              -- Ф0 baseline: 223 (3 Hz chain + the 1 Hz timer) → window-leaks Ф4: 163 (the timer yields to the chain)
end

--------------------------------------------------------------------------------
print("== scenario 4i: idle in the raid, between pulls (10 s) ==")
-- Nobody is fighting; the roster is 25. Whatever the addon asks the engine here is the price of
-- merely being in a raid group.
do
	seconds(6)   -- the off-battle timeout closes the pull
	reset()
	for _ = 1, 10 do
		worldNoise(4)
		seconds(1)
	end
	report("raid idle: 10 s, 25 members")
	budget("raid idle: engine probes", engineCalls(), 60)              -- Ф0: 511 (the 1 Hz death poll over the roster) → Ф1: 52 (one sweep)
	budget("raid idle: redraws", draws, 0)
end

--------------------------------------------------------------------------------
print("== scenario 4d: DoTs and top-offs after the pull (10 s, no fight) ==")
-- The pull is over, the fight closed; DoTs keep ticking on the boss and the healers top the raid
-- off. Every one of these events reaches the parser while no fight is open — what each costs is the
-- out-of-fight path (the in-combat probe, the stash).
do
	reset()
	local boss = 5000
	for s = 1, 10 do
		for i = 1, 5 do
			damage(100 + i * 5, boss, 120, 300 + i, "Raider" .. (i * 5))
			heal(100 + i, 100 + i + 10, 300, 400)
		end
		if (s == 10) then
			-- the raid REALLY is out of combat; nothing above may have opened a fight
			budget("raid tail: fights opened by stray events", MDM.parser:IsCollecting() and 1 or 0, 0)
		end
		seconds(1)
	end
	report("raid tail: 100 roster events out of a fight")
	budget("raid tail: object.IsInCombat", get("object.IsInCombat"), 280)   -- Ф0: 360 (the avatar per event + the roster sweep per tick) → Ф4: 270 (the avatar once per tick)
	budget("raid tail: GetAbsTimeMs", get("GetAbsTimeMs"), 0)               -- Ф0: 110 (a clock read per stashed event) → Ф4: 0 (the stash is stamped with the tick)
	budget("raid tail: engine probes", engineCalls(), 580)                   -- Ф0: 1230 → Ф1: 771 (the death poll gone) → Ф4: 571
end

--------------------------------------------------------------------------------
print("== scenario 4b: the breakdown open on the LAST pull while a new one runs (30 s) ==")
-- After the pull the player clicked a row: the breakdown shows that actor in the closed fight. A
-- new pull starts; the meter follows the live fight, the breakdown keeps the closed one — whose
-- numbers cannot change any more. Every breakdown draw during the new fight is a full sort and
-- render of a frozen list. (Widget writes are the display harness's business, tests/perf/test_display.lua;
-- here the draws themselves are counted.)
local bdDraws = 0
do
	local rawRefresh = MDM.breakdown.Refresh
	MDM.breakdown.Refresh = function(...) bdDraws = bdDraws + 1; return rawRefresh(...) end
	MDM.window:ClickRow(1)   -- the top actor of the closed pull
	budget("breakdown: not open after the click", MDM._breakdownActor and 0 or 1, 0)
	seconds(2)   -- the tail's stray hits on the boss leave the stash: this pull is a trash pull, not a journal entry
	reset(); bdDraws = 0
	inCombatIds[AVATAR] = true
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {objectId = AVATAR, inCombat = true})
	for s = 1, 30 do
		for i = 1, 25 do damage(100 + i, 4001, 900 + i, 300 + (i % 5), "Raider" .. i) end
		seconds(1)
		if (s == 30) then inCombatIds[AVATAR] = false end
	end
	report("breakdown on a closed fight: 30 s of a new one")
	budget("breakdown on a closed fight: meter redraws", draws, 85)        -- Ф0: 111 (the live fight: 3 Hz + 1 Hz) → Ф4: 81 (the 1 Hz timer yields to the chain)
	budget("breakdown on a closed fight: breakdown redraws", bdDraws, 0)     -- Ф0: 111 (drawn with every meter redraw) → Ф4: 0 (its fight is closed and unchanged)
	MDM._closeBreakdown(false)
end

--------------------------------------------------------------------------------
print("== scenario 4e: the breakdown open on the LIVE fight (30 s) ==")
-- The breakdown of the fight that is on: its numbers move with every event. It used to be sorted
-- and rendered with every tick of the 3 Hz chain; now the second timer draws it, once a second.
do
	seconds(6)   -- the 4b pull closes
	inCombatIds[AVATAR] = true
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {objectId = AVATAR, inCombat = true})
	for i = 1, 25 do damage(100 + i, 4003, 900 + i, 300 + (i % 5), "Raider" .. i) end
	seconds(1)
	MDM.window:ClickRow(1)   -- the top actor of the fight that is on
	budget("live breakdown: not open after the click", MDM._breakdownActor and 0 or 1, 0)
	reset(); bdDraws = 0
	for s = 1, 30 do
		for i = 1, 25 do damage(100 + i, 4003, 900 + i, 300 + (i % 5), "Raider" .. i) end
		seconds(1)
		if (s == 30) then inCombatIds[AVATAR] = false end
	end
	report("breakdown on the live fight: 30 s")
	budget("breakdown on the live fight: meter redraws", draws, 85)             -- the 3 Hz chain, as in 4b
	budget("breakdown on the live fight: breakdown redraws", bdDraws, 33)       -- Ф0: ~90 (every chain tick) → the second timer alone: 30
	MDM._closeBreakdown(false)
	seconds(6)   -- the pull closes
end

--------------------------------------------------------------------------------
print("== scenario 4o: the meter on the Overall while a pull runs (20 s) ==")
-- The overall changes when a fight is merged into it — at the fight's end, not during. Shown while
-- a pull runs, the meter used to rebuild and re-sort every actor of it three times a second: with
-- the redraw gate it is drawn once (the view change) and then when the overall changes.
do
	MDM.Actions.selectSegment("overall")
	inCombatIds[AVATAR] = true
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {objectId = AVATAR, inCombat = true})
	for i = 1, 25 do damage(100 + i, 4004, 900 + i, 300 + (i % 5), "Raider" .. i) end
	seconds(1)
	reset()
	for s = 1, 20 do
		for i = 1, 25 do damage(100 + i, 4004, 900 + i, 300 + (i % 5), "Raider" .. i) end
		seconds(1)
		if (s == 20) then inCombatIds[AVATAR] = false end
	end
	report("the meter on the overall: 20 s of a pull")
	budget("meter on the overall during a pull: BuildMeterEntries", draws, 0)   -- Ф0: ~60 (the chain, 3 Hz) → the redraw gate: 0 (nothing of the overall moved)
	seconds(6)   -- the pull closes and is merged: the overall changed, the meter draws it
	budget("meter on the overall after the pull: drawn again", (draws >= 1) and 0 or 1, 0)
	MDM.Actions.selectSegment("current")
end

--------------------------------------------------------------------------------
print("== scenario 4c: the fights window comparing two CLOSED pulls while a new one runs (30 s) ==")
-- The Compare tab is open on the last two pulls (A and B are the fights themselves, not positions:
-- the live pull joining the list does not shift them). Each compare is two BuildMeterEntries over
-- two frozen fights.
local compares = 0
do
	seconds(6)   -- the 4b pull closes
	local rawCompare = MDM.CompareFights
	MDM.CompareFights = function(...) compares = compares + 1; return rawCompare(...) end
	MDM.fights:Open("compare")
	local seg = MDM.parser:GetSegments()
	MDM.fights.ca, MDM.fights.cb = seg:GetSegment(2), seg:GetSegment(1)
	reset(); compares = 0
	inCombatIds[AVATAR] = true
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {objectId = AVATAR, inCombat = true})
	for s = 1, 30 do
		for i = 1, 25 do damage(100 + i, 4002, 900 + i, 300 + (i % 5), "Raider" .. i) end
		seconds(1)
		if (s == 30) then inCombatIds[AVATAR] = false end
	end
	report("compare of two closed fights: 30 s of a new one")
	budget("compare of two closed fights: compares", compares, 1)           -- Ф0: 110 (one per meter redraw) → Ф4: 1 (the pair, their revisions and the mode are unchanged)
	budget("compare of two closed fights: BuildMeterEntries", draws, 85)    -- Ф0: 330 (the meter, then A and B) → Ф4: 83 (the meter, 3 Hz, and that one compare)
	MDM.fights:Close()
	seconds(6)   -- the pull closes before the roster churn below
end

--------------------------------------------------------------------------------
print("== scenario 4r: roster churn (join a raid, five leave-and-return) ==")
-- Joining a raid fires RAID_CHANGED plus one RAID_MEMBER_CHANGED per member inside one second;
-- later a member drops and comes back. Per-unit subscriptions are diffed, so only the change may
-- cost Register/Unregister calls — and every registration must be undone with the arguments it was
-- made with (asymmetricUnreg), never twice (dupRejects).
do
	raidMembers = nil
	FIRE("EVENT_RAID_DISAPPEARED", {})
	seconds(2)
	-- start right after a fallback death sweep, so the 22 s below hold the same two sweeps whatever
	-- the scenarios above did to the tick counter
	while (MDM.parser.tickSeq % MDM.parser.deadSweepTicks ~= 0) do seconds(1) end
	reset()
	raidMembers = {{}}
	for i = 1, 25 do raidMembers[1][i] = {id = 100 + i, name = {ws = "Raider" .. i}} end
	FIRE("EVENT_RAID_CHANGED", {})
	for _ = 1, 11 do FIRE("EVENT_RAID_MEMBER_CHANGED", {}) end
	seconds(2)
	local joinRegs = get("RegisterEventHandler")
	for _ = 1, 5 do
		raidMembers[1][25] = nil
		FIRE("EVENT_RAID_MEMBER_REMOVED", {id = 125})
		seconds(2)
		raidMembers[1][25] = {id = 125, name = {ws = "Raider25"}}
		FIRE("EVENT_RAID_MEMBER_ADDED", {})
		seconds(2)
	end
	report("roster churn: a join + 5 leave/return")
	budget("roster churn: registrations at the join", joinRegs, 330)         -- 325: 25 × 13, including the two owner filters
	budget("roster churn: RegisterEventHandler", get("RegisterEventHandler"), 395)   -- 325 at the join + 5 × 13 for the returning member
	budget("roster churn: UnRegisterEventHandler", get("UnRegisterEventHandler"), 65)   -- 5 × 13 for the leaving member
	budget("roster churn: engine probes", engineCalls(), 1750)               -- 1659 + 70 registrations/unregistrations for the owner filters
	budget("roster churn: duplicate registrations", audit.dupRejects, 0)
	budget("roster churn: unregister with other arguments", audit.asymmetricUnreg, 0)
	-- exactly one death-status filter per roster unit (the avatar is a roster unit): 25 + 1
	budget("roster churn: death-status subscriptions off by",
		math.abs(filteredRegs("EVENT_UNIT_DEAD_CHANGED") - 26), 0)            -- Ф0: no subscription (the 1 Hz poll) → Ф1: 26
end

--------------------------------------------------------------------------------
-- THE FIGHT'S END, AND A LONG SESSION
--
-- The player's report: "a hard hitch when leaving combat, and it gets worse over time". Everything
-- above counts what the addon asks the engine DURING a fight; the end of one is a different cost
-- entirely — the fights are serialised into the per-character config, and what gets serialised
-- grows with everything the character has ever fought. Measured as config NODES written (tables +
-- leaves the engine has to walk) and section writes, at the close of the LAST fight of a session.
--------------------------------------------------------------------------------
local function overallShape()
	local o = MDM.parser:GetSegments():GetOverall()
	if (not o) then return 0, 0, 0 end
	local actors = #o[1]._ActorTable + #o[2]._ActorTable + #o[4]._ActorTable
	local buckets = 0
	for i = 1, 2 do
		for _ in pairs((o.timeline and o.timeline[i]) or {}) do buckets = buckets + 1 end
	end
	local deaths = 0
	for _, a in ipairs(o[4]._ActorTable) do deaths = deaths + #(a.deathLog or {}) end
	return actors, buckets, deaths
end
local function nodesOf(v)
	if (type(v) ~= "table") then return 1 end
	local n = 1
	for _, vv in pairs(v) do n = n + nodesOf(vv) end
	return n
end
-- everything the addon keeps in the config, across all of its sections
local function storedNodes()
	local n = 0
	for _, section in pairs(cfgStore) do n = n + nodesOf(section) end
	return n
end
-- ...and what it weighs in the config file
local function storedBytes()
	local n = 0
	for _, section in pairs(cfgStore) do n = n + MDM.CfgBytes(section) end
	return n
end
local function freshSession()
	raidMembers = nil
	FIRE("EVENT_RAID_DISAPPEARED", {})
	inCombatIds, deadIds = {}, {}
	seconds(8)   -- any open fight closes, the roster settles
	MDM.parser:ResetData()
	for k in pairs(cfgStore) do cfgStore[k] = nil end
	MDM.SelectSegment("current")
end
local function startFight()
	inCombatIds[AVATAR] = true
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {objectId = AVATAR, inCombat = true})
end
-- leave combat and let the off-battle timeout close the fight; returns what that close cost
local function closeFight()
	inCombatIds[AVATAR] = false
	reset()
	-- the fifth result: the most sections written in any ONE second. Each write makes the client
	-- rewrite its whole config file, so two in a tick are two hitches back to back.
	-- Seven seconds: the off-battle timeout (three) closes the fight, and a boss fight's journal
	-- entry is written two quiet ticks after that. A harness second is 30 frames of 33 ms, so the
	-- timer's phase drifts; six seconds held the journal's write or not depending on what ran before.
	-- Nine, since the close is spread over ticks: the fight's slot is written the tick after the
	-- close, and the journal two quiet ticks after that.
	local worst, before = 0, 0
	local tracking = instr.track
	instr.track = true
	for _ = 1, 9 do
		seconds(1)
		if (cfg.writes - before > worst) then worst = cfg.writes - before end
		before = cfg.writes
	end
	instr.track = tracking
	-- the sixth: the VM instructions of the dearest second-timer tick of the close (the one that
	-- closed the fight, until the close is spread over several)
	return cfg.writes, cfg.nodes, cfg.readNodes, cfg.bytes, worst, instrTick.max
end
-- The overall is written apart from the fight's end, once it has been quiet for a while (see
-- overallTick in Init.lua). Rest long enough for that write and return its size — and, fourth, the
-- VM instructions of the dearest tick of the rest (the write's).
local function restForOverall()
	reset()
	local tracking = instr.track
	instr.track = true
	seconds(14)
	instr.track = tracking
	local by = cfg.byName["MDM_overall"]
	return by and by.writes or 0, by and by.last or 0, by and by.lastBytes or 0, instrTick.max
end

--------------------------------------------------------------------------------
print("== scenario 5: a solo session, 100 pulls of mobs never met before ==")
do
	freshSession()
	local firstNodes, lastWrites, lastNodes, lastRead, lastBytes, lastTick, _
	local function pull(f)
		startFight()
		for m = 1, 3 do
			local mob = 100000 + f * 10 + m   -- a new id = a new name: object.GetName is "unit<id>"
			for _ = 1, 8 do
				damage(AVATAR, mob, 500, 100 + m, "Hero")
				damage(mob, AVATAR, 50, 200 + m, "unit" .. mob)
			end
			heal(AVATAR, AVATAR, 120, 400)
			seconds(1)
		end
		lastWrites, lastNodes, lastRead, lastBytes, _, lastTick = closeFight()
		firstNodes = firstNodes or lastNodes
	end
	for f = 1, 100 do pull(f) end
	local actors, buckets = overallShape()
	print(string.format("  · fight 1 closed with %d nodes written; fight 100 with %d in %d section writes",
		firstNodes, lastNodes, lastWrites))
	print(string.format("  · fight 100's closing tick: %d VM instructions [%s]", lastTick, partsLine(instrTick)))
	budget("solo x100: VM instructions in the closing tick", lastTick, 11200)    -- Ф0 baseline: 16740 (merge 6095, pack 9487, trim 2369 in one tick) → the close spread over ticks: 10245 (the pack's tick; the merge is the tick before)
	print(string.format("  · the overall after 100 fights: %d actors, %d graph buckets; config holds %d nodes",
		actors, buckets, storedNodes()))
	-- a fight's end writes that fight and nothing else, and reads nothing back
	budget("solo x100: section writes at the last close", lastWrites, 1)       -- Ф0: 1 (everything) → Ф1: 2 (fight + index) → thin-config Ф1: 1 (the fight carries its own place in the order)
	budget("solo x100: nodes written at the last close", lastNodes, 38)    -- Ф0: 25626 (fight 1: 975) → Ф1: 504 (fight 1: 502) → thin-config: 30 (a record is a string, not a table)
	budget("solo x100: nodes read back at the last close", lastRead, 0)       -- Ф0: 25397 → Ф1: 0
	local oWrites, oNodes, oBytes, oTick = restForOverall()
	print(string.format("  · in the file: fight 100 took %d bytes, the overall %d, the character's sections %d in all",
		lastBytes, oBytes, storedBytes()))
	print(string.format("  · the overall's write after fight 100: %d VM instructions [%s]", oTick, partsLine(instrTick)))
	budget("solo x100: VM instructions in the overall's write", oTick, 110000)      -- Ф0 baseline: 398516 (the pack 398021: 250 actors, the whole overall every time — the dearest Lua entry of a solo session) → pack cache: 108543 (the overall is also written every 300 s of back-to-back pulls, so this write packs the actors touched since)
	budget("solo x100: bytes written at the last close", lastBytes, 1800)    -- thin-config Ф0: 17070 → rows: 1479
	budget("solo x100: overall bytes in its write", oBytes, 48000)          -- thin-config Ф0: 672960 → rows: 46756
	budget("solo x100: config bytes held", storedBytes(), 56000)    -- thin-config Ф0: 757624 → rows: 54151
	budget("solo x100: overall writes in the rest after", oWrites, 1)
	budget("solo x100: overall nodes in that write", oNodes, 860)              -- Ф1: 23144 → Ф2: 19244 (enemies capped) → thin-config: 832
	budget("solo x100: overall graph buckets", buckets, 400)                   -- Ф0: 396
	budget("solo x100: overall actors", actors, 250)                           -- Ф0: 302 → Ф2: 250
	budget("solo x100: config nodes held", storedNodes(), 1020)                -- Ф0: 25626 → thin-config: 982

	-- the list on the overall, in a mode that shows every mob: one row widget per actor
	reset()
	MDM.SelectSegment("overall")
	MDM.window:SetMode(1, 3)   -- Damage Taken
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = {ws = "/mdm overall"}})
	budget("solo x100: rows shown, Damage Taken on overall", rows.peak, MDM.METER_ROWS_MAX)   -- Ф0: 301 → Ф3: 50
	MDM.window:SetMode(1, 1)
	MDM.SelectSegment("current")

	-- Ф2: and it STAYS that size. Three hundred more pulls, nine hundred more mob names: without
	-- ceilings on the overall every number below is four times what it was at fight 100.
	-- two more pulls, each followed by the overall's write. After fight 100 the overall stands right
	-- at its ceiling (250 strangers): fight 101 pushes it over, the enemies are pruned and the pack
	-- starts its record over (every actor packed once more, the pruned names gone from the list).
	-- Fight 102 is an ordinary pull: its write reuses the strings of the two hundred actors it did
	-- not touch — the shape of every solo write but the one right after a pruning.
	pull(101)
	restForOverall()
	pull(102)
	local _, _, _, oTick2 = restForOverall()
	local packedN, reusedN = MDM.PackCombatStats()
	print(string.format("  · the overall's write after fight 102: %d VM instructions [%s]; %d actors packed, %d reused", oTick2, partsLine(instrTick), packedN, reusedN))
	budget("solo x102: VM instructions in the overall's write", oTick2, 51000)      -- Ф0 (the whole overall): ~400000 → pack cache: 50158 (five actors packed — the hero's two hundred targets under each of its spells are most of it — two hundred reused)
	budget("solo x102: actors packed again", packedN, 8)                             -- the pull's three mobs, the hero, the hero's heal
	for f = 103, 400 do pull(f) end
	oNodes = select(2, restForOverall())
	actors, buckets = overallShape()
	print(string.format("  · the overall after 400 fights: %d actors, %d graph buckets, %d nodes in its write; fight 400 closed with %d",
		actors, buckets, oNodes, lastNodes))
	budget("solo x400: nodes written at the last close", lastNodes, 38)    -- including the player graph
	budget("solo x400: overall nodes in its write", oNodes, 860)               -- Ф2: 17895 (at fight 100: 19244) → thin-config: 775
	budget("solo x400: overall graph buckets", buckets, 2 * MDM.OVERALL_GRAPH_BUCKETS)
	budget("solo x400: overall actors", actors, 2 * (MDM.OVERALL_ENEMIES_MAX + 50) + 2)
	budget("solo x400: config nodes held", storedNodes(), 1020)                -- Ф2: 20388 → thin-config: 930
end

--------------------------------------------------------------------------------
print("== scenario 6: a raid evening, 25 players, 12 pulls with buffs and deaths ==")
do
	freshSession()
	raidMembers = {{}}
	for i = 1, 25 do
		raidMembers[1][i] = {id = 100 + i, name = {ws = "Raider" .. i}}
	end
	FIRE("EVENT_RAID_CHANGED", {})
	seconds(2)
	local lastWrites, lastNodes, lastRead, lastBytes, lastWorst, oWrites, oNodes, oBytes
	local lastTick, worstTick, oTick, lastParts = 0, 0, 0, ""   -- VM instructions: the closing tick, the worst of the twelve, the overall's write
	local buffSeq = 900000
	local procOf = {}   -- member id -> the proc instance up on them (removed eight seconds later)
	local classCalls = 0   -- summed across the pulls: closeFight resets the counters
	for f = 1, 12 do
		startFight()
		local boss = 5000 + f
		for s = 1, 90 do
			for i = 1, 25 do
				local id = 100 + i
				damage(id, boss, 900 + i, 300 + (i % 5), "Raider" .. i)
				if (s % 3 == 0) then damage(boss, id, 300, 700 + (s % 4), "unit" .. boss) end
				if (i % 5 == 0) then heal(id, 100 + ((i + 1) % 25) + 1, 400, 400) end
				-- a proc every ten seconds: eight buff kinds between them, each with a tooltip; it wears
				-- off eight seconds later, as a proc does, and the engine sends the REMOVED of that
				-- instance (a stretch that never closes is scenario 13's business)
				if (s % 10 == 1) then
					buffSeq = buffSeq + 100
					local inst = buffSeq + ((i + s) % 8)
					procOf[id] = inst
					FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = id, buffId = inst, buffName = {ws = "Proc" .. (inst % 100)}})
				elseif (s % 10 == 9 and procOf[id]) then
					local inst = procOf[id]
					procOf[id] = nil
					FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = id, buffId = inst, buffName = {ws = "Proc" .. (inst % 100)}})
				end
			end
			-- two deaths a pull; both are up again a few seconds later
			local d1, d2 = 100 + (f % 25) + 1, 100 + ((f + 7) % 25) + 1
			if (s == 40) then setDead(d1, true); setDead(d2, true) end
			if (s == 45) then setDead(d1, false); setDead(d2, false) end
			seconds(1)
		end
		classCalls = classCalls + get("unit.GetClass")
		lastWrites, lastNodes, lastRead, lastBytes, lastWorst, lastTick = closeFight()
		lastParts = partsLine(instrTick)
		if (lastTick > worstTick) then worstTick = lastTick end
		oWrites, oNodes, oBytes, oTick = restForOverall()   -- a raid regroups between pulls
	end
	-- the Lua work of the two hitches of a raid evening, in VM instructions: the tick that closes a
	-- pull (the parts: the merge into the overall with its trim, the journal entry, the packing of the
	-- fight) and the tick that writes the overall ten quiet seconds later — the latter grows with the
	-- evening, since the whole overall is packed every time
	print(string.format("  · pull 12's closing tick: %d VM instructions [%s]; the worst of the twelve %d", lastTick, lastParts, worstTick))
	print(string.format("  · the overall's write after pull 12: %d VM instructions [%s]", oTick, partsLine(instrTick)))
	budget("raid x12: VM instructions in the closing tick, worst pull", worstTick, 116000)    -- Ф0 baseline: 115753 (pull 12: pack 78874, merge 21513, trim 1506, journal 3051, the redraw 2657, all in one tick) → the close spread over ticks: 86337 (the pack's tick: pack 79302, journal 3051, the redraw)
	budget("raid x12: VM instructions in the overall's write, pull 12", oTick, 122000)      -- Ф0 baseline: 274068 (the pack 272694 — the whole overall, every time) → pack cache: 120762 (the pull's own actors packed, the rest reused)
	-- a class does not change between pulls: asked once per member, not once per member per pull
	budget("raid x12: unit.GetClass over the evening", classCalls, 30)        -- death-event Ф0: 444 (every member, every pull) → Ф4: 25 (once per member)
	local actors, buckets, deaths = overallShape()
	print(string.format("  · pull 12 closed with %d nodes written in %d section writes", lastNodes, lastWrites))
	print(string.format("  · the overall after 12 pulls: %d actors, %d graph buckets, %d death recaps; config holds %d nodes",
		actors, buckets, deaths, storedNodes()))
	print(string.format("  · in the file: pull 12 took %d bytes, the overall %d, the character's sections %d in all",
		lastBytes, oBytes, storedBytes()))
	budget("raid x12: bytes written at the last close", lastBytes, 28000)    -- thin-config Ф0: 179984 → rows: 25066 (the pull 11 KB, the journal's twelve entries 14 KB)
	budget("raid x12: overall bytes in its write", oBytes, 50000)           -- thin-config Ф0: 480009 → rows: 48678
	budget("raid x12: config bytes held", storedBytes(), 134000)    -- thin-config Ф0: 1192485 → rows: 120634
	-- a boss pull: the fight at its end, the journal two quiet seconds later — never both in a tick
	budget("raid x12: section writes at the last close", lastWrites, 2)        -- Ф0: 1 (everything) → Ф1: 3 → thin-config Ф1: 2 (no index)
	budget("raid x12: most section writes in one second", lastWorst, 1)        -- thin-config Ф0: 3 (fight, index, main) → Ф1: 1
	budget("raid x12: nodes written at the last close", lastNodes, 390)    -- Ф0: 35061 → Ф1: 5376 (the fight 3996 + the journal) → thin-config: 350
	budget("raid x12: nodes read back at the last close", lastRead, 0)         -- Ф0: 33501 → Ф1: 1274 (the main section, for the journal) → thin-config Ф1: 0 (the journal has its own section)
	budget("raid x12: overall writes in the rest after", oWrites, 1)
	budget("raid x12: overall nodes in that write", oNodes, 540)               -- Ф1: 14931 → Ф2: 13370 → death-event Ф1: 13411 (a recap window measured from the death's own moment keeps one more hit) → thin-config: 515
	budget("raid x12: overall graph buckets", buckets, 2 * MDM.OVERALL_GRAPH_BUCKETS)  -- Ф0: 2116 → Ф2: 530
	budget("raid x12: overall death recaps", deaths, 24)                       -- Ф0: 24
	budget("raid x12: config nodes held", storedNodes(), 1780)    -- Ф0: 35061 → Ф1: 35847 (now with 12 journal entries) → thin-config: 1583
end

--------------------------------------------------------------------------------
print("== scenario 7: one ten-minute boss fight, 25 players ==")
-- A long pull: the fight's own tables (the graph's per-second buckets above all) grow with its
-- length, and the whole of it is packed into the config at the close.
do
	startFight()
	local boss = 5100
	for s = 1, 600 do
		for i = 1, 25 do
			local id = 100 + i
			damage(id, boss, 900 + i, 300 + (i % 5), "Raider" .. i)
			if (s % 3 == 0) then damage(boss, id, 300, 700 + (s % 4), "unit" .. boss) end
			if (i % 5 == 0) then heal(id, 100 + ((i + 1) % 25) + 1, 400, 400) end
		end
		seconds(1)
	end
	local lastWrites, lastNodes, _, _, _, lastTick = closeFight()
	local fightNodes, fightBytes = 0, 0
	for name, by in pairs(cfg.byName) do
		if (name:match("_fight%d+$")) then fightNodes, fightBytes = by.last, by.lastBytes end
	end
	print(string.format("  · in the file: the 10-minute fight takes %d bytes", fightBytes))
	print(string.format("  · its closing tick: %d VM instructions [%s]", lastTick, partsLine(instrTick)))
	budget("10 min: VM instructions in the closing tick", lastTick, 235000)    -- Ф0 baseline: 135735 (pack 92644, merge 35148 in one tick) → the close spread over ticks: 97770 (the pack's tick)
	budget("10 min: the fight's own bytes", fightBytes, 12400)    -- thin-config Ф0: 132229 → rows: 11474 (the graph folded to 144 buckets on the way out)
	local _, buckets = overallShape()
	print(string.format("  · the 10-minute fight closed with %d nodes in %d section writes; the fight itself %d nodes",
		lastNodes, lastWrites, fightNodes))
	budget("10 min: nodes written at the close", lastNodes, 365)    -- Ф0 baseline: 7543 → thin-config: 171 (the fight alone; the journal's write fell outside the six-second window) → a seven-second close: 320 (the fight 172 + the boss journal)
	budget("10 min: the fight's own nodes", fightNodes, 185)                  -- Ф0 baseline: 6148 (1200 of them graph buckets) → thin-config: 171
	budget("10 min: overall graph buckets after", buckets, 2 * MDM.OVERALL_GRAPH_BUCKETS)
end

--------------------------------------------------------------------------------
print("== scenario 8: clicking through the modes between two pulls ==")
-- Every section write is a rewrite of the client's whole config file. A click on a mode used to be
-- one (and read the main section back first, journal and all): five clicks, five hitches.
do
	seconds(20)   -- whatever the last fight left to write is written
	reset()
	for _, mode in ipairs({"dps", "heal", "hps", "dtaken", "damage"}) do
		FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = {ws = "/mdm " .. mode}})
	end
	budget("5 mode clicks: section writes on the spot", cfg.writes, 0)        -- thin-config Ф0: 5
	budget("5 mode clicks: sections read back", cfg.reads, 0)                 -- thin-config Ф0: 5 (the main section, each with the boss journal)
	seconds(4)
	local main = cfg.byName["MDM"]
	budget("5 mode clicks: one write once it is quiet", cfg.writes, 1)
	budget("5 mode clicks: nodes in that write", main and main.last or 0, 25) -- thin-config Ф0: 1270 a click (the journal rode along)
end

--------------------------------------------------------------------------------
print("== scenario 9: the next login ==")
-- What the raid evening left in the config is read back. Reading is all a login may do: a write
-- here would be a rewrite of the config file on the loading screen, once per section.
do
	reset()
	local mainReads = 0
	local rawGet = _G.userMods.GetAvatarConfigSection
	_G.userMods.GetAvatarConfigSection = function(name)
		if (name == "MDM") then mainReads = mainReads + 1 end
		return rawGet(name)
	end
	regs, regsByEvent = {}, {}
	MDM._ready = false
	ModernDamageMeter_OnAvatarCreated()
	_G.userMods.GetAvatarConfigSection = rawGet
	print(string.format("  · login: %d sections read (%d nodes), %d written; %d fights restored",
		cfg.reads, cfg.readNodes, cfg.writes, MDM.parser:GetSegments():GetSegmentCount()))
	budget("login: reads of the main section", mainReads, 1)                  -- thin-config Ф0: 5
	budget("login: section writes", cfg.writes, 0)
	seconds(30)
	budget("login: section writes in the quiet half-minute after", cfg.writes, 0)   -- nothing was stale
end

--------------------------------------------------------------------------------
print("== scenario 10: the first login after the update ==")
-- The config as v0.7.0 left it: every record a table of named fields (a line of the file per
-- field), the fights ordered by an index section, the boss journal and the death watch inside the
-- main section — and in the account-wide section, fights from before the config became
-- per-character, which nothing has read since. All of it is taken over without a single write at
-- login, then rewritten one section a quiet second.
do
	-- a fight in the form before the rows (what MDM.PackCombat wrote up to v0.7.0)
	local function packV1(combat)
		local packed = {v = 1, start_time = combat.start_time, end_time = combat.end_time,
			combat_counter = combat.combat_counter, contra = combat.contra, isBoss = combat.isBoss,
			maxQuality = combat.maxQuality, totals = MDM.PackValue(combat.totals),
			totals_grupo = MDM.PackValue(combat.totals_grupo), timeline = MDM.PackValue(combat.timeline),
			timelineStep = combat.timelineStep, buff_uptime = {}, containers = {}}
		for unit, byBuff in pairs(combat.buff_uptime or {}) do
			local p = {}
			for buff, b in pairs(byBuff) do p[buff] = {ms = b.ms, count = b.count} end
			packed.buff_uptime[unit] = p
		end
		for attr = 1, 4 do
			local actors = {}
			for i, a in ipairs(combat[attr]._ActorTable) do
				local pa = MDM.PackValue(a, {serial = true, spells = true, avoidable_damage_spells = true})
				pa.spells_packed = {}
				for key, sp in pairs(a.spells._ActorTable) do
					local v = MDM.PackValue(sp)
					v.id = nil
					pa.spells_packed[#pa.spells_packed + 1] = {k = key, v = v}
				end
				actors[i] = pa
			end
			packed.containers[attr] = actors
		end
		return packed
	end
	local segs = MDM.parser:GetSegments()
	local fights, order, totalsBefore = {}, {}, {}
	for i = 1, math.min(5, segs:GetSegmentCount()) do fights[i] = segs:GetSegment(i) end
	local overall = segs:GetOverall()
	for k in pairs(cfgStore) do cfgStore[k] = nil end
	for i, c in ipairs(fights) do
		cfgStore["MDM_fight" .. i] = packV1(c)
		order[i], totalsBefore[i] = i, c.totals[1]
	end
	cfgStore.MDM_fights = {v = 2, order = order}
	cfgStore.MDM_overall = {v = 2, combat = packV1(overall)}
	cfgStore.MDM = {viewAttr = 1, viewSub = 1, segMode = "seg", segIndex = 0,
		bossLog = cfgCopy(MDM._bosses, {n = 0}), deathWatch = {active = false, list = {{n = "Raider3", c = 2}}}}
	cfgStore["global:MDM"] = {["DnD:MainForm.DFHost.MDMWindow"] = {posX = 6, posY = 37},
		viewAttr = 1, segments = {v = 1, fights = {packV1(fights[1])}, overall = packV1(overall)}}
	local before = storedBytes()

	reset()
	regs, regsByEvent = {}, {}
	MDM._ready = false
	ModernDamageMeter_OnAvatarCreated()
	local restored = MDM.parser:GetSegments()
	budget("first login: section writes", cfg.writes, 0)
	local same = restored:GetSegmentCount() == #fights
	for i = 1, #fights do
		same = same and math.abs(restored:GetSegment(i).totals[1] - totalsBefore[i]) < 1
	end
	budget("first login: fights that did not come back as they were", same and 0 or 1, 0)
	budget("first login: journal entries lost", (#MDM._bosses == #cfgStore.MDM.bossLog) and 0 or 1, 0)

	-- the takeover: one section a quiet second
	local worst, last = 0, 0
	for _ = 1, 45 do
		seconds(1)
		if (cfg.writes - last > worst) then worst = cfg.writes - last end
		last = cfg.writes
	end
	local after = storedBytes()
	print(string.format("  · the takeover: %d section writes; the character's part of the file %d -> %d bytes (%.0f%%)",
		cfg.writes, before, after, after / before * 100))
	budget("takeover: most section writes in one second", worst, 1)
	-- five fights, the index, the overall, the journal, the watch, the main section, the account-wide one
	budget("takeover: section writes in all", cfg.writes, 11)
	budget("takeover: bytes held, % of what was there", math.floor(after / before * 100), 20)
	budget("takeover: the index section still there", cfgStore.MDM_fights and 1 or 0, 0)
	budget("takeover: journal or watch still in the main section", (cfgStore.MDM.bossLog or cfgStore.MDM.deathWatch) and 1 or 0, 0)
	local global = cfgStore["global:MDM"]
	budget("takeover: dead fights still in the account-wide section", global.segments and 1 or 0, 0)
	budget("takeover: window places lost from it", global["DnD:MainForm.DFHost.MDMWindow"] and 0 or 1, 0)

	-- and the login after that has nothing left to do
	reset()
	regs, regsByEvent = {}, {}
	MDM._ready = false
	ModernDamageMeter_OnAvatarCreated()
	seconds(30)
	budget("the login after: section writes", cfg.writes, 0)
	budget("the login after: fights restored", MDM.parser:GetSegments():GetSegmentCount(), #fights)
	budget("the login after: fights missing", #fights - MDM.parser:GetSegments():GetSegmentCount(), 0)
	budget("the login after: journal entries missing", (#MDM._bosses > 0) and 0 or 1, 0)
	budget("the login after: death watch lost", (MDM._watch.counts.Raider3 == 2) and 0 or 1, 0)
end

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
print("== scenario 11: the raid boss of scenario 4, the Valor split on — five members under a support's Valor ==")
-- The same 60 s as scenario 4, in a session of its own (the split's fight must not shift what the
-- scenarios between weigh). Raider 25's Valor lands on raiders 1-5 every six seconds and goes four
-- seconds later (the talent's rhythm); the option is on. What the split adds to the raid: one
-- GetBuffInfo per application (the caster, read from the instance) and nothing per hit.
do
	freshSession()
	raidMembers = {{}}
	for i = 1, 25 do
		raidMembers[1][i] = {id = 100 + i, name = {ws = "Raider" .. i}}
	end
	FIRE("EVENT_RAID_CHANGED", {})
	seconds(2)
	MDM._opt.valorSplit, MDM.valorSplit, MDM.parser.valorSplit = true, true, true
	reset()
	inCombatIds[AVATAR] = true
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {objectId = AVATAR, inCombat = true})
	local boss = 5000
	local valorSeq, worn = 950000, {}
	for s = 1, 60 do
		if (s % 6 == 1) then
			for i = 1, 5 do
				valorSeq = valorSeq + 1
				worn[i] = valorSeq
				FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = 100 + i, buffId = valorSeq, resourceId = 777,
					buffName = {ws = L.BUFF_VALOR}, isNeedVisualize = true})
			end
		end
		for i = 1, 25 do
			local id = 100 + i
			damage(id, boss, 900 + i, 300 + (i % 5), "Raider" .. i)
			if (i % 5 == 0) then
				heal(id, 100 + ((i + 1) % 25) + 1, 400, 400)
			end
		end
		if (s % 6 == 5) then
			for i = 1, 5 do
				FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = 100 + i, buffId = worn[i], resourceId = 777,
					buffName = {ws = L.BUFF_VALOR}})
			end
		end
		worldNoise(4)
		seconds(1)
		if (s == 60) then inCombatIds[AVATAR] = false end
	end
	report("raid + valor: 60 s, 25 attackers, five under Valor")
	budget("raid + valor: object.GetBuffInfo", get("object.GetBuffInfo"), 52)        -- the resource once, then the caster per application (50)
	budget("raid + valor: object.GetBuffProducer", get("object.GetBuffProducer"), 0)  -- the caster came with GetBuffInfo
	budget("raid + valor: engine probes", engineCalls(), 2510 + 100)                  -- scenario 4 (2498) + the applications (50) + a fresh session's first pull (classes, the boss's rank)
	budget("raid + valor: redraws", draws, 170)
	-- and the shares are there: the support credited, a member's share marked, its total whole
	local c = MDM.parser:GetCombat()
	local sup, mem = c:GetActor(1, 125), c:GetActor(1, 101)
	budget("raid + valor: the support credited", (sup and sup.valor_given and sup.valor_given > 0) and 0 or 1, 0)
	budget("raid + valor: a member's share marked", (mem and mem.valor_recv and mem.valor_recv > 0) and 0 or 1, 0)
	budget("raid + valor: the member's total is whole", (mem and math.abs(mem.total - 60 * 901) < 1) and 0 or 1, 0)
	print(string.format("  · raider 1: total %.0f, of it %.0f from the support; the support gave %.0f",
		mem and mem.total or 0, mem and mem.valor_recv or 0, sup and sup.valor_given or 0))
	-- the close: the shares and the two name maps ride in the fight's section, a few nodes and a few
	-- hundred bytes (the journal written beside it still holds the evening's entries: not weighed here)
	local lastWrites, lastNodes = closeFight()
	local fightNodes, fightBytes = 0, 0
	for name, by in pairs(cfg.byName) do
		if (name:match("_fight%d+$")) then fightNodes, fightBytes = by.last, by.lastBytes end
	end
	print(string.format("  · the pull closed with %d nodes in %d section writes; the fight itself %d nodes, %d bytes",
		lastNodes, lastWrites, fightNodes, fightBytes))
	budget("raid + valor: nodes written at the close", lastNodes, 370)              -- scenario 6's close: 351 (the fight + the journal)
	budget("raid + valor: the fight's own bytes", fightBytes, 8850)    -- scenario 6's 90-s pull: 11 KB; this 60-s one with the split's maps: 7093
	MDM._opt.valorSplit, MDM.valorSplit, MDM.parser.valorSplit = false, false, false
end

--------------------------------------------------------------------------------
print("== scenario 12: the boss hits the raid back, every ability without an id (60 s) ==")
-- What the scenarios above leave out: most ENEMY abilities arrive with no id, so the parser keys the
-- spell by its NAME — a WString converted on every hit — and the boss's hits land on roster members,
-- so every one of them goes into that member's death-recap ring (RECAP_MAX entries, a time window).
-- The raid's own abilities are id-less here too (a few are, live). Counted: the Lua work of one such
-- event, the conversions, and how often the ring is trimmed from its front (a table.remove at index
-- 1 shifts everything behind it).
do
	freshSession()
	raidMembers = {{}}
	for i = 1, 25 do raidMembers[1][i] = {id = 100 + i, name = {ws = "Raider" .. i}} end
	FIRE("EVENT_RAID_CHANGED", {})
	seconds(2)
	reset()
	startFight()
	local boss = 5300
	instr.track = true
	for s = 1, 60 do
		for i = 1, 25 do
			local id = 100 + i
			damageIdless(id, boss, 900 + i, "Strike" .. (i % 5), "Raider" .. i, "ENUM_SubElement_FIRE")
			-- the boss: a cleave on everyone each second, in one of three schools
			damageIdless(boss, id, 200 + (s % 7), "Cleave", "unit" .. boss,
				(s % 3 == 0) and "ENUM_SubElement_FIRE" or (s % 3 == 1) and "ENUM_SubElement_FROST" or "ENUM_SubElement_PHYSICAL")
		end
		seconds(1)
	end
	instr.track = false
	report("raid taken: 60 s, 3000 id-less hits, half of them on the raid")
	print(string.format("  · raid taken: a combat event costs %d VM instructions on average, %d at most; %d table.remove calls; a redraw %d on average",
		avgOf(instrEvent), instrEvent.max, removes, avgOf(instrDraw)))
	budget("raid taken: VM instructions per combat event, average", avgOf(instrEvent), 615)    -- measured after the native filter simulation
	budget("raid taken: table.remove calls (the recap rings' front)", removes, 60)           -- Ф0 baseline: 1275 (every hit past the ring's 40 shifted the ring) → a ring with a moving head: 59 (the harness's own)
	budget("raid taken: FromWString", get("FromWString"), 3001)                                 -- Ф0 baseline: 3001 (the id-less ability's name, every hit)
	budget("raid taken: engine probes", engineCalls(), 6635)                                    -- Ф0 baseline: 6635
	budget("raid taken: VM instructions per redraw, average", avgOf(instrDraw), 6400)           -- Ф0 baseline: 6341
	closeFight()
end

--------------------------------------------------------------------------------
print("== scenario 13: a buff storm, and the stretches that never close (60 s + a quiet minute) ==")
-- Procs and HoTs on a raid: five members gain a buff and five lose one every second, each with its
-- resource id (what the live client sends). Every ADDED used to convert the buff's name although the
-- icon and description were already cached by that id. Then the stale half: a buff that expired while
-- its bearer was out of range sends no REMOVED, and its open stretch outlived the evening — swept at
-- every fight's close (StopFight), its uptime counted as whole. Counted: the conversions, the open
-- stretches once it is quiet, and what the sweep adds to the closing tick.
do
	freshSession()
	raidMembers = {{}}
	for i = 1, 25 do raidMembers[1][i] = {id = 100 + i, name = {ws = "Raider" .. i}} end
	FIRE("EVENT_RAID_CHANGED", {})
	seconds(2)
	reset()
	startFight()
	local boss = 5400
	local inst = 960000
	local open = {}   -- member id -> the instance last put on them
	for s = 1, 60 do
		for i = 1, 25 do damage(100 + i, boss, 900 + i, 300 + (i % 5), "Raider" .. i) end
		for k = 1, 5 do
			local i = ((s * 5 + k) % 25) + 1
			local id = 100 + i
			inst = inst + 1
			local kind = inst % 8
			FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = id, buffId = inst, resourceId = "res" .. kind, buffName = {ws = "Proc" .. kind}})
			-- the buff this member got five seconds ago wears off — unless the member was out of
			-- range for it (every other one): then the engine says nothing
			local old = open[id]
			open[id] = inst
			if (old and (old % 2 == 0)) then
				FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = id, buffId = old, resourceId = "res" .. (old % 8), buffName = {ws = "Proc" .. (old % 8)}})
			end
		end
		seconds(1)
	end
	report("buff storm: 60 s, 300 ADDED, half of them REMOVED")
	budget("buff storm: FromWString", get("FromWString"), 24)                  -- Ф0 baseline: 314 (every ADDED converted the name; the kinds are eight) → the name kept per resource id: 22
	budget("buff storm: object.GetBuffInfo", get("object.GetBuffInfo"), 8)   -- Ф0 baseline: 8 (icon and description cached by resource id already)
	local _, _, _, _, _, closeTick = closeFight()
	print(string.format("  · the closing tick: %d VM instructions [%s]", closeTick, partsLine(instrTick)))
	budget("buff storm: VM instructions in the closing tick", closeTick, 88000)    -- Ф0 baseline: 109216 (pack 57524, merge 21294, the sweep over the open stretches 10283) → the close spread over ticks, the stale stretches swept: 64595
	seconds(90)   -- a quiet minute and a half: the sweep over the open stretches gets round the roster
	local stale = 0
	for _, byUnit in pairs(MDM.parser._buffOpen) do for _ in pairs(byUnit) do stale = stale + 1 end end
	print(string.format("  · open stretches a quiet minute and a half later: %d", stale))
	budget("buff storm: open stretches after a quiet minute and a half", stale, 0)   -- Ф0 baseline: 163 (the never-REMOVED half stayed open until the bearer left the roster) → the sweep (_syncBuffs): 0
end

--------------------------------------------------------------------------------
print("== scenario 14: Reset data after the evening — the sections go one per quiet second ==")
-- The fights and the overall of the scenarios above are on disk. A click on "Reset data" used to
-- delete every fight slot and the overall on the spot — up to eleven section writes in one tick,
-- each a rewrite of the client's whole config file.
-- The click writes the reset markers in the main section. The old data goes one section
-- per quiet second, and a login in between restores none of it.
local function historyAtLogin()
	local store = MDM.NewSegmentStore({get = function(name) return cfgGet("MDM_" .. name) end, set = function() end})
	local main = cfgGet("MDM") or {}
	local mgr = store:Load(main.segments, main)
	if (type(main) == "table" and type(main.dropSlots) == "table") then store:DropSlots(main.dropSlots, mgr) end
	return mgr:GetSegmentCount() + (mgr:GetOverall() and 1 or 0)
end
do
	seconds(20)   -- whatever still waits is written
	budget("reset all: the store holds fewer than two fights before the click", (#MDM._segStore.order < 2) and 1 or 0, 0)
	reset()
	-- what the Reset menu item and "/mdm reset all" do (the slash handler is Init's, registered once
	-- at load; the login scenarios above re-run setup with a fresh registry, so it is not there now)
	MDM.Actions.reset("all")
	budget("reset all: section writes in the click's tick", cfg.writes, 1)
	budget("reset all: fights left in memory", MDM.parser:GetSegments():GetSegmentCount(), 0)
	budget("reset all: an immediate login restores nothing", historyAtLogin(), 0)
	seconds(3)
	budget("reset all: a login during cleanup restores nothing", historyAtLogin(), 0)
	local worst, before = 0, cfg.writes
	for _ = 1, 17 do
		seconds(1)
		if (cfg.writes - before > worst) then worst = cfg.writes - before end
		before = cfg.writes
	end
	budget("reset all: most section writes in one second", worst, 1)
	local left = 0
	for name in pairs(cfgStore) do
		if (name:match("_fight%d+$") or name:match("_overall$")) then left = left + 1 end
	end
	budget("reset all: fight and overall sections left after twenty quiet seconds", left, 0)
	budget("reset all: the main section names no slot any more", (cfgGet("MDM") or {}).dropSlots and 1 or 0, 0)
	budget("reset all: nothing restored at the next login", historyAtLogin(), 0)
end

--------------------------------------------------------------------------------
print("== scenario 15: client 18.0 - the boss's hits come without a source, refinements follow (60 s) ==")
-- The 18.0 header lets a main event go out with its source incomplete (sequenceId set); an *_UPDATE
-- may name the source within 5 s. 12 of 25 hits each second are refined and one member takes a burst of
-- 60 unrefined hits. Count the Lua work and check that expiry clears the burst.
do
	freshSession()
	raidMembers = {{}}
	for i = 1, 25 do raidMembers[1][i] = {id = 100 + i, name = {ws = "Raider" .. i}} end
	FIRE("EVENT_RAID_CHANGED", {})
	seconds(2)
	reset()
	startFight()
	local seq, hits, updates = 0, 0, 0
	instr.track = true
	for s = 1, 60 do
		for i = 1, 25 do
			local id = 100 + i
			seq = seq + 1
			hits = hits + fireEvent("EVENT_UNIT_DAMAGE_RECEIVED", {targetId = id, amount = 200 + (s % 7), spellId = 4400,
				targetName = {ws = "Raider" .. i}, sequenceId = seq,
					sysSubElement = "ENUM_SubElement_SHADOW", damageSource = DAMAGE_SOURCE_SPELL})
			if (i % 2 == 0) then
				updates = updates + fireEvent("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = id, sequenceId = seq,
					sourceName = {ws = "Lurker"}, isFinalEvent = true})
			end
		end
		if (s == 30) then
			for _ = 1, 60 do
				seq = seq + 1
				hits = hits + fireEvent("EVENT_UNIT_DAMAGE_RECEIVED", {targetId = 101, amount = 5, spellId = 4401, sequenceId = seq,
						targetName = {ws = "Raider1"}, sysSubElement = "ENUM_SubElement_SHADOW", damageSource = DAMAGE_SOURCE_DOT})
			end
		end
		seconds(1)
	end
	instr.track = false
	assert(hits == 1560 and updates == 720 and instrEvent.n == hits + updates,
		"raid sourceless: expected 1560 hits and 720 refinements at registered handlers")
	local combat = MDM.parser:GetCombat()
	local perPlayer = 0
	for s = 1, 60 do perPlayer = perPlayer + 200 + s % 7 end
	assert(combat.totals[1] == 25 * perPlayer + 300)
	for i = 1, 25 do
		assert(combat:GetActor(1, 100 + i).damage_taken == perPlayer + (i == 1 and 300 or 0))
	end
	local waiting = 0
	for _, byTarget in pairs(MDM.parser._srcPending) do
		for _, bySequence in pairs(byTarget) do
			for _ in pairs(bySequence) do waiting = waiting + 1 end
		end
	end
	report("raid sourceless: 60 s, 1500 hits without a source, 720 refinements, a 60-tick burst")
	print(string.format("  · raid sourceless: an event costs %d VM instructions on average, %d at most; %d lines still waiting",
		avgOf(instrEvent), instrEvent.max, waiting))
	budget("raid sourceless: VM instructions per event, average", avgOf(instrEvent), 535)
	-- An unmatched source settles on expiry, including the 60-event burst.
	-- Keep this work visible even when the combat event itself gets cheaper.
	budget("raid sourceless: peak timer including expiry", instrTick.max, 20000)
	budget("raid sourceless: lines left waiting at the end", waiting, 65)                    -- 13 targets × at most five one-second rounds
	closeFight()
	local sourceTotal = 0
	for _, a in ipairs(combat[1]._ActorTable) do sourceTotal = sourceTotal + a.total end
	assert(sourceTotal == combat.totals[1], "unresolved hits were lost or counted twice")
end

-- Conclave-shaped workload, not a recording: two bosses, many incidental
-- targets. Ordinary addon filters must discard hits with neither side in the raid.
for _, split in ipairs({false, true}) do
	freshSession()
	raidMembers = {{}}
	-- The instance mock reports 125 as the caster. Include that support in the raid.
	for i = 1, 25 do raidMembers[1][i] = {id = 100 + i, name = {ws = "Raider" .. i}} end
	FIRE("EVENT_RAID_CHANGED", {})
	seconds(2)
	secondAccum = 0
	MDM._opt.valorSplit = split
	MDM.Settings.applyOptions()
	-- Give each run its own cold resource. Resolve it here before measuring
	-- the warm run, regardless of earlier Valor scenarios.
	local resource = split and 9778 or 9777
	reset()
	FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = 101, buffId = 959999, resourceId = resource,
		casterId = 125, buffName = {ws = L.BUFF_VALOR}, isNeedVisualize = true})
	FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = 101, buffId = 959999, resourceId = resource})
	assert(get("object.GetBuffInfo") == 1, "Conclave cold resource was not resolved exactly once")
	reset()
	startFight()
	for s = 1, 20 do
		local boss = 5000 + s % 2
		local key = 950000 + s
		-- Half the applications provide the caster in the event itself.
		FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = 101, buffId = key, resourceId = resource,
			casterId = s % 2 == 0 and 125 or nil, buffName = {ws = L.BUFF_VALOR}, isNeedVisualize = true})
		instr.track = true
		for i = 1, 24 do
			damage(100 + i, boss, 900, 301, "Raider" .. i)
			damageIdless(boss, 100 + i, 300, "Area", "Boss")
			damage(101, 6000 + i, 100, 302, "Raider1")
		end
		-- Exclude non-deliveries from the VM instruction average.
		instr.track = false
		local before = ev.delivered
		for i = 1, 100 do damageIdless(boss, 6000 + i, 300, "Area", "Boss") end
		assert(ev.delivered == before, "unrelated area damage reached the parser")
		FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = 101, buffId = key, resourceId = resource})
		instr.track = true
		seconds(1)
		instr.track = false
	end
	local label = "Conclave split=" .. tostring(split)
	local combat = MDM.parser:GetCombat()
	local author, member = combat:GetActor(1, 125), combat:GetActor(1, 101)
	local credit = author and author.valor_given or 0
	report(label)
	print(string.format("  VM instructions/event avg=%d max=%d, credit=%d", avgOf(instrEvent), instrEvent.max, credit))
	assert(instrEvent.n == 1440 and instrEvent.sum > 0)
	assert(member.total == 66000 and credit == (split and 13200 or 0))
	budget(label .. " buff reads", get("object.GetBuffInfo"), split and 10 or 0)
	budget(label .. " producer reads", get("object.GetBuffProducer"), 0)
	budget(label .. " redraws", draws, 65)
	-- 24 attackers, 2 bosses, 24 directly hit targets and optionally their support.
	budget(label .. " damage actors", #combat[1]._ActorTable, split and 51 or 50)
	budget(label .. " engine probes", engineCalls(), 2400)
	budget(label .. " VM instructions per event", avgOf(instrEvent), 640)
	closeFight()
end

-- No watched effects: measure a full apply/remove pair, separately from
-- combat events. Warm the name cache and use already resolved icon data.
do
	local roster, events, resources = {}, {}, {}
	for i = 1, 30 do resources[i] = newproxy(true) end
	for unitId = 1, 24 do
		roster[unitId] = "Hero" .. unitId
		for i = 1, 30 do
			events[#events + 1] = {objectId = unitId, buffId = unitId * 100 + i,
				resourceId = resources[i], buffName = "Effect" .. i}
		end
	end
	for _, combat in ipairs({false, true}) do
		local p = MDM.Parser.New({avatarId = 1, buffIconResolver = function() return "icon", "desc" end})
		p._accumBuff = rawAccumBuff   -- exclude the close profiler's wrapper on each removal
		p:SetRoster(roster)
		local function add() for i = 1, #events do p:OnBuffAdded(events[i]) end end
		local function remove() for i = 1, #events do p:OnBuffRemoved(events[i]) end end
		add()
		remove()
		if (combat) then p:StartFight() end
		local stat = {n = 0, sum = 0, max = 0}
		counted(stat, add)
		assert(not p._activeEffects)
		clockMs = clockMs + 500
		counted(stat, remove)
		if (combat) then assert(p:GetCombat().buff_uptime.Hero1[resources[1]].ms == 500) end
		budget("untracked: VM instructions/apply + remove, combat=" .. tostring(combat),
			math.floor(stat.sum / #events), combat and 250 or 140)
	end
end

-- Five watched resources, two present. Growing the unrelated set must not
-- add a scan to damage or healing. Populate it before enabling coverage.
do
	local small
	for _, size in ipairs({2, 30}) do
		freshSession()
		startFight()
		for i = 1, size do
			FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = AVATAR, buffId = 970000 + i,
				resourceId = 8800 + i, buffName = {ws = "Effect" .. i}})
		end
		local watched = {}
		for i = 1, 5 do watched[8797 + i] = "Effect" .. (i - 3) end
		assert(not MDM.parser._activeEffects)
		MDM.parser:SetTrackedEffects(watched)
		reset()
		instr.track = true
		for _ = 1, 100 do
			damage(AVATAR, 5050, 100, 301, "Hero")
			heal(AVATAR, AVATAR, 50, 401)
		end
		instr.track = false
		local stats = MDM.parser:GetCombat().detail.players[MDM.parser.roster[AVATAR]].coverage
		for attr = 1, 2 do
			for key in pairs(watched) do
				local count = stats[attr][key]
				assert(count.total == 100 and count.hits == (key >= 8801 and 100 or 0))
			end
		end
		local avg = avgOf(instrEvent)
		small = small or avg
		budget("coverage: VM instructions/event with " .. size .. " buffs", avg, small + 5)
		budget("coverage: no buff reads on hit", get("object.GetBuffInfo") + get("object.GetBuffs"), 0)
		MDM.parser:SetTrackedEffects(nil)
		assert(not MDM.parser._activeEffects)
		for i = 1, size do FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = AVATAR, buffId = 970000 + i}) end
		closeFight()
	end
end

print("== the whole run ==")

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
