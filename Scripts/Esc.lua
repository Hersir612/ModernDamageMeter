-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/Esc.lua — the addon's single EscSequenceManager owner, so the
-- Esc key closes the click-opened breakdown window. Ported from the months-proven AceGUI-Allods
-- backend Esc logic. The engine rules are unforgiving — EACH violation can zombie-ban the addon's
-- Esc until a FULL client restart (a reload does NOT clear it):
--   * RegisterEscSequence(true) takes EXACTLY 1 arg, ONCE per session, on the READY event;
--   * every CLOSE for our addon MUST be answered with NotifyEscSequence(false, rank);
--   * <= 5 armed escapes at any time; no double-register.
-- MDM.EscPush(fn)/MDM.EscPop(handle): a LIFO close-callback stack — one Notify(true) per push, one
-- Notify(false) per pop/CLOSE (balanced). Anything pushed before READY arms on READY. The close
-- callback runs on the Esc path (the CLOSE handler ALREADY popped the stack entry — do NOT EscPop
-- from inside it); non-Esc close paths (re-click, reset) call EscPop(handle) themselves.

local MDM = _G.MDM

local ESC_RANK = 6   -- ESCAPE_SEQUENCE_RANK_POPUP_MENU

local escReady, escRegistered = false, false
local escStack = {}   -- { fn = closeCb, rank = n, armed = bool } (LIFO)

local function escArmPending()
	if (not (escReady and escRegistered)) then return end
	for i = 1, #escStack do
		local e = escStack[i]
		if (not e.armed) then e.armed = true; pcall(userMods.NotifyEscSequence, true, e.rank) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
end

local function escOnReady()
	escReady = true
	if (escRegistered) then return end   -- a repeated READY: re-registering raises DOUBLE_REG
	escRegistered = true
	pcall(userMods.RegisterEscSequence, true) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	escArmPending()
end

local function escOnClose(params)
	if (not params) then return end
	local ours = safeCall(common.GetAddonSysName)
	if (params.addonName and ours and params.addonName ~= ours) then return end   -- not our close
	local rank = params.rank or ESC_RANK
	pcall(userMods.NotifyEscSequence, false, rank) -- luacheck: read globals pcall (docs/lua-exceptions.md#1; rule 2: acknowledge EVERY close for our addon)
	for i = #escStack, 1, -1 do                       -- pop the topmost entry of this rank, run its cb
		if (escStack[i].rank == rank) then
			local e = table.remove(escStack, i)
			if (e.fn) then safeCall(e.fn) end
			return
		end
	end
end

local ESC_ERROR_NAMES = {
	[0] = "REG", [1] = "UNREG", [2] = "DOUBLE_REG", [3] = "NOTIFY_NOREG",
	[4] = "NOTIFY_RANK", [5] = "NOTIFY_LIMIT", [6] = "NOTIFY_RELEASE", [7] = "ZOMBIE",
}
local function escOnError(params)
	if (not params) then return end   -- surfaces which rule was violated (invaluable in-game)
	safeCall(chatSay, "[esc] error: " .. (ESC_ERROR_NAMES[params.reason] or ("?/" .. tostring(params.reason))))
end

-- Push a close callback for a freshly shown window; returns an opaque handle for EscPop on the
-- non-Esc close paths. A nil handle is a safe no-op in EscPop.
function MDM.EscPush(fn, rank)
	if (type(fn) ~= "function") then return nil end
	local e = { fn = fn, rank = rank or ESC_RANK, armed = false }
	escStack[#escStack + 1] = e
	if (escReady and escRegistered) then
		e.armed = true
		pcall(userMods.NotifyEscSequence, true, e.rank) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
	return e
end

function MDM.EscPop(handle)
	if (not handle) then return end
	for i = #escStack, 1, -1 do
		if (escStack[i] == handle) then
			table.remove(escStack, i)
			if (handle.armed) then pcall(userMods.NotifyEscSequence, false, handle.rank) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
			return
		end
	end
end

-- register the Esc-manager events at module load: SCRIPT_ESCSEQUENCE_READY fires early (before
-- setup runs), so a late registration would miss it and Esc-close would never arm.
safeCall(common.RegisterEventHandler, escOnReady, "SCRIPT_ESCSEQUENCE_READY")
safeCall(common.RegisterEventHandler, escOnClose, "SCRIPT_ESCSEQUENCE_CLOSE")
safeCall(common.RegisterEventHandler, escOnError, "SCRIPT_ESCSEQUENCE_ERROR")
