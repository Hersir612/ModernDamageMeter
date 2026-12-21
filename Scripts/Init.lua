-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/Init.lua — entry point (loads LAST).
-- Puts the parts together into a running addon: setup() opens the DF host and builds the parser
-- (Allods events -> the ported Details! classes) and the windows, phase by phase, and wires them to
-- one another; the second timer drives what is not an event (secondTick); the named globals are
-- the engine's entry points. The parts live in core/ and window/ (AddonDesc loads them before this
-- file, in the order they lean on each other) and are copied into locals below.

local MDM = _G.MDM

-- the engine's answers about units, spells and buffs (core/resolvers.lua)
local Resolve = MDM.Resolve
local nameOf, classOf, deadOf = Resolve.nameOf, Resolve.classOf, Resolve.deadOf
local inCombatOf = Resolve.inCombatOf
local spellNameOf, qualityOf = Resolve.spellNameOf, Resolve.qualityOf
local spellTipInfo, spellIconOf = Resolve.spellTipInfo, Resolve.spellIconOf
local buffInfoOf, buffIdsOf = Resolve.buffInfoOf, Resolve.buffIdsOf
local standingBuffsOf, buffCasterOf = Resolve.standingBuffsOf, Resolve.buffCasterOf
local healthLimitOf = Resolve.healthLimitOf

-- /mdm perf's switch, clocks and counters (core/perfstat.lua)
local Perf = MDM.Perf
local perf, perfClocks, perfOut = Perf.stats, Perf.clocks, Perf.out

-- what is saved, and when (core/savequeue.lua)
local SaveQueue = MDM.SaveQueue
local quietTick, expireOverall = SaveQueue.quietTick, SaveQueue.expireOverall
local onFightStop, closeStep = SaveQueue.onFightStop, SaveQueue.closeStep
local loadSaved = SaveQueue.loadSaved

-- which fight the meter shows, and the view as saved (core/selection.lua)
local Selection = MDM.Selection
local activeCombat = Selection.activeCombat
local fightList = Selection.fightList

-- when the windows are drawn (window/refresh.lua)
local Refresh = MDM.Refresh
local isLiveCombat, refreshSecondary = Refresh.isLiveCombat, Refresh.refreshSecondary
local refreshWindow, setUIHidden = Refresh.refreshWindow, Refresh.setUIHidden
local scheduleRefresh, wantSecondDraw = Refresh.scheduleRefresh, Refresh.wantSecondDraw
local setMeterHidden = Refresh.setMeterHidden

-- the windows on screen: drag, lock, real placement, draw order (window/drag.lua)
local Drag = MDM.Drag
local wireDrag, lockCaption, applyLock = Drag.wireDrag, Drag.lockCaption, Drag.applyLock
local toggleLock = Drag.toggleLock
local panelBox, raisePanel = Drag.panelBox, Drag.raisePanel

-- the meter's popups: menu anchors, closing them, the switch grid (window/popups.lua)
local headerAnchor, closePopups = MDM.Popups.headerAnchor, MDM.Popups.closePopups
local openSwitchGrid = MDM.Popups.openSwitchGrid

-- what a click, a menu item and a slash command all end up doing (core/actions.lua)
local reportLine = MDM.Actions.reportLine

-- the options: defaults, load, save, apply (core/settings.lua)
local loadOptions, saveOptions = MDM.Settings.loadOptions, MDM.Settings.saveOptions
local applyOptions = MDM.Settings.applyOptions

-- the deaths the parser reports: the watch and the announcement (core/deaths.lua)
local onDeath, onDeathEdge = MDM.Deaths.onDeath, MDM.Deaths.onDeathEdge

-- who the parser listens to (core/roster.lua)
local Roster = MDM.Roster
local buildRoster, syncFollowerSubs = Roster.build, Roster.syncFollowers
local rebuildRosterNow, requestRosterRebuild = Roster.rebuildNow, Roster.request

