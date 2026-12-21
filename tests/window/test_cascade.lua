-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the cascade menu (the header buttons' menus): two levels, the second built
-- when the cursor gets to its row; inert lines; where it opens at each edge of the screen; one Esc
-- entry for both levels; closing when the cursor has left, whatever order the client reports it in.
-- Run from repo root:  luajit tests/window/test_cascade.lua

local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile("tests/locale_boot.lua")
dofile("Scripts/window/window.lua")
dofile("Scripts/window/menu.lua")

local MDM = _G.MDM

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-52s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-52s = %s (want %s)", label, tostring(got), tostring(want))) end
end

local created = 0
local mockDF = {}
function mockDF:CreatePanel()
	created = created + 1
	local p = {_shown = true}
	function p:SetPoint(_, x, y) self._x, self._y = x, y end
	function p:SetBackgroundColor() end
	function p:SetSize(w, h) self._w, self._h = w, h end
	function p:Show() self._shown = true end
	function p:Hide() self._shown = false end
	return p
end
function mockDF:CreateButton(_, cb)
	created = created + 1
	local b = {_cb = cb, _shown = true}
	function b:SetPoint() end
	function b:SetSize(w, h) self._w, self._h = w, h end
	function b:SetText(t) self._text = t end
	function b:SetScript(name, fn) self["_on" .. name] = fn end
	function b:Show() self._shown = true end
	function b:Hide() self._shown = false end
	return b
end

-- the Esc stack and the delayed calls, as the menu sees them
local escStack = {}
MDM.EscPush = function(fn) escStack[#escStack + 1] = fn; return fn end
MDM.EscPop = function(h)
	for i = #escStack, 1, -1 do
		if (escStack[i] == h) then table.remove(escStack, i) end
	end
end
local waits = {}
local function runWaits()
	local due = waits
	waits = {}
	for _, fn in ipairs(due) do fn() end
end

local screenW, screenH = 1000, 600
local m = MDM.CreateCascadeMenu(mockDF, nil, {
	rows = 6, subRows = 4,
	screen = function() return screenW, screenH end,
	delay = function(_, fn) waits[#waits + 1] = fn; return true end,
})
local L1, L2 = m.levels[1], m.levels[2]

--------------------------------------------------------------------------------
print("== closed: nothing on screen ==")
eq("level 1 hidden", L1.panel._shown, false)
eq("level 2 hidden", L2.panel._shown, false)
eq("not visible", m.visible, false)

--------------------------------------------------------------------------------
print("== open: entries, a header, a plain line, a gap, a checked one ==")
local picked, subBuilt = nil, 0
local function items()
	return {
		{label = "Group", header = true},
		{label = "Damage", checked = true, onClick = function() picked = "damage" end,
			sub = {{label = "Done", onClick = function() picked = "done" end}, {label = "DPS", onClick = function() picked = "dps" end}}},
		{label = "Fight", preview = true, onClick = function() picked = "fight" end,
			sub = function() subBuilt = subBuilt + 1; return {{label = "Enemy: Boss", text = true}, {label = "Time: 1:00", text = true}} end},
		{divider = true},
		{label = "Tools", sub = {{label = "Options", onClick = function() picked = "options" end}}},
		{label = "just a line", text = true},
	}
end
local owner = {}
m:Open(items(), {x = 100, y = 50, w = 60, h = 20}, owner)
eq("visible", m.visible, true)
eq("level 1 shown", L1.panel._shown, true)
eq("level 2 not yet", L2.panel._shown, false)
eq("header text", L1.rows[1]._text, "- Group -")
eq("checked entry with a submenu", L1.rows[2]._text, "[Damage] >")
eq("a preview carries no mark", L1.rows[3]._text, "Fight")
eq("a gap is an empty row", L1.rows[4]._text, "")
eq("unchecked entry with a submenu", L1.rows[5]._text, "Tools >")
eq("plain line as written", L1.rows[6]._text, "just a line")
eq("opens under the button", L1.panel._y, -70)
eq("...at its left edge", L1.panel._x, 100)
eq("one Esc entry", #escStack, 1)
eq("a function submenu is not built until the cursor gets there", subBuilt, 0)

--------------------------------------------------------------------------------
print("== the second level follows the cursor ==")
m:HoverRow(1, 2, true)
eq("hover an entry with a submenu: level 2", L2.panel._shown, true)
eq("its rows", L2.rows[1]._text .. "," .. L2.rows[2]._text, "Done,DPS")
eq("unused rows hidden", L2.rows[3]._shown, false)
eq("to the right of the list", L2.panel._x, L1.x + L1.w)
eq("level with its row", L2.panel._y, -(L1.y + 19))
m:HoverRow(1, 2, false); m:HoverRow(1, 3, true)
eq("another row: its submenu, built now", subBuilt, 1)
eq("...the lines about the entry", L2.rows[1]._text, "Enemy: Boss")
m:HoverRow(1, 3, true)
eq("the same row again does not rebuild it", subBuilt, 1)
eq("still one Esc entry with both levels up", #escStack, 1)
m:ClickRow(2, 1)
eq("a plain line does nothing", m.visible and picked, nil)
m:HoverRow(1, 3, false); m:HoverRow(1, 6, true)
eq("a row with nothing under it closes level 2", L2.panel._shown, false)
m:HoverRow(1, 6, false)

--------------------------------------------------------------------------------
print("== clicks ==")
m:ClickRow(1, 1)
eq("a header keeps the menu", m.visible and picked, nil)
m:ClickRow(1, 5)
eq("a click opens a submenu too (no hover needed)", L2.panel._shown and L2.rows[1]._text, "Options")
m:ClickRow(1, 5)
eq("...and closes it", L2.panel._shown, false)
m:ClickRow(1, 5); m:ClickRow(2, 1)
eq("an entry of level 2 runs", picked, "options")
eq("...and the whole menu closes", m.visible or L1.panel._shown or L2.panel._shown, false)
eq("the Esc entry is popped", #escStack, 0)
m:Open(items(), {x = 100, y = 50, h = 20}, owner)
m:ClickRow(1, 2)
eq("an entry that also has a submenu runs on a click", picked, "damage")
eq("...and closes", m.visible, false)

print("== keepOpen: a two-click entry re-captions itself ==")
local armed = false
m:Open({{label = "Reset all", keepOpen = true, onClick = function(it)
	if (armed) then picked = "reset"; m:Close() else armed = true; it.label = "Sure?" end
end}}, {x = 0, y = 0, h = 20}, owner)
m:ClickRow(1, 1)
eq("first click: still open", m.visible, true)
eq("...with the new caption", L1.rows[1]._text, "Sure?")
m:ClickRow(1, 1)
eq("second click: done and closed", picked == "reset" and m.visible, false)

--------------------------------------------------------------------------------
print("== Toggle: the owner's own click closes, another button's replaces ==")
local other = {}
m:Toggle(owner, items(), {x = 100, y = 50, h = 20})
eq("opened for the owner", m:IsOpenFor(owner), true)
m:Toggle(other, {{label = "X", onClick = function() end}}, {x = 300, y = 50, h = 20})
eq("another button: its menu instead", m:IsOpenFor(other) and L1.rows[1]._text, "X")
eq("...moved to it", L1.panel._x, 300)
eq("...rows of the longer menu hidden", L1.rows[2]._shown, false)
eq("...still one Esc entry", #escStack, 1)
m:Toggle(other, {}, {})
eq("its own click closes", m.visible, false)

--------------------------------------------------------------------------------
print("== Esc ==")
m:Open(items(), {x = 100, y = 50, h = 20}, owner)
m:HoverRow(1, 2, true)
local esc = table.remove(escStack)   -- the CLOSE handler pops the entry, then calls it
esc()
eq("Esc closes both levels", m.visible or L1.panel._shown or L2.panel._shown, false)
eq("...without popping again", #escStack, 0)

--------------------------------------------------------------------------------
print("== more items than rows ==")
local long = {}
for i = 1, 9 do long[i] = {label = "item " .. i, onClick = function() picked = i end} end
m:Open(long, {x = 0, y = 0, h = 20}, owner)
eq("five entries shown", L1.rows[5]._text, "item 5")
eq("the last row says how many are left out", L1.rows[6]._text, string.format(L.MENU_MORE_N, 4))
m:ClickRow(1, 6)
eq("...and is not an entry", m.visible, true)
m:ClickRow(1, 5)
eq("the entries above it still are", picked, 5)

--------------------------------------------------------------------------------
print("== the edges of the screen ==")
local function open(x, y) m:Open(items(), {x = x, y = y, w = 60, h = 20}, owner) end
open(980, 50)
eq("right edge: pushed back inside", L1.panel._x, screenW - L1.w)
m:HoverRow(1, 2, true)
eq("...and level 2 goes to the left of the list", L2.panel._x, L1.x - L2.w)
m:Close()
open(100, 560)
eq("bottom edge: over the button", L1.panel._y, -(560 - L1.h))
m:HoverRow(1, 5, true)
eq("...level 2 stays on screen", -L2.panel._y + L2.h <= screenH, true)
m:Close()
open(-30, 5)
eq("left edge: not off screen", L1.panel._x, 0)
m:Close()
screenH = 100   -- a screen shorter than the menu
open(100, 50)
eq("no room either way: the top of the screen", L1.panel._y, 0)
m:Close()
screenH = 600

--------------------------------------------------------------------------------
print("== the cursor leaves: closes after the wait, in either order of the reports ==")
runWaits()   -- the waits the sections above left behind: all of them stale by now
eq("stale waits closed nothing", m.visible, false)
open(100, 50)
m:Hover(owner, true)
m:Hover(owner, false)
eq("left the button: a wait is running", #waits, 1)
m:HoverRow(1, 2, true)   -- ...and arrived on a row before it ran out
runWaits()
eq("arrived on a row in time: stays", m.visible, true)
-- row 2 -> row 5, the client saying "entered 5" BEFORE "left 2"
m:HoverRow(1, 5, true); m:HoverRow(1, 2, false)
eq("enter before leave: no wait at all", #waits, 0)
-- row 5 -> row 2, "left 5" first
m:HoverRow(1, 5, false); m:HoverRow(1, 2, true)
runWaits()
eq("leave before enter: stays", m.visible, true)
-- onto level 2 and around it
m:HoverRow(1, 2, false); m:HoverRow(2, 1, true)
runWaits()
eq("on level 2: stays", m.visible and L2.panel._shown, true)
m:HoverRow(2, 1, false)
m:HoverRow(2, 2, true); m:HoverRow(2, 2, false)
eq("two leaves in a row: two waits", #waits, 2)
local first = table.remove(waits, 1)
first()
eq("the first of them does not close (a later one is running)", m.visible, true)
runWaits()
eq("the last one does", m.visible, false)
eq("...and the Esc entry is popped", #escStack, 0)
-- a wait left over from a closed menu must not close the next one
open(100, 50)
m:HoverRow(1, 1, true); m:HoverRow(1, 1, false)
m:Close()
open(100, 50)
m:HoverRow(1, 1, true)
runWaits()
eq("a stale wait does not close a menu opened since", m.visible, true)
m:Close()

print("== no delayed calls on the client: the menu just stays ==")
local m2 = MDM.CreateCascadeMenu(mockDF, nil, {rows = 3, subRows = 2, delay = function() return false end})
m2:Open({{label = "A", onClick = function() end}}, {x = 0, y = 0, h = 20}, owner)
m2:HoverRow(1, 1, true); m2:HoverRow(1, 1, false)
eq("stays open", m2.visible, true)
m2:Close()

--------------------------------------------------------------------------------
print("== opening again makes no widgets ==")
local before = created
open(100, 50); m:HoverRow(1, 2, true); m:Close()
open(100, 50); m:HoverRow(1, 3, true); m:Close()
eq("widgets created by two more opens", created - before, 0)

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
