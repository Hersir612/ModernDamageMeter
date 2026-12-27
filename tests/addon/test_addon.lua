-- SPDX-License-Identifier: GPL-3.0-or-later
-- Integration smoke test of the assembled addon WIRING. Run from repo root:
--   luajit Scripts/tests/test_addon.lua
-- Loads the full script chain in the manifest's order on the REAL DetailsFramework-Allods (its widget
-- mock stands for the engine's widgets) under a mock Allods engine, runs Init()/setup(), fires a
-- combat, and asserts the meter window shows the damage. Exercises Init.lua + engine_allods.lua + the
-- parser->classes->window chain end to end; clicks, right clicks and hovers go through the engine's
-- reactions (tests/ui.lua). (On-screen rendering is validated in-game.)

local boot = require("tests.boot")
local ui = require("tests.ui")
boot.ui()   -- the lib + its widget mock (vendored by scripts/vendor-df.sh); the mock owns common/userMods

--------------------------------------------------------------------------------
-- mock Allods engine (filled into the widget mock's common / userMods: what it does not have)
--------------------------------------------------------------------------------
local function fill(into, from) for k, v in pairs(from) do if (into[k] == nil) then into[k] = v end end end
local clockMs = 5000
local regs = {}
local delayedSeq, delayedQueue = 0, {}
local panelBroadcasts = {}
fill(_G.common, {
	LogInfo = function() end,
	EnablePersonalEvent = function() end, DisablePersonalEvent = function() end,
	GetAddonSysName = function() return "UserAddon/ModernDamageMeter" end,
	RegisterEventHandler = function(handler, event, filter) regs[#regs + 1] = {h = handler, e = event, f = filter} end,
	-- filter-aware, like the live engine: unregistering ONE per-unit filter must not
	-- drop the handler's other registrations (single-key filters, the UM model)
	UnRegisterEventHandler = function(handler, event, filter)
		for i = #regs, 1, -1 do
			local r = regs[i]
			if (r.h == handler and r.e == event) then
				if (filter == nil and r.f == nil) then
					table.remove(regs, i)
				elseif (filter ~= nil and r.f ~= nil) then
					local fk, fv = next(filter)
					local rk, rv = next(r.f)
					if (fk == rk and fv == rv) then table.remove(regs, i) end
				end
			end
		end
	end,
	RegisterFrameHandler = function() end,
	RegisterReactionHandler = function() end,
	GetAbsTimeMs = function() return clockMs end,
	GetAddonName = function() return "MDM" end,
	SendUserModsEvent = function(event, payload) panelBroadcasts[#panelBroadcasts + 1] = {event, payload} end,
	-- the live display runs as a chain of delayed calls, not on the frame handler; a virtual
	-- queue lets the test step it. Nothing here fires on its own — RUN_DELAYED does it.
	DelayedCall = function(delayMs, fn, ...)
		delayedSeq = delayedSeq + 1
		delayedQueue[delayedSeq] = {fn = fn, args = {...}}
		return delayedSeq
	end,
	CancelDelayedCall = function(ref)
		if (ref and delayedQueue[ref]) then delayedQueue[ref] = nil; return true end
		return false
	end,
})
-- fire every delayed call that is currently queued (one round; a call that re-arms the chain
-- lands in the NEXT round, so a runaway chain cannot hang the test)
function RUN_DELAYED()
	local due, n = {}, 0
	for ref, c in pairs(delayedQueue) do n = n + 1; due[n] = c; delayedQueue[ref] = nil end
	for i = 1, n do due[i].fn(unpack(due[i].args)) end
	return n
end
local cfgStore = {MDM = {hidden = true}}   -- restart with the meter closed
local mainConfigWrites = 0
function FIRE(event, params)
	for _, r in ipairs(regs) do
		if (r.e == event) then
			if (r.f == nil) then r.h(params)
			else
				local ok = true
				for k, v in pairs(r.f) do if (params[k] ~= v) then ok = false end end
				if (ok) then r.h(params) end
			end
		end
	end
end
fill(_G.userMods, {
	RegisterEscSequence = function() end, NotifyEscSequence = function() end,
	ToWString = function(s) return {ws = s} end,
	FromWString = function(w) if (type(w) == "table") then return w.ws end return w end,
	SendSelfChatMessage = function() end,
	GetGlobalConfigSection = function(name) return cfgStore[name] end,
	SetGlobalConfigSection = function(name, section) cfgStore[name] = section end,
	-- per-character config (what MDM now uses); same in-memory store for the test
	GetAvatarConfigSection = function(name) return cfgStore[name] end,
	SetAvatarConfigSection = function(name, section)
		if (name == "MDM") then mainConfigWrites = mainConfigWrites + 1 end
		cfgStore[name] = section
	end,
})
_G.avatar = {IsAlive = function() return true end, GetId = function() return 1 end, IsExist = function() return true end}
-- IsExist gates GetName (a despawned object makes GetName C-spam the error counter); here
-- every referenced object exists. id 7 is the dead-ally case in the parser test.
-- live combat flag the parser polls each tick (UniverseMeter ShouldCollectData); the test
-- toggles it around the fight so the off-battle timeout fires for the right reason
local inCombatFlag = false
-- buff resolution is the other engine round-trip the addon makes per event; count both halves
local buffInfoCalls, buffTipCalls, buffProducerCalls = 0, 0, 0
_G.object = {
	IsUnit = function() return true end, IsPlayer = function() return true end,
	IsDead = function() return false end, GetHealthInfo = function() end, GetBuffs = function() return {} end,
	GetName = function(id) return {ws = (id == 1 and "Hero") or ("unit" .. tostring(id))} end,
	IsExist = function() return true end,
	IsInCombat = function() return inCombatFlag end,
	GetBuffInfo = function(instId)
		buffInfoCalls = buffInfoCalls + 1
		-- instances 7700..7799 are the Valor scenario's: cast by Ally (2), and the instance says so
		-- for the even ones; the odd ones name no caster (client 18.0: casterId is a BuffInfo field)
		local casterId = (instId >= 7700 and instId < 7800 and instId % 2 == 0) and 2 or nil
		return {texture = "tex" .. tostring(instId), buffId = 900, casterId = casterId}
	end,
	GetBuffProducer = function(instId)
		buffProducerCalls = buffProducerCalls + 1
		return (instId >= 7700 and instId < 7800) and {casterId = 2} or {}
	end,
	GetBuffTooltipInfo = function()
		buffTipCalls = buffTipCalls + 1
		return {description = {ws = "<b>Steady</b>   hands"}}
	end,
}
-- group.GetMembers(): { name = WString, id = ObjectId or nil }. The 2nd member has no id
-- (FAR/offline) — it must be skipped, not turned into a table-keyed roster entry.
_G.group = {GetMembers = function() return { {id = 2, name = {ws = "Ally"}}, {name = {ws = "FarGuy"}} } end}
_G.unit = {GetQuality = function() end, GetRage = function() end, GetClass = function(id) return (id == 1) and {className = "WARRIOR"} or nil end}
-- engine constants exist from load in game; Init builds its quality->rank table on first use
_G.UNIT_QUALITY_COMMON, _G.UNIT_QUALITY_BOSS = 101, 104

local launcher = boot.mock.newWidget("MDMLauncher")
local launcherCaption = launcher:CreateChildByDesc({_tplName = "Caption"})
_G.mainForm = {GetChildUnchecked = function(_, name)
	if (name == "DFHost") then return boot.host end
	if (name == "MDMLauncher") then return launcher end
end}
_G.mainForm.GetChildChecked = _G.mainForm.GetChildUnchecked
local function pressLauncher()
	boot.mock.fireReaction("mdm_toggle_meter", {widget = launcher})
end

--------------------------------------------------------------------------------
-- load the addon chain in AddonDesc order (the lib is loaded already); the last one, Init.lua,
-- runs Init() -> setup() (avatar exists)
--------------------------------------------------------------------------------
boot.load{}

local MDM = _G.MDM


local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-30s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-30s = %s (want %s)", label, tostring(got), tostring(want))) end
end

print("== addon wired up ==")
eq("setup completed", MDM._ready, true)
eq("parser created", MDM.parser ~= nil, true)
eq("window created", MDM.window ~= nil, true)
eq("meter stays closed from the saved config", ui.shown(MDM.window.panel), false)
eq("launcher is visible with the meter closed", launcher:IsVisible(), true)
eq("launcher caption", userMods.FromWString(launcherCaption._vals.text), "mdm")
pressLauncher()
eq("launcher opens the meter after reload", ui.shown(MDM.window.panel), true)
eq("launcher advertises in AOPanel on setup", panelBroadcasts[1][1], "AOPANEL_SEND_ADDON")
FIRE("AOPANEL_START", {})
eq("panel restart advertises MDM again", panelBroadcasts[2][2].sysName, "MDM")
FIRE("AOPANEL_BUTTON_LEFT_CLICK", {sender = "AnotherAddon"})
eq("ignores another addon's AOPanel button", ui.shown(MDM.window.panel), true)
FIRE("AOPANEL_BUTTON_LEFT_CLICK", {sender = "MDM"})
eq("AOPanel click hides the meter", ui.shown(MDM.window.panel), false)
eq("the draggable launcher stays visible", launcher:IsVisible(), true)
FIRE("AOPANEL_BUTTON_LEFT_CLICK", {sender = "MDM"})
eq("AOPanel click opens the meter", ui.shown(MDM.window.panel), true)
eq("roster has avatar", MDM.parser.roster[1], "Hero")
eq("roster has group member (id+name)", MDM.parser.roster[2], "Ally")
-- the nil-id member must be skipped: no table key may poison the roster / per-unit filters
local rosterN, tableKeys = 0, 0
for k in pairs(MDM.parser.roster) do rosterN = rosterN + 1; if (type(k) == "table") then tableKeys = tableKeys + 1 end end
eq("roster = avatar + 1 member (nil-id skipped)", rosterN, 2)
eq("no table keys in roster", tableKeys, 0)
-- the windows on the lib: every drag handle wired (LibDnD keys a handle by the handle itself), the
-- meter's resize grip, and the three lists in three of the host's four static scroll containers
eq("drag handles: the meter's two, options, the fights' two, the breakdown's two", #MDM._dragHandles, 7)
eq("the meter's resize grip is wired", MDM._meterResizeGrip ~= nil, true)
local slots = {}
for _, w in ipairs({MDM.window, MDM.fights, MDM.breakdown}) do slots[#slots + 1] = tostring(w.scroll._df_poolName) end
eq("each list in a static container of its own", slots[1] ~= slots[2] and slots[2] ~= slots[3] and slots[1] ~= slots[3] and not table.concat(slots):find("nil", 1, true), true)

print("== fire a combat -> window shows damage ==")
inCombatFlag = true   -- avatar is now in combat: the per-tick poll keeps the fight open
FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 1000, spellId = 100, sourceName = "Hero", targetName = "Boss"})
FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 50, amount = 9999, sourceName = "Stranger", targetName = "Boss"})  -- non-roster, filtered
FIRE("EVENT_SECOND_TIMER", {})
RUN_DELAYED()   -- the live chain draws (the 1 Hz timer yields to it while the chain is armed)

eq("window shows 1 row", MDM.window.shownCount, 1)
eq("row1 name", ui.name(MDM.window, 1), "1. Hero")
eq("row1 bar value", ui.amount(MDM.window, 1), 1000)
eq("row1 bar full (top)", ui.fill(MDM.window, 1), 1.0)
eq("non-roster filtered out", MDM.parser:GetCombat():DamageContainer():GetActor(99), nil)

print("== /mdm hps switches mode ==")
FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm hps"})
eq("attribute -> heal", MDM.window.attribute, MDM.attributes.heal)

print("== view-state persisted on /mdm change ==")
FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm dtaken"})
eq("mode -> damage taken (sub 3)", MDM.window.sub, 3)
-- A section write makes the client rewrite its whole config file, so a click only MARKS the main
-- section: it is written once nobody is fighting (the fight below ends, then two quiet seconds).
eq("the view is noted", MDM._cfgMain.viewAttr == 1 and MDM._cfgMain.viewSub, 3)
eq("...and nothing is written while the fight is on", mainConfigWrites, 0)

print("== lock button toggles + persists (caption + config) ==")
ui.press(MDM.window.lockBtn)   -- click the lock button
eq("locked after click", MDM._locked, true)
eq("lock noted for the next write", MDM._cfgMain.locked, true)
eq("caption -> Unlock", ui.text(MDM.window.lockBtn), "Unlock")
ui.press(MDM.window.lockBtn)   -- click again -> unlock
eq("unlocked after 2nd click", MDM._locked, false)
eq("caption -> Lock", ui.text(MDM.window.lockBtn), "Lock")

print("== /mdm report prints the current view to chat ==")
local chatLines = {}
_G.userMods.SendSelfChatMessage = function(ws) chatLines[#chatLines + 1] = (type(ws) == "table") and ws.ws or tostring(ws) end
FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})   -- back to the damage view
chatLines = {}
FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm report 3"})
eq("header names the mode", chatLines[1] ~= nil and chatLines[1]:find("Damage Done", 1, true) ~= nil, true)
eq("top row is Hero", chatLines[2] ~= nil and chatLines[2]:find("1. Hero", 1, true) ~= nil, true)
eq("report is not a mode switch (no echo)", chatLines[3], nil)

