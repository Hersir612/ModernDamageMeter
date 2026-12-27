-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/menus.lua
-- What the header buttons' menus hold (the Details! title-bar menus), as item lists for the cascade
-- (window/menu.lua). Built anew on every open, so the marks always show the current view. Nothing
-- here touches a widget or the engine: `api` is how the lists see the addon —
--   api.actions          MDM.Actions (what an entry does)
--   api.view()           -> attribute, sub of the meter
--   api.selection()      -> kind ("current" | "overall" | "fight"), the pinned fight
--   api.segments()       -> the segment manager (current, history, overall)
--   api.lastSub(attr)    -> the sub-display that attribute was last shown in
--   api.watchActive()    -> is the death watch running
--   api.reportN()        -> the report size from the options

local MDM = _G.MDM

local function line(label) return {label = label, text = true} end

-- Combat totals include incoming hits. A newer timeline records only the group's
-- contribution, even when the roster changes. Older timelines include both sides.
local function groupTotal(combat, attr)
	local series = combat.timelineGroupOnly and combat.timeline and combat.timeline[attr]
	local total = 0
	if (series) then
		for _, amount in pairs(series) do total = total + amount end
	else
		local container = combat[attr]
		for _, actor in ipairs(container and container._ActorTable or {}) do
			if (actor.grupo) then total = total + (actor.total or 0) end
		end
	end
	return total
end

