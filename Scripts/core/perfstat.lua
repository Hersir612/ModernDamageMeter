-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/perfstat.lua — /mdm perf: the clocks, the counters and the
-- output line of what a fight's end costs on the live client (Init's close and save path feeds it).

local MDM = _G.MDM

-- the switch (/mdm perf on|off) and the numbers of the line being built
local Perf = {on = false}
MDM.Perf = Perf

-- /mdm perf: what the end of a fight costs ON THE LIVE CLIENT. The headless budgets (tests/perf)
-- count the nodes we hand the engine, but not what the engine charges to serialise them — that only
-- exists in game. While on, every fight's end prints one line to the chat and to mods.txt: the
-- whole closing tick, the config work inside it (packing, the section writes, the nodes written),
-- and the redraw. Two clocks are read because nothing documents whether either advances INSIDE a
-- handler: GetLocalDateTimeMs is the wall clock, GetAbsTimeMs may be latched per frame — a run where
-- one of them reads zero against thousands of nodes answers that. Off by default, never saved.
---@type table<string, number>
local perf = {}
local function perfClocks()
	return safeCall(common.GetLocalDateTimeMs) or 0, safeCall(common.GetAbsTimeMs) or 0
end
local function perfNodes(v)
	if (type(v) ~= "table") then return 1 end
	local n = 1
	for _, vv in pairs(v) do n = n + perfNodes(vv) end
	return n
end
-- one timed step: runs fn, adds its wall time to perf[key]
local function perfStep(key, fn, ...)
	if (not Perf.on) then return fn(...) end
	local t0 = perfClocks()
	local a, b = fn(...)
	perf[key] = (perf[key] or 0) + (perfClocks() - t0)
	return a, b
end
local function perfOut(s)
	chatSay("[perf] " .. s)
	safeCall(common.LogInfo, "common", "[MDM perf] " .. s)
end

-- a section write's weight on the line: one more write, its nodes, its bytes in the config file
-- (both writers count it: the character's sections and the account-wide one)
local function perfCount(section)
	if (not Perf.on) then return end
	perf.writes = (perf.writes or 0) + 1
	perf.nodes = (perf.nodes or 0) + perfNodes(section)
	perf.bytes = (perf.bytes or 0) + MDM.CfgBytes(section)
end

Perf.stats, Perf.clocks, Perf.nodes, Perf.step, Perf.count, Perf.out = perf, perfClocks, perfNodes, perfStep, perfCount, perfOut