print("== Shift+left-click on a bar reports that single line (Details!) ==")
_G.KBF_SHIFT = 1   -- keyboard-flag bit; isShift reads bit.band(params.kbFlags, KBF_SHIFT)
FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
FIRE("EVENT_SECOND_TIMER", {})        -- render the damage view (Hero is row 1)
MDM._breakdownActor = nil
MDM.breakdown.panel:Hide()
chatLines = {}
ui.click(MDM.window, 1, {kbFlags = KBF_SHIFT})   -- Shift+left-click row 1
eq("shift-click reported a line", chatLines[1] ~= nil and chatLines[1]:find("Hero", 1, true) ~= nil, true)
eq("shift-click did NOT open the breakdown", MDM._breakdownActor, nil)
ui.click(MDM.window, 1)                            -- plain click opens the breakdown
eq("plain click opened the breakdown", MDM._breakdownActor ~= nil, true)
MDM._breakdownActor = nil; MDM.breakdown.panel:Hide()

print("== right-click a bar opens the switch grid (modes/segments) ==")
ui.rclick(MDM.window, 1, {})   -- opens the in-window switch (overlaid on the meter body)
eq("switch popup opened on right-click", MDM.switch.visible, true)
MDM.switch:ClickCell(2)   -- item 2 = DPS (mode 1/2)
eq("switch closed on pick", MDM.switch.visible, false)
eq("mode switched to DPS via the grid", MDM.window.sub, 2)

print("== raid roster + pets (rebuild on raid event) ==")
_G.raid = {
	IsExist = function() return true end,
	-- raid.GetMembers(): one nested list PER GROUP (the UniverseMeter shape)
	GetMembers = function() return {
		{ {id = 2, name = {ws = "Ally"}}, {id = 3, name = {ws = "Mage"}} },
		{ {id = 4, name = {ws = "Healer"}}, {name = {ws = "FarRaider"}} },   -- id-less: skipped
	} end,
}
_G.unit.GetFollowers = function(id) return (id == 3) and {30} or nil end   -- the Mage's pet
FIRE("EVENT_RAID_CHANGED", {})
local rosterCount = 0
for _ in pairs(MDM.parser.roster) do rosterCount = rosterCount + 1 end
eq("raid roster = avatar + 3 members", rosterCount, 4)
eq("member from the second group", MDM.parser.roster[4], "Healer")
eq("pet mapped to its owner", MDM.parser.petOwners[30], 3)
FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 30, targetId = 50, amount = 700, spellId = 300, sourceName = "Imp", targetName = "Boss"})
eq("pet damage lands on the owner", MDM.parser:GetCombat():DamageContainer():GetActor(3).total, 700)
_G.unit.GetFollowers = function() return nil end
FIRE("EVENT_UNIT_FOLLOWERS_LIST_CHANGED", {id = 3})   -- pet dismissed
-- rebuilds are damped: the first roster event in a quiet second rebuilds at once, every further
-- one coalesces into a single rebuild on the next second timer. This dismiss lands in the same
-- second as the EVENT_RAID_CHANGED above, so it takes the coalesced path.
eq("dismiss coalesced, not applied yet", MDM.parser.petOwners[30], 3)
FIRE("EVENT_SECOND_TIMER", {})
eq("pet unsubscribed on dismiss", MDM.parser.petOwners[30], nil)

print("== roster rebuild storm is coalesced (a raid join fires a dozen events) ==")
FIRE("EVENT_SECOND_TIMER", {})   -- a quiet second: the damper window closes
local rebuilds = 0
local rawGetMembers = _G.raid.GetMembers
_G.raid.GetMembers = function() rebuilds = rebuilds + 1; return rawGetMembers() end
for _ = 1, 12 do FIRE("EVENT_RAID_MEMBER_CHANGED", {}) end
eq("12 roster events -> 1 immediate rebuild", rebuilds, 1)
FIRE("EVENT_SECOND_TIMER", {})
eq("the coalesced rebuild lands on the tick", rebuilds, 2)
FIRE("EVENT_SECOND_TIMER", {})
eq("no rebuild without new events", rebuilds, 2)
FIRE("EVENT_RAID_MEMBER_CHANGED", {})
eq("a later event is served immediately again", rebuilds, 3)
_G.raid.GetMembers = rawGetMembers

print("== deaths view: row click opens the death recap ==")
FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 99, targetId = 2, amount = 4000, spellId = 5, sourceName = "Boss",
	targetName = "Ally", lethal = true, sequenceId = 55})
FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm deaths"})
FIRE("EVENT_SECOND_TIMER", {})
eq("deaths row shown for Ally", ui.name(MDM.window, 1):find("Ally", 1, true) ~= nil, true)
ui.click(MDM.window, 1)
eq("breakdown opened on the Death tab", MDM.breakdown.bmode, "death")
eq("recap shows the killing blow", ui.name(MDM.breakdown, 1):find("killing blow", 1, true) ~= nil, true)

print("== fight end persists segments to config ==")
inCombatFlag = false   -- combat genuinely ends: the poll now accrues off-battle and stops
FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = false, objectId = 1})
for _ = 1, 9 do FIRE("EVENT_SECOND_TIMER", {}) end
eq("the closed fight waits for its recap update before writing", cfgStore["MDM_fight1"], nil)
clockMs = clockMs + 4000
FIRE("EVENT_UNIT_DAMAGE_RECEIVED_UPDATE", {targetId = 2, sequenceId = 55, sourceId = 99, sourceName = "Late Boss", isFinalEvent = true})
FIRE("EVENT_SECOND_TIMER", {})
local savedFight = cfgStore["MDM_fight1"]
local restoredFight = savedFight and MDM.RestoreCombat(savedFight)
eq("the fight in its own section", restoredFight ~= nil and restoredFight.totals[1] > 0, true)
local savedAlly = restoredFight and restoredFight:MiscContainer():GetActor("Ally")
local savedRecap = savedAlly and savedAlly.deathLog[1].events
eq("the saved recap contains the final source", savedRecap and savedRecap[#savedRecap].source, "Late Boss")
eq("...stamped with its place in the order", savedFight ~= nil and savedFight.seq, 1)
eq("no index section beside it", cfgStore["MDM_fights"], nil)
eq("the overall is not written with the fight", cfgStore["MDM_overall"], nil)
for _ = 1, 10 do FIRE("EVENT_SECOND_TIMER", {}) end   -- ...but once it has been quiet for a while
eq("overall written after the quiet wait", cfgStore["MDM_overall"] ~= nil and MDM.RestoreCombat(cfgStore["MDM_overall"].combat).totals[1] > 0, true)
eq("and the main section, with the view clicked in the fight", cfgStore["MDM"] ~= nil and cfgStore["MDM"].viewAttr, 4)
eq("...carrying no fights", (cfgStore["MDM"] or {}).segments, nil)

print("== dtaken row click opens the taken view ==")
FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm dtaken"})
FIRE("EVENT_SECOND_TIMER", {})
MDM._breakdownActor = nil   -- reset the click toggle (the deaths section left Ally open)
ui.click(MDM.window, 1)      -- Ally: 4000 taken from the Boss's killing blow
eq("breakdown in taken mode", MDM.breakdown.bmode, "taken")
eq("taken row names the attacker", ui.name(MDM.breakdown, 1):find("Boss", 1, true) ~= nil, true)

print("== the header buttons: mode menu in two levels, the reset menu ==")
-- the row of a menu level whose caption contains `text` (a shown row; captions come from L)
local function menuRow(level, text)
	local lv = MDM.menu.levels[level]
	if (not lv.shown) then return nil end
	for i, b in ipairs(lv.rows) do
		if (ui.shown(b) and ui.text(b) and ui.text(b):find(text, 1, true)) then return i end
	end
	return nil
end
local HB = MDM.window.headerBtns
eq("no Menu button in the footer any more", MDM.window.menuBtn, nil)
ui.press(HB.mode)
eq("the mode button opens its menu", MDM.menu.visible, true)
eq("...with the attribute groups", menuRow(1, L.MENU_DAMAGE) ~= nil and menuRow(1, L.MENU_HEALING) ~= nil and menuRow(1, L.MENU_MISC) ~= nil, true)
eq("...and no mode at the first level", menuRow(1, MDM.MODES[1][2].name), nil)
MDM.menu:HoverRow(1, menuRow(1, L.MENU_DAMAGE), true)
local dpsRow = menuRow(2, MDM.MODES[1][2].name)
eq("the damage group lists DPS at the second level", dpsRow ~= nil, true)
MDM.menu:ClickRow(2, dpsRow)
eq("mode switched via the menu", MDM.window.sub, 2)
eq("menu closed on pick", MDM.menu.visible, false)
ui.press(HB.mode)   -- reopen: items rebuilt, DPS now checked
MDM.menu:HoverRow(1, menuRow(1, L.MENU_DAMAGE), true)
eq("current mode shows checked", ui.text(MDM.menu.levels[2].rows[menuRow(2, MDM.MODES[1][2].name)]), "[" .. MDM.MODES[1][2].name .. "]")
eq("...and its group", ui.text(MDM.menu.levels[1].rows[menuRow(1, L.MENU_DAMAGE)]):sub(1, 1), "[")
FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm heal"})
eq("a slash command closes nothing it should not", MDM.menu.visible, true)
MDM.menu:ClickRow(1, menuRow(1, L.MENU_DAMAGE))
eq("a click on the group: back to its last sub-display", MDM.window.attribute == 1 and MDM.window.sub, 2)
ui.press(HB.mode); ui.press(HB.mode)
eq("the button's own click closes its menu", MDM.menu.visible, false)
ui.press(HB.mode); ui.press(HB.reset)
eq("another button: its menu instead", MDM.menu:IsOpenFor(HB.reset), true)
eq("the reset menu: three resets", menuRow(1, L.RESET_OVERALL) ~= nil and menuRow(1, L.RESET_FIGHTS) ~= nil and menuRow(1, L.RESET_ALL) ~= nil, true)
local allRow = menuRow(1, L.RESET_ALL)
MDM.menu:ClickRow(1, allRow)
eq("reset everything: the first click only asks", MDM.menu.visible and MDM.parser:GetSegments():GetCurrent() ~= nil, true)
eq("...in the row itself", ui.text(MDM.menu.levels[1].rows[allRow]), L.RESET_ALL_CONFIRM)
MDM.menu:ClickRow(1, allRow)
eq("the second click resets", MDM.menu.visible, false)
eq("reset wiped the history", MDM.parser:GetSegments():GetSegmentCount(), 0)
eq("reset wiped the current fight", MDM.parser:GetCombat(), nil)
eq("wipe persisted: the overall generation advanced", (cfgStore.MDM.overallGeneration or 0) > 0, true)
for _ = 1, 14 do FIRE("EVENT_SECOND_TIMER", {}) end   -- the fight slots go one per quiet second
eq("wipe cleaned up: no overall", cfgStore["MDM_overall"], nil)
eq("wipe persisted: no fight sections", cfgStore["MDM_fight1"], nil)
ui.press(HB.reset)
eq("opened again, the row asks anew", ui.text(MDM.menu.levels[1].rows[menuRow(1, L.RESET_ALL)]), L.RESET_ALL)
MDM.menu:Close()

print("== options: open from the toolbar, values apply + persist ==")
FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 700, spellId = 100, sourceName = "Hero", targetName = "Boss"})
FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
FIRE("EVENT_SECOND_TIMER", {})
eq("fresh fight after the reset", ui.name(MDM.window, 1), "1. Hero")
local writesBeforeOptions = mainConfigWrites
ui.press(HB.mode)
MDM.menu:ClickRow(1, menuRow(1, L.MENU_TOOLS))   -- a click opens a submenu just as hovering does
eq("the tools: journal, comparison, death watch", menuRow(2, L.MENU_BOSSES) ~= nil and menuRow(2, L.MENU_COMPARE) ~= nil and menuRow(2, L.MENU_WATCH_START) ~= nil, true)
eq("options moved out of the tools menu", menuRow(2, L.OPT_TITLE), nil)
ui.press(HB.options)
eq("options closes the menu", MDM.menu.visible, false)
eq("options window opened", MDM.options.visible, true)
ui.press(MDM.options._rows[1].btn)   -- Rank numbers off
eq("rank prefix gone from the row", ui.name(MDM.window, 1), "Hero")
eq("rank noted for the next write", MDM._cfgMain.optRank, false)
ui.press(MDM.options._rows[2].plus)  -- Report top-N 5 -> 6
eq("reportN noted for the next write", MDM._cfgMain.optReportN, 6)
ui.press(MDM.options._rows[1].btn)   -- rank back on (leave a clean state)
eq("rank back on", ui.name(MDM.window, 1), "1. Hero")
eq("always show me is on from the start", MDM.window.showMe, true)
eq("...knowing who that is", MDM.window.meId == 1 and MDM.window.meName, "Hero")
ui.press(MDM.options._rows[10].btn)  -- Always show me off
eq("switched off, it reaches the window", MDM.window.showMe, false)
eq("...and is noted for the next write", MDM._cfgMain.optShowMe, false)
ui.press(MDM.options._rows[10].btn)
eq("and on again", MDM.window.showMe, true)
do
	local button = MDM.options._rows[13].btn
	local dropdown = MDM.menu.levels[1]
	local sample = {{name = "Hero", value = 700, right = "700"}}
	MDM.fights:Render(sample)
	MDM.breakdown:Render(sample)
	local function checkBars(level)
		for _, list in ipairs({MDM.window, MDM.fights, MDM.breakdown}) do
			local bar = ui.row(list, 1)
			for _, label in ipairs({bar._nameLabel, bar._valueLabel}) do
				local real = label:GetReal()
				eq("outline on " .. real._name, tonumber(real._format:match('outline="(%d)"')) or 0, level)
				eq("still readable " .. real._name, real._vals.text.ws, label:GetText())
			end
		end
	end
	checkBars(2)
	eq("dropdown caption", ui.text(button), L.OPT_OUTLINE_THICK)
	ui.press(button)
	eq("outline list above options", dropdown.panel:GetReal()._priority > MDM.options.panel:GetReal()._priority, true)
	eq("current outline marked", dropdown.items[3].checked, true)
	FIRE("SCRIPT_ESCSEQUENCE_CLOSE", {rank = 6})
	eq("Esc leaves options open", MDM.options.visible and not MDM.menu.visible, true)
	for _, v in ipairs({1, 0, 2}) do
		ui.press(button)
		ui.press(dropdown.rows[v + 1])
		eq("outline option saved", MDM._cfgMain.optOutline, v)
		eq("choice closes dropdown", MDM.menu.visible, false)
		eq("choice updates caption", ui.text(button), dropdown.items[v + 1].label)
		checkBars(v)
	end
	ui.press(button)
