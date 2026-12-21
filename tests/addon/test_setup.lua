-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: tests/addon/test_setup.lua — a setup that fails says so. The whole addon is
-- loaded in the manifest's order on the real DetailsFramework-Allods, with the meter's builder made
-- to throw: the error used to vanish into safeCall and leave the addon half built and silent. Now
-- one line goes to mods.txt (common.LogInfo) and one to the chat, and setup is not run again on the
-- next EVENT_AVATAR_CREATED (it was marked ready before building, on purpose).
-- Run from repo root: luajit tests/addon/test_setup.lua

local boot = require("tests.boot")
boot.ui()   -- the lib + its widget mock (vendored by scripts/vendor-df.sh)

--------------------------------------------------------------------------------
-- the engine, as little of it as setup reaches before the meter is built
--------------------------------------------------------------------------------
local regs, logged, chat = {}, {}, {}
local function fill(into, from) for k, v in pairs(from) do if (into[k] == nil) then into[k] = v end end end
fill(_G.common, {
	RegisterEventHandler = function(handler, event, filter) regs[#regs + 1] = {h = handler, e = event, f = filter} end,
	UnRegisterEventHandler = function() end,
	GetAbsTimeMs = function() return 5000 end,
	GetAddonName = function() return "MDM" end,
	DelayedCall = function() return 1 end,
	LogInfo = function(filter, text) logged[#logged + 1] = tostring(filter) .. "|" .. tostring(text) end,
})
fill(_G.userMods, {
	SendSelfChatMessage = function(ws) chat[#chat + 1] = (type(ws) == "table") and ws.ws or tostring(ws) end,
	GetAvatarConfigSection = function() return nil end,
	SetAvatarConfigSection = function() end,
	GetGlobalConfigSection = function() return nil end,
	SetGlobalConfigSection = function() end,
})
_G.avatar = {GetId = function() return 1 end, IsExist = function() return true end}
_G.object = {GetName = function() return {ws = "Hero"} end, IsExist = function() return true end,
	IsInCombat = function() return false end}
_G.group = {GetMembers = function() return {} end}
_G.unit = {GetClass = function() return nil end}
_G.mainForm = {GetChildChecked = function() return boot.host end}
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
boot.load{from = "Scripts/core/report.lua"}

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-56s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-56s = %s (want %s)", label, tostring(got), tostring(want))) end
end
local function has(list, text)
	for _, l in ipairs(list) do if (l:find(text, 1, true)) then return l end end
end

print("== a setup that throws ==")
eq("the meter's builder was reached", builds, 1)
eq("the error is kept", (MDM._setupError or ""):find("no meter today", 1, true) ~= nil, true)
local line = has(logged, "[MDM] setup failed:")
eq("one line in mods.txt (LogInfo, filter common)", line ~= nil and line:sub(1, 7), "common|")
eq("...naming the error", line ~= nil and line:find("no meter today", 1, true) ~= nil, true)
local said = has(chat, L.SETUP_FAILED:match("^[^%%]*"))
eq("one line in the chat, in the locale's words", said ~= nil, true)
eq("...naming the error", said ~= nil and said:find("no meter today", 1, true) ~= nil, true)
eq("marked ready before it built anything", MDM._ready, true)

print("== and not run again ==")
local chatN, logN = #chat, #logged
FIRE("EVENT_AVATAR_CREATED")
eq("the next avatar-created event builds nothing", builds, 1)
eq("...and says nothing more", #chat .. "/" .. #logged, chatN .. "/" .. logN)

boot.done(checks, fails)
