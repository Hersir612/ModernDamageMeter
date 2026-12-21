-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the options window: declarative toggle/stepper controls flow through
-- get/set, steppers clamp to min/max, captions reflect values, Close hides.
-- Run from repo root:  luajit tests/window/test_options.lua

local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile("tests/locale_boot.lua")   -- L proxy + English catalog (window/Init read L at load)
dofile("Scripts/window/window.lua")   -- loads before options.lua in the addon too (MDM.EscArm)
dofile("Scripts/window/options.lua")

local MDM = _G.MDM

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-40s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-40s = %s (want %s)", label, tostring(got), tostring(want))) end
end

local mockDF = {}
function mockDF:CreatePanel()
	local p = {_shown = false}
	function p:SetPoint() end
	function p:SetBackgroundColor() end
	function p:Show() self._shown = true end
	function p:Hide() self._shown = false end
	return p
end
function mockDF:CreateButton(parent, cb, w, h)
	local b = {_cb = cb, _w = w, _h = h}
	function b:SetPoint(...) self._pt = {...} end
	function b:SetText(t) self._text = t end
	function b:GetText() return self._text end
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

--------------------------------------------------------------------------------
local state = {rank = true, reportN = 5}
local win = MDM.CreateOptionsWindow(mockDF, nil, {
	name = "Opt", width = 250,
	controls = {
		{key = "rank",    label = "Rank numbers", kind = "toggle"},
		{key = "reportN", label = "Report top-N", kind = "stepper", min = 1, max = 10},
	},
	get = function(k) return state[k] end,
	set = function(k, v) state[k] = v end,
})

print("== open + captions ==")
win:Open()
eq("visible", win.visible, true)
eq("toggle caption (on)", win._rows[1].btn:GetText(), "[x] Rank numbers")
eq("stepper caption", win._rows[2].label:GetText(), "Report top-N: 5")

print("== the title row drags the window ==")
-- a captionless button over the title (Init wires it to LibDnD); it must end above the first
-- control (y = -24), or it would swallow that control's clicks
local dh = win.dragHandle
eq("drag handle exists", type(dh), "table")
eq("drag handle carries no caption", dh and dh._text, nil)
eq("drag handle at the panel's top", dh and dh._pt and dh._pt[5], -2)
eq("drag handle ends above the first row", dh and (-dh._pt[5] + dh._h <= -win._rows[1].btn._pt[5]), true)

print("== toggle flips ==")
win._rows[1].btn._cb()
eq("value flipped", state.rank, false)
eq("caption follows", win._rows[1].btn:GetText(), "[  ] Rank numbers")
win._rows[1].btn._cb()
eq("flips back", state.rank, true)

print("== stepper bumps + clamps ==")
win._rows[2].plus._cb()
eq("plus bumps", state.reportN, 6)
win._rows[2].minus._cb(); win._rows[2].minus._cb()
eq("minus bumps", state.reportN, 4)
for _ = 1, 20 do win._rows[2].plus._cb() end
eq("clamped at max", state.reportN, 10)
for _ = 1, 20 do win._rows[2].minus._cb() end
eq("clamped at min", state.reportN, 1)
eq("caption tracks", win._rows[2].label:GetText(), "Report top-N: 1")

print("== close ==")
win.closeBtn._cb()
eq("hidden", win.visible, false)
eq("panel hidden", win.panel._shown, false)

print("== Esc closes it too, and the push/pop stays balanced ==")
-- the real Esc owner is Scripts/Esc.lua; stub it here to capture what the window pushes.
-- Balance matters more than the close itself: an extra Notify(false) zombie-bans the addon's
-- Esc until a full client restart.
local escCb, pushes, pops
escCb, pushes, pops = nil, 0, 0
MDM.EscPush = function(fn) pushes = pushes + 1; escCb = fn; return {} end
MDM.EscPop = function(h) if (h) then pops = pops + 1 end end

win:Open()
eq("options pushed an Esc handle", type(escCb), "function")
escCb()                                  -- the Esc CLOSE event (it already popped the stack entry)
eq("Esc closed the options window", win.visible, false)
eq("Esc path did NOT pop again", pops, 0)

win:Open()
win.closeBtn._cb()                       -- the non-Esc close path pops itself
eq("button close popped once", pops, 1)
eq("one push per open", pushes, 2)
MDM.EscPush, MDM.EscPop = nil, nil

print(string.format("%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