end
ui.press(MDM.options.closeBtn)
eq("closing options dismisses its dropdown", MDM.menu.visible, false)
eq("options closed", MDM.options.visible, false)
MDM.Popups.openSwitchGrid("modes")
eq("the grid is open before selecting options", MDM.switch.visible, true)
ui.press(HB.options)
eq("options closes the grid and opens its window", not MDM.switch.visible and MDM.options.visible, true)
ui.press(HB.options)
eq("a second click closes options", MDM.options.visible, false)
ui.press(HB.options)
FIRE("SCRIPT_ESCSEQUENCE_CLOSE", {rank = 6})
eq("Esc closes options", MDM.options.visible, false)

print("== the outline dropdown shares the popup and Esc stack ==")
do
	local button = MDM.options._rows[13].btn
	ui.press(HB.mode)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm options"})
	eq("slash options retires the old menu", MDM.options.visible and not MDM.menu.visible, true)
	ui.press(button)
	FIRE("SCRIPT_ESCSEQUENCE_CLOSE", {rank = 6})
	eq("Esc closes only the new menu", MDM.options.visible and not MDM.menu.visible, true)
	ui.press(HB.mode)
	eq("a header menu opened over options", MDM.menu:IsOpenFor(HB.mode), true)
	ui.press(button)
	eq("dropdown replaces another owner", MDM.menu:IsOpenFor(button), true)
	ui.press(button)
	eq("same button closes the dropdown", not MDM.menu.visible and MDM.options.visible, true)
	MDM.Popups.openSwitchGrid("modes")
	ui.press(button)
	eq("dropdown replaces the grid", MDM.menu:IsOpenFor(button) and not MDM.switch.visible, true)
	FIRE("SCRIPT_ESCSEQUENCE_CLOSE", {rank = 6})
	eq("first Esc leaves options", not MDM.menu.visible and MDM.options.visible, true)
	FIRE("SCRIPT_ESCSEQUENCE_CLOSE", {rank = 6})
	eq("next Esc closes options", MDM.options.visible, false)
end

print("== buff events feed the Buffs tab data ==")
FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 7, buffName = {ws = "Might"}})
clockMs = clockMs + 4000
FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = 1, buffId = 7})
local bu = MDM.parser:GetCombat().buff_uptime["Hero"]
eq("uptime by resource from GetBuffInfo when the event lacks it", bu and bu[900] and bu[900].ms, 4000)
eq("the localized name is kept for display", bu and bu[900] and bu[900].name, "Might")

--------------------------------------------------------------------------------
print("== EVENT_INTERFACE_TOGGLE hides/shows the UI (cutscene parity) ==")
_G.ENUM_InterfaceToggle_Target_All = 1
FIRE("EVENT_INTERFACE_TOGGLE", {toggleTarget = 1, hide = true})
eq("UI hidden flag set", MDM._uiHidden, true)
eq("meter panel hidden", ui.shown(MDM.window.panel), false)
eq("launcher hidden with the interface", launcher:IsVisible(), false)
pressLauncher()
FIRE("EVENT_INTERFACE_TOGGLE", {toggleTarget = 1, hide = false})
eq("UI shown flag cleared", MDM._uiHidden, false)
eq("meter panel restored", ui.shown(MDM.window.panel), true)
eq("launcher restored with the interface", launcher:IsVisible(), true)
FIRE("EVENT_INTERFACE_TOGGLE", {toggleTarget = 999, hide = true})   -- ship-progress etc. -> ignored
eq("a non-All toggle is ignored", MDM._uiHidden, false)

print("== live refresh ticker: sub-second redraw only during a fight ==")
-- The DF frame handler is on a 5 ms budget and the engine disables it after 100 overruns, so the
-- sub-second redraw must not run when it has nothing new to show (out of a fight the parser records
-- nothing). The chain is delayed calls, not frames: out of a fight it must not merely return early
-- — it must not be scheduled at all, so the addon costs the client nothing while idle.
local draws = 0
local rawBuild = MDM.BuildMeterEntries
MDM.BuildMeterEntries = function(...) draws = draws + 1; return rawBuild(...) end
inCombatFlag = false
for _ = 1, 6 do FIRE("EVENT_SECOND_TIMER", {}) end   -- close whatever the earlier blocks opened
for _ = 1, 5 do if (RUN_DELAYED() == 0) then break end end   -- drain the expiring chain (bounded)
eq("earlier fights are closed", MDM.parser:IsCollecting(), false)
eq("out of a fight nothing is queued", RUN_DELAYED(), 0)
eq("meter panel has no per-frame subscriber", MDM.window.panel:GetScript("OnUpdate"), nil)
inCombatFlag = true
FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 100, spellId = 100, sourceName = "Hero", targetName = "Boss"})
draws = 0
eq("the opening fight armed the chain", RUN_DELAYED(), 1)
eq("collecting: the chain redraws", draws > 0, true)
draws = 0
eq("the chain re-armed itself", RUN_DELAYED(), 1)
eq("collecting: it keeps redrawing", draws > 0, true)
inCombatFlag = false
for _ = 1, 5 do FIRE("EVENT_SECOND_TIMER", {}) end   -- off-battle window expires -> StopFight
eq("fight stopped", MDM.parser:IsCollecting(), false)
draws = 0
RUN_DELAYED()   -- the pending link fires once more and lets the chain expire
eq("not collecting: the chain skips the redraw", draws, 0)
eq("not collecting: nothing re-armed", RUN_DELAYED(), 0)

-- The 1 Hz floor is revision-gated, not unconditional. Out of a fight the model is frozen, so
-- redrawing every second repeats the previous draw forever — a full RefreshAmounts + sort +
-- Render over every row, including every mob a questing session ever hit. It draws when a fight
-- is live (its clock moves) or when the model actually changed; every view change draws itself.
draws = 0
FIRE("EVENT_SECOND_TIMER", {})
eq("idle + unchanged model: the floor skips the redraw", draws, 0)
local rev = MDM.parser:Revision()
MDM.parser:_touch()   -- stand in for whatever moved the model
eq("the revision moved", MDM.parser:Revision() ~= rev, true)
draws = 0
FIRE("EVENT_SECOND_TIMER", {})
eq("idle + changed model: the floor draws", draws > 0, true)
draws = 0
FIRE("EVENT_SECOND_TIMER", {})
eq("and settles again on the next second", draws, 0)

-- The floor yields to the chain: while a fight is on and the chain is armed, the 1 Hz timer does not
-- draw the same pixels a fourth time each second (it draws a live fight only when nothing else is).
-- And the chain lets itself expire while the interface is hidden; the unhide draws and re-arms it.
inCombatFlag = true
FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 100, spellId = 100, sourceName = "Hero", targetName = "Boss"})
eq("a fight is on again", MDM.parser:IsCollecting(), true)
draws = 0
FIRE("EVENT_SECOND_TIMER", {})
eq("collecting with the chain armed: the floor yields", draws, 0)
draws = 0
eq("the chain is the one drawing", RUN_DELAYED(), 1)
eq("...and it drew", draws > 0, true)
FIRE("EVENT_INTERFACE_TOGGLE", {toggleTarget = 1, hide = true})
draws = 0
RUN_DELAYED()   -- the pending link fires into a hidden interface
eq("hidden: nothing drawn", draws, 0)
eq("hidden: the chain let itself expire", RUN_DELAYED(), 0)
draws = 0
FIRE("EVENT_INTERFACE_TOGGLE", {toggleTarget = 1, hide = false})
eq("shown again: drawn at once", draws > 0, true)
eq("shown again: the chain is re-armed", RUN_DELAYED(), 1)
inCombatFlag = false
for _ = 1, 5 do FIRE("EVENT_SECOND_TIMER", {}) end
for _ = 1, 5 do if (RUN_DELAYED() == 0) then break end end
eq("closed again", MDM.parser:IsCollecting(), false)
MDM.BuildMeterEntries = rawBuild

