-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/refresh.lua — when the windows are drawn: the 3 Hz chain of
-- delayed calls while a fight is live (every third link a full draw), the second timer's floor, the
-- meter on the fight the selection names, the breakdown and the fights window on their own fights;
-- the interface hidden by the client (a cutscene) and the meter closed by the player.

local MDM = _G.MDM

local markDirty = MDM.SaveQueue.markDirty
local activeCombat, segmentLabel = MDM.Selection.activeCombat, MDM.Selection.segmentLabel

-- The native scroll containers are HOST children, not panel children (their scrollbar only drags
-- when statically placed), so they have to be re-glued whenever their panel moves, resizes or
-- changes visibility. Render and Resize do it themselves; this is for the events that move a panel
-- WITHOUT drawing anything: dragging it, and hiding/showing the whole UI.
function MDM.SyncScrolls()
	if (MDM.window and MDM.window.SyncScroll) then MDM.window:SyncScroll() end
	if (MDM.breakdown and MDM.breakdown.SyncScroll) then MDM.breakdown:SyncScroll() end
	if (MDM.fights and MDM.fights.SyncScroll) then MDM.fights:SyncScroll() end
end

-- is this combat the one being collected right now? Its numbers move with every event and its clock
-- with every tick; a closed fight's never do again, and a window showing one redraws only when
-- the fight object itself says it changed (combat.rev: the parser bumps the open fight's on every
-- event, the segments bump the overall's on every merge).
local function isLiveCombat(combat)
	local p = MDM.parser
	return (p ~= nil and combat ~= nil and combat == p.combat and p:IsCollecting()) and true or false
end

-- The breakdown and the comparison draw themselves on every view change; from here they are
-- redrawn only when the fight they show is live or has changed since their last draw (the
-- breakdown used to be sorted and rendered on every meter redraw of a NEW fight while showing an
-- actor of the LAST one, whose numbers could not move). A LIVE fight's breakdown or comparison is
-- redrawn from the second timer alone — once a second, not with every tick of the 3 Hz chain: each
-- such draw sorts and renders its whole list.
local function refreshSecondary()
	if (MDM._uiHidden or MDM._hidden) then return end
	if (MDM.fights and MDM.fights.visible and MDM.fights.view ~= "bosses") then MDM.fights:Refresh() end
	if (MDM.breakdown and MDM._breakdownActor) then MDM.breakdown:RefreshIfChanged(isLiveCombat(MDM.breakdown.combat)) end
end

-- meterOnly: the 3 Hz chain draws the meter alone (see refreshSecondary); quick: a chain draw between
-- two full ones — with the tiered redraw the rows out of sight are left for the full draw (window.lua)
local function refreshWindow(meterOnly, quick)
	if (MDM._uiHidden or MDM._hidden) then return end   -- interface hidden (cutscene / hide-UI key), or the meter closed: don't draw
	local w = MDM.window
	if (not (MDM.parser and w)) then return end
	MDM._drawnRev = MDM.parser:Revision()   -- what this draw is showing (see OnSecondTimer)
	local combat = activeCombat()
	-- the clock, once per redraw, and only while a fight is open AND shown: a closed segment has its
	-- end time, and the meter used to ask the engine twice per draw (the DPS divisor, then the header
	-- timer). The window's Refresh takes a clock as "this fight is live: draw it" — the overall or a
	-- past fight shown during a pull is drawn when it changed, not with every tick.
	local now = (combat and isLiveCombat(combat)) and MDM:GetTime() or nil
	if (combat) then w:SetCombat(combat); w:SetSegmentLabel(segmentLabel(combat)); w:Refresh(now, quick) end
	if (not meterOnly) then refreshSecondary() end
end

-- EVENT_INTERFACE_TOGGLE (toggleTarget = All) fires for in-game cutscenes and the hide-UI keybind:
-- hide every window so the addon doesn't draw over a cinematic, and restore on the way back (ModernUI
-- parity). Transient popups close (their Esc handles pop); the meter restores, and the breakdown only
-- if it was open (its actor is still set). _uiHidden also gates refreshWindow so nothing re-shows.
local function setUIHidden(hide)
	MDM._uiHidden = hide and true or false
	if (MDM.launcher) then MDM.launcher:Show(not MDM._uiHidden) end
	if (MDM._uiHidden) then
		if (MDM.window and MDM.window.panel) then MDM.window.panel:Hide() end
		if (MDM.breakdown and MDM.breakdown.panel) then MDM.breakdown.panel:Hide() end
		if (MDM.menu and MDM.menu.Close) then MDM.menu:Close() end
		if (MDM.switch and MDM.switch.Close) then MDM.switch:Close() end
		if (MDM.tooltip and MDM.tooltip.Hide) then MDM.tooltip:Hide() end
		if (MDM.abilityTip and MDM.abilityTip.Hide) then MDM.abilityTip:Hide() end
		if (MDM.options and MDM.options.Close) then MDM.options:Close() end
		if (MDM.fights and MDM.fights.visible) then MDM.fights:Close() end
		MDM.SyncScrolls()   -- the scroll containers are host children: hide them with their panels
	else
		if (MDM.window and MDM.window.panel and not MDM._hidden) then MDM.window.panel:Show() end
		if (MDM._breakdownActor and MDM.breakdown and MDM.breakdown.panel) then MDM.breakdown.panel:Show() end
		MDM.SyncScrolls()
		refreshWindow()
		MDM._scheduleRefresh()   -- the live chain let itself expire while hidden; a fight may still be on
	end
