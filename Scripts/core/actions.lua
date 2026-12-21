-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/actions.lua — what a click, a menu item and a slash command all
-- end up doing (MDM.Actions): a mode, a fight, a step through them, a report to the chat, the three
-- resets, the fights and options windows, the death watch, the meter shown or hidden, /mdm me.

local MDM = _G.MDM

local SaveQueue, Selection = MDM.SaveQueue, MDM.Selection
local resetSegments = SaveQueue.resetSegments
local forgetOverall, forgetFights = SaveQueue.forgetOverall, SaveQueue.forgetFights
local saveView, segIndexOf = Selection.saveView, Selection.segIndexOf
local activeCombat, segmentLabel = Selection.activeCombat, Selection.segmentLabel
local refreshWindow, setMeterHidden = MDM.Refresh.refreshWindow, MDM.Refresh.setMeterHidden
local applyOptions = MDM.Settings.applyOptions
local dndPlaced, meterBox = MDM.Drag.dndPlaced, MDM.Drag.meterBox

-- the current view's top rows to chat (the Details! report). Platform limit: the chat API
-- is self-only (SendSelfChatMessage is not relayed), so this prints locally.
local function chatReport(n, channel)
	local combat = activeCombat()
	-- the window carries the current view (attribute/sub) the report is built from. setup() can
	-- fail AFTER the parser is live (an error building the windows: runSetup reports it, and does
	-- not run setup again), and the parser keeps collecting — so a fight can exist with no window
	-- to read the mode off. Report nothing rather than indexing nil.
	if (not (combat and MDM.window)) then chatSay(L.CHAT_REPORT_NONE) return end
	MDM.SendReport(MDM.BuildMeterReport(combat, MDM.window.attribute, MDM.window.sub, n, segmentLabel(combat)), channel)
end

-- a SINGLE actor's line to chat (Details! Shift+click on a bar): the actor's rank + name + value
-- in the current view. Falls back to the bare name if the actor isn't ranked in this mode.
local function reportLine(actor)
	local combat = activeCombat()
	if (not (combat and actor)) then return end
	local entries, _, mode = MDM.BuildMeterEntries(combat, MDM.window.attribute, MDM.window.sub)
	for i, e in ipairs(entries) do
		if (e.actor == actor) then
			chatSay(string.format("%s: %d. %s  %s", mode.name, i, e.name, e.right)); return
		end
	end
	chatSay(string.format("%s: %s", mode.name, actor.nome or "?"))
end

-- The three resets (Details! reset menu): everything; the overall alone; the fights alone.
-- After any of them the meter may have nothing left to show, and a window open on a fight that is
-- gone closes.
local function afterReset()
	local combat = activeCombat()
	local w = MDM.window
	if (w and not combat) then
		w:SetCombat(nil)
		w:Render({})
		w:SetHeaderText("00:00  -  " .. L.RESET_TAG)
	end
	local bd = MDM.breakdown
	if (bd and MDM._breakdownActor and MDM._closeBreakdown) then
		local segs = MDM.parser:GetSegments()
		local shown = bd.combat
		if (shown ~= segs:GetCurrent() and shown ~= segs:GetOverall() and not segIndexOf(shown)) then MDM._closeBreakdown(false) end
	end
	refreshWindow()
	saveView()
end
local function resetAll()
	if (not MDM.parser) then return end
	MDM.parser:ResetData()
	applyOptions()   -- ResetData swaps in a fresh segment manager: re-apply the history cap
	MDM.SelectSegment("current")
	afterReset()
	resetSegments(L.CHAT_RESET)
end
local function resetOverall()
	if (not MDM.parser) then return end
	MDM.parser:ResetOverall()
	afterReset()
	forgetOverall(L.CHAT_RESET_OVERALL)
end
local function resetFights()
	if (not MDM.parser) then return end
	MDM.parser:ResetFights()
	afterReset()
	forgetFights(L.CHAT_RESET_FIGHTS)
end

-- What a click, a menu item and a slash command all end up doing — one place each, so the header
-- menus, the switch grid and /mdm cannot drift apart. Each one redraws and notes the view itself.
---@type table<string, function>
MDM.Actions = {}
local function viewChanged()
	refreshWindow()
	saveView()
end
function MDM.Actions.setMode(attr, sub)
	local w = MDM.window
	if (not (w and MDM.MODES[attr] and MDM.MODES[attr][sub])) then return end
	w:SetMode(attr, sub)
	MDM._lastSub[attr] = sub
	viewChanged()
end
function MDM.Actions.selectSegment(kind, combat)
	MDM.SelectSegment(kind, combat)
	viewChanged()
end
function MDM.Actions.selectSegmentIndex(index)
	MDM.SelectSegmentIndex(index)
	viewChanged()
end
function MDM.Actions.step(dir, ring)
	MDM.StepSegment(dir, ring)
	viewChanged()
end
function MDM.Actions.reset(what)
	if (what == "all") then resetAll()
	elseif (what == "overall") then resetOverall()
	elseif (what == "fights") then resetFights()
	else chatSay(L.CHAT_RESET_USAGE) end
end
function MDM.Actions.report(n, channel) chatReport(n or MDM._opt.reportN, channel) end
function MDM.Actions.toggleFights(view)
	if (not MDM.fights) then return end
	if (not MDM.fights.visible) then MDM.Drag.placeBesideMeter(MDM.fights) end
	MDM.fights:Toggle(view)
end
function MDM.Actions.toggleOptions()
	if (not MDM.options) then return end
	-- open under the meter's CURRENT box (see meterBox) — until the user drags it somewhere: then it
	-- opens where it was left, like the breakdown and the fights window
	if (not dndPlaced(MDM.options.panel)) then
		local x, y, _, h = meterBox()
		if (x) then MDM.options.panel:SetPoint("topleft", x, -(y + h + 4)) end
	end
	MDM.options:Toggle()
end
function MDM.Actions.watchToggle()
	if (MDM._watch.active) then MDM._watchApi.stop() else MDM._watchApi.start() end
end
function MDM.Actions.watchShow() MDM._watchApi.show() end
function MDM.Actions.hide() setMeterHidden(true) end
function MDM.Actions.show() setMeterHidden(false) end
function MDM.Actions.toggle() setMeterHidden(not MDM._hidden) end
-- the breakdown of the player's own row in the current view (Details! /details me)
function MDM.Actions.me()
	local w = MDM.window
	local combat = activeCombat()
	if (not (w and combat and MDM._openBreakdown)) then chatSay(L.CHAT_ME_NONE) return end
	local container = combat:GetContainer(w.attribute)
	local name = MDM.parser.roster[MDM._avatarId] or w.meName
	local actor = container and (container:GetActor(MDM._avatarId) or container:GetActor(name))
	if (not actor) then chatSay(L.CHAT_ME_NONE) return end
	if (MDM._hidden) then setMeterHidden(false) end
	w:SetCombat(combat)
	MDM._openBreakdown(actor)
end

-- a single actor's line to the chat (Shift + a left click on a bar): Init's row click
MDM.Actions.reportLine = reportLine