--------------------------------------------------------------------------------
print("== popups open against the meter's CURRENT position, not where it started ==")
-- DF resolves a SetPoint graph once, at materialisation; LibDnD then drags the window by writing
-- straight onto the REAL widget, so the wrapper's anchor keeps pointing at the original spot.
-- The menu and the options window anchored that way and opened at the meter's start position —
-- including right after login, where LibDnD restores the saved position. They now read the real
-- box at open time (the switch grid always did).
do
	-- where LibDnD left the meter: written onto the engine widget, behind the wrapper's anchor
	local BOX = {posX = 500, posY = 300, sizeX = 320, sizeY = 210}
	local meterReal = MDM.window.panel:GetReal()
	local placedWas = meterReal._placement
	meterReal._placement = BOX   -- the engine answers GetPlacementPlain with a copy of it
	local function at(panel) return ui.point(panel, "topleft") or {} end

	ui.press(HB.seg)   -- open the fight menu
	local box = MDM.window:HeaderBox("seg")
	local mp = ui.point(MDM.menu.levels[1].panel, "topleft")
	eq("menu anchored absolutely", mp ~= nil and mp.relativePoint, "topleft")
	eq("menu x = its button's left edge", mp and mp.x, BOX.posX + box.x)
	eq("menu y = under its button", mp and mp.y, -(BOX.posY + box.y + box.h))
	MDM.menu:Close()

	MDM.Actions.toggleOptions()
	local op = at(MDM.options.panel)
	eq("options x = meter left edge", op.x, BOX.posX)
	eq("options y = below the meter", op.y, -(BOX.posY + BOX.sizeY + 4))
	MDM.options:Close()

	-- once the user dragged the options window (LibDnD keeps a "DnD:<path>" place), it opens where
	-- it was left: no anchoring under the meter any more
	do
		local savedDnD, savedGet = rawget(_G, "DnD"), rawget(_G, "GetConfig")
		rawset(_G, "DnD", {GetWidgetTreePath = function() return "MDMOptions" end})
		local cfg = {}
		rawset(_G, "GetConfig", function(k) return cfg[k] end)
		MDM.options.panel:ClearAllPoints()
		MDM.Actions.toggleOptions()
		eq("options never dragged: under the meter", at(MDM.options.panel).x, BOX.posX)
		MDM.options:Close()
		local getScreen = common.GetPosConverterParams
		local screen = {fullVirtualSizeX = 1920, fullVirtualSizeY = 1080}
		common.GetPosConverterParams = function() return screen end
		local panel = MDM.options.panel
		local w, h = ui.width(panel), ui.height(panel)
		BOX.posX, BOX.posY = 1800, 620
		MDM.Actions.toggleOptions()
		eq("near the bottom: opens above", ui.place(panel).posY, BOX.posY - h - 4)
		eq("near the right: shifts left", ui.place(panel).posX, 1920 - w)
		MDM.options:Close()
		BOX.posX, BOX.posY = -8, 100
		MDM.Actions.toggleOptions()
		eq("left edge stays on screen", ui.place(panel).posX, 0)
		eq("room below: stays below", ui.place(panel).posY, BOX.posY + BOX.sizeY + 4)
		MDM.options:Close()
		cfg["DnD:MDMOptions"] = {posX = 10, posY = 20}
		MDM.options.panel:ClearAllPoints()
		MDM.Actions.toggleOptions()
		eq("options dragged: opens where it was left", ui.point(MDM.options.panel, "topleft"), nil)
		eq("...and opens", MDM.options.visible, true)
		MDM.options:Close()
		local saved = {posX = 1750, posY = 1080 - (h - 20)}
		cfg["DnD:MDMOptions"] = saved
		local real = panel:GetReal()
		real._placement = {posX = saved.posX, posY = saved.posY, sizeX = w, sizeY = h}
		MDM.Actions.toggleOptions()
		eq("saved x fitted to screen", ui.place(panel).posX, 1920 - w)
		eq("saved y fitted to taller window", ui.place(panel).posY, 1080 - h)
		eq("saved x unchanged", saved.posX, 1750)
		eq("saved y unchanged", saved.posY, 1080 - (h - 20))
		MDM.options:Close()
		screen.fullVirtualSizeX, screen.fullVirtualSizeY = 2560, 1440
		MDM.Actions.toggleOptions()
		eq("saved x restored on larger screen", ui.place(panel).posX, saved.posX)
		eq("saved y restored on larger screen", ui.place(panel).posY, saved.posY)
		MDM.options:Close()
		common.GetPosConverterParams = getScreen
		rawset(_G, "DnD", savedDnD); rawset(_G, "GetConfig", savedGet)
	end

	-- the meter moves; the next open must follow it
	BOX.posX, BOX.posY = 900, 120
	ui.press(HB.seg)
	eq("menu follows the moved meter", at(MDM.menu.levels[1].panel).x, 900 + box.x)
	-- ...and a drag in progress closes it: it hangs from where the meter was
	FIRE("EVENT_DND_DRAG_TO", {})
	eq("a drag closes the menu", MDM.menu.visible, false)

	-- the switch grid sits under the buttons and the header, over the rows
	ui.rclick(MDM.window, 1, {})
	eq("grid y = the rows' top", at(MDM.switch.panel).y, -(BOX.posY + MDM.window.rowTop))
	ui.press(HB.mode)
	eq("a menu and the grid are never up together", MDM.menu.visible and not MDM.switch.visible, true)
	ui.rclick(MDM.window, 1, {})
	eq("...either way round", MDM.switch.visible and not MDM.menu.visible, true)
	MDM.switch:Close()
	meterReal._placement = placedWas
end

--------------------------------------------------------------------------------
print("== /mdm report survives a setup that never produced a window ==")
-- setup() builds the parser BEFORE the window and can still abort afterwards (no DFHost on
-- mainForm). The parser keeps collecting, so a fight exists with no window to read the current
-- view off — and chatReport indexed MDM.window.attribute straight away.
do
	local savedWindow = MDM.window
	MDM.window = nil
	chatLines = {}
	local ok = pcall(FIRE, "EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm report 3"})
	eq("no error without a window", ok, true)
	eq("it says there is nothing to report", chatLines[1] ~= nil, true)
	MDM.window = savedWindow
end

--------------------------------------------------------------------------------
print("== a re-applied buff is resolved once, not once per application ==")
-- Icon and description are resolved at BUFF_ADDED, while the instance is alive. params.buffId is
-- that instance's ObjectId — a new one every time — so it can never be a cache key; params
-- .resourceId is the buff RESOURCE, and a resource's icon and description do not change at
-- runtime. Every proc used to cost GetBuffInfo + GetBuffTooltipInfo + apitype + four gsubs.
do
	buffInfoCalls, buffTipCalls = 0, 0
	for i = 1, 5 do
		FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 700 + i, resourceId = 4242,
			buffName = {ws = "Steady Hands"}, isNeedVisualize = true})
		FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = 1, buffId = 700 + i, resourceId = 4242,
			buffName = {ws = "Steady Hands"}})
	end
	eq("5 applications -> one GetBuffInfo", buffInfoCalls, 1)
	eq("5 applications -> one GetBuffTooltipInfo", buffTipCalls, 1)

	-- a DIFFERENT buff resource still resolves on its own
	FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 800, resourceId = 4343,
		buffName = {ws = "Other"}, isNeedVisualize = true})
	eq("a new resource resolves once", buffInfoCalls, 2)

	-- and the description is the tooltip text with its markup and runs of spaces cleaned up
	local open = MDM.parser._buffOpen[1]
	local rec
	for _, b in pairs(open or {}) do if (b.name == "Other") then rec = b end end
	eq("description resolved and cleaned", rec and rec.desc, "Steady hands")
end

--------------------------------------------------------------------------------
print("== the Valor split, end to end: the option, the buff's caster, the split row, the probe ==")
do
	eq("off by default", MDM._opt.valorSplit, false)
	ui.press(MDM.options._rows[11].btn)   -- the option on (the LAST row: new options go after it)
	eq("on: the parser writes the shares", MDM.parser.valorSplit, true)
	eq("on: the window draws them", MDM.valorSplit, true)
	eq("on: noted for the next write", MDM._cfgMain.optValorSplit, true)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})
	inCombatFlag = true
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	buffInfoCalls, buffProducerCalls = 0, 0
	-- Ally's Valor on the Hero: the instance names its caster
	FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 7700, resourceId = 5151, buffName = {ws = L.BUFF_VALOR}, isNeedVisualize = true})
	eq("the caster read from the instance", MDM.parser._valorCaster[1], 2)
	eq("...GetBuffProducer not needed", buffProducerCalls, 0)
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 1000, spellId = 100, sourceName = "Hero", targetName = "Boss"})
	FIRE("EVENT_SECOND_TIMER", {})
	RUN_DELAYED()
	local hero, ally = MDM.parser:GetCombat():GetActor(1, 1), MDM.parser:GetCombat():GetActor(1, 2)
	eq("the hero's share", hero and hero.valor_recv, 200)
	eq("the ally credited", ally and ally.valor_given, 200)
	eq("the hero's row: the bar keeps its length", ui.amount(MDM.window, 1), 1000)
	eq("...its own share four fifths", ui.own(MDM.window, 1), 800)
	eq("the ally's row: what it gave", ui.amount(MDM.window, 2), 200)
	eq("...nothing of it its own", ui.own(MDM.window, 2), 0)
	-- a re-apply whose instance names no caster: GetBuffProducer is asked
	FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = 1, buffId = 7700, resourceId = 5151, buffName = {ws = L.BUFF_VALOR}})
	FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 7701, resourceId = 5151, buffName = {ws = L.BUFF_VALOR}, isNeedVisualize = true})
	eq("no caster on the instance: GetBuffProducer asked", buffProducerCalls, 1)
	eq("...and it knew", MDM.parser._valorCaster[1], 2)
	-- the probe: the next application, then it unhooks
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm probe valor 1"})
	eq("probe valor hooked", MDM.parser.probe_buff ~= nil, true)
	FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = 1, buffId = 7701, resourceId = 5151, buffName = {ws = L.BUFF_VALOR}})
	FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 7702, resourceId = 5151, buffName = {ws = L.BUFF_VALOR}, isNeedVisualize = true})
	eq("one application seen: unhooked", MDM.parser.probe_buff, nil)
	eq("...and forgotten", MDM._probeValor, nil)
	FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = 1, buffId = 7702, resourceId = 5151, buffName = {ws = L.BUFF_VALOR}})
	-- the option off again: the next hit is whole, the rows one segment, the ally's row gone
	ui.press(MDM.options._rows[11].btn)
	eq("off: the parser stops", MDM.parser.valorSplit, false)
	eq("off: noted", MDM._cfgMain.optValorSplit, false)
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 1000, spellId = 100, sourceName = "Hero", targetName = "Boss"})
	FIRE("EVENT_SECOND_TIMER", {})
	RUN_DELAYED()
	eq("off: the hero's share unchanged", hero.valor_recv, 200)
	eq("off: the hero's row is one segment", ui.own(MDM.window, 1), nil)
	eq("off: the ally has no row", MDM.window.shownCount, 1)
	inCombatFlag = false
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = false, objectId = 1})
	for _ = 1, 9 do FIRE("EVENT_SECOND_TIMER", {}) end
end

--------------------------------------------------------------------------------
print("== toggling a live self-cast Valor keeps the full bar after a missing caster read ==")
do
	local getBuffs = object.GetBuffs
	object.GetBuffs = function(id) return id == 1 and {7800} or {} end
	local toggle = MDM.options._rows[11].btn
	ui.press(toggle)
	inCombatFlag = true
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	FIRE("EVENT_OBJECT_BUFF_ADDED", {objectId = 1, buffId = 7800, resourceId = 5151,
		buffName = {ws = L.BUFF_VALOR}, casterId = 1})
	ui.press(toggle)
	ui.press(toggle)
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 1000, spellId = 100})
	FIRE("EVENT_SECOND_TIMER", {})
	RUN_DELAYED()
	eq("self-cast keeps all damage", ui.amount(MDM.window, 1), 1000)
	eq("no second segment from an unknown source", ui.own(MDM.window, 1), nil)
	FIRE("EVENT_OBJECT_BUFF_REMOVED", {objectId = 1, buffId = 7800})
	object.GetBuffs = getBuffs
	ui.press(toggle)
	inCombatFlag = false
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = false, objectId = 1})
	for _ = 1, 9 do FIRE("EVENT_SECOND_TIMER", {}) end
	local saved = MDM.RestoreCombat(MDM.PackCombat(MDM.parser:GetCombat()))
	eq("no phantom share after reload", saved:GetActor(1, "Hero").valor_recv, 0)
end

print("== the death watch: slash commands, counting, persistence ==")
do
	_G.common.GetLocalDateTime = function() return {d = 25, m = 9, h = 21, min = 5} end
	chatLines = {}
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm watch start"})
	eq("started", MDM._watch.active, true)
	eq("since stamped", MDM._watch.since, "25.09 21:05")
	-- a death between fights counts at once; the section follows when it is quiet
	local p = MDM.parser
	p.onDeathEdge("Hero", false)
	p.onDeathEdge("Hero", false)
	p.onDeathEdge("Medic", false)
	eq("not written on the spot", cfgStore["MDM_watch"], nil)
	if (p:IsCollecting()) then p:StopFight() end
	for _ = 1, 16 do FIRE("EVENT_SECOND_TIMER", {}) end
	eq("its own section, as a list", type(cfgStore["MDM_watch"] and cfgStore["MDM_watch"].list), "table")
	eq("the main section does not carry it", cfgStore["MDM"].deathWatch, nil)
	eq("the report size set through options was saved on a later write",
		mainConfigWrites > writesBeforeOptions and cfgStore["MDM"].optReportN, 6)
	local saved = {}
	for _, e in ipairs(cfgStore["MDM_watch"].list) do saved[e.n] = e.c end
	eq("Hero counted twice, saved", saved.Hero, 2)
	chatLines = {}
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm watch"})
	eq("show: header", chatLines[1] ~= nil and chatLines[1]:find("since 25.09 21:05, 3 total", 1, true) ~= nil, true)
	eq("show: worst first", chatLines[2] ~= nil and chatLines[2]:find("1. Hero - 2", 1, true) ~= nil, true)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm watch stop"})
	p.onDeathEdge("Hero", false)
	eq("a stopped watch counts nothing", MDM._watch.counts.Hero, 2)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm watch reset"})
	eq("reset empties it", next(MDM._watch.counts), nil)
end

