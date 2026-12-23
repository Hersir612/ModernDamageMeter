-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: tests/perf/test_display.lua
-- What DRAWING costs the engine. tests/perf/test_hot_paths.lua mocks the widget library away and
-- counts what the parser asks the game; this harness is the other half: the REAL
-- DetailsFramework-Allods (vendored by scripts/vendor-df.sh) on its own widget mock, under the real
-- window code, counting every widget write the client would have to service — per redraw, per
-- resize step, per drag step — and what the backend keeps alive afterwards (a wrapper that outlives
-- its row is a leak the client pays for on every later resolve).
-- Run from repo root:  luajit tests/perf/test_display.lua
-- Budgets hold the measured baseline; the "window without leaks" milestone lowers them phase by phase.

-- The JIT is OFF for this file: D14 counts VM instructions with the count hook, and a compiled
-- trace runs no hook — with the JIT on the count missed whatever had been compiled by then. The
-- client has no JIT either.
if (rawget(_G, "jit")) then jit.off() end

local LIB = "Scripts/Libs/DetailsFramework-Allods/"
dofile(LIB .. "fw.lua")
dofile(LIB .. "anchor.lua")
dofile(LIB .. "mixins.lua")
local mock = dofile("tests/mock/df_widget_mock.lua")   -- installs common/userMods, counts engine calls
dofile(LIB .. "backend_allods.lua")
dofile(LIB .. "scrollbox.lua")
dofile(LIB .. "widgets.lua")

local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile(C .. "class_spelldamage.lua")
dofile(C .. "class_spellhealing.lua")
dofile(C .. "container_spells.lua")
dofile(C .. "class_damage.lua")
dofile(C .. "class_heal.lua")
dofile(C .. "class_misc.lua")
dofile(C .. "container_actors.lua")
dofile(C .. "class_combat.lua")
dofile("tests/locale_boot.lua")
dofile("Scripts/window/window.lua")
dofile("Scripts/window/breakdown.lua")
dofile("Scripts/window/fights.lua")
dofile("Scripts/window/menu.lua")
dofile("Scripts/window/tipdata.lua")

local DF = _G.DetailsFramework
local MDM = _G.MDM
local backend = DF.Backend
MDM.GetOrderNumber = function() return 0 end
MDM.ClassIcon = function(classe) return "icon:" .. classe end   -- the meter rows carry a class icon

backend:SetHost(mock.newHost())
require("tests.boot").mockTextFormat(backend.host, mock)
backend:RegisterReactions()
backend:EnableTick()

--------------------------------------------------------------------------------
-- scoreboard
--------------------------------------------------------------------------------
local fails, checks = 0, 0
local function budget(label, got, max)
	checks = checks + 1
	if (got <= max) then print(string.format("  ok   %-52s %7.1f  (budget %g)", label, got, max))
	else fails = fails + 1; print(string.format("  FAIL %-52s %7.1f  (budget %g)", label, got, max)) end