-- The breakdown window: open it for an actor, close it. Set as MDM._openBreakdown and
-- MDM._closeBreakdown in setup (the row clicks, the menus, the actions and Esc reach them there).
-- open the breakdown for an actor; the clicked view picks the breakdown: deaths -> recap,
-- damage/healing taken -> "who hit/healed me by spell", friendly fire -> per-friend; else the
-- spell list. The combat always rides along (the Graph/Buffs tabs read it). Shared by the
-- left-click toggle and the right-click menu's "Breakdown" item.
-- close the breakdown (shared by the re-click toggle, the menu's Reset, and Esc). fromEsc=true
-- means the EscSequenceManager CLOSE event already popped our handle off the stack, so we must
-- NOT EscPop again (a double-pop would unbalance the engine's Notify count -> zombie ban).
local function closeBreakdown(fromEsc)
	MDM._breakdownActor = nil
	if (MDM.breakdown) then
		MDM.breakdown.panel:Hide()
		-- ...and its rows: they sit in a scroll container that is a child of the HOST, so
		-- hiding the panel does not hide them. This used to be re-glued every frame; since
		-- that moved to events, nothing told the container the window had closed and the
		-- bars stayed on screen.
		-- The rows are emptied out as well as the container hidden: an empty list detaches
		-- every row and hides each one itself, so the window is gone whether or not the
		-- client hides a scroll container's elements along with it.
		MDM.breakdown:Render({})
		MDM.breakdown:SyncScroll()
	end
	MDM.EscDisarm(MDM, "_breakdownEsc", fromEsc)
end

-- combat: the fight to open it on — the meter's, unless the breakdown's own fight button picked another
local function openBreakdownFor(actor, combat, deathIndex)
	if (MDM._hidden) then return end
	combat = combat or MDM.window.combat
	if (not MDM._breakdownActor) then Drag.placeBesideMeter(MDM.breakdown) end
	MDM._breakdownActor = actor
	MDM.breakdown:SetCombat(combat)
	local attr, sub = MDM.window.attribute, MDM.window.sub
	if (deathIndex or (attr == MDM.attributes.misc and sub == 5)) then
		MDM.breakdown:SetDeathRecap(actor, deathIndex)
	elseif (attr == MDM.attributes.damage and (sub == 3 or sub == 5)) then
		-- Damage Taken, and Shields (what hit the shields is what hit the member)
		MDM.breakdown:SetTakenView(actor, combat, 1)
	elseif (attr == MDM.attributes.heal and sub == 4) then
		MDM.breakdown:SetTakenView(actor, combat, 2)
	elseif (attr == MDM.attributes.damage and sub == 4) then
		MDM.breakdown:SetFFView(actor)
	else
		MDM.breakdown:SetActor(actor)
	end
	MDM.breakdown:Refresh()   -- keeps the current tab (Spells / Targets / Death)
	MDM.breakdown.panel:Show()
	-- Refresh drew while the panel was still hidden, so its sync left the rows hidden too
	MDM.breakdown:SyncScroll()
	-- arm Esc to close it. One handle for the whole open session: switching to another actor
	-- keeps the window (and the same handle) open; only a real close pops it.
	MDM.EscArm(MDM, "_breakdownEsc", function() MDM._closeBreakdown(true) end)
end

-- setup, the data: the parser over the fights the last session left, and its roster
local function setupData(avatarId, restored)
	-- nameResolver lets the parser resolve a unit id straight from object.GetName when the
	-- pre-built roster misses it (the roster's group ids don't always match event source ids).
	MDM.parser = MDM.Parser.New({engine = MDM.AllodsEngine, avatarId = avatarId,
		nameResolver = nameOf, classResolver = classOf, deadResolver = deadOf,
		spellNameResolver = spellNameOf,   -- a live spell finds its row in an overall restored by name
		buffIconResolver = buffInfoOf,   -- resolve buff icon+desc at BUFF_ADDED (instance alive)
		buffScanner = standingBuffsOf,   -- buffs a unit already carries when it joins the roster
		buffIdsScanner = buffIdsOf,      -- ...and what it carries now, for the sweep over stretches that never closed
		buffCasterResolver = buffCasterOf,   -- the Valor split: who cast it (BUFF_ADDED of Valor only)
		trackedEffects = next(MDM.Settings.effects.tracked) and MDM.Settings.effects.tracked or nil,
		tagResolver = Resolve.combatTagOf,
		rageResolver = unit.GetRage and Resolve.rageOf,
		valorName = L.BUFF_VALOR,        -- ...and the buff's name as this client sends it
		combatResolver = inCombatOf,   -- object.IsInCombat — UM ShouldCollectData drives the decay (parser)
		-- UniverseMeter MaxOffBattleTime: the fight stops 3s after nobody is in combat (re-polled each
		-- Tick). The 3s grace catches events that arrive just after a fight (UM's note).
		maxOffBattleSec = 3,
		segments = restored,
		healthLimitResolver = healthLimitOf,   -- once per death: the recap's HP as percentages
		onDeath = onDeath,               -- announce a death (chat / screen, per the options)
		onDeathEdge = onDeathEdge,       -- the death watch
		qualityResolver = qualityOf,     -- the boss verdict: what rank the group was hitting
		onFightStop = onFightStop,       -- the boss journal, then persistence
		onOverallRecapUpdate = SaveQueue.markOverallDirty,
		-- a fight opened: an overall left over from another evening goes, and the sub-second
		-- display chain starts
		onFightStart = function() expireOverall(); scheduleRefresh() end})
	expireOverall()
	MDM.parser:SetRoster(buildRoster(avatarId))
	syncFollowerSubs(MDM.parser.roster)
end

-- setup, the meter: built, its saved view and the options applied, opened; dragged and resized
local function setupMeter(DF, avatarId, cfg)
	MDM.window = MDM.CreateMeterWindow(DF, nil, {name = "MDMWindow", rows = 10, width = 300})
	MDM.window.redrawGate = true   -- a fight that is not live is drawn when it changed, not with every tick (win:Refresh)
	MDM.window:SetAttribute(MDM.attributes.damage)
	MDM.window:SetSegmentLabel(L.SEG_CURRENT)
	-- whose row "always show me" keeps in sight
	MDM.window.meId, MDM.window.meName = avatarId, nameOf(avatarId) or ("unit:" .. tostring(avatarId))
	-- restore the saved view (mode + segment) from the previous session
	if (cfg.viewAttr) then
		local attr, sub = cfg.viewAttr, cfg.viewSub or 1
		-- the Absorbs mode moved from heal [5] to damage [5] (Shields): a view saved before the move
		-- would otherwise fall back to Damage Done
		if (attr == MDM.attributes.heal and sub == 5) then attr = MDM.attributes.damage end
		MDM.window:SetMode(attr, sub)
	end
	-- the saved segment is a position; the history is already restored, so it becomes a fight here
	if (cfg.segMode == "overall") then MDM.SelectSegment("overall") else MDM.SelectSegmentIndex(cfg.segIndex or 0) end
	MDM._lastSub[1], MDM._lastSub[2], MDM._lastSub[4] = cfg.lastSub1, cfg.lastSub2, cfg.lastSub4
	-- the saved options are applied once both the window and the parser exist (they were loaded
	-- before anything was built: see setup)
	applyOptions()   -- rank toggle + history cap + recap window onto the freshly built window/parser
	MDM.window.panel:SetPoint("topleft", 40, -220)
	DF.Backend:Open(MDM.window.panel)
	scheduleRefresh()   -- resume the live display if the addon reloaded mid-fight
	-- window dragging: a transparent drag-handle button over the header is the title bar, the
	-- panel is the movable. LibDnD persists the position itself (keyed by widget tree path). The
	-- handle is a DFButton (pickable); the header DFLabel never fired DND pick. Match the proven
	-- ModernUI call shape: fLockedToParentArea = false.
	-- The free stretch of the button row above the header is a handle too.
	local panelReal = MDM.window.panel.GetReal and MDM.window.panel:GetReal()
	wireDrag(MDM.window.panel, MDM.window.dragHandle)
	wireDrag(MDM.window.panel, MDM.window.stripHandle)
	-- resize: drag the bottom-right "Size" grip to resize the meter; LibDnD persists the size
	local gripReal = MDM.window.resizeGrip and MDM.window.resizeGrip.GetReal and MDM.window.resizeGrip:GetReal()
	if (rawget(_G, "DnD") and DnD.InitResize and panelReal and gripReal) then
		pcall(DnD.InitResize, panelReal, gripReal, function(w, h) MDM.window:Resize(w, h) end, true, 180, 90) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
	MDM._meterResizeGrip = gripReal   -- lock also disables resizing
end

-- setup, the header buttons' menus
local function setupHeaderMenus(DF)
	-- the header buttons' menus (window/menus.lua builds the lists, window/menu.lua shows them): ONE
	-- cascade for all four buttons — a click on another button moves it there
	MDM.menu = MDM.CreateCascadeMenu(DF, nil, {name = "MDMMenu",
		screen = function()
			local sc = safeCall(common.GetPosConverterParams)
			if (type(sc) == "table") then return sc.fullVirtualSizeX, sc.fullVirtualSizeY end
			return nil, nil
		end})
	for level = 1, 2 do
		local panel = MDM.menu.levels[level].panel
		DF.Backend:Open(panel)
		raisePanel(panel, 119 + level)     -- above the scroll container (and the breakdown); level 2 over level 1
		panel:Hide()
	end
	local menus = MDM.BuildHeaderMenus({
		actions = MDM.Actions,
		view = function() return MDM.window.attribute, MDM.window.sub end,
		selection = function() activeCombat(); return MDM._seg.kind, MDM._seg.combat end,
		segments = function() return MDM.parser and MDM.parser:GetSegments() end,
		lastSub = function(attr) return MDM._lastSub[attr] end,
		watchActive = function() return MDM._watch.active end,
		reportN = function() return MDM._opt.reportN end,
		closeMenu = function() MDM.menu:Close() end,
	})
	-- How the buttons open their menus. By default a click does (and the fight button's right click
	-- steps round the ring without a menu). With the "menus on hover" option it is Details! as it
	-- comes: the cursor resting on a button opens its menu, and the fight button's clicks step —
	-- left to an older fight, right to a newer one. Off by default: only buttons report the cursor
	-- here, the buttons sit right over the drag strip, and what the client reports as the cursor
	-- moves between a button and a popup under it is not yet known (README, the in-game checklist).
	local HOVER_OPEN_MS = 150
	local builders = {mode = menus.mode, seg = menus.segment, report = menus.report, reset = menus.reset}
	local function openMenu(key, btn)
		if (MDM.switch and MDM.switch.visible) then MDM.switch:Close() end   -- the grid and the menu share the screen and the Esc stack
		MDM.menu:Open(builders[key](), headerAnchor(key), btn)
	end
	for key in pairs(builders) do
		MDM.window:SetHeaderHandler(key, function(btn)
			if (MDM._opt.menuHover and key == "seg") then
				closePopups()
				MDM.Actions.step(1, true)
			elseif (MDM.menu:IsOpenFor(btn)) then
				MDM.menu:Close()
			else
				openMenu(key, btn)
			end
		end)
	end
	MDM.window:SetHeaderHandler("options", function()
		closePopups()
		MDM.Actions.toggleOptions()
	end)
	MDM.window:SetHeaderHandler("close", function() MDM.Actions.hide() end)
	MDM.window:SetHeaderRightHandler("seg", function()
		closePopups()
		MDM.Actions.step(MDM._opt.menuHover and -1 or 1, true)
	end)
	-- the cursor on a menu's own button counts as "on the menu" (it closes when left alone). The
	-- hover-open wait is a delayed call that is never cancelled: it opens only if the cursor is
	-- still on the button it was started for, and only the last one started looks.
	local hoverKey, hoverSeq = nil, 0
	MDM.window:SetHeaderHover(function(key, btn, active)
		if (MDM.menu:IsOpenFor(btn)) then MDM.menu:Hover(btn, active) end
		if (not (MDM._opt.menuHover and builders[key])) then return end
		if (not active) then
			if (hoverKey == key) then hoverKey = nil end
			return
		end
		hoverKey = key
		hoverSeq = hoverSeq + 1
		local seq = hoverSeq
		if (MDM.menu:IsOpenFor(btn) or not common.DelayedCall) then return end
		pcall(common.DelayedCall, HOVER_OPEN_MS, function() -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
			if (seq ~= hoverSeq or hoverKey ~= key or MDM._hidden or MDM._uiHidden) then return end
			if (not MDM.menu:IsOpenFor(btn)) then
				openMenu(key, btn)
				MDM.menu:Hover(btn, true)
			end
		end)
	end)
end

-- setup, the popups: the switch grid, the options window, the death alerts
local function setupPopups(DF)
	MDM.switch = MDM.CreateSwitchPopup(DF, nil, {name = "MDMSwitch", maxCells = 28})   -- the fights face: back, current, 25 fights, overall
	DF.Backend:Open(MDM.switch.panel)
	raisePanel(MDM.switch.panel, 125)      -- above the scroll container (like the menu)
	MDM.switch:Close()

	-- options window (proven primitives only: toggle buttons + steppers); values live in
	-- MDM._opt (loaded above), persist to the config, and re-apply immediately
	MDM.options = MDM.CreateOptionsWindow(DF, nil, {
		name = "MDMOptions", width = 250,
		controls = MDM.Settings.controls(),   -- core/settings.lua: one list, in its order
		get = function(key) return MDM._opt[key] end,
		set = function(key, value) MDM._opt[key] = value; applyOptions(); saveOptions(); refreshWindow() end,
	})
	MDM.options.panel:SetPoint("topleft", MDM.window.panel, "bottomleft", 0, -4)
	DF.Backend:Open(MDM.options.panel)
	raisePanel(MDM.options.panel, 130)     -- options window on top of everything
	wireDrag(MDM.options.panel, MDM.options.dragHandle)   -- by its title row; wired while materialised
	MDM.options:Close()

	-- on-screen death alerts (hidden until one fires; aged out by the second timer)
	MDM.alerts = MDM.CreateDeathAlerts(DF, nil, {name = "MDMAlerts"})
	DF.Backend:Open(MDM.alerts.panel)
	raisePanel(MDM.alerts.panel, 140)
	MDM.alerts.panel:Hide()
end

-- setup, the fights window
local function setupFights(DF)
	-- the fights window (boss journal + fight comparison), opened from the menu / slash
	MDM.fights = MDM.CreateFightsWindow(DF, nil, {name = "MDMFights", rows = 14, width = 380,
		getFights = fightList,
		getActiveFight = activeCombat,
		openDeath = function(actor, combat, index)
			if (MDM._hidden) then setMeterHidden(false) end
			openBreakdownFor(actor, combat, index)
		end,
		getBosses = function() return MDM._bosses end,
		getMode = function() return MDM.window.attribute, MDM.window.sub end,
		isLive = isLiveCombat})
	MDM.fights.panel:SetPoint("topleft", 40 + MDM.window.width + 4, -220)
	DF.Backend:Open(MDM.fights.panel)
	raisePanel(MDM.fights.panel, 65)
	-- its own scroll container above its backdrop, as the breakdown's is (see below): left at the
	-- pool's default the backdrop was drawn over the list
	raisePanel(MDM.fights.scroll, 67)
	-- draggable like the other two windows, by the header strip and the free stretch of the tab row;
	-- wired while materialised and shown
	wireDrag(MDM.fights.panel, MDM.fights.dragHandle)
	wireDrag(MDM.fights.panel, MDM.fights.stripHandle)
	MDM.fights.panel:Hide()
	MDM.fights:SyncScroll()
end

-- setup, the breakdown window, and the lock over all the windows' handles (wired by now)
local function setupBreakdown(DF, cfg)
	-- breakdown window (one actor's spells), opened by clicking a meter row; hidden until then
	MDM.breakdown = MDM.CreateBreakdownWindow(DF, nil, {name = "MDMBreakdown", rows = 10, width = 340,
		spellName = spellNameOf, spellIcon = spellIconOf,
		effects = MDM.Settings.effects, toggleEffect = MDM.Settings.toggleEffect,
		buffUptime = function(...) return MDM.parser:BuffUptime(...) end,
		activeEffects = function(...) MDM.parser:ActiveEffectsAt(...) end})
	MDM.breakdown.panel:SetPoint("topleft", 40 + MDM.window.width + 4, -220)
	DF.Backend:Open(MDM.breakdown.panel)
	raisePanel(MDM.breakdown.panel, 60)    -- above the meter's scroll container if dragged over it
	-- ...but the breakdown's OWN scroll container (the static pool's default Priority 50) must sit
	-- ABOVE this panel, or the panel's semi-transparent backdrop is drawn over the scrolled rows and
	-- covers the list. Raise it above the panel (still above the meter's container at 50).
	raisePanel(MDM.breakdown.scroll, 62)
	-- breakdown is draggable too (same transparent header-strip handle, which sits below the
	-- Spells/Targets tabs so they stay clickable); it persists its own position. Wire DnD while
	-- materialised & shown, then hide until first use.
	wireDrag(MDM.breakdown.panel, MDM.breakdown.dragHandle)
	wireDrag(MDM.breakdown.panel, MDM.breakdown.stripHandle)
	-- wire the meter's lock button to toggle dragging on BOTH windows; restore the saved state
	if (cfg.locked ~= nil) then MDM._locked = cfg.locked end
	if (MDM.window.SetLockHandler) then
		MDM.window:SetLockHandler(toggleLock)
		MDM.window:SetLockCaption(lockCaption(), MDM._locked)
	end
	applyLock()
	MDM.breakdown.panel:Hide()
	MDM.breakdown:SyncScroll()   -- its scroll container is a host child: hide it with the panel
end

-- setup, the breakdown's own buttons
local function setupBreakdownButtons()
	-- The breakdown's own buttons. Player: everyone in the meter's view of the breakdown's fight —
	-- another player without going back to the meter. Fight: the same player in another fight (found
	-- by id, then by name: a restored fight keeps names only). Report: what the window shows.
	-- Close, and a right click on a row or on the drag strip (out of a spell's targets first).
	local bd = MDM.breakdown
	local function bdAnchor(key)
		local box = bd:NavBox(key)
		local x, y = panelBox(bd.panel)
		if (not (box and x)) then return {x = 0, y = 0, h = 0} end
		return {x = x + box.x, y = y + box.y, w = box.w, h = box.h}
	end
	bd:SetNavHandler("player", function(btn)
		local entries = MDM.BuildMeterEntries(bd.combat, MDM.window.attribute, MDM.window.sub, nil, MDM.METER_ROWS_MAX)
		local items = {}
		-- copied out of BuildMeterEntries' shared buffer: the next redraw reuses it under the open menu
		for i = 1, #entries do
			local actor, name = entries[i].actor, entries[i].name
			items[i] = {label = i .. ". " .. tostring(name), checked = (actor == MDM._breakdownActor),
				onClick = function() openBreakdownFor(actor, bd.combat) end}
		end
		MDM.menu:Toggle(btn, items, bdAnchor("player"))
	end)
	bd:SetNavHandler("segment", function(btn)
		local segs = MDM.parser:GetSegments()
		local attr = MDM.window.attribute
		local function pick(combat)
			local was = MDM._breakdownActor
			if (not (combat and was)) then return end
			local actor = (was.serial ~= nil) and combat:GetActor(attr, was.serial) or nil
			if (not actor and was.nome) then actor = combat:GetActor(attr, was.nome) end
			if (not actor) then chatSay(string.format(L.BD_NO_DATA, was.nome or "?")) return end
			openBreakdownFor(actor, combat)
		end
		local items = {}
		local function add(label, combat)
			items[#items + 1] = {label = label, checked = (combat ~= nil and combat == bd.combat), preview = true,
				sub = combat and function() return MDM.FightPreview(combat) end or nil,
				onClick = function() pick(combat) end}
		end
		local cur = segs:GetCurrent()
		if (cur and not cur:IsEmpty()) then add(L.SEG_CURRENT, cur) end
		for i = 1, segs:GetSegmentCount() do add(MDM.FightLabel(segs:GetSegment(i), i), segs:GetSegment(i)) end
		local overall = segs:GetOverall()
		if (overall) then
			items[#items + 1] = {divider = true}
			add(L.SEG_OVERALL, overall)
		end
		MDM.menu:Toggle(btn, items, bdAnchor("segment"))
	end)
	bd:SetNavHandler("report", function()
		closePopups()
		MDM.SendReport(bd:GetReportLines(MDM._opt.reportN))
	end)
	bd:SetNavHandler("close", function() closePopups(); MDM._closeBreakdown(false) end)
	bd:SetNavHover(function(btn, active)
		if (MDM.menu:IsOpenFor(btn)) then MDM.menu:Hover(btn, active) end
	end)
	local function bdRightClick()
		closePopups()
		if (not bd:StepBack()) then MDM._closeBreakdown(false) end
	end
	bd:SetRowRightClick(bdRightClick)
	if (bd.dragHandle and bd.dragHandle.SetScript) then bd.dragHandle:SetScript("OnRightClick", bdRightClick) end
end

-- setup, the meter's rows: a click, a right click
local function setupMeterRows()
	-- click a row to open the breakdown for that actor; re-click the same row closes it
	-- (the Details! behaviour). The Spells/Targets tabs inside the breakdown switch the view.
	MDM.window:SetRowClick(function(entry, _, params)
		local actor = entry and entry.actor
		if (MDM._probeKeys) then MDM._probeRow("click", params) end
		if (MDM.menu.visible) then MDM.menu:Close() end
		if (not actor) then return end
		-- Shift + left-click = report this single line to chat (Details! Shift+click on a bar)
		if (MDM.ModsOf(params)) then reportLine(actor); return end
		if (MDM._breakdownActor == actor) then
			MDM._closeBreakdown(false)
			return
		end
		openBreakdownFor(actor)
	end)

	-- right-click a row -> the Details! "switch" grid OVERLAID ON THE METER BODY (in the same window,
	-- like Details!): the modes. With Shift, the fights (Details! Shift+right-click); with Ctrl, the
	-- window closes (Details! Ctrl+right-click) — once the client is known to say Ctrl was held, see
	-- core/keys.lua. The same grid opens for any row: left-click is what acts on the row itself.
	MDM.window:SetRowRightClick(function(_, _, _, _, params)
		if (MDM._probeKeys) then MDM._probeRow("rclick", params) end
		local shift, ctrl = MDM.ModsOf(params)
		if (ctrl) then
			closePopups()
			MDM.Actions.hide()
			return
		end
		if (MDM.switch and MDM.switch.visible) then MDM.switch:Close() return end
		openSwitchGrid(shift and "segments" or "modes")
	end)
end

-- setup, the tooltips: the meter rows' and the breakdown rows'
local function setupTips(DF)
	-- hover tooltip: the row's df_hover reaction fires on enter (params.active) and leave.
	MDM.tooltip = MDM.CreateTooltip(DF, "MDMTip")
	DF.Backend:Open(MDM.tooltip.panel)
	raisePanel(MDM.tooltip.panel, 140)     -- tooltip always on top (it overlaps the scrolled rows)
	-- ...but input-transparent so the cursor passes THROUGH it to the row below. On top + opaque to
	-- input, the tooltip stole the hover (cursor over tooltip -> row "leave" -> hide -> re-enter ->
	-- show) -> flicker. DFLabel is already TransparentInput; the DFPanel backdrop is not, so flip it.
	local ttReal = MDM.tooltip.panel.GetReal and MDM.tooltip.panel:GetReal()
	if (ttReal and ttReal.SetTransparentInput) then pcall(ttReal.SetTransparentInput, ttReal, true) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	MDM.tooltip.panel:Hide()
	MDM.window:SetRowHover(function(entry, params)
		if (MDM._probeKeys) then MDM._probeRow((params and params.active) and "enter" or "leave", params) end
		local actor = entry and entry.actor
		if (not (params and params.active and actor)) then MDM.tooltip:Hide(); return end
		-- Shift / Ctrl / Alt held as the cursor arrives each open one block in full (Details!
		-- shift-ctrl-alt tooltips) — when the client says so in the hover's params, which
		-- /mdm probe keys is asking; the "full tooltip" option opens all three regardless
		local full = MDM._opt.tipFull
		local shift, ctrl, alt = MDM.ModsOf(params)
		local w = MDM.window
		local blocks = MDM.BuildTipBlocks({actor = actor, combat = w.combat, attr = w.attribute, sub = w.sub,
			time = (w.combat and w.combat.GetCombatTime) and w.combat:GetCombatTime() or 0,
			expand = {full or shift, full or ctrl, full or alt},
			spellName = spellNameOf, spellIcon = spellIconOf})
		if (#blocks == 0) then MDM.tooltip:Hide(); return end
		MDM.tooltip:SetBlocks(blocks)
		MDM.tooltip:SetPos(params.x, params.y)
		MDM.tooltip:Show()
	end)

	-- ability tooltip: hovering a breakdown SPELL row (its icon) shows the ability's native
	-- tooltip (name + description). The breakdown spell entries carry _id (the spell/ability/buff
	-- id); other views (targets/buffs) have no id, so the tip stays hidden there.
	MDM.abilityTip = MDM.CreateAbilityTip(DF, "MDMAbilityTip")
	DF.Backend:Open(MDM.abilityTip.panel)
	raisePanel(MDM.abilityTip.panel, 145)   -- above the breakdown + its scroll/rows
	local atReal = MDM.abilityTip.panel.GetReal and MDM.abilityTip.panel:GetReal()
	if (atReal and atReal.SetTransparentInput) then pcall(atReal.SetTransparentInput, atReal, true) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	MDM.abilityTip.panel:Hide()
	MDM.breakdown:SetRowHover(function(entry, params)
		local info = nil
		if (params and params.active and entry) then
			local own = MDM.breakdown
			-- buffs carry a pre-resolved _tip (resolved at BUFF_ADDED); spells resolve lazily by _id
			if (entry._tip) then
				info = entry._tip
			elseif (entry._id ~= nil) then
				-- a spell of the actor's own list: its statistics above the ability's description
				local stats = (own.bmode == "spells") and own:SpellStatLines(entry._id) or nil
				local tip = spellTipInfo(entry._id)
				if (stats and #stats > 0) then
					info = {name = (tip and tip.name) or entry.name, description = tip and tip.description, stats = stats}
				else
					info = tip
				end
			elseif (entry._target ~= nil) then
				-- a target: the spells the actor used on it
				local stats = own:TargetSpellLines(entry._target)
				if (stats and #stats > 0) then info = {name = entry._target, stats = stats} end
			end
		end
		if (not info) then MDM.abilityTip:Hide(); return end
		MDM.abilityTip:SetContent(info)
		MDM.abilityTip:SetPos(params.x, params.y)
		MDM.abilityTip:Show()
	end)
end

-- The removal event can precede the change to group.GetMembers(). Recheck
-- once after the event burst, even if the first rebuild ran immediately.
local function onMemberRemoved(params)
	requestRosterRebuild()
	if (params and params.id and MDM.parser and MDM.parser.roster[params.id]) then
		MDM._rosterDirty = true
	end
end

-- setup, the events the addon listens to
local function setupEvents()
	common.RegisterEventHandler(ModernDamageMeter_OnSecondTimer, "EVENT_SECOND_TIMER")
	-- hide all windows during cutscenes / when the player hides the UI (ModernUI parity)
	pcall(common.RegisterEventHandler, ModernDamageMeter_OnInterfaceToggle, "EVENT_INTERFACE_TOGGLE") -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	-- the roster-change event set UniverseMeter listens to (EVENT_GROUP_CHANGED is not one
	-- of them); group<->raid conversion and raid subgroup shuffles all land here
	for _, ev in ipairs({"EVENT_GROUP_APPEARED", "EVENT_GROUP_DISAPPEARED", "EVENT_GROUP_CONVERTED",
		"EVENT_GROUP_MEMBER_ADDED", "EVENT_GROUP_MEMBER_REMOVED", "EVENT_GROUP_MEMBER_CHANGED",
		"EVENT_RAID_APPEARED", "EVENT_RAID_DISAPPEARED", "EVENT_RAID_CHANGED",
		"EVENT_RAID_MEMBER_ADDED", "EVENT_RAID_MEMBER_REMOVED", "EVENT_RAID_MEMBER_CHANGED"}) do
		local removed = ev == "EVENT_GROUP_MEMBER_REMOVED" or ev == "EVENT_RAID_MEMBER_REMOVED"
		pcall(common.RegisterEventHandler, removed and onMemberRemoved or ModernDamageMeter_OnGroupChanged, ev) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
	-- The static scroll containers are siblings of the panels. Sync after LibDnD
	-- writes the placement, including the rollback when the user cancels a drag.
	if (rawget(_G, "DnD")) then DnD.onMoved = MDM.SyncScrolls end
	common.RegisterEventHandler(ModernDamageMeter_OnDragMenu, "EVENT_DND_DRAG_TO")
	common.RegisterEventHandler(MDM.SyncScrolls, "EVENT_POS_CONVERTER_CHANGED")
	-- pets: re-subscribe when a roster member's follower list changes (summon/dismiss).
	-- Subscribed per roster member by syncFollowerSubs, not globally — see the note there.
end

local function setupLauncher()
	local launcher = mainForm:GetChildChecked("MDMLauncher", false)
	launcher:GetChildChecked("Caption", false):SetVal("text", ToWS("mdm"))
	local dnd = rawget(_G, "DnD")
	common.RegisterReactionHandler(function()
		if (MDM._uiHidden or (dnd and dnd.IsDragging())) then return end
		MDM.Actions.toggle()
	end, "mdm_toggle_meter")
	MDM.launcher = launcher
	launcher:Show(not MDM._uiHidden)
	-- The button is its own drag handle. LibDnD keeps its position within the form and saves it.
	if (dnd) then
		pcall(dnd.Init, launcher, launcher, true, true) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
	local addonName = safeCall(common.GetAddonName) or "ModernDamageMeter"
	local function advertise()
		safeCall(common.SendUserModsEvent, "AOPANEL_SEND_ADDON", {name = addonName, sysName = addonName,
			param = {header = {val = ToWS("mdm")}, ptype = "button", size = 32}})
	end
	safeCall(common.RegisterEventHandler, advertise, "AOPANEL_START")
	safeCall(common.RegisterEventHandler, function(p)
		if (p and p.sender == addonName and not MDM._uiHidden) then MDM.Actions.toggle() end
	end, "AOPANEL_BUTTON_LEFT_CLICK")
	advertise()
end

local function setup()
	if (MDM._ready) then return end
	local DF = LibStub("DetailsFramework-Allods")
	if (not (DF and DF.Backend and mainForm)) then chatSay("setup aborted: lib/mainForm missing"); return end

	local host = safeCall(mainForm.GetChildChecked, mainForm, "DFHost", false)
	if (not host) then chatSay("setup aborted: DFHost not found on mainForm"); return end
	-- set before anything is built, and on purpose: a setup that fails halfway is not run again
	-- (a second run over half-built windows would register every event twice and bind the scroll
	-- containers again) — runSetup says it failed instead
	MDM._ready = true

	DF.Backend:SetHost(host)
	DF.Backend:RegisterReactions()
	DF.Backend:EnableTick()

	local avatarId = safeCall(avatar.GetId)
	MDM._avatarId = avatarId   -- deadOf() needs it to pick avatar.IsAlive() over object.IsDead() for self
	local mainCfg, restored = loadSaved()
	-- the saved options before anything is built: a window that read an option at its build would
	-- otherwise see the default whatever the player saved (the meter did, with the old `scroll`;
	-- tests/window guard that none reads one now)
	loadOptions()
	setupData(avatarId, restored)
	setupMeter(DF, avatarId, mainCfg)
	setupHeaderMenus(DF)
	setupPopups(DF)
	setupFights(DF)
	setupBreakdown(DF, mainCfg)
	MDM._closeBreakdown = closeBreakdown
	MDM._openBreakdown = openBreakdownFor
	setupBreakdownButtons()
	setupMeterRows()
	setupTips(DF)
	setupEvents()
	setupLauncher()
	-- LibDnD put the panels where the last session left them: glue the scroll containers over them
	-- now, so the first draw does not have to ask (a redraw reads a panel's placement only after
	-- something could have moved it — a drag, a resize, a hide/show, this).
	MDM.SyncScrolls()
	chatSay(L.CHAT_LOADED)
	if (mainCfg.hidden) then setMeterHidden(true) end   -- restore the saved visibility of the meter
end

-- One second of the addon (EVENT_SECOND_TIMER): the roster rebuild that was deferred, the parser's
-- tick (the off-battle timeout and the reported deaths — it may close the fight, which merges it
-- into the overall), the alerts, the pinned row, the redraw the model asks for — then ONE section
-- write at most: a fight closed last tick into its slot (closeStep), else whatever waits for a
-- quiet moment (quietTick). With `timed` (/mdm perf) the clocks are read around the steps: a line
-- for the tick that closed a fight, and a line for every write — each is a hitch of its own.
local function secondTick(timed)
	-- the coalesced roster rebuild (see requestRosterRebuild) — before the tick, so the parser
	-- polls combat/deaths over the fresh roster. When nothing is pending, close the window so
	-- the next roster event is served immediately again.
	if (MDM._rosterDirty) then rebuildRosterNow() else MDM._rosterRebuiltThisSecond = false end
	local p = MDM.parser
	local wasCollecting = p and p:IsCollecting()
	local w0, a0, w1
	if (timed) then w0, a0 = perfClocks() end
	if (p) then p:Tick(1000) end   -- off-battle timeout + the reported deaths (1 Hz granularity)
	if (timed) then w1 = perfClocks() end
	if (MDM.alerts and MDM.alerts.shown) then MDM.alerts:Tick(MDM:GetTime() * 1000) end
	-- "always show me": the wheel scrolls the list without an event, so whether the player's own row
	-- is in sight is asked here (nothing is asked unless there is such a row to keep in sight)
	if (MDM.window and not (MDM._hidden or MDM._uiHidden)) then MDM.window:PollPinned() end
	-- 1 Hz floor; the live display runs off the delayed-call chain while collecting. Out of a
	-- fight the model is frozen, so an unconditional redraw here repeated the previous one every
	-- second forever — a full RefreshAmounts + table.sort + Render over every row (and, after a
	-- session of questing, over every mob ever hit) to arrive at the same pixels. Draw when the
	-- model actually changed, or when a fight is live and nothing else is drawing it; every VIEW
	-- change (mode, segment, options, resize, breakdown tab) already draws itself.
	if (wantSecondDraw(p)) then refreshWindow() else refreshSecondary() end
	if (timed and wasCollecting and p and not p:IsCollecting()) then
		local w2, a2 = perfClocks()
		perfOut(string.format("fight end: %d ms (abs clock %d) = close %d + redraw %d, %d rows, slot write queued",
			w2 - w0, a2 - a0, w1 - w0, w2 - w1, (MDM.window and MDM.window.shownCount) or 0))
	end
	if (timed) then
		perf.readMs, perf.saveMs, perf.writeMs, perf.writes, perf.nodes, perf.bytes = 0, 0, 0, 0, 0, 0
		MDM.ClearPackCombatStats()
	end
	local written, saved = closeStep()
	if (not written) then written, saved = quietTick() end
	if (timed and written) then
		-- the overall's pack reuses the strings of the actors the last fight did not touch: how
		-- many it packed again and how many it reused says whether that is working on this client.
		-- A fight is packed once (reused 0 by design); a section that packs no combat has no actors.
		local packedN, reusedN = MDM.PackCombatStats()
		local actors = packedN and string.format("; actors packed %d, reused %d", packedN, reusedN) or ""
		perfOut(string.format("%s %s: pack %d ms, write %d ms; %d sections, %d nodes, %d bytes%s",
			written, saved and "saved" or "write failed", math.max(0, perf.saveMs - perf.writeMs), perf.writeMs,
			perf.writes, perf.nodes, perf.bytes, actors))
	end
end

--------------------------------------------------------------------------------
-- engine entry points (named globals)
--------------------------------------------------------------------------------
function ModernDamageMeter_OnSecondTimer()
	secondTick(Perf.on)   -- the same tick, with the clocks read around it under /mdm perf
end

-- "time to hide/show the interface" — fires for cutscenes (toggleTarget = All) and the hide-UI key.
-- Only the whole-UI target concerns us; ship-construction/repair-progress toggles are ignored.
function ModernDamageMeter_OnInterfaceToggle(params)
	if (not params) then return end
	if (params.toggleTarget ~= ENUM_InterfaceToggle_Target_All) then return end
	setUIHidden(params.hide and true or false)
end

function ModernDamageMeter_OnGroupChanged()
	requestRosterRebuild()
end

-- Close the menu as soon as a move or resize starts.
function ModernDamageMeter_OnDragMenu()
	if (MDM.menu and MDM.menu.visible) then MDM.menu:Close() end   -- it hangs from where the meter WAS
end

-- EVENT_UNIT_FOLLOWERS_LIST_CHANGED is unfiltered and fires for ANY unit in range; only a
-- roster member's pets changing should rebuild the subscriptions
function ModernDamageMeter_OnFollowersChanged(params)
	if (not MDM.parser) then return end
	if (params and params.id ~= nil and not MDM.parser.roster[params.id]) then return end
	requestRosterRebuild()
end

-- setup under the one guard that tells: an error in it used to vanish into safeCall and leave the
-- addon half built (a parser collecting, perhaps no window, no second timer) with nothing in the chat
-- or in mods.txt. It is reported now, once — the line to send — and not retried (see MDM._ready).
local function runSetup()
	local ok, err = pcall(setup) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	if (ok) then return end
	MDM._setupError = tostring(err)
	safeCall(common.LogInfo, "common", "[MDM] setup failed: " .. MDM._setupError)
	chatSay(string.format(L.SETUP_FAILED, MDM._setupError))
end

function ModernDamageMeter_OnAvatarCreated()
	runSetup()
end

function Init()
	common.RegisterEventHandler(ModernDamageMeter_OnAvatarCreated, "EVENT_AVATAR_CREATED")
	common.RegisterEventHandler(ModernDamageMeter_OnSlash, "EVENT_UNKNOWN_SLASH_COMMAND")
	if (safeCall(avatar.IsExist)) then runSetup() end   -- addon reload after login
end

Init()