print("== a death is announced to the chat when the option is on ==")
do
	MDM._opt.deathChat = false
	chatLines = {}
	MDM.parser.onDeath({name = "Hero", ability = "Crush", source = "Boss", amount = 1600})
	eq("off by default: silent", #chatLines, 0)
	MDM._opt.deathChat = true
	MDM.parser.onDeath({name = "Hero", ability = "Crush", source = "Boss", amount = 1600})
	eq("announced", chatLines[1] ~= nil and chatLines[1]:find("Hero dies to \"Crush\" 1.6K (Boss)", 1, true) ~= nil, true)
	MDM._opt.deathChat = false
	-- on screen: an alert shows and ages out on the second timer
	MDM._opt.deathScreen = true
	MDM.parser.onDeath({name = "Hero", ability = "Crush", source = "Boss", amount = 1600})
	eq("alert shown", MDM.alerts.shown, true)
	eq("alert text", MDM.alerts.slots[1].label:GetText() ~= nil
		and MDM.alerts.slots[1].label:GetText():find("Hero dies", 1, true) ~= nil, true)
	MDM._opt.deathScreen = false
end

--------------------------------------------------------------------------------
print("== a boss fight lands in the journal, which persists; the fights window opens ==")
do
	local savedUnit = _G.unit.GetQuality
	_G.unit.GetQuality = function() return UNIT_QUALITY_BOSS end
	local before = #MDM._bosses
	local p = MDM.parser
	p:StartFight()
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 777, amount = 5000, spellId = 100, sourceName = "Hero"})
	p:StopFight()
	eq("the boss fight is in the journal", #MDM._bosses, before + 1)
	eq("newest first, with the ranking", MDM._bosses[1].top[1] and MDM._bosses[1].top[1].n, "Hero")
	for _ = 1, 16 do FIRE("EVENT_SECOND_TIMER", {}) end   -- the journal is written when it is quiet
	eq("persisted in its own section", cfgStore["MDM_bosses"] and #cfgStore["MDM_bosses"].list, before + 1)
	eq("the main section does not carry it", cfgStore["MDM"].bossLog, nil)
	_G.unit.GetQuality = savedUnit
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm bosses"})
	eq("/mdm bosses opens the journal", MDM.fights.visible and MDM.fights.view, "bosses")
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm compare"})
	eq("/mdm compare switches to the comparison", MDM.fights.view, "compare")
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm compare"})
	eq("again closes it", MDM.fights.visible, false)
end

--------------------------------------------------------------------------------
print("== /mdm probe: the field inventory, then it unhooks ==")
do
	local logged = {}
	_G.common.LogInfo = function(filter, text) logged[#logged + 1] = filter .. "|" .. text end
	local function tag(name, helpful)
		return {GetInfo = function() return {name = {ws = name}, isHelpful = helpful} end}
	end
	local valor = tag("Valor", true)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm probe 2"})
	eq("hooked", MDM.parser.probe ~= nil, true)
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 10, spellId = 100,
		sourceTags = {valor, tag("Weakness", false)}, targetTags = {}})
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 20, spellId = 100,
		sourceTags = {tag("Valor", true)}})
	FIRE("EVENT_UNIT_HEAL_RECEIVED", {sourceId = 1, targetId = 1, heal = 5, spellId = 7})
	FIRE("EVENT_UNIT_HEAL_RECEIVED", {sourceId = 1, targetId = 1, heal = 5, spellId = 7})
	local all = table.concat(logged, "\n")
	eq("keys dumped once per kind", select(2, all:gsub("dmg keys:", "")), 1)
	eq("the key list names the fields", all:find("sourceTags:table", 1, true) ~= nil, true)
	eq("tags named with helpful flags", all:find("Valor[table,+], Weakness[table,-]", 1, true) ~= nil, true)
	eq("the second Valor is compared with the first", all:find("Valor[table,+]{==false", 1, true) ~= nil, true)
	eq("written to mods.txt under 'common'", logged[1]:sub(1, 7), "common|")
	eq("unhooked after n of each", MDM.parser.probe, nil)
end

--------------------------------------------------------------------------------
print("== /mdm perf: one line per fight end, and the overall's own ==")
do
	local logged = {}
	_G.common.LogInfo = function(_, text) logged[#logged + 1] = text end
	_G.common.GetLocalDateTimeMs = function() return 1700000000000 + clockMs end
	-- Expire the probe scenario's pre-fight queue before counting this one hit.
	for _ = 1, 3 do FIRE("EVENT_SECOND_TIMER", {}) end
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm perf on"})
	inCombatFlag = true
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 900, spellId = 100, sourceName = "Hero", targetName = "Boss"})
	FIRE("EVENT_SECOND_TIMER", {})
	eq("nothing printed while the fight runs", #logged, 1)   -- only the "on" line
	inCombatFlag = false
	for _ = 1, 5 do FIRE("EVENT_SECOND_TIMER", {}) end
	local line = logged[2] or ""
	eq("the fight's end is reported", line:find("fight end:", 1, true) ~= nil, true)
	eq("...the fight's slot write is queued", line:find("slot write queued", 1, true) ~= nil, true)
	eq("combat load summarized", line:find("damage peak/tick 1, actors 2, valor shares 0", 1, true) ~= nil, true)
	local saved = logged[3] or ""
	eq("the fight's write is a line of its own", saved:find("fight saved:", 1, true) ~= nil, true)
	eq("one section written: the fight", saved:find("1 sections", 1, true) ~= nil, true)
	eq("with its weight in the config file", tonumber(saved:match("(%d+) bytes")) ~= nil and tonumber(saved:match("(%d+) bytes")) > 0, true)
	eq("...and the actors it packed, none reused (a fight is packed once)", saved:find("; actors packed %d+, reused 0$") ~= nil, true)
	eq("the overall is not in those lines", #logged, 3)
	for _ = 1, 12 do FIRE("EVENT_SECOND_TIMER", {}) end
	eq("the overall's write is reported apart", (logged[4] or ""):find("overall saved:", 1, true) ~= nil, true)
	eq("...with its actors packed and reused", (logged[4] or ""):find("; actors packed %d+, reused %d+$") ~= nil, true)
	-- a section that packs no combat: the counts were the last fight's, read in game off the boss
	-- log's line ("bosses saved: ... actors packed 59, reused 0" right after a fight of 59 actors)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm watch start"})
	for _ = 1, 3 do FIRE("EVENT_SECOND_TIMER", {}) end
	local watchLine = nil
	for _, l in ipairs(logged) do if (l:find("watch saved:", 1, true)) then watchLine = l end end
	eq("the death watch's write is reported", watchLine ~= nil, true)
	eq("...with no actors: it packs no combat", watchLine ~= nil and watchLine:find("actors", 1, true), nil)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm watch stop"})
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm perf size"})
	local size = logged[#logged]
	eq("/mdm perf size: what the character's sections weigh", size:find("size: %d+ bytes in %d+ sections") ~= nil, true)
	eq("...section by section", size:find("overall %d+") ~= nil and size:find("fight1 %d+") ~= nil, true)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm perf off"})
	eq("off again", logged[#logged]:find("off", 1, true) ~= nil, true)
	eq("no combat counters while off", MDM.parser.traffic, nil)
end

--------------------------------------------------------------------------------
print("== the breakdown's rows go with its window ==")
-- The rows live in a scroll container that is a child of the HOST, not of the breakdown panel: it
-- shows and hides only when SyncScroll tells it to. Closing the window hid the panel and nothing
-- else, so the bars stayed on screen over whatever was behind them — by Esc and by re-click alike.
do
	local bd = MDM.breakdown
	-- what the engine was last told about the container: shown or not
	local function containerShown() return ui.onScreen(bd.scroll) end
	MDM._closeBreakdown(false)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
	FIRE("EVENT_SECOND_TIMER", {})
	ui.click(MDM.window, 1)
	eq("opened", MDM._breakdownActor ~= nil and ui.shown(bd.panel), true)
	ui.press(bd._tabs.spells)   -- an earlier section left the Taken view up, which is empty for this actor
	eq("the list has rows", bd.shownCount > 0, true)
	eq("the rows are shown with the window", containerShown(), true)
	MDM._closeBreakdown(true)   -- the Esc path
	eq("Esc closed the window", ui.shown(bd.panel), false)
	eq("Esc hid the rows too", containerShown(), false)
	eq("...and emptied the list", bd.shownCount, 0)
	ui.click(MDM.window, 1)
	eq("reopened: rows shown", containerShown(), true)
	eq("reopened: the list is filled again", bd.shownCount > 0, true)
	ui.click(MDM.window, 1)      -- re-click the same row closes it
	eq("re-click closed the window", ui.shown(bd.panel), false)
	eq("re-click hid the rows too", containerShown(), false)
end

--------------------------------------------------------------------------------
print("== an overall left from another evening starts over ==")
do
	local overallBefore = MDM.parser:GetSegments():GetOverall()
	eq("there is an overall to lose", overallBefore ~= nil and overallBefore.totals[1] > 0, true)
	-- a fight an hour later keeps adding to it
	clockMs = clockMs + 3600000
	MDM.parser:StartFight()
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 100, spellId = 100, sourceName = "Hero", targetName = "Boss"})
	MDM.parser:StopFight()
	eq("an hour's break: the same overall", MDM.parser:GetSegments():GetOverall(), overallBefore)
	-- the client sat open overnight
	clockMs = clockMs + 7 * 3600000
	MDM.parser:StartFight()
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 250, spellId = 100, sourceName = "Hero", targetName = "Boss"})
	MDM.parser:StopFight()
	local fresh = MDM.parser:GetSegments():GetOverall()
	eq("seven hours later: a new overall", fresh ~= overallBefore, true)
	eq("holding only the new fight", fresh.totals[1], 250)
	eq("the fights themselves are kept", MDM.parser:GetSegments():GetSegmentCount() > 0, true)
end

--------------------------------------------------------------------------------
print("== the meter holds its fight by reference, not by position ==")
do
	local segs = MDM.parser:GetSegments()
	local function pull(amount)
		MDM.parser:StartFight()
		FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = amount, spellId = 100, sourceName = "Hero", targetName = "Boss"})
		MDM.parser:StopFight()
	end
	_G.common.GetLocalDateTime = function() return {d = 8, m = 10, h = 21, min = 40} end
	pull(111); pull(222); pull(333)
	eq("a fight is stamped with the wall clock when it ends", segs:GetCurrent().wallEnd, "08.10 21:40")
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})
	eq("current: the last pull", MDM.window.combat.totals[1], 333)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm prev"})
	local pinned = MDM.window.combat
	eq("one older", pinned.totals[1], 222)
	eq("held as that fight", MDM._seg.kind == "fight" and MDM._seg.combat == pinned, true)
	pull(444)
	FIRE("EVENT_SECOND_TIMER", {})
	eq("a new pull does not move the window off its fight", MDM.window.combat, pinned)
	eq("...which is now two back", segs:GetSegment(2), pinned)
	eq("...and no position is saved while it waits for a slot", MDM._cfgMain.segIndex, nil)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm next"})
	eq("newer: the fight between it and the current one", MDM.window.combat, segs:GetSegment(1))
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm next"})
	eq("newer again: current", MDM._seg.kind, "current")
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm next"})
	eq("...and it stops there", MDM._seg.kind, "current")

	-- the ring the header button walks: Current -> fights, newest first -> Overall -> Current
	local n = segs:GetSegmentCount()
	local seen = {}
	for _ = 1, n + 2 do
		MDM.StepSegment(1, true)
		seen[#seen + 1] = (MDM._seg.kind == "fight") and segs:GetSegment(1) == MDM._seg.combat and "newest" or MDM._seg.kind
	end
	eq("ring: first step is the newest fight", seen[1], "newest")
	eq("ring: after the oldest comes the overall", seen[n + 1], "overall")
	eq("ring: then current again", seen[n + 2], "current")
	MDM.StepSegment(-1, true)
	eq("ring backwards from current: overall", MDM._seg.kind, "overall")

	-- a pinned fight that falls off the history
	MDM.SelectSegmentIndex(n)
	local oldest = MDM._seg.combat
	eq("pinned to the oldest", oldest, segs:GetSegment(n))
	local cap = segs.maxSegments
	segs.maxSegments = n
	pull(555); pull(666)
	segs.maxSegments = cap
	FIRE("EVENT_SECOND_TIMER", {})
	eq("the oldest fight left the history", segs:GetSegment(n) ~= oldest, true)
	eq("...and the window fell back to the current one", MDM._seg.kind, "current")
	eq("...showing it", MDM.window.combat.totals[1], 666)
	eq("a fight that is not in the history cannot be picked", (MDM.SelectSegment("fight", oldest) or MDM._seg.kind), "current")
end

--------------------------------------------------------------------------------
print("== right-click a bar: the modes; with Shift, the fights; with Ctrl, close ==")
do
	local segs = MDM.parser:GetSegments()
	local function cell(text)
		for i, b in ipairs(MDM.switch.cells) do
			if (ui.shown(b) and ui.text(b) and ui.text(b):find(text, 1, true)) then return i end
		end
		return nil
	end
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})
	ui.rclick(MDM.window, 1, {})
	eq("plain: the modes face", cell(MDM.MODES[1][1].name) ~= nil and cell(L.GRID_SEGMENTS) ~= nil, true)
	eq("...with no fight in it", cell(MDM.FightLabel(segs:GetSegment(1), 1)), nil)
	ui.rclick(MDM.window, 1, {})
	eq("a second right click closes it", MDM.switch.visible, false)
	-- the way to the fights that needs no modifier
	ui.rclick(MDM.window, 1, {})
	MDM.switch:ClickCell(cell(L.GRID_SEGMENTS))
	eq("the Fights cell swaps the grid in place", MDM.switch.visible and cell(L.GRID_MODES) ~= nil, true)
	local n = segs:GetSegmentCount()
	eq("every fight of the history is a cell", cell(MDM.FightLabel(segs:GetSegment(n), n)) ~= nil, true)
	local second = segs:GetSegment(2)
	MDM.switch:ClickCell(cell(MDM.FightLabel(second, 2)))
	eq("a fight cell picks that fight", MDM._seg.kind == "fight" and MDM.window.combat, second)
	eq("...and closes the grid", MDM.switch.visible, false)
	ui.rclick(MDM.window, 1, {})
	eq("the modes face marks that a fight is pinned", ui.text(MDM.switch.cells[cell(L.GRID_SEGMENTS)]), "[" .. L.GRID_SEGMENTS .. "]")
	MDM.switch:ClickCell(cell(L.GRID_SEGMENTS))
	eq("the fights face marks which", ui.text(MDM.switch.cells[cell(MDM.FightLabel(second, 2))]):sub(1, 1), "[")
	MDM.switch:ClickCell(cell(L.GRID_MODES))
	eq("...and leads back to the modes", MDM.switch.visible and cell(MDM.MODES[1][1].name) ~= nil, true)
	MDM.switch:Close()
	-- Shift + right click (the client is known to report Shift on a left click; on a right click
	-- it is what /mdm probe keys asks)
	ui.rclick(MDM.window, 1, {kbFlags = 1})
	eq("Shift: straight to the fights", MDM.switch.visible and cell(L.GRID_MODES) ~= nil, true)
	MDM.switch:ClickCell(cell(L.SEG_CURRENT))
	eq("current from there", MDM._seg.kind, "current")
	-- Ctrl: unknown bit -> nothing special; known bit -> the window closes
	ui.rclick(MDM.window, 1, {kbFlags = 2})
	eq("Ctrl with its bit unknown: just the grid", MDM.switch.visible and ui.shown(MDM.window.panel), true)
	MDM.switch:Close()
	MDM.KBF.ctrl = 2
	ui.rclick(MDM.window, 1, {kbFlags = 2})
	eq("Ctrl with its bit known: the meter closes", ui.shown(MDM.window.panel), false)
	eq("...and no grid opens", MDM.switch.visible, false)
	MDM.KBF.ctrl = nil
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm show"})
end

