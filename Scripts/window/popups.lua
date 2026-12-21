-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/popups.lua — the meter's popups: where a header button's menu
-- hangs, closing whatever popup is up, and the switch grid a right click on a bar opens (the modes
-- face and the fights face).

local MDM = _G.MDM

local meterBox = MDM.Drag.meterBox
local activeCombat = MDM.Selection.activeCombat

-- The header buttons' menus hang from their buttons, at the meter's CURRENT place (see meterBox)
local function headerAnchor(key)
	local box = MDM.window:HeaderBox(key)
	local x, y = meterBox()
	if (not (box and x)) then return {x = 0, y = 0, h = 0} end
	return {x = x + box.x, y = y + box.y, w = box.w, h = box.h}
end
local function closePopups()
	if (MDM.menu and MDM.menu.visible) then MDM.menu:Close() end
	if (MDM.switch and MDM.switch.visible) then MDM.switch:Close() end
end

-- the Details! "switch" grid (right-click a bar): a flat list of cells, reflowed by the switch popup
-- to fit the meter width and overlaid on the meter body. Rebuilt on every open so the checked cell
-- tracks the current view. Full mode names (the grid wraps; clearer than shorts). Two faces: the
-- modes (with Current, Overall and a way to the fights), and the fights themselves (Details!
-- Shift+right-click) — every fight of the history, held by reference like the menu's rows.
local openSwitchGrid
local function buildSwitchItems()
	local w = MDM.window
	local items = {}
	local function add(text, checked, onClick) items[#items + 1] = {text = text, checked = checked, onClick = onClick} end
	local function mode(attr, sub)
		local m = MDM.MODES[attr] and MDM.MODES[attr][sub]
		if (m) then add(m.name, (w.attribute == attr and w.sub == sub),
			function() MDM.Actions.setMode(attr, sub) end) end
	end
	for sub = 1, #MDM.MODES[1] do mode(1, sub) end
	for sub = 1, #MDM.MODES[2] do mode(2, sub) end
	mode(4, 5)   -- Deaths (MODES[4] is keyed at [5], not contiguous)
	-- segments
	activeCombat()   -- a pinned fight that is gone becomes "current" before the marks are read
	local kind = MDM._seg.kind
	add(L.SEG_CURRENT, kind == "current", function() MDM.Actions.selectSegment("current") end)
	add(L.SEG_OVERALL, kind == "overall", function() MDM.Actions.selectSegment("overall") end)
	add(L.GRID_SEGMENTS, kind == "fight", function() openSwitchGrid("segments") end)
	return items
end
local function buildSegmentGridItems()
	local items = {}
	local function add(text, checked, onClick) items[#items + 1] = {text = text, checked = checked, onClick = onClick} end
	activeCombat()
	local kind, pinned = MDM._seg.kind, MDM._seg.combat
	add(L.GRID_MODES, false, function() openSwitchGrid("modes") end)
	add(L.SEG_CURRENT, kind == "current", function() MDM.Actions.selectSegment("current") end)
	local segs = MDM.parser and MDM.parser:GetSegments()
	for i = 1, segs and segs:GetSegmentCount() or 0 do
		local c = segs:GetSegment(i)
		add(MDM.FightLabel(c, i), kind == "fight" and pinned == c, function() MDM.Actions.selectSegment("fight", c) end)
	end
	add(L.SEG_OVERALL, kind == "overall", function() MDM.Actions.selectSegment("overall") end)
	return items
end
-- lay the grid over the meter's rows (its real posX/posY, below the buttons and the header)
openSwitchGrid = function(face)
	if (not (MDM.switch and MDM.window)) then return end
	if (MDM.menu and MDM.menu.visible) then MDM.menu:Close() end
	local top = MDM.window.rowTop or 22
	local x, y = meterBox()
	if (x) then
		MDM.switch.panel:SetPoint("topleft", x, -(y + top))
	else
		MDM.switch.panel:SetPoint("topleft", MDM.window.panel, "topleft", 0, -top)
	end
	MDM.switch:Open((face == "segments") and buildSegmentGridItems() or buildSwitchItems(), MDM.window.width or 300)
end

MDM.Popups = {headerAnchor = headerAnchor, closePopups = closePopups, openSwitchGrid = openSwitchGrid}
