-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/drag.lua — the windows on screen: dragging them by their
-- handles (LibDnD), the lock that stops it, where a window really is (the engine's placement, not
-- the wrapper's anchor: LibDnD moves the real widget), whether LibDnD keeps a place for one, and the
-- draw order of the panels over the scroll containers.

local MDM = _G.MDM

local saveView = MDM.Selection.saveView

-- window lock (Details! lock button): disable LibDnD on BOTH windows so they can't be dragged.
-- The drag handles are stored on MDM in setup(); persisted with the view above.
---@type userdata[]
MDM._dragHandles = {}
-- make a button of a window drag that window. A window can have several such handles (the header
-- strip, the free stretch of the button row): LibDnD keys a handle by the handle itself and the
-- saved place by the window, so they all move — and remember — the same thing.
local function wireDrag(panel, handle)
	local panelReal = panel and panel.GetReal and panel:GetReal()
	local handleReal = handle and handle.GetReal and handle:GetReal()
	if (not (rawget(_G, "DnD") and panelReal and handleReal)) then return end
	DnD.Init(panelReal, handleReal, true, false)
	MDM._dragHandles[#MDM._dragHandles + 1] = handleReal   -- for the lock button (DnD.Enable on/off)
end
local function lockCaption() return MDM._locked and L.BTN_UNLOCK or L.BTN_LOCK end
local function applyLock()
	if (not rawget(_G, "DnD")) then return end
	local enable = not (MDM._locked and true or false)   -- dragging enabled == not locked
	for _, handle in ipairs(MDM._dragHandles) do
		DnD.Enable(handle, enable)
	end
	if (MDM._meterResizeGrip) then DnD.Enable(MDM._meterResizeGrip, enable) end
end
local function toggleLock()
	MDM._locked = not (MDM._locked and true or false)
	applyLock()
	if (MDM.window and MDM.window.SetLockCaption) then MDM.window:SetLockCaption(lockCaption(), MDM._locked) end
	saveView()
end

-- The meter's CURRENT on-screen box (posX, posY, sizeX, sizeY), or nil when it isn't materialised
-- (headless, or before DF.Backend:Open).
--
-- Why popups can't just anchor to the meter panel: DF resolves a SetPoint graph ONCE, when the
-- widget materialises (anchor.lua -> FlushPlacement), and Show() on an already-materialised panel
-- does not re-resolve it. LibDnD, meanwhile, moves a window by writing SetPlacementPlain straight
-- onto the REAL widget — the wrapper's anchor never learns the new position. So a menu anchored
-- "to the right of the meter" kept opening where the meter STARTED, which includes right after
-- login: LibDnD restores the saved position after the panel is already materialised at (40,-220).
-- Read the real box at open time instead (the switch grid always did this; menu/options did not).
local function panelBox(panel)
	local pr = panel and panel.GetReal and panel:GetReal()
	local pp = pr and pr.GetPlacementPlain and pr:GetPlacementPlain()
	if (not pp) then return nil end
	return (pp.posX or 0), (pp.posY or 0), (pp.sizeX or 0), (pp.sizeY or 0)
end
local function meterBox() return panelBox(MDM.window and MDM.window.panel) end
-- LibDnD writes "DnD:<widget tree path>" on a drop and restores it at DnD.Init.
local function savedPlace(panel)
	local real = panel and panel.GetReal and panel:GetReal()
	local dnd, getCfg = rawget(_G, "DnD"), rawget(_G, "GetConfig")
	if (not (real and dnd and dnd.GetWidgetTreePath and getCfg)) then return nil end
	return getCfg("DnD:" .. dnd.GetWidgetTreePath(real))
end
local function dndPlaced(panel) return savedPlace(panel) ~= nil end

-- A new option can make the window taller than it was when the player placed it.
-- Clamp only the displayed position. A larger screen can use the original drop again.
local function placeOptions(panel)
	local px, py, w, h = panelBox(panel)
	if (not px or not py) then return end
	local sc = common.GetPosConverterParams and common.GetPosConverterParams()
	local sw, sh = sc and sc.fullVirtualSizeX, sc and sc.fullVirtualSizeY
	local saved = savedPlace(panel)
	local x, y
	if (saved) then
		x, y = saved.posX or px, saved.posY or py
	else
		local mx, my, _, mh = meterBox()
		if (not mx) then return end
		x, y = mx, my + mh + 4
		if (sh and y + h > sh and my >= h + 4) then y = my - h - 4 end
	end
	if (sw) then x = math.max(0, math.min(x, sw - w)) end
	if (sh) then y = math.max(0, math.min(y, sh - h)) end
	if (not saved) then
		panel:SetPoint("topleft", x, -y)
	elseif (x ~= px or y ~= py) then
		-- As with a drag, the wrapper's cached anchor may be stale.
		panel:GetReal():SetPlacementPlain({posX = x, posY = y, sizeX = w, sizeY = h})
	end
end

-- Follow the meter until the player gives the secondary window its own position.
-- LibDnD may have moved or resized the meter since the last time this window opened.
local function placeBesideMeter(win)
	local x, y, w = meterBox()
	if (not x or dndPlaced(win.panel)) then return end
	local left = x + w + 4
	local sc = common.GetPosConverterParams and common.GetPosConverterParams()
	if (sc and sc.fullVirtualSizeX and left + win.width > sc.fullVirtualSizeX and x >= win.width + 4) then
		left = x - win.width - 4
	end
	win.panel:SetPoint("topleft", left, -y)
end

-- raise an opened panel's draw priority above the meter's scroll container (DFScrollStatic,
-- Priority 50): tooltip/menu/breakdown are DFPanel (Priority 4) and would otherwise render BEHIND
-- the scrolled rows (the "tooltip broke" report). SetPriority orders among siblings — all are
-- DFHost children, so this works. No-op headless (mock real has no SetPriority).
local function raisePanel(panel, pri)
	local r = panel and panel.GetReal and panel:GetReal()
	if (r and r.SetPriority) then r:SetPriority(pri) end
end

MDM.Drag = {
	placeBesideMeter = placeBesideMeter, placeOptions = placeOptions,
	wireDrag = wireDrag, lockCaption = lockCaption, applyLock = applyLock, toggleLock = toggleLock,
	panelBox = panelBox, meterBox = meterBox, dndPlaced = dndPlaced, raisePanel = raisePanel,
}
