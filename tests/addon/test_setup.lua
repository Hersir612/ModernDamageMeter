-- SPDX-License-Identifier: GPL-3.0-or-later
-- Errors must reach the client without replaying a partially built UI.
-- Run from repo root: luajit tests/addon/test_setup.lua

local boot = require("tests.boot")
boot.ui()   -- the lib + its widget mock (vendored by scripts/vendor-df.sh)

--------------------------------------------------------------------------------
-- the engine, as little of it as setup reaches before the meter is built
--------------------------------------------------------------------------------
local regs, logged, chat = {}, {}, {}
local function fill(into, from) for k, v in pairs(from) do if (into[k] == nil) then into[k] = v end end end
fill(_G.common, {
	EnablePersonalEvent = function() end, DisablePersonalEvent = function() end,
	GetAddonSysName = function() return "UserAddon/ModernDamageMeter" end,
	RegisterEventHandler = function(handler, event, filter) regs[#regs + 1] = {h = handler, e = event, f = filter} end,
	UnRegisterEventHandler = function() end,
	GetAbsTimeMs = function() return 5000 end,
	GetAddonName = function() return "MDM" end,
	DelayedCall = function() return 1 end,
	LogInfo = function(filter, text) logged[#logged + 1] = tostring(filter) .. "|" .. tostring(text) end,
})
fill(_G.userMods, {
	RegisterEscSequence = function() end, NotifyEscSequence = function() end,
	SendSelfChatMessage = function(ws) chat[#chat + 1] = (type(ws) == "table") and ws.ws or tostring(ws) end,
	GetAvatarConfigSection = function() return nil end,
	SetAvatarConfigSection = function() end,
	GetGlobalConfigSection = function() return nil end,
	SetGlobalConfigSection = function() end,
})
_G.avatar = {IsAlive = function() return true end, GetId = function() return 1 end, IsExist = function() return true end}
_G.object = {
	IsUnit = function() return true end, IsPlayer = function() return true end,
	IsDead = function() return false end, GetHealthInfo = function() end, GetBuffs = function() return {} end,
	GetName = function() return {ws = "Hero"} end, IsExist = function() return true end,
	IsInCombat = function() return false end}
_G.group = {GetMembers = function() return {} end}
_G.unit = {GetQuality = function() end, GetRage = function() end, GetClass = function() return nil end}
_G.mainForm = {GetChildUnchecked = function() return boot.host end}
local function FIRE(event, params)
	for _, r in ipairs(regs) do if (r.e == event and r.f == nil) then r.h(params or {}) end end
end

--------------------------------------------------------------------------------
-- the windows load; the meter's builder breaks; Init.lua (last) runs setup
--------------------------------------------------------------------------------
boot.load{upto = "Scripts/window/fights.lua"}
local MDM = _G.MDM
local builds = 0
MDM.CreateMeterWindow = function() builds = builds + 1; error("no meter today") end
local success, reason = pcall(boot.load, {from = "Scripts/core/report.lua"})

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-56s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-56s = %s (want %s)", label, tostring(got), tostring(want))) end
end
print("== a setup that throws ==")
eq("the meter's builder was reached", builds, 1)
eq("the original error propagates", not success and tostring(reason):find("no meter today", 1, true) ~= nil, true)
eq("partial setup is not ready", MDM._ready, nil)

print("== and not run again ==")
local chatN, logN = #chat, #logged
FIRE("EVENT_AVATAR_CREATED")
eq("the next avatar-created event builds nothing", builds, 1)
eq("...and says nothing more", #chat .. "/" .. #logged, chatN .. "/" .. logN)

boot.done(checks, fails)