--------------------------------------------------------------------------------
print("== the bar tooltip follows the meter's mode; a held key or the option opens a block in full ==")
do
	local tip = MDM.tooltip
	local function hover(params)
		params = params or {}
		params.active = true
		ui.hover(MDM.window, 1, true, params)
	end
	MDM.parser:StartFight()
	for i = 1, 9 do
		FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 100 * i, spellId = 700 + i, sourceName = "Hero", targetName = "Boss", ability = "Blow" .. i})
	end
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 50, targetId = 1, amount = 4000, spellId = 800, sourceName = "Boss", targetName = "Hero", ability = "Smash"})
	MDM.parser:StopFight()
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
	hover()
	eq("damage: the first block is the spells", tip.heads[1].name:GetText():find(L.TIP_SPELLS, 1, true) ~= nil, true)
	eq("...six of the nine as hovered, and a target", tip.shownRows, MDM.TIP_COMPACT[1] + 1)
	eq("...with a share column", tip.rows[1].pct:GetText():find("%%") ~= nil, true)
	hover({kbFlags = 1})
	eq("Shift held as the cursor arrives: all nine spells", tip.shownRows, 9 + 1)
	MDM._opt.tipFull = true
	hover()
	eq("the option does the same without a key", tip.shownRows, 9 + 1)
	MDM._opt.tipFull = false
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm dtaken"})
	FIRE("EVENT_SECOND_TIMER", {})
	local heroRow
	for i = 1, MDM.window.shownCount do
		local e = ui.entry(MDM.window, i)
		if (e and e.actor and e.actor.nome == "Hero") then heroRow = i end
	end
	ui.hover(MDM.window, heroRow, true)
	eq("damage taken: who hit, not what the actor cast", tip.heads[1].name:GetText(), L.TIP_AGGRESSORS)
	eq("...the boss", tip.rows[1].name:GetText(), "Boss")
	eq("...then with what", tip.rows[2].name:GetText(), "Smash (Boss)")
	ui.hover(MDM.window, heroRow, false)
	eq("leaving hides it", ui.shown(tip.panel), false)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
	FIRE("EVENT_SECOND_TIMER", {})
end

--------------------------------------------------------------------------------
print("== the breakdown's own buttons ==")
do
	local bd = MDM.breakdown
	local segs = MDM.parser:GetSegments()
	local lines = {}
	_G.userMods.SendSelfChatMessage = function(ws) lines[#lines + 1] = (type(ws) == "table") and ws.ws or tostring(ws) end
	local function row(level, text)
		local lv = MDM.menu.levels[level]
		if (not lv.shown) then return nil end
		for i, b in ipairs(lv.rows) do
			if (ui.shown(b) and ui.text(b) and ui.text(b):find(text, 1, true)) then return i end
		end
		return nil
	end
	-- two players in one fight
	MDM.parser:StartFight()
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 900, spellId = 100, sourceName = "Hero", targetName = "Boss", ability = "Slash"})
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 2, targetId = 50, amount = 300, spellId = 101, sourceName = "Ally", targetName = "Boss", ability = "Poke"})
	MDM.parser:StopFight()
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
	FIRE("EVENT_SECOND_TIMER", {})
	ui.click(MDM.window, 1)
	eq("opened on the top player", MDM._breakdownActor.nome, "Hero")
	-- another player
	ui.press(bd._nav.player)
	eq("the player button lists the view's players", row(1, "Hero") ~= nil and row(1, "Ally") ~= nil, true)
	eq("...the shown one marked", ui.text(MDM.menu.levels[1].rows[row(1, "Hero")]):sub(1, 1), "[")
	MDM.menu:ClickRow(1, row(1, "Ally"))
	eq("picking one switches the breakdown", MDM._breakdownActor.nome, "Ally")
	eq("...in the same fight", bd.combat, segs:GetCurrent())
	eq("...and the window stays open", ui.shown(bd.panel), true)
	-- another fight for the same player
	ui.press(bd._nav.segment)
	local older = segs:GetSegment(1)
	eq("the fight button lists the fights", row(1, L.SEG_CURRENT) ~= nil and row(1, MDM.FightLabel(older, 1)) ~= nil, true)
	eq("...the shown one marked", ui.text(MDM.menu.levels[1].rows[row(1, L.SEG_CURRENT)]):sub(1, 1), "[")
	Locales.eng.BD_NO_DATA = "NOT-IN %s"
	lines = {}
	MDM.menu:ClickRow(1, row(1, MDM.FightLabel(older, 1)))
	eq("a fight the player was not in: a line, and nothing changes", lines[1] ~= nil and lines[1]:find("NOT-IN Ally", 1, true) ~= nil and bd.combat, segs:GetCurrent())
	ui.press(bd._nav.player); MDM.menu:ClickRow(1, row(1, "Hero"))
	ui.press(bd._nav.segment)
	MDM.menu:ClickRow(1, row(1, MDM.FightLabel(older, 1)))
	eq("a fight the player was in: the breakdown moves there", bd.combat, older)
	eq("...onto that fight's own record of the player", MDM._breakdownActor == older:GetActor(1, "Hero") or MDM._breakdownActor == older:GetActor(1, 1), true)
	eq("...while the meter stays where it was", MDM.window.combat, segs:GetCurrent())
	-- report
	lines = {}
	ui.press(bd._nav.report)
	eq("report: the window's header", lines[1] ~= nil and lines[1]:find("Hero", 1, true) ~= nil, true)
	eq("...and its rows", lines[2] ~= nil and lines[2]:find("1. ", 1, true) ~= nil, true)
	-- right click: out of a drill first, then the window
	bd:SetBreakdownMode("spells"); bd:Refresh()
	bd:OnRowClick({_id = 100})
	bd._rowRightClick()
	eq("right click in a spell's targets: back to the spells", bd.bmode == "spells" and ui.shown(bd.panel), true)
	bd._rowRightClick()
	eq("right click on the spells: the window closes", MDM._breakdownActor == nil and ui.shown(bd.panel), false)
	ui.click(MDM.window, 1)
	ui.rpress(bd.dragHandle)
	eq("right click on the drag strip closes too", MDM._breakdownActor, nil)
	ui.click(MDM.window, 1)
	ui.press(bd._nav.player)
	ui.press(bd.closeBtn)
	eq("the close button closes the window", MDM._breakdownActor, nil)
	eq("...and a menu it had open", MDM.menu.visible, false)
end

--------------------------------------------------------------------------------
print("== hovering the breakdown: a spell's statistics, the spells used on a target ==")
do
	local bd, tip = MDM.breakdown, MDM.abilityTip
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
	FIRE("EVENT_SECOND_TIMER", {})
	ui.click(MDM.window, 1)
	bd:SetBreakdownMode("spells"); bd:Refresh()
	local spellRow = ui.entry(bd, 1)
	bd._rowHover(spellRow, {active = true, x = 10, y = 10})
	eq("a spell row: the tooltip is up", ui.shown(tip.panel), true)
	eq("...its first line is the hit statistics", tip.lines[1]:GetText():find(L.ST_NORMAL, 1, true) ~= nil, true)
	bd._rowHover(spellRow, {active = false})
	eq("leaving hides it", ui.shown(tip.panel), false)
	bd:SetBreakdownMode("targets"); bd:Refresh()
	local targetRow = ui.entry(bd, 1)
	bd._rowHover(targetRow, {active = true, x = 10, y = 10})
	eq("a target row: titled with the target", tip.title:GetText(), targetRow.name)
	eq("...listing what was used on it, with shares", tip.lines[1]:GetText():find("100.0%", 1, true) ~= nil, true)
	bd._rowHover(targetRow, {active = false})
	MDM._closeBreakdown(false)
end

--------------------------------------------------------------------------------
print("== the option: menus on hover, and the fight button's clicks step ==")
do
	local segs = MDM.parser:GetSegments()
	local btns = MDM.window.headerBtns
	local function enter(key) ui.enter(btns[key], true) end
	local function leave(key) ui.enter(btns[key], false) end
	for _ = 1, 5 do RUN_DELAYED() end   -- drain what the sections above left queued
	MDM.menu:Close()
	enter("mode"); RUN_DELAYED()
	eq("off (the default): resting on a button opens nothing", MDM.menu.visible, false)
	leave("mode")
	MDM._opt.menuHover = true
	enter("options"); RUN_DELAYED()
	eq("hover on options opens neither window nor menu", MDM.options.visible or MDM.menu.visible, false)
	leave("options")
	enter("mode")
	eq("on: not at once", MDM.menu.visible, false)
	RUN_DELAYED()
	eq("...after the wait, the button's menu", MDM.menu:IsOpenFor(btns.mode), true)
	leave("mode"); enter("reset"); RUN_DELAYED()
	eq("moving to another button moves the menu", MDM.menu:IsOpenFor(btns.reset), true)
	MDM.menu:Close()
	leave("reset")
	enter("report"); leave("report"); RUN_DELAYED()
	eq("a cursor that only passed over opens nothing", MDM.menu.visible, false)
	enter("report"); leave("report"); enter("mode"); RUN_DELAYED()
	eq("of two waits, only the last button's opens", MDM.menu:IsOpenFor(btns.mode), true)
	MDM.menu:Close(); leave("mode")
	enter("mode"); MDM.Actions.hide(); RUN_DELAYED()
	eq("a meter closed during the wait opens nothing", MDM.menu.visible, false)
	MDM.Actions.show(); leave("mode")
	-- the fight button, Details!-style
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})
	ui.press(btns.seg)
	eq("left click on the fight button: an older fight, no menu", MDM._seg.combat == segs:GetSegment(1) and not MDM.menu.visible, true)
	ui.rpress(btns.seg)
	eq("right click: newer", MDM._seg.kind, "current")
	enter("seg"); RUN_DELAYED()
	eq("its menu still opens on hover", MDM.menu:IsOpenFor(btns.seg), true)
	MDM.menu:Close(); leave("seg")
	MDM._opt.menuHover = false
	ui.press(btns.seg)
	eq("off again: a left click opens the menu", MDM.menu:IsOpenFor(btns.seg), true)
	MDM.menu:Close()
	ui.rpress(btns.seg)
	eq("...and a right click steps to an older fight", MDM._seg.combat, segs:GetSegment(1))
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})
end