-- A few lines about a fight, shown beside its row in the segment menu: whom it was against, how
-- long, what the group did in it, and when it ended (the wall clock is stamped at the fight's end;
-- a fight saved before that was kept has none).
function MDM.FightPreview(combat)
	if (not combat) then return {} end
	local t = (combat.GetCombatTime and combat:GetCombatTime()) or 0
	local damage = groupTotal(combat, 1)
	local out = {}
	if (combat.contra) then out[#out + 1] = line(string.format(L.PREV_ENEMY, combat.contra)) end
	out[#out + 1] = line(string.format(L.PREV_TIME, MDM.FormatMMSS(t)))
	out[#out + 1] = line(string.format(L.PREV_DAMAGE, MDM.FormatNumber(damage)))
	if (t > 0) then out[#out + 1] = line(string.format(L.PREV_RAID_DPS, MDM.FormatNumber(damage / t))) end
	out[#out + 1] = line(string.format(L.PREV_HEALING, MDM.FormatNumber(groupTotal(combat, 2))))
	if (combat.wallEnd) then out[#out + 1] = line(string.format(L.PREV_END, combat.wallEnd)) end
	return out
end
-- ...and about the overall: how many fights are in it, their summed length, the last few of them
function MDM.OverallPreview(overall)
	if (not overall) then return {} end
	local out = {}
	if (overall.mergedN) then out[#out + 1] = line(string.format(L.PREV_MERGED_N, overall.mergedN)) end
	out[#out + 1] = line(string.format(L.PREV_TIME, MDM.FormatMMSS((overall.GetCombatTime and overall:GetCombatTime()) or 0)))
	out[#out + 1] = line(string.format(L.PREV_DAMAGE, MDM.FormatNumber(groupTotal(overall, 1))))
	out[#out + 1] = line(string.format(L.PREV_HEALING, MDM.FormatNumber(groupTotal(overall, 2))))
	local names = overall.mergedNames
	if (type(names) == "table" and #names > 0) then
		out[#out + 1] = line(L.PREV_LAST_FIGHTS)
		for i = 1, #names do out[#out + 1] = line("  " .. tostring(names[i])) end
	end
	return out
end

function MDM.BuildHeaderMenus(api)
	local act = api.actions
	local menus = {}

	-- What is shown. Damage / Healing / Misc each open their sub-displays; a click on the group
	-- itself goes to the one it was last shown in. Under them, what used to be the flat menu's
	-- "Actions": the other windows and the death watch.
	function menus.mode()
		local attr, sub = api.view()
		local function group(a, label)
			local subs = {}
			local modes = MDM.MODES[a]
			local first = nil
			for s = 1, 8 do
				local m = modes[s]
				if (m) then
					first = first or s
					subs[#subs + 1] = {label = m.name, icon = m.icon, checked = (attr == a and sub == s),
						onClick = function() act.setMode(a, s) end}
				end
			end
			local last = api.lastSub(a)
			if (not (last and modes[last])) then last = first end
			return {label = label, checked = (attr == a), sub = subs, onClick = function() act.setMode(a, last) end}
		end
		return {
			group(MDM.attributes.damage, L.MENU_DAMAGE),
			group(MDM.attributes.heal, L.MENU_HEALING),
			group(MDM.attributes.misc, L.MENU_MISC),
			{divider = true},
			{label = L.MENU_TOOLS, sub = {
				{label = L.MENU_BOSSES, onClick = function() act.toggleFights("bosses") end},
				{label = L.MENU_COMPARE, onClick = function() act.toggleFights("compare") end},
				{label = api.watchActive() and L.MENU_WATCH_STOP or L.MENU_WATCH_START, onClick = act.watchToggle},
				{label = L.MENU_WATCH_SHOW, onClick = act.watchShow},
				{label = L.FIGHTS_DEATHS_MENU, onClick = function() act.toggleFights("deathlog") end},
			}},
		}
	end

	-- Which fight: the current one, every fight of the history (newest first, bosses marked), the
	-- overall. A row holds the fight ITSELF, not its number — the history can shift while the menu
	-- is open. Beside each row, a few lines about that fight.
	function menus.segment()
		local kind, pinned = api.selection()
		local segs = api.segments()
		local items = {}
		local cur = segs and segs:GetCurrent()
		items[1] = {label = L.SEG_CURRENT, checked = (kind == "current"), preview = true,
			sub = (cur and not cur:IsEmpty()) and function() return MDM.FightPreview(cur) end or nil,
			onClick = function() act.selectSegment("current") end}
		local n = segs and segs:GetSegmentCount() or 0
		for i = 1, n do
			local c = segs:GetSegment(i)
			local label = MDM.FightLabel(c, i)
			if (c.isBoss) then label = L.SEG_BOSS_MARK .. label end
			items[#items + 1] = {label = label, checked = (kind == "fight" and pinned == c), preview = true,
				sub = function() return MDM.FightPreview(c) end,
				onClick = function() act.selectSegment("fight", c) end}
		end
		local overall = segs and segs:GetOverall()
		items[#items + 1] = {divider = true}
		items[#items + 1] = {label = L.SEG_OVERALL, checked = (kind == "overall"), preview = true,
			sub = overall and function() return MDM.OverallPreview(overall) end or nil,
			onClick = function() act.selectSegment("overall") end}
		return items
	end

	-- Report the current view: the size from the options, and the usual other sizes. With one
	-- channel (the player's own chat — all there is today, see core/report.lua) a size is an entry;
	-- with more, each size opens the channels.
	function menus.report()
		local items = {}
		local n = api.reportN()
		local channels = MDM.AvailableReportChannels()
		local seen = {}
		for _, size in ipairs({n, 3, 5, 10}) do
			if (not seen[size]) then
				seen[size] = true
				local item = {label = string.format(L.MENU_REPORT_TOP, size), onClick = function() act.report(size) end}
				if (#channels > 1) then
					item.sub = {}
					for i, ch in ipairs(channels) do
						item.sub[i] = {label = ch.label, onClick = function() act.report(size, ch.key) end}
					end
				end
				items[#items + 1] = item
			end
		end
		return items
	end

	-- Reset. Nothing here asks "are you sure" in a dialog, so the one that cannot be taken back
	-- takes two clicks: the first only re-captions the row.
	function menus.reset()
		local armed = false
		return {
			{label = L.RESET_OVERALL, onClick = function() act.reset("overall") end},
			{label = L.RESET_FIGHTS, onClick = function() act.reset("fights") end},
			{divider = true},
			{label = L.RESET_ALL, keepOpen = true, onClick = function(it)
				if (armed) then
					api.closeMenu()
					act.reset("all")
				else
					armed = true
					it.label = L.RESET_ALL_CONFIRM
				end
			end},
		}
	end

	return menus
end
