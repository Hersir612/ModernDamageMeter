-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/keys.lua
-- Which modifier keys were held on a click. A reaction's params carry kbFlags (the KBF_...
-- keyboard flags), but the KBF_* globals are NOT exposed in the addon sandbox: they read nil while
-- Shift sets kbFlags = 1. So the bits are kept here — Shift is known from the live client, Ctrl and
-- Alt stay unknown (nil, never held) until `/mdm probe keys` has told what they are.

local MDM = _G.MDM

---@type table<string, number?>
-- plain reads: client 18.0 puts a client global into _G on its first read, so rawget sees nil until then (rawget left ctrl/alt nil and shift at its fallback)
MDM.KBF = {
	shift = KBF_SHIFT or 0x1,
	ctrl = KBF_CTRL,
	alt = KBF_ALT,
}

local function held(flags, mask)
	return (mask ~= nil and mask ~= 0 and bit.band(flags, mask) ~= 0) and true or false
end

-- shift, ctrl, alt — three booleans; all false when the reaction carries no flags
function MDM.ModsOf(params)
	local flags = params and params.kbFlags
	if (type(flags) ~= "number" or type(bit) ~= "table") then return false, false, false end
	local k = MDM.KBF
	return held(flags, k.shift), held(flags, k.ctrl), held(flags, k.alt)
end