--------------------------------------------------------------------------------
print("== close with X, reopen with mdm, and slash commands ==")
do
	local lines = {}
	_G.userMods.SendSelfChatMessage = function(ws) lines[#lines + 1] = (type(ws) == "table") and ws.ws or tostring(ws) end
	local hintWas = L.CHAT_HIDDEN_HINT
	Locales.eng.CHAT_HIDDEN_HINT = "HINT-X"
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
	ui.click(MDM.window, 1)
	eq("a breakdown is open", MDM._breakdownActor ~= nil, true)
	lines = {}
	ui.press(MDM.window.headerBtns.close)
	eq("hidden", ui.shown(MDM.window.panel), false)
	eq("launcher stays visible after X", launcher:IsVisible(), true)
	eq("the breakdown went with it", MDM._breakdownActor, nil)
	eq("it says how to come back, in the locale's words", lines[1] ~= nil and lines[1]:find("HINT-X", 1, true) ~= nil, true)
	eq("noted for the next write", MDM._cfgMain.hidden, true)
	local drawn = MDM.window.combat
	MDM.parser:StartFight()
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = 9, spellId = 100, sourceName = "Hero", targetName = "Boss"})
	FIRE("EVENT_SECOND_TIMER", {})
	eq("nothing is drawn while it is closed", MDM.window.combat, drawn)
	MDM._setUIHidden(true); MDM._setUIHidden(false)
	eq("a cutscene does not bring it back", ui.shown(MDM.window.panel), false)
	ui.click(MDM.window, 1)
	eq("no breakdown from a closed meter", MDM._breakdownActor, nil)
	DnD.Dragging = 1
	pressLauncher()
	DnD.Dragging = nil
	eq("dragging the launcher does not open the meter", ui.shown(MDM.window.panel), false)
	pressLauncher()
	eq("launcher opens the meter", ui.shown(MDM.window.panel), true)
	eq("...and drawn at once", MDM.window.combat.totals[1], 9)
	eq("the note is gone", MDM._cfgMain.hidden, nil)
	MDM.parser:StopFight()
	pressLauncher()
	eq("launcher also closes the meter", ui.shown(MDM.window.panel), false)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm show"})
	eq("slash command reopens the meter", ui.shown(MDM.window.panel), true)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm toggle"})
	eq("toggle closes", ui.shown(MDM.window.panel), false)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm toggle"})
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm hide"})
	eq("hide closes", ui.shown(MDM.window.panel), false)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm me"})
	eq("me opens the meter", ui.shown(MDM.window.panel), true)
	eq("...and the player's own breakdown", MDM._breakdownActor ~= nil and MDM._breakdownActor.nome, "Hero")
	MDM._closeBreakdown(false)
	do
		local mgr = MDM.parser:GetSegments()
		FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm overall"})
		FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm me"})
		eq("me opens the overall actor", MDM._breakdownActor, mgr:GetOverall():GetActor(1, "Hero"))
		MDM._closeBreakdown(false)
		local saved = MDM.RestoreCombat(MDM.PackCombat(mgr:GetCurrent()))
		table.insert(mgr.segments, 1, saved)
		MDM.Actions.selectSegment("fight", saved)
		FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm me"})
		eq("me opens the restored actor in the selected fight", MDM._breakdownActor, saved:GetActor(1, "Hero"))
		MDM._closeBreakdown(false)
		FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})
		table.remove(mgr.segments, 1)
	end
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm deaths"})
	Locales.eng.CHAT_ME_NONE = "NOT-THERE"
	lines = {}
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm me"})
	eq("me in a view the player is not in: a line, no window", MDM._breakdownActor == nil and lines[1] ~= nil and lines[1]:find("NOT-THERE", 1, true) ~= nil, true)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
	local was = MDM.options.visible
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm options"})
	eq("options toggles the options window", MDM.options.visible, not was)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm config"})
	eq("config toggles the same window back", MDM.options.visible, was)
	Locales.eng.CHAT_HIDDEN_HINT = hintWas

	print("== the mode menu remembers each attribute's last sub-display ==")
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm dps"})
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm overheal"})
	eq("damage: DPS", MDM._lastSub[1], 2)
	eq("healing: overhealing", MDM._lastSub[2], 3)
	eq("...noted for the next write", MDM._cfgMain.lastSub1 == 2 and MDM._cfgMain.lastSub2, 3)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})

	print("== modifier keys: Shift is known, Ctrl and Alt are not until probed ==")
	local sh, ct, al = MDM.ModsOf({kbFlags = 7})
	eq("all bits set: only Shift reads as held", sh == true and ct == false and al, false)
	MDM.KBF.ctrl, MDM.KBF.alt = 2, 4
	sh, ct, al = MDM.ModsOf({kbFlags = 6})
	eq("with the bits known", sh == false and ct == true and al, true)
	MDM.KBF.ctrl, MDM.KBF.alt = nil, nil
	eq("no params", MDM.ModsOf(nil), false)
end