end
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-52s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-52s = %s (want %s)", label, tostring(got), tostring(want))) end
end
local calls = mock.calls
local function get(k) return calls[k] or 0 end
local function perLine(title, div)
	local keys = {}
	for k in pairs(calls) do keys[#keys + 1] = k end
	table.sort(keys)
	local parts = {}
	for _, k in ipairs(keys) do parts[#parts + 1] = string.format("%s %.1f", k, calls[k] / div) end
	print("  · " .. title .. ": " .. table.concat(parts, ", "))
end
local function wrapperCount()
	local n = 0
	for _ in pairs(backend.realToWrapper) do n = n + 1 end
	return n
end
-- the backend's footprint: wrappers mapped from engine widgets, wrappers it will cascade over,
-- children hanging off the scroll container, and engine widgets the mock still holds valid
local function footprint(list)
	return {wrappers = wrapperCount(), materialised = #backend.materialised,
		children = list and #list.scroll._df_children or 0, live = mock.liveWidgets()}
end
local function growth(a, b, steps)
	return {wrappers = (b.wrappers - a.wrappers) / steps, materialised = (b.materialised - a.materialised) / steps,
		children = (b.children - a.children) / steps, live = (b.live - a.live) / steps}
end

--------------------------------------------------------------------------------
-- a closed fight with 50 group actors (the overall's Damage Taken list is the long one in-game;
-- 50 is the window's row cap) and a few spells each
--------------------------------------------------------------------------------
local CLASSES = {"WARRIOR", "PALADIN", "MAGE", "DRUID", "PSIONIC", "STALKER", "PRIEST", "NECROMANCER", "BARD", "ENGINEER", "WARLOCK"}
local N = 50
local combat = MDM:NewCombat(false)
combat:SetStartTime(0)
local actors = {}
for i = 1, N do
	local a = combat:DamageContainer():GetOrCreateActor(100 + i, "Raider" .. i, nil, true)
	a.total = (N - i + 1) * 1000
	a.grupo = true
	a.classe = CLASSES[(i % #CLASSES) + 1]
	a.start_time, a.end_time = 0, 60
	for s = 1, 4 do
		local sp = a.spells:GetOrCreateSpell(1000 + s, true)
		sp.total = a.total / 4
		sp.counter = 10 + s
	end
	a.targets = {Boss = a.total}
	actors[i] = a
end
combat:SetEndTime(60)
combat.timeline = {{}, {}}
for sec = 0, 59 do combat.timeline[1][sec] = 500 + (sec * 37) % 400 end
combat.contra = "Boss"

local function bumpTotals(t)
	for i = 1, N do actors[i].total = actors[i].total + (i % 7) * t end
end

--------------------------------------------------------------------------------
-- the meter window, as Init builds it: the scroll path (the client's default), 10 rows tall
--------------------------------------------------------------------------------
-- row fills, counted: a fill is Lua work per row per redraw whatever it then writes to the engine
-- (D14 budgets how many rows a live redraw refills)
local fills = 0
do
	local rawCreateScrollBox = DF.CreateScrollBox
	DF.CreateScrollBox = function(self, parent, name, opts)
		if (opts and opts.fill) then
			local rawFill = opts.fill
			opts.fill = function(...) fills = fills + 1; return rawFill(...) end
		end
		return rawCreateScrollBox(self, parent, name, opts)
	end
end
-- VM instructions of one call: the Lua work of a redraw with the REAL library under it (the mock's
-- own bookkeeping rides along, small and the same every time); deterministic on any Lua 5.1 VM
local function instructionsOf(fn, ...)
	local n = 0
	debug.sethook(function() n = n + 1 end, "", 1)
	fn(...)
	debug.sethook()
	return n
end
local win = MDM.CreateMeterWindow(DF, nil, {name = "MDM", rows = 10, width = 240, rowHeight = 18})
win:SetRowOutline(2)
win.panel:SetPoint("topleft", 40, -220)
backend:Open(win.panel)
win:SetCombat(combat)
win:SetMode(MDM.attributes.damage, 1)
local CHROME = 22 + 22 + 2 + 28   -- the header buttons + rowTop + bottom pad + footer (see CreateBarList)
local function heightFor(rows) return CHROME + rows * 19 end

mock.resetCalls()
win:Refresh()
print("== the first draw: 50 rows built ==")
print("  · " .. mock.callsTotal() .. " engine calls, " .. get("CreateWidgetByDesc") .. " free widgets + "
	.. get("CreateChildByDesc") .. " children")
eq("rows on screen", win.shownCount, N)
eq("first draw formats both columns once", get("SetFormat"), N * 2)
eq("first draw writes each label and the header once", get("SetVal"), N * 2 + 1)
eq("only two format strings for the whole list", get("ToWString"), N * 2 + 3)
local fp0 = footprint(win)

--------------------------------------------------------------------------------
print("== D1: a fight redraw — 10 draws, every value moving ==")
do
	mock.resetCalls()
	-- Lua work the engine-call counters cannot see: how many times the library resolved an anchor
	-- chain. The emulator's profile of a raid pull (tests/emu) found 44 % of everything the meter
	-- did in there — every bar fill that moved re-resolved itself, its bar and its row to arrive at
	-- the corner it already had.
	local resolves = 0
	local rawResolve = DF.Anchor.ResolveLocal
	DF.Anchor.ResolveLocal = function(...) resolves = resolves + 1; return rawResolve(...) end
	collectgarbage("stop")
	local kb0 = collectgarbage("count")
	for t = 1, 10 do bumpTotals(t); win:Refresh() end
	local kb = collectgarbage("count") - kb0
	collectgarbage("restart")
	DF.Anchor.ResolveLocal = rawResolve
	perLine("per redraw", 10)
	budget("D1: anchor chains resolved per redraw", resolves / 10, 0)                  -- DF v5: one per fill that moved → DF v6: 0 (a fill changes size in place, SetPlacedSize)
	print(string.format("  · %.1f KB allocated per redraw", kb / 10))
	budget("D1: engine calls per redraw", mock.callsTotal() / 10, 41)                  -- Ф0: 130 → DF v2: 129 → DF v3a: 40.3
	budget("D1: SetPlacementPlain per redraw", get("SetPlacementPlain") / 10, 5)       -- Ф0: 93 (every fill, 43 of them twice: SetMinMaxValues moved it, then SetValue again) → DF v3a: 4.5 (once, and only the fills that moved a whole pixel)
	budget("D1: SetVal per redraw", get("SetVal") / 10, 18)                            -- Ф0: 17.4 (the values whose short form changed, and the header)
	eq("D1: no repeated format writes", get("SetFormat"), 0)
	budget("D1: Show per redraw", get("Show") / 10, 0)                                 -- Ф0: 1 (the scrollbar, unchanged or not) → DF v2: 0 (on change only)
	budget("D1: GetPlacementPlain per redraw", get("GetPlacementPlain") / 10, 0)       -- Ф0: 1 (syncToPanel asked the panel where it was, every draw) → Ф5: 0 (only after something could have moved it)
	local g = growth(fp0, footprint(win), 10)
	budget("D1: wrappers kept per redraw", g.wrappers, 0)
	budget("D1: materialised kept per redraw", g.materialised, 0)
end

--------------------------------------------------------------------------------
print("== D2: the resize grip dragged — 30 width steps ==")
-- LibDnD calls onResize on every EVENT_DND_DRAG_TO, i.e. on every mouse move: each step here is one
-- such call with the width one pixel further and the height unchanged.
do
	local fpA = footprint(win)
	mock.resetCalls()
	-- the anchor resolves the engine-call counters cannot see (see D1): a row's hit overlay and name
	-- column are re-anchored through the full resolve on every step although they hang off the row's
	-- own top-left corner
	local resolves = 0
	local rawResolve = DF.Anchor.ResolveLocal
	DF.Anchor.ResolveLocal = function(...) resolves = resolves + 1; return rawResolve(...) end
	collectgarbage("stop")
	local kb0 = collectgarbage("count")
	for i = 1, 30 do win:Resize(240 + i, heightFor(10)) end
	local kb = collectgarbage("count") - kb0
	collectgarbage("restart")
	DF.Anchor.ResolveLocal = rawResolve
	perLine("per width step", 30)
	print(string.format("  · %.1f KB allocated per width step", kb / 30))
	budget("D2: anchor chains resolved per width step", resolves / 30, 158)              -- 157 + the title backdrop
	budget("D2: engine calls per width step", mock.callsTotal() / 30, 287)             -- 285.6 + the title backdrop
	budget("D2: widgets created per width step", (get("CreateWidgetByDesc") + get("CreateChildByDesc")) / 30, 0)   -- Ф0: 300 (6 per row) → Ф3: 0
	budget("D2: DestroyWidget per width step", get("DestroyWidget") / 30, 0)          -- Ф0: 50 → Ф3: 0
	budget("D2: SetPlacementPlain per width step", get("SetPlacementPlain") / 30, 234)   -- 232.6 + the title backdrop
	budget("D2: GetPlacementPlain per width step", get("GetPlacementPlain") / 30, 53)    -- Ф3: 53 (each row's own placement, the panel's, and syncToPanel's two)
	budget("D2: At() per width step", get("At") / 30, 0)                              -- Ф0: 50 (ClearRows walked the container) → DF v2: 0
	local g = growth(fpA, footprint(win), 30)
	budget("D2: wrappers kept per width step", g.wrappers, 0)                         -- Ф0: 250 (weak keys, but the wrapper held its key) → DF v2: 0 (Forget)
	budget("D2: materialised kept per width step", g.materialised, 0)                 -- Ф0: 300 (only Destroy() removed) → DF v2: 0
	budget("D2: container children kept per width step", g.children, 0)              -- Ф0: 50 (the bars stayed in _df_children) → DF v2: 0
	budget("D2: live engine widgets kept per width step", g.live, 0)                 -- Ф0: 0 (DestroyWidget does reach them)
	eq("D2: rows still on screen", win.shownCount, N)
	-- and the geometry is right: the row, the fill, the name column, the value column pinned right
	local r5 = win.scroll:GetRow(5)
	eq("D2: the backdrop took the width", win.panel:GetReal()._placement.sizeX, 270)
	eq("D2: the header line took the width", win.header:GetReal()._placement.sizeX, 270 - 8)
	eq("D2: a row took the width", r5:GetReal()._placement.sizeX, 270 - 4)
	eq("D2: its fill follows", r5:GetFill():GetReal()._placement.sizeX, math.floor((270 - 4) * r5:GetPercent() + 0.5))
	eq("D2: its name column grew", r5._nameLabel:GetReal()._placement.sizeX, 270 - 128 - 12 - 21)
	eq("D2: its value column is pinned right", r5._valueLabel:GetReal()._placement.posX, 270 - 8 - 128)
	eq("D2: its hit overlay covers the row", r5._hit:GetReal()._placement.sizeX, 270 - 4)
	eq("D2: the resize grip followed the right edge", win.resizeGrip:GetReal()._placement.posX > 200, true)
end

--------------------------------------------------------------------------------
print("== D3: the same size again, and height-only steps ==")
-- A drag that pauses delivers the same size over and over; a vertical drag changes only the row
-- count. Neither changes any row's width.
do
	win:Resize(270, heightFor(10))
	mock.resetCalls()
	for _ = 1, 10 do win:Resize(270, heightFor(10)) end
	budget("D3: engine calls per repeated size", mock.callsTotal() / 10, 0)            -- Ф0: 1758 (rebuilt all the same) → DF v2: 1706 → Ф3: 0
	mock.resetCalls()
	for i = 1, 10 do win:Resize(270, heightFor(10 + (i % 3))) end
	perLine("per height step", 10)
	budget("D3: engine calls per height step", mock.callsTotal() / 10, 8)              -- Ф0: 1763 → DF v2: 1711 → Ф3: 8 (the backdrop, the container, the footer buttons)
	budget("D3: widgets created per height step", (get("CreateWidgetByDesc") + get("CreateChildByDesc")) / 10, 0)   -- Ф0: 300 → Ф3: 0
end

--------------------------------------------------------------------------------
print("== D8: a shorter list, a resize, the long list again — the pooled tail ==")
-- The list shrank from 50 rows to 10: the scrollbox pools the other 40, hidden. The pool is
-- bounded (the window's row cap), so it is not a leak as long as a resize treats it right: it used
-- to destroy the pushed rows only and leave the hidden ones alive for good (Ф0), then the whole
-- pool and rebuild (DF v2); now it restretches the pool in place, hidden rows included, so the long
-- list comes back with nothing built and every row at the current width.
do
	local small = MDM:NewCombat(false)
	small:SetStartTime(0)
	for i = 1, 10 do
		local a = small:DamageContainer():GetOrCreateActor(200 + i, "Few" .. i, nil, true)
		a.total = (11 - i) * 1000; a.grupo = true; a.classe = CLASSES[i]
	end
	small:SetEndTime(30)
	win:SetCombat(small)
	win:Refresh()
	eq("D8: ten rows on screen", win.shownCount, 10)
	local live = mock.liveWidgets()
	mock.resetCalls()
	win:Resize(271, heightFor(10))
	budget("D8: widgets created by the resize", get("CreateWidgetByDesc") + get("CreateChildByDesc"), 0)   -- Ф0: 70 (the 10 rows rebuilt) → Ф3: 0
	budget("D8: widgets destroyed by the resize", get("DestroyWidget"), 0)                               -- Ф0: 10 (the pushed rows; 40 hidden ones lived on) → DF v2: 50 → Ф3: 0
	eq("D8: engine widgets alive after it", mock.liveWidgets(), live)
	win:SetCombat(combat)
	mock.resetCalls()
	win:Refresh()
	budget("D8: widgets built when the long list returns", get("CreateWidgetByDesc"), 0)                -- Ф0: 40 → Ф3: 0 (the pool had them)
	eq("D8: a pooled row came back at the new width", win.scroll:GetRow(40):GetReal()._placement.sizeX, 271 - 4)
	eq("D8: fifty rows on screen again", win.shownCount, N)
end

--------------------------------------------------------------------------------
print("== D4: the window dragged — 30 moves ==")
-- LibDnD moves the panel; MDM.SyncScrolls re-glues the scroll container on every drag event
do
	local pr = win.panel:GetReal()
	mock.resetCalls()
	for _ = 1, 30 do
		pr._placement.posX = pr._placement.posX + 1   -- the engine moved the panel under us
		win:SyncScroll()
	end
	budget("D4: GetPlacementPlain per move", get("GetPlacementPlain") / 30, 2)         -- Ф0: 2 (the panel, then the container)
	budget("D4: SetPlacementPlain per move", get("SetPlacementPlain") / 30, 1)         -- Ф0: 1 (the container follows)
	budget("D4: other engine calls per move", (mock.callsTotal() - get("GetPlacementPlain") - get("SetPlacementPlain")) / 30, 0)
	eq("D4: the container sits over the panel's rows", win.scroll:GetReal()._placement.posX, pr._placement.posX + 2)
	-- a redraw after the drag does not ask again: the drag's own sync glued the container
	mock.resetCalls()
	win:Refresh()
	budget("D4: GetPlacementPlain on the redraw after a drag", get("GetPlacementPlain"), 0)
end

--------------------------------------------------------------------------------
-- the breakdown window, as Init builds it
--------------------------------------------------------------------------------
local function breakdown(name, outline)
	local window = MDM.CreateBreakdownWindow(DF, nil, {name = name, rows = 10, width = 340,
		spellName = function(id) return "spell " .. tostring(id) end, spellIcon = function(id) return "icon:" .. tostring(id) end})
	window:SetRowOutline(outline)
	window.panel:SetPoint("topleft", 310, -220)
	backend:Open(window.panel)
	window:SetCombat(combat)
	window:SetActor(actors[1])
	return window
end
local bd = breakdown("MDMBreakdown", 2)

print("== D5: the breakdown's Graph tab redrawn — 10 draws ==")
do
	bd:SetBreakdownMode("graph")
	bd:Refresh()
	mock.resetCalls()
	for t = 1, 10 do
		combat.timeline[1][t] = combat.timeline[1][t] + 100   -- the curve moves
		bd:Refresh()
	end
	perLine("per graph draw", 10)
	budget("D5: SetPlacementPlain per graph draw", get("SetPlacementPlain") / 10, 7)    -- Ф0: 7 (the columns whose height moved: the placement guard skips the rest)
	budget("D5: engine calls per graph draw", mock.callsTotal() / 10, 11)             -- Ф0: 11
end

print("== D6: the breakdown's Spells tab on an actor with 120 spells ==")
do
	local a = combat:DamageContainer():GetOrCreateActor(999, "Grinder", nil, true)
	a.total = 120 * 100; a.grupo = true
	for s = 1, 120 do
		local sp = a.spells:GetOrCreateSpell(2000 + s, true)
		sp.total = s * 100 / 2; sp.counter = s
	end
	local function firstDraw(window, mode, formats)
		window:SetActor(a)
		window:SetBreakdownMode("spells")
		mock.resetCalls()
		window:Refresh()
		budget("D6: rows built for 120 spells " .. mode, get("CreateWidgetByDesc"), 50)
		budget("D6: engine calls for the first draw " .. mode, mock.callsTotal(), 1700)
		eq("D6: the window shows the cap " .. mode, window.shownCount, MDM.METER_ROWS_MAX)
		eq("D6: format writes " .. mode, get("SetFormat"), formats)
		eq("D6: one write per label plus header " .. mode, get("SetVal"), 101)
		eq("D6: cached formats " .. mode, get("ToWString"), 101)
	end
	firstDraw(bd, "with thick outline", 100)
	bd:SetActor(actors[1])
	local plain = breakdown("MDMPlain", 0)
	plain:SetBreakdownMode("graph")
	plain:Refresh()
	firstDraw(plain, "without outline", 0)
	backend:Destroy(plain.scroll)
	backend:Destroy(plain.panel)
end

--------------------------------------------------------------------------------
-- the fights window, comparing two closed fights
--------------------------------------------------------------------------------
print("== D7: the fights window's Compare tab redrawn — 10 draws ==")
do
	local other = MDM:NewCombat(false)
	other:SetStartTime(0)
	for i = 1, N do
		local a = other:DamageContainer():GetOrCreateActor(100 + i, "Raider" .. i, nil, true)
		a.total = (N - i + 1) * 900; a.grupo = true; a.classe = CLASSES[(i % #CLASSES) + 1]
	end
	other:SetEndTime(50)
	local fights = {{combat = combat, label = "A"}, {combat = other, label = "B"}}
	local fw = MDM.CreateFightsWindow(DF, nil, {name = "MDMFights", rows = 14, width = 380,
		getFights = function() return fights end, getBosses = function() return {} end,
		getMode = function() return MDM.attributes.damage, 1 end})
	fw.panel:SetPoint("topleft", 310, -500)
	backend:Open(fw.panel)
	fw:Open("compare")
	mock.resetCalls()
	for _ = 1, 10 do fw:Refresh() end
	perLine("per compare draw", 10)
	budget("D7: engine calls per unchanged compare draw", mock.callsTotal() / 10, 0)   -- Ф0: 2 (the scrollbar Show, syncToPanel's ask) → Ф4: 0 (two closed fights, unchanged: not drawn at all)
	fw:Close()
end

--------------------------------------------------------------------------------
-- the cascade menu: 27 rows of fights, a preview beside them
--------------------------------------------------------------------------------
print("== D9: the header menu — opened again, and open over a fight redraw ==")
do
	local menu = MDM.CreateCascadeMenu(DF, nil, {name = "MDMCascade", screen = function() return 1920, 1080 end,
		delay = function() return true end})
	backend:Open(menu.levels[1].panel)
	backend:Open(menu.levels[2].panel)
	local function items()
		local out = {}
		for i = 1, 27 do
			out[i] = {label = "Fight -" .. i .. ": Boss", preview = true, onClick = function() end,
				sub = function() return {{label = "Enemy: Boss", text = true}, {label = "Time: 3:12", text = true},
					{label = "Damage: 1.2M", text = true}, {label = "Ended: 21:40", text = true}} end}
		end
		return out
	end
	local anchor = {x = 40, y = 198, w = 60, h = 20}
	mock.resetCalls()
	menu:Open(items(), anchor, win)
	menu:HoverRow(1, 3, true)
	print("  · the first open and a preview: " .. mock.callsTotal() .. " engine calls, "
		.. (get("CreateWidgetByDesc") + get("CreateChildByDesc")) .. " widgets")
	menu:Close()
	local fp = footprint(win)
	mock.resetCalls()
	menu:Open(items(), anchor, win)
	menu:HoverRow(1, 3, true)
	perLine("the second open and a preview", 1)
	budget("D9: widgets created by a second open", get("CreateWidgetByDesc") + get("CreateChildByDesc"), 0)
	budget("D9: engine calls for a second open and a preview", mock.callsTotal(), 4)                 -- the same entries again: two panels shown, nothing rewritten
	local g = growth(fp, footprint(win), 1)
	budget("D9: wrappers kept by a second open", g.wrappers, 0)
	-- an open menu is a snapshot: a fight redraw under it costs what it costs without it. The same
	-- ten steps are drawn twice — the totals move the same way both times — closed, then open.
	menu:Close()
	local function tenDraws()
		local saved = {}
		for i = 1, N do saved[i] = actors[i].total end
		mock.resetCalls()
		for t = 1, 10 do bumpTotals(t); win:Refresh() end
		local n = mock.callsTotal()
		for i = 1, N do actors[i].total = saved[i] end
		win:Refresh()
		return n
	end
	tenDraws()   -- once to land on the state both measured runs start from
	local closed = tenDraws()
	menu:Open(items(), anchor, win)
	menu:HoverRow(1, 3, true)
	local open = tenDraws()
	menu:Close()
	print(string.format("  · ten redraws: %d engine calls closed, %d open", closed, open))
	eq("D9: an open menu adds nothing to a redraw", open, closed)
end

--------------------------------------------------------------------------------
-- the menu's marks with icons on: a tick, a submenu arrow, a display's icon — each a 12px square
-- at its edge of the row. Anchored twice (the centre, then an edge) the two points stacked and
-- every mark was stretched across the row: lines over the whole menu.
--------------------------------------------------------------------------------
print("== D10: the menu's marks keep their size ==")
do
	local savedIcon = MDM.UiIcon
	MDM.UiIcon = function(name) return "ui:" .. name end
	local menu = MDM.CreateCascadeMenu(DF, nil, {name = "MDMCascadeIcons", rows = 4, subRows = 2,
		delay = function() return true end})
	backend:Open(menu.levels[1].panel)
	menu:Open({
		{label = "Ticked", checked = true, onClick = function() end},
		{label = "More", sub = {{label = "x", text = true}}},
		{label = "Damage", icon = "ModeDamage", checked = true, onClick = function() end},
	}, {x = 40, y = 198, w = 22, h = 20}, win)
	MDM.UiIcon = savedIcon
	local rows = menu.levels[1].rows
	for _, m in ipairs({{rows[1]._check, "the tick"}, {rows[2]._arrow, "the submenu arrow"},
		{rows[3]._icon, "a display's icon"}, {rows[3]._checkR, "the tick beside an icon"}}) do
		local pic, what = m[1], m[2]
		local points = 0
		for _ in pairs(pic._df_points) do points = points + 1 end
		eq("D10: " .. what .. " hangs by one point", points, 1)
		eq("D10: " .. what .. " is 12 wide", pic:GetReal()._placement.sizeX, 12)
	end
	menu:Close()
end

--------------------------------------------------------------------------------
-- the bar tooltip: three blocks, opened in full
--------------------------------------------------------------------------------
print("== D11: the bar tooltip — shown again, and hidden over a fight redraw ==")
do
	local tip = MDM.CreateTooltip(DF, "MDMTip")
	backend:Open(tip.panel)
	tip.panel:Hide()
	local hero = actors[1]
	hero.targets = {}
	for i = 1, 9 do hero.targets["Mob" .. i] = i * 100 end
	for s = 5, 16 do
		local sp = hero.spells:GetOrCreateSpell(1000 + s, true)
		sp.total, sp.counter = s * 10, 1
		if (s > 12) then sp.petName = "Pet" .. (s % 3) end
	end
	local function blocks()
		return MDM.BuildTipBlocks({actor = hero, combat = combat, attr = MDM.attributes.damage, sub = 1, time = 60,
			expand = {true, true, true}, spellName = function(id) return "Spell " .. tostring(id) end})
	end
	mock.resetCalls()
	tip:SetBlocks(blocks()); tip:SetPos(300, 220); tip:Show()
	print("  · the first show, every block in full: " .. mock.callsTotal() .. " engine calls, "
		.. (get("CreateWidgetByDesc") + get("CreateChildByDesc")) .. " widgets, " .. tip.shownRows .. " rows")
	tip:Hide()
	local fp = footprint(win)
	mock.resetCalls()
	tip:SetBlocks(blocks()); tip:SetPos(300, 220); tip:Show()
	perLine("the same bar hovered again", 1)
	budget("D11: widgets created by a second show", get("CreateWidgetByDesc") + get("CreateChildByDesc"), 0)
	budget("D11: engine calls for the same content again", mock.callsTotal(), 2)                          -- the panel shown; no text or placement rewritten
	budget("D11: wrappers kept by a second show", growth(fp, footprint(win), 1).wrappers, 0)
	tip:Hide()
	local function tenDraws()
		local saved = {}
		for i = 1, N do saved[i] = actors[i].total end
		mock.resetCalls()
		for t = 1, 10 do bumpTotals(t); win:Refresh() end
		local n = mock.callsTotal()
		for i = 1, N do actors[i].total = saved[i] end
		win:Refresh()
		return n
	end
	tenDraws()
	local hidden = tenDraws()
	tip:SetBlocks(blocks()); tip:Show()
	local shown = tenDraws()
	tip:Hide()
	eq("D11: a tooltip, hidden or shown, adds nothing to a redraw", shown, hidden)
end

--------------------------------------------------------------------------------
-- "always show me" on the scrolled list: the player's row is one more row, outside the container,
-- over the last row in sight. Moved INTO the list (as the flat path does) it scrolled away with it,
-- and stayed on the row the window had before a height change.
--------------------------------------------------------------------------------
print("== D12: the player's own row stays on the last row in sight ==")
do
	local function pinOf()
		for _, w in pairs(backend.realToWrapper) do if (w._df_name == "MDMPin") then return w end end
	end
	local function top() return win.panel:GetReal()._placement.posY + win.rowTop end
	win:Resize(270, heightFor(10))
	win.showMe, win.meId = true, 100 + 30          -- Raider30: far below ten rows
	mock.resetCalls()
	win:Refresh()
	local pin = pinOf()
	eq("D12: the row exists", pin ~= nil, true)
	eq("D12: ...shown", pin._df_shown, true)
	eq("D12: ...over the tenth row", pin:GetReal()._placement.posY, top() + 9 * 19)
	eq("D12: ...as wide as a row", pin:GetReal()._placement.sizeX, 270 - 4)
	eq("D12: ...with the player's own entry", pin._entry.actor.serial, 130)
	eq("D12: the list under it is untouched", win.scroll:GetRow(10)._entry.actor ~= pin._entry.actor, true)
	mock.resetCalls()
	win:Refresh()
	perLine("an unchanged redraw with the row", 1)
	-- the row asks the engine where the list is scrolled to (GetContainerOffset + GetMaxContainerOffset)
	-- on every redraw — even for a list that fits its window, where the answer cannot matter
	budget("D12: engine calls the row adds to an unchanged redraw", mock.callsTotal(), 2)   -- Ф0 baseline: 2 (the mock did not have the offset calls before; in-game they were always there)
	-- the height changes: it moves to the new last row at once, without a redraw
	win:Resize(270, heightFor(6))
	eq("D12: a shorter window: over the sixth row", pin:GetReal()._placement.posY, top() + 5 * 19)
	win:Resize(300, heightFor(6))
	eq("D12: a wider window: as wide", pin:GetReal()._placement.sizeX, 300 - 4)
	-- the list scrolled down to the player's own row: no second copy; scrolled back: it returns
	local sr = win.scroll:GetReal()
	local hiddenRows = N - 6
	sr._maxOffset = hiddenRows * 19
	sr._offset = 26 * 19        -- rows 27..32 in sight
	win:PollPinned()
	eq("D12: the player's row scrolled into sight: hidden", pin._df_shown, false)
	sr._offset = 0
	win:PollPinned()
	eq("D12: scrolled back: shown again", pin._df_shown, true)
	sr._offset = 40 * 19        -- rows 41..46: the player is ABOVE
	win:PollPinned()
	eq("D12: scrolled past it: still shown", pin._df_shown, true)
	sr._offset, sr._maxOffset = nil, nil
	win:PollPinned()   -- the list is back at the top: the second timer asks, a redraw trusts the last answer
	-- the player among the rows in sight, the window closed, the option off
	win.meId = 100 + 2
	win:Refresh()
	eq("D12: a player in sight needs no such row", pin._df_shown, false)
	win.meId = 100 + 30
	win:Refresh()
	win.panel:Hide(); win:SyncScroll()
	eq("D12: it hides with the window", pin._df_shown, false)
	win.panel:Show(); win:SyncScroll()
	eq("D12: ...and comes back with it", pin._df_shown, true)
	win.showMe = false
	win:Refresh()
	eq("D12: the option off: gone", pin._df_shown, false)
	win.meId = nil
end

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
-- the Valor split (DF v7): a second segment on the rows that have one — an overlay born on the
-- row's first split, sized in place from then on; a row never split costs what it cost (D1).
--------------------------------------------------------------------------------
print("== D13: the Valor split on — 6 rows in two segments, 10 draws, then off ==")
do
	local _, minor = _G.LibStub:GetLibrary("DetailsFramework-Allods")
	eq("D13: the vendored library knows the split (DF v7+)", (minor or 0) >= 7, true)
	-- the rows are pooled and refilled in sort order, so a row is found by the name on it (the totals
	-- carry the bumps of the scenarios above)
	local function rowOf(name)
		for i = 1, N do
			local r = win.scroll:GetRow(i)
			if (r and r._entry and r._entry.name == name) then return r end
		end
	end
	-- five members under the support's Valor, the support itself given credit: six rows split
	for i = 2, 6 do
		actors[i].valor_recv = actors[i].total * 0.2
		actors[i].valor_from = {Raider7 = actors[i].valor_recv}
	end
	actors[7].valor_given = 4500
	actors[7].valor_to = {Raider2 = 4500}
	MDM.valorSplit = true
	mock.resetCalls()
	win:Refresh()
	perLine("the first split draw", 1)
	eq("D13: an overlay born per split row", get("CreateChildByDesc"), 6)
	eq("D13: each fill stepped under its overlay once", get("SetPriority"), 6)
	eq("D13: no other widget born", get("CreateWidgetByDesc"), 0)
	-- the geometry: the support's bar is total + given, its own share its total; a member's bar
	-- keeps its length, its own share four fifths of it
	local top = win.scroll:GetRow(1):GetValue()
	local sup, mem = rowOf("Raider7"), rowOf("Raider2")
	local barW = sup:GetBarWidth()
	eq("D13: the support's bar is total + given", sup:GetValue(), actors[7].total + 4500)
	eq("D13: its overlay is its own total", sup:GetOverlay():GetReal()._placement.sizeX,
		math.floor(barW * (actors[7].total / top) + 0.5))
	eq("D13: its fill is the whole bar's value", sup:GetFill():GetReal()._placement.sizeX,
		math.floor(barW * ((actors[7].total + 4500) / top) + 0.5))
	eq("D13: the fill under the overlay (priority 3)", sup:GetFill():GetReal()._priority, 3)
	eq("D13: the overlay at the bar's corner", sup:GetOverlay():GetReal()._placement.posX, 0)
	eq("D13: a member's row keeps its length", mem:GetValue(), actors[2].total)
	eq("D13: ...its overlay four fifths of it", mem:GetOverlay():GetReal()._placement.sizeX,
		math.floor(barW * (actors[2].total * 0.8 / top) + 0.5))
	eq("D13: a row never split has no overlay", rowOf("Raider1"):GetOverlay(), nil)
	-- ten draws with every value moving: the overlays move in place, nothing is born
	mock.resetCalls()
	for t = 1, 10 do bumpTotals(t); win:Refresh() end
	perLine("per split redraw", 10)
	budget("D13: widgets born per redraw", (get("CreateChildByDesc") + get("CreateWidgetByDesc")) / 10, 0)
	budget("D13: SetPlacementPlain per redraw", get("SetPlacementPlain") / 10, 5 + 6)   -- D1's fills + the six overlays
	budget("D13: SetPriority per redraw", get("SetPriority") / 10, 0)
	budget("D13: Show per redraw", get("Show") / 10, 0)
	budget("D13: engine calls per redraw", mock.callsTotal() / 10, 41 + 6)
	-- the option off: the overlays hide, the fills take the colour back, and a redraw costs D1 again
	MDM.valorSplit = false
	mock.resetCalls()
	win:Refresh()
	eq("D13: off — a split row's overlay hidden", sup:GetOverlay():GetReal()._shown, false)
	eq("D13: off — the support's row is its total again", rowOf("Raider7"):GetValue(), actors[7].total)
	budget("D13: off — nothing born", get("CreateChildByDesc") + get("CreateWidgetByDesc"), 0)
	mock.resetCalls()
	for t = 1, 10 do bumpTotals(t); win:Refresh() end
	budget("D13: off — SetPlacementPlain per redraw (D1)", get("SetPlacementPlain") / 10, 5)
	budget("D13: off — Show per redraw", get("Show") / 10, 0)
	for i = 2, 6 do actors[i].valor_recv, actors[i].valor_from = 0, {} end
	actors[7].valor_given, actors[7].valor_to = 0, {}
end

--------------------------------------------------------------------------------
-- a LIVE fight, the Damage mode (a total and its rate), a raid of 25 in a 10-row window: what the
-- 3 Hz chain pays for each redraw while a fight is on. The clock moves between draws, so every
-- row's "total (rate)" text is rebuilt (and written) even where the digits shown did not change, and
-- every one of the 25 rows is refilled although ten are in sight.
--------------------------------------------------------------------------------
print("== D14: a live fight in the Damage mode (a total and its rate) — 25 actors, a 10-row window, 10 draws ==")
local live = MDM:NewCombat(false)
live:SetStartTime(0)
local liveActors = {}
for i = 1, 25 do
	local a = live:DamageContainer():GetOrCreateActor(200 + i, "Raider" .. i, nil, true)
	a.total = (26 - i) * 1000
	a.grupo = true
	a.classe = CLASSES[(i % #CLASSES) + 1]
	a.start_time, a.end_time = 0, 60
	liveActors[i] = a
end
live.contra = "Boss"
local function liveTick(t)   -- a third of a second of the pull: every raider lands a hit
	for i = 1, 25 do liveActors[i].total = liveActors[i].total + 300 + i end
	win:Refresh(60 + t / 3)
end
do
	win:Resize(270, heightFor(10))
	win:SetCombat(live)
	win:SetMode(MDM.attributes.damage, 1)   -- Damage: "total (rate)", the default view; the rate moves with the clock
	win:Refresh(60)
	local fp = footprint(win)
	mock.resetCalls()
	fills = 0
	collectgarbage("stop")
	local kb0 = collectgarbage("count")
	local n = 0
	for t = 1, 10 do n = n + instructionsOf(liveTick, t) end
	local kb = collectgarbage("count") - kb0
	collectgarbage("restart")
	perLine("per live DPS redraw", 10)
	print(string.format("  · %.1f KB allocated and %d VM instructions per live redraw; %d row fills", kb / 10, n / 10, fills / 10))
	budget("D14: row fills per live redraw", fills / 10, 25)                           -- Ф0 baseline: 25 (every row, ten in sight)
	budget("D14: ToWString per live redraw", get("ToWString") / 10, 26)                 -- Ф0 baseline: 26 (every row's text — the rate moves with the clock — and the header)
	budget("D14: SetVal per live redraw", get("SetVal") / 10, 26)                       -- Ф0 baseline: 26
	budget("D14: engine calls per live redraw", mock.callsTotal() / 10, 73)             -- Ф0 baseline: 72.5 (26 texts, 20.5 fills that moved a pixel, 2 offset reads)
	budget("D14: KB allocated per live redraw", kb / 10, 10.5)                            -- Ф0 baseline: 10.1 (two format strings and a concat per row, a placement table per moved fill)
	budget("D14: VM instructions per live redraw", n / 10, 11400)                          -- Ф0 baseline: 11259 (the entries, the sort, 25 strings, 25 row fills through the library)
	local g = growth(fp, footprint(win), 10)
	budget("D14: wrappers kept per live redraw", g.wrappers, 0)
end

--------------------------------------------------------------------------------
-- the list grows by one row (a raider's first hit, a new mob in a Taken view): the container used
-- to be emptied (RemoveItems) and every row pushed back in, which also reset the scroll position
--------------------------------------------------------------------------------
print("== D15: one more actor joins the live list ==")
do
	win:Refresh(70)
	mock.resetCalls()
	fills = 0
	local a = live:DamageContainer():GetOrCreateActor(300, "Newcomer", nil, true)
	a.total, a.grupo, a.classe = 500, true, "MAGE"
	a.start_time, a.end_time = 0, 70
	win:Refresh(70.3)
	perLine("the list grows by one", 1)
	eq("D15: twenty-six rows on screen", win.shownCount, 26)
	budget("D15: RemoveItems when the list grows by one", get("RemoveItems"), 0)          -- Ф0 baseline: 1 (the whole container emptied) → DF v8: 0
	budget("D15: PushBack when the list grows by one", get("PushBack"), 1)               -- Ф0 baseline: 26 (every row pushed back in) → DF v8: 1 (the new row)
	budget("D15: widgets born when the list grows by one", get("CreateWidgetByDesc") + get("CreateChildByDesc"), 0)   -- the pool holds 50 rows since the first draw
	eq("D15: the new row is the twenty-sixth", win.scroll:GetRow(26)._entry.actor.nome, "Newcomer")
	live:DamageContainer()._ActorTable[26] = nil   -- (the newcomer leaves: D14t draws the twenty-five)
	live:DamageContainer()._NameIndexTable[300] = nil
end

--------------------------------------------------------------------------------
-- the same live fight with the tiered redraw (the option; DF v8): a quick draw of the 3 Hz chain
-- fills the rows in sight and two on either side; the rest keep their last text and are given their
-- entry (a click is right), to be filled by the full draw every third tick, or when the list scrolls
--------------------------------------------------------------------------------
print("== D14t: the live fight, the tiered redraw — quick draws between the full ones ==")
do
	local _, minor = _G.LibStub:GetLibrary("DetailsFramework-Allods")
	eq("D14t: the vendored library knows the ranges (DF v8+)", (minor or 0) >= 8, true)
	win.tiered = true
	win:Refresh(70)   -- a full draw, as the chain's third tick does
	eq("D14t: twenty-five rows", win.shownCount, 25)
	local function liveTickQuick(t)
		for i = 1, 25 do liveActors[i].total = liveActors[i].total + 300 + i end
		win:Refresh(70 + t / 3, true)
	end
	mock.resetCalls()
	fills = 0
	collectgarbage("stop")
	local kb0 = collectgarbage("count")
	local n = 0
	for t = 1, 10 do n = n + instructionsOf(liveTickQuick, t) end
	local kb = collectgarbage("count") - kb0
	collectgarbage("restart")
	perLine("per quick redraw", 10)
	print(string.format("  · %.1f KB allocated and %d VM instructions per quick redraw; %d row fills", kb / 10, n / 10, fills / 10))
	budget("D14t: row fills per quick redraw", fills / 10, 12)                          -- D14: 25 → the ten in sight and two below (the list stands at its top)
	budget("D14t: ToWString per quick redraw", get("ToWString") / 10, 13)                -- D14: 26 → the rows in sight alone: 13 (twelve texts and the header)
	budget("D14t: SetVal per quick redraw", get("SetVal") / 10, 13)                      -- D14: 26 → 13
	budget("D14t: engine calls per quick redraw", mock.callsTotal() / 10, 33)            -- D14: 72.5 → 32.7 (the fills that moved, the texts, the offset asked once)
	budget("D14t: KB allocated per quick redraw", kb / 10, 5.3)                           -- D14: 10.1 → 5.1
	budget("D14t: VM instructions per quick redraw", n / 10, 7750)                         -- D14: 11259 → 7664 (the entries and the sort are the same; twelve rows filled instead of twenty-five)
	-- a row out of sight knows the entry it stands for now (the shared entries are the actors' own)
	local entries = MDM.BuildMeterEntries(live, MDM.attributes.damage, 1, 74, 50)
	eq("D14t: a row out of sight knows its entry", win.scroll:GetRow(20)._entry == entries[20], true)
	-- the full draw (every third tick of the chain) fills them all
	fills = 0
	win:Refresh(74, false)
	eq("D14t: a full draw fills every row", fills, 25)
	-- scrolled down between two full draws: the second timer's poll fills what is stale
	local row = win.scroll:GetRow(20)
	local oldText = row._valueLabel:GetText()
	liveTickQuick(11)
	eq("D14t: off-screen text waits to be formatted", row._valueLabel:GetText(), oldText)
	eq("D14t: the cached text has not been formatted yet", row._entry.right, oldText)
	local sr = win.scroll:GetReal()
	sr._maxOffset, sr._offset = 15 * 19, 10 * 19   -- rows 11..20 in sight now
	fills = 0
	win:PollPinned()
	eq("D14t: scrolled, the stale rows catch up at the poll", fills >= 10, true)
	local value, ct = row._entry.value, live:GetCombatTime(70 + 11 / 3)
	eq("D14t: a scrolled row formats its latest value and rate", row._valueLabel:GetText(),
		MDM.FormatNumber(value) .. " (" .. MDM.FormatNumber(value / ct) .. ")")
	fills = 0
	win:PollPinned()
	eq("D14t: ...once", fills, 0)
	sr._offset, sr._maxOffset = nil, nil
	win.tiered = false
	win:SetCombat(combat)
	win:SetMode(MDM.attributes.damage, 1)
	win:Refresh()
end

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