end
MDM._setUIHidden = setUIHidden   -- exposed for the headless toggle test

-- Live display refresh — smoother DPS than the 1 Hz EVENT_SECOND_TIMER. It runs as a chain of
-- common.DelayedCall, NOT as a per-frame handler.
--
-- It used to be an OnUpdate accumulator riding the DF frame handler, which meant the addon paid
-- for a Lua call on every single frame of the client's life just to find out it had nothing to
-- do. The engine also DISABLES a frame handler that overruns its budget 100 times, and the
-- sanction is harsh: the block on the addon's frame subscription lasts UNTIL THE CLIENT RESTARTS.
-- The budget itself: FunctionCommonRegisterFrameHandler documents 3 ms, the live client enforces
-- 5 ms ("limit [5 ms]" in mods.txt). mods.txt shows the counter walking 4/100 -> 23/100 over one
-- 70-minute session at 5 Hz, and to 15/100 in one session at 3 Hz (6..10 ms overruns, 15..31 ms
-- on a session's first refresh).
-- A delayed-call chain is not a frame handler, so none of that applies to it.
--
-- Out of a fight the model is frozen (the parser records nothing), so a sub-second redraw would
-- re-render identical numbers: the chain simply does not exist then. It is started by the
-- parser's onFightStart hook and lets itself expire on the first tick after the fight closes —
-- deliberately NOT cancelled, because a DelayedCall reference is documented as reusable after it
-- fires ("Ссылка на отмену вызова НЕ уникальна по времени"), so cancelling a stale one could kill
-- somebody else's call. The unconditional 1 Hz second timer keeps the window live in between, and
-- every view change drives its own redraw (mode/segment switches call refreshWindow, resize calls
-- win:Refresh through the resized handler).
local REFRESH_MS = 333   -- ~3 Hz
local refreshPending = false
local chainTicks = 0     -- every third tick of the chain is a full draw (the tiered redraw's rows out of sight)
local scheduleRefresh
local function refreshTick()
	refreshPending = false
	if (not (MDM.parser and MDM.parser:IsCollecting())) then return end   -- fight over: chain ends
	if (MDM._uiHidden or MDM._hidden) then return end   -- nothing to draw while the interface is hidden or the meter closed: the chain ends, the unhide restarts it
	chainTicks = chainTicks + 1
	refreshWindow(true, chainTicks % 3 ~= 0)   -- the meter; the breakdown and the comparison of a live fight are the second timer's
	scheduleRefresh()
end
scheduleRefresh = function()
	if (refreshPending or not common.DelayedCall) then return end
	if (not (MDM.parser and MDM.parser:IsCollecting())) then return end
	refreshPending = true
	if (not pcall(common.DelayedCall, REFRESH_MS, refreshTick)) then refreshPending = false end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end
MDM._scheduleRefresh = scheduleRefresh   -- the parser's onFightStart hook (and the headless test)

-- Does the 1 Hz second timer need to draw? While a fight is on, the delayed-call chain above draws
-- it at 3 Hz, and a fourth draw per second from here was the same pixels again; the timer draws a
-- live fight only when the chain is not running (no DelayedCall on this client, or its scheduling
-- failed). Out of a fight the model is frozen: draw when it actually changed since the last draw.
local function wantSecondDraw(p)
	if (not p) then return false end
	if (p:IsCollecting()) then return not refreshPending end
	return p:Revision() ~= MDM._drawnRev
end

-- The meter stays closed through a relog. The launcher and slash commands can bring it back.
local function setMeterHidden(hide)
	hide = hide and true or false
	if (MDM._hidden == hide) then return end
	MDM._hidden = hide
	MDM._cfgMain.hidden = hide or nil
	markDirty("main")
	local w = MDM.window
	if (not (w and w.panel)) then return end
	if (hide) then
		if (MDM._closeBreakdown and MDM._breakdownActor) then MDM._closeBreakdown(false) end
		if (MDM.menu and MDM.menu.Close) then MDM.menu:Close() end
		if (MDM.switch and MDM.switch.Close) then MDM.switch:Close() end
		if (MDM.tooltip and MDM.tooltip.Hide) then MDM.tooltip:Hide() end
		w.panel:Hide()
		MDM.SyncScrolls()
		chatSay(L.CHAT_HIDDEN_HINT)
	elseif (not MDM._uiHidden) then
		w.panel:Show()
		MDM.SyncScrolls()
		refreshWindow()
		scheduleRefresh()
	end
end

MDM.Refresh = {
	isLiveCombat = isLiveCombat, refreshSecondary = refreshSecondary, refreshWindow = refreshWindow,
	setUIHidden = setUIHidden, scheduleRefresh = scheduleRefresh, wantSecondDraw = wantSecondDraw,
	setMeterHidden = setMeterHidden,
}