--------------------------------------------------------------------------------
print("== /mdm reset overall | fights | all ==")
do
	local lines = {}
	_G.userMods.SendSelfChatMessage = function(ws) lines[#lines + 1] = (type(ws) == "table") and ws.ws or tostring(ws) end
	local segs = function() return MDM.parser:GetSegments() end
	local function pull(amount, keepOpen)
		MDM.parser:StartFight()
		FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, amount = amount, spellId = 100, sourceName = "Hero", targetName = "Boss"})
		if (not keepOpen) then MDM.parser:StopFight() end
	end
	local function quiet(n) for _ = 1, n do FIRE("EVENT_SECOND_TIMER", {}) end end
	local function fightSections()
		local n = 0
		for name in pairs(cfgStore) do if (name:find("^MDM_fight%d")) then n = n + 1 end end
		return n
	end
	local function reloaded()
		return MDM.NewSegmentStore({get = function(name) return cfgStore["MDM_" .. name] end}):Load(cfgStore.MDM.segments, cfgStore.MDM)
	end
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})
	pull(100); pull(200)
	quiet(14)   -- the overall's quiet write
	eq("fights are saved", fightSections() > 0, true)
	eq("the overall is saved", cfgStore["MDM_overall"] ~= nil, true)

	Locales.eng.CHAT_RESET_USAGE = "USAGE-X"
	lines = {}
	local before = segs():GetSegmentCount()
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm reset"})
	eq("a bare reset only says how", lines[1] ~= nil and lines[1]:find("USAGE-X", 1, true) ~= nil, true)
	eq("...and resets nothing", segs():GetSegmentCount() == before and segs():GetOverall() ~= nil, true)

	-- the overall alone
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm overall"})
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm reset overall"})
	eq("overall: gone", segs():GetOverall(), nil)
	eq("overall: the fights stay", segs():GetSegmentCount(), before)
	eq("overall: its old section awaits cleanup", cfgStore["MDM_overall"] ~= nil, true)
	eq("overall: a reload already excludes it", reloaded():GetOverall(), nil)
	quiet(14)
	eq("overall: the quiet write deletes the section", cfgStore["MDM_overall"], nil)
	eq("overall: the saved fights are untouched", fightSections() > 0, true)
	pull(300)
	eq("the next fight starts a new overall", segs():GetOverall().totals[1], 300)
	quiet(14)
	eq("...which is saved", cfgStore["MDM_overall"] ~= nil, true)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm current"})

	-- the fights alone, with a fight on
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm prev"})
	ui.click(MDM.window, 1)
	eq("a breakdown on an old fight is open", MDM._breakdownActor ~= nil, true)
	pull(400, true)
	local live = MDM.parser:GetCombat()
	local overall = segs():GetOverall()
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm reset fights"})
	eq("fights: the history is empty", segs():GetSegmentCount(), 0)
	eq("fights: the fight that is on goes on", segs():GetCurrent() == live and MDM.parser:IsCollecting(), true)
	eq("fights: the overall is the same object", segs():GetOverall(), overall)
	-- The cutoff is durable while the physical sections wait for quiet ticks.
	eq("fights: the saved sections wait their turn (a fight is on)", fightSections() > 0, true)
	eq("fights: a reload already excludes them", reloaded():GetSegmentCount(), 0)
	eq("fights: the overall's section is kept", cfgStore["MDM_overall"] ~= nil, true)
	eq("fights: the breakdown of a dropped fight closed", MDM._breakdownActor, nil)
	eq("fights: the meter fell back to the current fight", MDM._seg.kind == "current" and MDM.window.combat, live)
	MDM.parser:StopFight()
	eq("the fight that was on lands in the overall", segs():GetOverall().totals[1], 700)
	quiet(14)
	eq("fights: once it is quiet only the fight that was on is saved", fightSections(), 1)
	eq("fights: the main section names no slot any more", MDM._cfgMain.dropSlots, nil)

	-- the fights alone, nothing on: the meter has only the overall left
	pull(50)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm reset fights"})
	eq("fights, out of combat: no current fight either", segs():GetCurrent(), nil)
	eq("...the meter shows the overall rather than nothing", MDM.window.combat, segs():GetOverall())

	-- an old single section is the only copy of the overall
	pull(60)
	MDM._legacySegments = true
	MDM._cfgMain.segments = {fights = {}, overall = MDM.PackCombat(segs():GetOverall())}
	MDM._segStore.overallStale = true
	cfgStore["MDM_overall"] = nil
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm reset fights"})
	eq("legacy: the old copy is kept during migration", cfgStore.MDM.segments ~= nil, true)
	quiet(14)
	eq("legacy: the overall has moved to its own section", cfgStore["MDM_overall"] ~= nil, true)
	eq("legacy: the old copy is dropped following that write", MDM._legacySegments == false and cfgStore.MDM.segments == nil, true)

	-- everything
	pull(70)
	ui.click(MDM.window, 1)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm reset all"})
	eq("all: no fights, no overall", segs():GetSegmentCount() == 0 and segs():GetOverall(), nil)
	eq("all: the old overall's section awaits cleanup", cfgStore["MDM_overall"] ~= nil, true)
	eq("all: a reload immediately excludes the old overall", reloaded():GetOverall(), nil)
	eq("all: a reload immediately excludes the old fights", reloaded():GetSegmentCount(), 0)
	quiet(14)   -- one slot per quiet second
	eq("all: nothing saved once it is quiet", fightSections() == 0 and cfgStore["MDM_overall"] == nil, true)
	eq("all: the meter is empty", MDM.window.combat, nil)
	eq("all: the breakdown closed", MDM._breakdownActor, nil)

	print("== the boss journal is independent of the slot, reset and later options ==")
	local p, quality = MDM.parser, MDM.parser.qualityResolver
	p.qualityResolver = function() return MDM.BOSS_RANK_MIN end
	for _, delay in ipairs({0, 3}) do
		local count = #MDM._bosses
		pull(300 + delay)
		quiet(delay)
		MDM.Actions.reset("fights")
		quiet(14)
		eq("one journal entry after a reset at tick " .. delay, #MDM._bosses, count + 1)
		local journal = MDM.UnpackBossLog(cfgStore.MDM_bosses)
		eq("its snapshot reached disk", journal[1].top[1].a, 300 + delay)
		eq("no fight slot survived the reset", fightSections(), 0)
	end
	local split, roster = MDM._opt.valorSplit, p.roster
	MDM._opt.valorSplit = true
	MDM.Settings.applyOptions()
	p:SetRoster({[1] = "Hero", [2] = "Ally"})
	p:StartFight()
	p:OnBuffAdded({objectId = 1, buffId = 9900, resourceId = 5151, buffName = L.BUFF_VALOR, casterId = 2})
	p:OnDamage({sourceId = 1, targetId = 88, amount = 1000, spellId = 100, targetName = "Boss"})
	p:OnDamage({targetId = 1, sequenceId = 92, amount = 10, spellId = 101})
	p:StopFight()
	local entry = MDM._bosses[1]
	eq("the support is already in the snapshot", entry.top[2] and entry.top[2].n, "Ally")
	MDM._opt.valorSplit = false
	MDM.Settings.applyOptions()
	p:OnSourceUpdate("dmg", {targetId = 1, sequenceId = 92, sourceId = 88, sourceName = "Boss", isFinalEvent = true})
	eq("a late source update keeps the same journal entry", MDM._bosses[1], entry)
	quiet(14)
	local journal = MDM.UnpackBossLog(cfgStore.MDM_bosses)
	eq("the support's original share reached disk", journal[1].top[2] and journal[1].top[2].a, 200)
	p:OnBuffRemoved({objectId = 1, buffId = 9900})
	p:SetRoster(roster)
	p.qualityResolver, MDM._opt.valorSplit = quality, split
	MDM.Settings.applyOptions()
	MDM.Actions.reset("all")
	quiet(14)

	pull(80)
	quiet(14)
	local savedMain = {}
	for key, value in pairs(cfgStore.MDM) do savedMain[key] = value end
	cfgStore.MDM = savedMain
	local write, attempts = _G.userMods.SetAvatarConfigSection, {}
	_G.userMods.SetAvatarConfigSection = function(name, section)
		attempts[#attempts + 1] = name
		if (#attempts == 1) then error("test first write failure") end
		write(name, section)
	end
	lines = {}
	local resetOK, resetError = pcall(FIRE, "EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm reset fights"})
	eq("write failure propagates", not resetOK and tostring(resetError):find("test first write failure", 1, true) ~= nil, true)
	eq("failed reset only attempted the main section", table.concat(attempts, ","), "MDM")
	eq("failed reset has no success message yet", #lines, 0)
	eq("failed reset leaves the previous saved fight available", reloaded():GetSegmentCount(), 1)
	quiet(1)
	eq("the next tick retries only the reset marker", table.concat(attempts, ","), "MDM,MDM")
	eq("accepted reset acknowledges once", #lines, 1)
	eq("accepted reset is durable before cleaning the old slot", fightSections() == 1 and reloaded():GetSegmentCount() == 0, true)
	_G.userMods.SetAvatarConfigSection = write
	quiet(3)

	pull(1000)   -- leave data for the sections below
	quiet(1)
	attempts = {}
	_G.userMods.SetAvatarConfigSection = function(name, section)
		attempts[#attempts + 1] = name
		if (#attempts == 1) then error("test first slot write failure") end
		write(name, section)
	end
	local slotOK, slotError = pcall(quiet, 1)
	eq("slot failure propagates", not slotOK and tostring(slotError):find("test first slot write failure", 1, true) ~= nil, true)
	eq("failed slot write consumed the tick", #attempts, 1)
	eq("failed slot write is not represented as saved", reloaded():GetSegmentCount(), 0)
	quiet(1)
	eq("next tick retries the same slot", #attempts == 2 and attempts[1] == attempts[2], true)
	eq("accepted slot write restores the fight", reloaded():GetSegment(1).totals[1], 1000)
	_G.userMods.SetAvatarConfigSection = write
end

--------------------------------------------------------------------------------
print("== /mdm probe keys: the modifier bits of a row reaction, then it unhooks ==")
do
	local lines = {}
	_G.userMods.SendSelfChatMessage = function(ws) lines[#lines + 1] = (type(ws) == "table") and ws.ws or tostring(ws) end
	local function has(text)
		for _, l in ipairs(lines) do if (l:find(text, 1, true)) then return true end end
		return false
	end
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm damage"})
	FIRE("EVENT_SECOND_TIMER", {})
	MDM._closeBreakdown(false)
	eq("off by default", MDM._probeKeys, nil)
	lines = {}
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm probe keys"})
	eq("the constants are printed as the sandbox has them", has("KBF_CTRL=nil"), true)
	eq("not a view change (no mode echo)", has("mode:"), false)
	lines = {}
	ui.click(MDM.window, 1, {kbFlags = 2})
	eq("a left click prints its flags", has("click kbFlags=2"), true)
	eq("...and the params keys once", has("click keys: kbFlags:number"), true)
	MDM._closeBreakdown(false)
	ui.rclick(MDM.window, 1, {kbFlags = 4})
	eq("a right click now carries its params", has("rclick kbFlags=4"), true)
	if (MDM.switch.visible) then MDM.switch:Close() end
	ui.hover(MDM.window, 1, true, {kbFlags = 1})
	eq("hover enter", has("enter kbFlags=1"), true)
	ui.hover(MDM.window, 1, false)
	eq("hover leave, flags absent", has("leave kbFlags=nil"), true)
	for _ = 1, 12 do
		ui.click(MDM.window, 1, {kbFlags = 0}); MDM._closeBreakdown(false)
		ui.rclick(MDM.window, 1, {}); if (MDM.switch.visible) then MDM.switch:Close() end
		ui.hover(MDM.window, 1, true); ui.hover(MDM.window, 1, false)
	end
	eq("twelve of each, then done", has("keys done"), true)
	eq("...and unhooked", MDM._probeKeys, nil)
	lines = {}
	ui.click(MDM.window, 1, {kbFlags = 2}); MDM._closeBreakdown(false)
	eq("silent afterwards", #lines, 0)

	print("== /mdm probe chat: what could send; fill only prefills ==")
	local filled = nil
	_G.mission = {
		SetChatInputText = function(ws) filled = (type(ws) == "table") and ws.ws or ws end,
		GetChatInput = function() return {text = "x", cursorPos = 1} end,
		SendChatMessageToGroup = function() error("the probe must never send") end,
	}
	lines = {}
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm probe chat"})
	eq("lists the send-like functions", has("SendChatMessageToGroup"), true)
	eq("lists the chat input keys", has("chat input: cursorPos:number text:string"), true)
	eq("nothing was put in the input", filled, nil)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm probe chat fill"})
	eq("fill prefills the input line", filled, "MDM probe")
	_G.mission = nil
end

--------------------------------------------------------------------------------
print("== raid deaths journal opens the exact saved recap ==")
do
	MDM.Actions.selectSegment("current")
	local combat = MDM.parser:GetSegments():GetCurrent()
	local actor = combat:MiscContainer():GetOrCreateActor(2, "Ally", nil, true)
	actor.deathLog = {{tFight = 9, events = {}}, {tFight = 30, events = {}}}
	MDM.Actions.hide()
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm deathlog"})
	eq("slash opens deaths", MDM.fights.view, "deathlog")
	eq("deaths sorted newest first", ui.entry(MDM.fights, 1).time, 30)
	MDM.fights._rowClick(ui.entry(MDM.fights, 2))
	eq("the row opens the death tab", MDM.breakdown.bmode, "death")
	eq("clicked the older death", MDM.breakdown._deathShown, 1)
	eq("the breakdown uses the journal's fight", MDM.breakdown.combat, combat)
	eq("journal shortcut opens the recap from a hidden meter", ui.shown(MDM.breakdown.panel), true)
	MDM._closeBreakdown(false)
end

--------------------------------------------------------------------------------
print("== a removal notification before the roster changes, with and without an object id ==")
do
	local oldGroup, oldRaid = group.GetMembers, raid
	for _, kind in ipairs({"GROUP", "RAID"}) do
		local members
		_G.group.GetMembers = function() return members end
		_G.raid = {IsExist = function() return kind == "RAID" end, GetMembers = function() return {members} end}
		for _, params in ipairs({{name = {ws = "Ally"}}, {id = 2, name = {ws = "Ally"}}}) do
			members = {{id = 2, name = {ws = "Ally"}}}
			FIRE("EVENT_" .. kind .. "_MEMBER_ADDED", members[1])
			FIRE("EVENT_SECOND_TIMER", {})
			FIRE("EVENT_SECOND_TIMER", {})
			eq(kind .. " subscribed before removal", MDM.parser._buffPE[2], true)
			FIRE("EVENT_" .. kind .. "_MEMBER_REMOVED", params)
			eq(kind .. " the list was stale at removal", MDM.parser.roster[2], "Ally")
			members = {}
			FIRE("EVENT_SECOND_TIMER", {})
			FIRE("EVENT_SECOND_TIMER", {})
			eq(kind .. " removed on recheck", MDM.parser.roster[2], nil)
			eq(kind .. " personal events released", MDM.parser._buffPE[2], nil)
			local registered = 0
			for _, r in ipairs(regs) do
				if (r.f and (r.f.sourceId == 2 or r.f.targetId == 2 or r.f.sourceMasterId == 2 or r.f.id == 2)) then
					registered = registered + 1
				end
			end
			eq(kind .. " combat and follower handlers released", registered, 0)
		end
	end
	_G.group.GetMembers, _G.raid = oldGroup, oldRaid
	FIRE("EVENT_RAID_CHANGED", {})
end

print("== repeated perf on preserves a running fight's counters ==")
do
	MDM.Actions.reset("all")
	inCombatFlag = true
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm perf on"})
	FIRE("EVENT_OBJECT_COMBAT_STATUS_CHANGED", {inCombat = true, objectId = 1})
	local function damage()
		FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 50, targetName = "Boss", amount = 100, spellId = 100})
	end
	damage()
	FIRE("EVENT_SECOND_TIMER", {})
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm perf on"})
	eq("kept the peak", MDM.parser.traffic.peak, 1)
	damage()
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm perf on"})
	damage()
	eq("kept the current tick", MDM.parser.traffic.hits, 2)
	FIRE("EVENT_UNKNOWN_SLASH_COMMAND", {text = "/mdm perf off"})
	eq("off releases counters", MDM.parser.traffic, nil)
	inCombatFlag = false
	MDM.parser:StopFight()
end

print("== reopening the breakdown from the meter and navigating back from the overall ==")
do
	local w, bd = MDM.window, MDM.breakdown
	MDM.Actions.setMode(1, 1)
	ui.click(w, 1)
	ui.press(bd._tabs.spells)
	ui.click(w, 1)
	MDM.Actions.setMode(1, 3)
	ui.click(w, 1)
	eq("taken on the boss", bd.bmode, "taken")
	ui.click(w, 1)
	MDM.Actions.setMode(1, 1)
	ui.click(w, 1)
	eq("regular row leaves taken", bd.bmode, "spells")
	eq("the player's own spell", ui.amount(bd, 1), 300)
	ui.press(bd._tabs.targets)
	ui.click(w, 1)
	MDM.Actions.setMode(1, 3)
	ui.click(w, 1)
	ui.click(bd, 1)
	eq("opened a source's spells", bd.bmode, "takenspells")
	ui.click(w, 1)
	MDM.Actions.setMode(1, 1)
	ui.click(w, 1)
	eq("the previous ordinary tab is restored", bd.bmode, "targets")
	eq("the target is from Hero", ui.name(bd, 1), "Boss")
	local current, hero = w.combat, MDM._breakdownActor
	local overall = MDM.parser:GetSegments():GetOverall()
	local function pick(label)
		ui.press(bd._nav.segment)
		MDM.menu:ClickRow(1, menuRow(1, label))
	end
	pick(L.SEG_OVERALL)
	eq("current to overall", bd.combat, overall)
	local group = current:DamageContainer()
	group:GetOrCreateActor(81, "Hero", nil, true, false)
	pick(L.SEG_CURRENT)
	eq("overall to current ignores a nonmember namesake", MDM._breakdownActor, hero)
	pick(L.SEG_OVERALL)
	group:GetOrCreateActor(82, "Hero", nil, true, true)
	pick(L.SEG_CURRENT)
	eq("an ambiguous group name leaves the fight unchanged", bd.combat, overall)
	ui.press(bd.closeBtn)
end

print("== a full reset detaches the pinned bar too ==")
do
	MDM.Actions.reset("all")
	local w = MDM.window
	MDM.parser:StartFight()
	for i = 1, w.visibleRows + 1 do
		FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 1, targetId = 100 + i, targetName = "Mob" .. i, amount = i + 1})
	end
	FIRE("EVENT_UNIT_DAMAGE_RECEIVED", {sourceId = 50, targetId = 1, amount = 1})
	MDM.Actions.setMode(1, 3)
	local pin = ui.pin(w)
	eq("Hero is pinned outside the visible rows", ui.onScreen(pin), true)
	MDM.Actions.reset("all")
	w:PollPinned()
	eq("list empty", w.shownCount, 0)
	eq("pin hidden", ui.onScreen(pin), false)
	eq("pin rank cleared", w._pinIndex, nil)
	ui.press(pin._hit)
	eq("a stale click cannot reopen the old breakdown", MDM._breakdownActor, nil)
end

boot.done(checks, fails)
