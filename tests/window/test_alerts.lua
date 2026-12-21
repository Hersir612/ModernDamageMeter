-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the on-screen death alerts: at most three, newest on top, each living five
-- seconds, centred on the screen width given at show time, hidden entirely when empty.
-- Run from repo root: luajit tests/window/test_alerts.lua

dofile("Scripts/classes/Core.lua")
dofile("Scripts/window/alerts.lua")
local MDM = _G.MDM

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-40s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-40s = %s (want %s)", label, tostring(got), tostring(want))) end
end

local function widget()
	local w = {_shown = true}
	function w:SetPoint(p, x, y) self._p, self._x, self._y = p, x, y end
	function w:SetBackgroundColor() end
	function w:SetText(t) self._text = t end
	function w:GetText() return self._text end
	function w:Show() self._shown = true end
	function w:Hide() self._shown = false end
	return w
end
local mockDF = {}
function mockDF:CreatePanel() return widget() end
function mockDF:CreateLabel() return widget() end

local a = MDM.CreateDeathAlerts(mockDF, nil, {width = 400})
eq("hidden at start", a.panel._shown, false)
a:Push("one", 0, 1600)
eq("shown on the first alert", a.panel._shown, true)
eq("centred on the screen", a.panel._x, 600)
eq("first slot", a.slots[1].label:GetText(), "one")
eq("second slot empty", a.slots[2].bg._shown, false)
a:Push("two", 1000)
a:Push("three", 2000)
a:Push("four", 3000)
eq("newest on top", a.slots[1].label:GetText(), "four")
eq("the oldest was pushed out", a.slots[3].label:GetText(), "two")
eq("three at most", #a.items, 3)
eq("a push without a width keeps the place", a.panel._x, 600)
a:Tick(6500)
eq("'two' aged out at 6 s", #a.items, 2)
a:Tick(8000)
eq("all gone", #a.items, 0)
eq("the container hides when empty", a.panel._shown, false)
eq("tick with nothing to drop reports no change", a:Tick(9000), false)

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
