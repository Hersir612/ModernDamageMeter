-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the EscSequenceManager discipline (Scripts/Esc.lua): RegisterEscSequence once
-- on READY, balanced Notify(true)/Notify(false) per push/pop, ack EVERY CLOSE, LIFO close order,
-- pre-READY arming, and ignoring a CLOSE meant for another addon. The engine rules are unforgiving
-- (a violation zombie-bans Esc until a FULL client restart), so the push/pop balance is verified
-- here rather than discovered in-game. Run from repo root:  luajit tests/core/test_esc.lua

_G.MDM = {}

local notifies = {}   -- { {on=bool, rank=n}, ... }  (engine NotifyEscSequence calls)
local registers = 0
local handlers = {}   -- event name -> fn

_G.userMods = {
	RegisterEscSequence = function(arg) registers = registers + 1; _G._lastRegArg = arg end,
	NotifyEscSequence = function(on, rank) notifies[#notifies + 1] = {on = on, rank = rank} end,
}
_G.common = {
	RegisterEventHandler = function(fn, name) handlers[name] = fn end,
	GetAddonSysName = function() return "UserAddon/MDM" end,
}
function safeCall(fn, ...)
	if (type(fn) ~= "function") then return nil end
	local ok, r = pcall(fn, ...); if (ok) then return r end
end
function chatSay() end

dofile("Scripts/Esc.lua")

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-42s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-42s = %s (want %s)", label, tostring(got), tostring(want))) end
end
local function lastNotify() return notifies[#notifies] or {} end

print("== registration on READY (exactly once) ==")
eq("subscribed READY", type(handlers["SCRIPT_ESCSEQUENCE_READY"]), "function")
eq("subscribed CLOSE", type(handlers["SCRIPT_ESCSEQUENCE_CLOSE"]), "function")
eq("subscribed ERROR", type(handlers["SCRIPT_ESCSEQUENCE_ERROR"]), "function")
-- a push BEFORE ready must not Notify yet (we are not registered)
MDM.EscPush(function() end)
eq("pre-READY push does not Notify", #notifies, 0)
handlers["SCRIPT_ESCSEQUENCE_READY"]()
eq("RegisterEscSequence called once", registers, 1)
eq("RegisterEscSequence arg is true", _G._lastRegArg, true)
eq("pre-READY push arms on READY (true)", lastNotify().on, true)
eq("  ...at rank 6", lastNotify().rank, 6)
-- a repeated READY must NOT re-register (that raises DOUBLE_REG -> zombie ban)
handlers["SCRIPT_ESCSEQUENCE_READY"]()
eq("repeated READY does not re-register", registers, 1)

print("== push arms; Esc CLOSE acks + pops LIFO ==")
local order = {}
MDM.EscPush(function() order[#order + 1] = "first" end)
eq("push 1 notifies true", lastNotify().on, true)
MDM.EscPush(function() order[#order + 1] = "second" end)
eq("push 2 notifies true", lastNotify().on, true)
handlers["SCRIPT_ESCSEQUENCE_CLOSE"]({addonName = "UserAddon/MDM", rank = 6})
eq("CLOSE acks Notify(false)", lastNotify().on, false)
eq("CLOSE ran LIFO topmost", order[#order], "second")
handlers["SCRIPT_ESCSEQUENCE_CLOSE"]({addonName = "UserAddon/MDM", rank = 6})
eq("second CLOSE ran 'first'", order[#order], "first")

print("== EscPop (non-Esc close) balances Notify ==")
local n0 = #notifies
local h3 = MDM.EscPush(function() end)
eq("push notifies true", lastNotify().on, true)
MDM.EscPop(h3)
eq("EscPop notifies false", lastNotify().on, false)
eq("two notifies (push+pop)", #notifies - n0, 2)
local n1 = #notifies
MDM.EscPop(h3); MDM.EscPop(nil)
eq("double / nil EscPop is a no-op", #notifies, n1)

print("== a CLOSE for ANOTHER addon is ignored ==")
local n2 = #notifies
handlers["SCRIPT_ESCSEQUENCE_CLOSE"]({addonName = "UserAddon/Other", rank = 6})
eq("foreign CLOSE: no Notify", #notifies, n2)

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
