-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the switch grid (right-click a bar): cells reflow to the width, the current
-- one shows bracketed, a click runs its handler and closes, Esc closes. The cascade menu has its
-- own test (test_cascade.lua). Run from repo root:  luajit tests/window/test_menu.lua

local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile("tests/locale_boot.lua")   -- L proxy + English catalog (window/Init read L at load)
dofile("Scripts/window/window.lua")
dofile("Scripts/window/menu.lua")

local MDM = _G.MDM

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-40s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-40s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- minimal mock DF
local mockDF = {}
function mockDF:CreatePanel()
	local p = {_shown = false}
	function p:SetPoint() end
	function p:SetBackgroundColor() end
	function p:SetSize(w, h) self._w, self._h = w, h end
	function p:Show() self._shown = true end
	function p:Hide() self._shown = false end
	return p
end
function mockDF:CreateButton(parent, cb)
	local b = {_cb = cb, _shown = false}
	function b:SetPoint() end
	function b:SetSize(w, h) self._w, self._h = w, h end
	function b:SetText(t) self._text = t end
	function b:GetText() return self._text end
	function b:Show() self._shown = true end
	function b:Hide() self._shown = false end
	return b
end
function mockDF:CreateLabel()
	local l = {_shown = false}
	function l:SetPoint() end
	function l:SetText(t) self._text = t end
	function l:GetText() return self._text end
	function l:Show() self._shown = true end
	function l:Hide() self._shown = false end
	return l
end
function mockDF:CreateBar() return {SetPoint = function() end, Show = function() end, Hide = function() end} end

--------------------------------------------------------------------------------
print("== switch grid: flat reflowing cells + checked bracket + cell click ==")
local swPicked = nil
local sw = MDM.CreateSwitchPopup(mockDF, nil, {name = "SW"})
sw:Open({
	{text = "Damage Done", checked = true, onClick = function() swPicked = "dd" end},
	{text = "DPS",         onClick = function() swPicked = "dps" end},
	{text = "Current",     checked = true, onClick = function() swPicked = "cur" end},
}, 300)
eq("switch visible", sw.visible, true)
eq("checked cell bracketed", sw.cells[1]:GetText(), "[Damage Done]")
eq("plain cell", sw.cells[2]:GetText(), "DPS")
eq("third cell bracketed", sw.cells[3]:GetText(), "[Current]")
eq("unused cell hidden", sw.cells[4]._shown, false)
sw:ClickCell(2)   -- click "DPS"
eq("cell handler ran", swPicked, "dps")
eq("cell click closes", sw.visible, false)

--------------------------------------------------------------------------------
print("== dynamic width: long labels don't clip ==")
-- the switch grid drops to ONE column when a cell label is too wide to tile
local longCell = {{text = string.rep("W", 40), onClick = function() end}, {text = "DPS", onClick = function() end}}
sw:Open(longCell, 300)
eq("long-label switch cell ~ full width (1 column)", sw.cells[1]._w > 250, true)
sw:Open({{text = "DPS", onClick = function() end}, {text = "HPS", onClick = function() end}}, 300)
eq("short-label switch cell tiles (< half-ish)", sw.cells[1]._w < 160, true)

--------------------------------------------------------------------------------
print("== Esc closes the switch ==")
-- the real Esc owner is Scripts/Esc.lua; stub it here to capture the close callback Open pushes
local escCb
MDM.EscPush = function(fn) escCb = fn; return {} end
MDM.EscPop = function() end
sw:Open({{text = "X", onClick = function() end}}, 300)
eq("switch pushed an Esc handle", type(escCb), "function")
escCb()
eq("Esc closed the switch", sw.visible, false)
MDM.EscPush, MDM.EscPop = nil, nil

print(string.format("%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
