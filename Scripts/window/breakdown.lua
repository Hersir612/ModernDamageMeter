-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/breakdown.lua
-- Breakdown window: detail for one actor, with Details!-style tabs (Spells | Targets):
--   * Spells  — the actor's abilities by amount (name / % of total / hit count), actor.spells
--   * Targets — who the actor hit/healed by amount, actor.targets[name]
-- A single reused window (the Details! model): Init opens it for the clicked actor; the tab
-- buttons switch the view. Built on MDM.CreateBarList with topPad reserved for the tab row.

local MDM = _G.MDM

-- one shared comparator instead of a fresh closure per sort: every branch of Refresh sorts the
-- same way, and Refresh runs at the display rate while the window is open
local function byValueDesc(a, b) return a.value > b.value end

local function miscActorOf(combat, actor)
	if (not combat) then return nil end
	local attr = MDM.attributes.misc
	local misc = actor.serial ~= nil and combat:GetActor(attr, actor.serial)
	return misc or (actor.nome and combat:GetActor(attr, actor.nome))
end
-- the list is not virtualised (six widgets per row), so a view stops at the window's row cap —
-- cut AFTER the sort and BEFORE the strings are built, so the rows past the cap cost nothing
local function capRows(entries)
	for i = #entries, MDM.METER_ROWS_MAX + 1, -1 do entries[i] = nil end
	return entries
end

-- The spell drill-down's statistics block (TetraMeter's "Подробности"): hit classes with
-- min/avg/max, misses, and what the targets' defences took off. Rendered as bar rows above the
-- per-target split; a row's bar is its share of the spell's total, so the block and the targets
-- below read on one scale.
local STAT_COLOR = {0.45, 0.5, 0.6}
local BUFF_COLOR = {0.55, 0.4, 0.75}
local DEATH_BUFF_ROWS = 10

-- Qualify names across the whole fight, even when the other resource
-- is hidden or falls outside the selected graph interval.
local function distinguishEffects(entries, buffs)
	local seen = {}
	for key, row in pairs(buffs or entries) do
		local name = row.name or key
		seen[name] = (seen[name] or 0) + 1
	end
	for _, row in ipairs(entries) do
		if ((seen[row.name] or 0) > 1) then
			local id = MDM.FightDetail.effectNumber(row._effect)
			if (id) then row.name = row.name .. " [" .. id .. "]" end
		end
	end
end

local function addEffectOptions(entries, selected, tracked)
	for i, entry in ipairs(entries) do
		local key, name = entry._effect, entry._effectName
		if (key == selected) then
			local trackKey = (not tracked[key] and tracked[name]) and name or key
			table.insert(entries, i + 1, {value = 0, name = L.BUFF_HIDE, right = "",
				_effect = key, _effectName = name, _effectKind = "hidden"})
			table.insert(entries, i + 2, {value = 0, name = tracked[trackKey] and L.BUFF_UNTRACK or L.BUFF_TRACK,
				right = "", _effect = trackKey, _effectName = name, _effectKind = "tracked"})
			return
		end
	end
end

local function hiddenRows(hidden)
	local entries = {}
	for key, label in pairs(hidden) do
		local name = type(label) == "string" and label or key
		entries[#entries + 1] = {value = 0, name = name, right = L.BUFF_RESTORE, _effect = key}
	end
	distinguishEffects(entries)
	table.sort(entries, function(a, b) return a.name < b.name end)
	if (#entries == 0) then entries[1] = {value = 0, name = L.BUFF_EXCLUSIONS_EMPTY, right = ""} end
	return entries
end

-- A death recap as display rows, newest first. Consecutive events that are the same thing — same
-- kind, spell, source, in the same second before the death — fold into one "xN" row (a DoT's ticks,
-- a flurry of autoattacks), keeping the sum and the health after the LAST of them.
-- Each row: {text, right, amount, hp (0..100 or nil), kind, spellId}. Exposed for the tests.
function MDM.DeathRecapRows(death, spellName)
	local rows = {}
	local events = death.events or {}
	local last
	for i = #events, 1, -1 do
		local ev = events[i]
		local dt = math.max(0, ((death.tMs or 0) - (ev.tMs or death.tMs or 0)) / 1000)
		local sec = math.floor(dt)
		local nm = ev.ability or (spellName and spellName(ev.spellId)) or "?"
		if (last and not ev.lethal and not last.lethal and last.kind == ev.kind and last.nm == nm
			and last.source == ev.source and last.sec == sec and (last.miss ~= nil) == (ev.miss ~= nil)) then
			last.count = last.count + 1
			last.amount = last.amount + (ev.amount or 0)
			last.crit = last.crit or ev.crit
		else
			last = {kind = ev.kind, nm = nm, source = ev.source, sec = sec, dt = dt, count = 1,
				amount = ev.amount or 0, hp = ev.hp, lethal = ev.lethal, crit = ev.crit,
				miss = ev.miss, spellId = ev.spellId}
			rows[#rows + 1] = last
		end
	end
	for _, r in ipairs(rows) do
		local nm = r.nm
		if (r.crit) then nm = nm .. " " .. L.DEATH_CRIT end
		if (r.count > 1) then nm = nm .. " x" .. r.count end
		if (r.source) then nm = nm .. " (" .. r.source .. ")" end
		if (r.lethal) then nm = nm .. "  " .. L.KILLING_BLOW end
		r.text = string.format("-%.1fs  %s", r.dt, nm)
		local amt = r.miss and L.DEATH_MISS or ((r.kind == "heal" and "+" or "-") .. MDM.FormatNumber(r.amount))
		r.right = r.hp and string.format("%s  %d%%", amt, math.floor(r.hp + 0.5)) or amt
	end
	return rows
end
local function fmt(v) return MDM.FormatNumber(v or 0) end
local function hitRow(rows, label, amt, total, lo, hi, counter, spTotal)
	amt = amt or 0
	if (amt <= 0) then return end
	local share = (counter > 0) and (amt / counter) or 0
	rows[#rows + 1] = {
		value = spTotal * share,
		name = (lo ~= nil) and string.format(L.ST_HITS_MINMAX, label, amt, fmt(lo), fmt((total or 0) / amt), fmt(hi))
			or string.format(L.ST_HITS, label, amt),
		right = string.format("%.1f%%", share * 100),
		color = STAT_COLOR,
	}
end
local function spellStatRows(sp, isHeal)
	local rows = {}
	local counter = sp.counter or 0
	local spTotal = sp.total or 0
	hitRow(rows, L.ST_NORMAL, sp.n_amt, sp.n_total, sp.n_min, sp.n_max, counter, spTotal)
	hitRow(rows, L.ST_CRIT, sp.c_amt, sp.c_total, sp.c_min, sp.c_max, counter, spTotal)
	if (isHeal) then
		if ((sp.overheal or 0) > 0) then
			rows[#rows + 1] = {value = 0, name = L.ST_OVERHEAL, right = fmt(sp.overheal), color = STAT_COLOR}
		end
		if ((sp.wounds or 0) > 0) then
			rows[#rows + 1] = {value = 0, name = L.ST_WOUNDS, right = fmt(sp.wounds), color = STAT_COLOR}
		end
		return rows
	end
	local allGlancing = (sp.g_sample or 0) > 0 and sp.g_sample == sp.g_amt
	hitRow(rows, L.ST_GLANCING, sp.g_amt, sp.g_dmg, allGlancing and sp.g_min or nil,
		allGlancing and sp.g_max or nil, counter, spTotal)
	if (not allGlancing and (sp.g_amt or 0) > 0 and sp.g_dmg ~= nil) then
		rows[#rows].name = string.format(L.ST_HITS_AVG, L.ST_GLANCING, sp.g_amt, fmt(sp.g_dmg / sp.g_amt))
	end
	local miss, dodge = sp.MISS or 0, sp.DODGE or 0
	if (miss + dodge > 0) then
		rows[#rows + 1] = {value = 0, name = string.format(L.ST_MISSES, miss, dodge),
			right = string.format("%.1f%%", (counter > 0) and ((miss + dodge) / counter * 100) or 0), color = STAT_COLOR}
	end
	local mitAmt = sp.mit_amt or 0
	if (mitAmt > 0) then
		rows[#rows + 1] = {value = sp.mit_total or 0,
			name = string.format(L.ST_REDUCED, mitAmt, fmt(sp.mit_min), fmt((sp.mit_total or 0) / mitAmt), fmt(sp.mit_max)),
			right = fmt(sp.mit_total), color = STAT_COLOR}
		local kinds = {}
		if ((sp.blk_dmg or 0) > 0) then kinds[#kinds + 1] = string.format(L.ST_KIND_BLOCK, fmt(sp.blk_dmg)) end
		if ((sp.par_dmg or 0) > 0) then kinds[#kinds + 1] = string.format(L.ST_KIND_PARRY, fmt(sp.par_dmg)) end
		if ((sp.res_dmg or 0) > 0) then kinds[#kinds + 1] = string.format(L.ST_KIND_RESIST, fmt(sp.res_dmg)) end
		if ((sp.bar_dmg or 0) > 0) then kinds[#kinds + 1] = string.format(L.ST_KIND_BARRIER, fmt(sp.bar_dmg)) end
		if ((sp.abs_dmg or 0) > 0) then kinds[#kinds + 1] = string.format(L.ST_KIND_ABSORB, fmt(sp.abs_dmg)) end
		if ((sp.mul_dmg or 0) ~= 0) then kinds[#kinds + 1] = string.format(L.ST_KIND_MULT, fmt(sp.mul_dmg)) end
		if (#kinds > 0) then
			rows[#rows + 1] = {value = 0, name = "  " .. table.concat(kinds, ", "), right = "", color = STAT_COLOR}
		end
	end
	return rows
end
MDM.SpellStatRows = spellStatRows   -- exposed for the headless breakdown test

function MDM.CreateBreakdownWindow(DF, parent, opts)
	opts = opts or {}
	opts.header = (opts.header ~= false)
	opts.topPad = opts.topPad or 44   -- two rows of buttons above the header: the tabs, then player / fight / report
	opts.dragHandle = true            -- header strip is a drag handle (below the tabs); wired in Init
	opts.icons = (opts.icons ~= false)   -- breakdown rows reserve a left icon slot (spell icons)

	-- tab row (the Details! breakdown tabs). The ACTIVE tab shows bracketed "[Caption]", so each tab
	-- is sized to its WIDEST (bracketed) caption via MDM.TextPx (Cyrillic is wider — a fixed width
	-- clipped "Targets"->"[Target..." and the RU "Баффы"). Compute the tabs FIRST so the window can be
	-- made at least as wide as the WHOLE row (the RU captions need ~375px; a fixed 340 clipped the last
	-- tab off the right edge). Allods has no synchronous text measure, hence the per-glyph estimate.
	local TABPAD, TABGAP = 12, 4
	local TABS = {"spells", "targets", "death", "graph", "buffs"}
	local TABCAP = {spells = L.TAB_SPELLS, targets = L.TAB_TARGETS, death = L.TAB_DEATH, graph = L.TAB_GRAPH, buffs = L.TAB_BUFFS}
	local function tabWidth(cap)
		local px = MDM.TextPx("[" .. cap .. "]")
		return math.ceil(px) + TABPAD
	end
	local tabW, rowEnd = {}, 4
	for _, key in ipairs(TABS) do
		tabW[key] = tabWidth(TABCAP[key])
		rowEnd = rowEnd + tabW[key] + TABGAP   -- includes a trailing gap = the window's right margin
	end
	opts.width = math.max(opts.width or 300, rowEnd)   -- widen the window to fit the whole tab row

	local win = MDM.CreateBarList(DF, parent, opts)
	local effects = opts.effects or {hidden = {}, tracked = {}}
	local function actorBuffs(combat, name)
		local byUnit = combat and combat.buff_uptime
		return (opts.buffUptime and opts.buffUptime(combat, name)) or (byUnit and byUnit[name])
	end
	-- string spell keys ARE the display name (id-less abilities are keyed by name)
	win._spellName = opts.spellName or function(id)
		if (type(id) == "string") then return MDM.SpellKeyName(id) end
		return "spell " .. tostring(id)
	end
	-- spell icon resolver (numeric id -> engine texture; nil for id-less/string keys). Each
	-- icon-bearing view stamps entry.icon so the bar list shows it in the reserved left slot.
	win._spellIcon = opts.spellIcon
	-- ids are ResourceId userdata, not Lua numbers — gate out only string (id-less name) keys and nil
	function win:_iconFor(id)
		if (not (self._spellIcon and id ~= nil and type(id) ~= "string")) then return nil end
		return self._spellIcon(id)
	end
	win.bmode = "spells"

	-- lay the (pre-measured) tabs left-to-right. 18px tall: a 13px button clipped the descenders.
	win._tabs = {}
	local tabX = 4
	for _, key in ipairs(TABS) do
		local b = MDM.CreateButton(DF, win.panel, (opts.name or "MDMBreakdown") .. "Tab" .. key, function() win:SetBreakdownMode(key); win:Refresh() end, tabW[key], 18, TABCAP[key])
		b:SetPoint("topleft", win.panel, "topleft", tabX, -2)
		b:Show()
		win._tabs[key] = b
		tabX = tabX + tabW[key] + TABGAP
	end

	-- Under the tabs, the window's own navigation, with a close button at the right end of that row
	-- (the Details! breakdown has a player list and a segment list down its left side; here they
	-- are two buttons, each opening a list — Init wires them to the cascade menu): another player
	-- of the same view, another fight for the same player, and a report of what the window shows.
	local NAV_KEYS = {"player", "segment", "report"}
	local NAVCAP = {player = L.BD_PLAYER, segment = L.BD_SEGMENT, report = L.BD_REPORT}
	win._nav, win._navBox, win._navHandlers = {}, {}, {}
	local navX = 4
	for _, key in ipairs(NAV_KEYS) do
		local w = tabWidth(NAVCAP[key])
		local b = MDM.CreateButton(DF, win.panel, (opts.name or "MDMBreakdown") .. "Nav" .. key, function() if (win._navHandlers[key]) then win._navHandlers[key](win._nav[key]) end end, w, 18, NAVCAP[key])
		b:SetPoint("topleft", win.panel, "topleft", navX, -24)
		b:SetScript("OnEnter", function(_, params)
			if (win._navHover) then win._navHover(win._nav[key], params and params.active and true or false) end
		end)
		b:Show()
		win._nav[key] = b
		win._navBox[key] = {x = navX, y = 24, w = w, h = 18}
		navX = navX + w + TABGAP
	end
	local iconic = (MDM.HasIcons and MDM.HasIcons(DF)) or false   -- icons instead of the "X" / "<" / ">" captions
	local closeW = iconic and 20 or tabWidth(L.HB_CLOSE)
	win.closeBtn = MDM.CreateButton(DF, win.panel, (opts.name or "MDMBreakdown") .. "Close", function() if (win._navHandlers.close) then win._navHandlers.close() end end, closeW, 18, iconic and "" or L.HB_CLOSE)
	if (iconic) then MDM.IconOn(DF, win.closeBtn, "Close"); MDM.HintOn(DF, win.closeBtn, L.BTN_CLOSE) end
	win.closeBtn:SetPoint("topleft", win.panel, "topleft", opts.width - closeW - 4, -24)
	win.closeBtn:Show()
	-- the free stretch of that row, between Report and the close button, drags the window too
	local contextX = opts.width - closeW - 114
	local stripW = opts.width - closeW - 4 - TABGAP - navX
	if (stripW >= 8) then
		win.stripHandle = MDM.CreateButton(DF, win.panel, (opts.name or "MDMBreakdown") .. "Strip", function() end, stripW, 18)
		win.stripHandle:SetPoint("topleft", win.panel, "topleft", navX, -24)
		win.stripHandle:Show()
	end
	function win:SetNavHandler(key, fn) self._navHandlers[key] = fn end   -- player | segment | report | close
	function win:SetNavHover(fn) self._navHover = fn end                  -- fn(button, active)
	function win:NavBox(key) return self._navBox[key] end                 -- {x, y, w, h} inside the panel

	local function contextButton(name, x, w, onClick)
		local b = MDM.CreateButton(DF, win.panel, (opts.name or "MDMBreakdown") .. name, onClick, w, 18)
		b:SetPoint("topleft", win.panel, "topleft", x, -24)
		b:Hide()
		return b
	end
	win._context = contextButton("Context", contextX, 102, function()
		if (win.bmode == "buffs") then
			win._showHidden = not win._showHidden
			win._effectOptions = nil
		elseif (win._graphRange) then
			win._graphRange, win._graphSecond = nil, nil
		else
			win._groupGraph = not win._groupGraph
		end
		win:Refresh()
	end)
	function win:_stepGraphSecond(delta)
		local range = self._graphRange
		if (not range) then return end
		local second = self._graphSecond
		if (second == nil) then second = (delta > 0) and range.first or range.last
		else
			second = second + delta
			if (second < range.first or second > range.last) then second = nil end
		end
		self._graphSecond = second
		self:Refresh()
	end
	win._graphPrev = contextButton("GraphPrev", contextX, 20, function() win:_stepGraphSecond(-1) end)
	win._graphNext = contextButton("GraphNext", contextX + 22, 20, function() win:_stepGraphSecond(1) end)

	-- What the window shows, as report lines: its header, then its rows as numbered lines. Read off
	-- the last draw, so a report says what is on screen.
	local rawRender, rawHeader = win.Render, win.SetHeaderText
	function win:Render(entries, topValue)
		self._shownEntries = entries
		return rawRender(self, entries, topValue)
	end
	function win:SetHeaderText(text)
		self._headerText = text
		return rawHeader(self, text)
	end
	function win:GetReportLines(n)
		local lines = {self._headerText or ""}
		local i = 0
		for _, e in ipairs(self._shownEntries or {}) do
			if (i >= n) then break end
			if (e.name and e.name ~= "") then
				i = i + 1
				local right = (e.right and e.right ~= "") and ("  " .. e.right) or ""
				lines[#lines + 1] = string.format("%d. %s%s", i, e.name, right)
			end
		end
		return lines
	end

	-- is the window on a view a row click led INTO (a spell's targets)? A right click steps back out
	-- of it before it closes the window.
	function win:IsDrilled()
		return self.bmode == "spelltargets" or self.bmode == "takenspells" or self._graphRange ~= nil
	end
	function win:StepBack()
		if (not self:IsDrilled()) then return false end
		if (self._graphRange) then self._graphRange, self._graphSecond = nil, nil
		else self:SetBreakdownMode((self.bmode == "takenspells") and "taken" or "spells") end
		self:Refresh()
		return true
	end

	-- What a hover on a row adds to its tooltip, as plain lines. A spell row: the spell's
	-- statistics (the block its drill-down opens with) — the Details! breakdown fills a panel
	-- beside the list as the cursor moves; this window is one list wide, so the tooltip carries it.
	-- A target row: the spells the actor used on that target.
	local TIP_LINES_MAX = 8
	function win:SpellStatLines(spellId)
		local actor = self.actor
		local sp = actor and actor.spells and actor.spells._ActorTable[spellId]
		if (not sp) then return nil end
		local lines = {}
		for _, r in ipairs(MDM.SpellStatRows(sp, actor.tipo == MDM.attributes.heal)) do
			if (#lines >= TIP_LINES_MAX) then break end
			lines[#lines + 1] = (r.right ~= "") and (r.name .. "  " .. r.right) or r.name
		end
		return lines
	end
	function win:TargetSpellLines(targetName)
		local actor = self.actor
		if (not (actor and actor.spells and targetName)) then return nil end
		local list, sum = {}, 0
		for spellId, sp in pairs(actor.spells._ActorTable) do
			local amt = sp.targets and sp.targets[targetName]
			if (amt and amt > 0) then
				sum = sum + amt
				local nm = sp.nome or self._spellName(spellId)
				if (sp.petName) then nm = nm .. " (" .. sp.petName .. ")" end
				list[#list + 1] = {name = nm, value = amt}
			end
		end
		table.sort(list, function(a, b) if (a.value ~= b.value) then return a.value > b.value end return a.name < b.name end)
		local lines = {}
		for i = 1, math.min(#list, TIP_LINES_MAX) do
			lines[i] = string.format("%s  %s  %.1f%%", list[i].name, MDM.FormatNumber(list[i].value), list[i].value / sum * 100)
		end
		if (#list > TIP_LINES_MAX) then lines[#lines + 1] = string.format(L.MENU_MORE_N, #list - TIP_LINES_MAX) end
		return lines
	end

	function win:_updateTabs()
		for key, b in pairs(self._tabs) do
			b:SetText((self.bmode == key) and ("[" .. TABCAP[key] .. "]") or TABCAP[key])
		end
		self:_updateDeathNav()
	end

	-- "< >" on the Death tab: step through the actor's deaths in this fight (newest first). Shown
	-- only on that tab and only when there is more than one death to step through.
	local NAVW = 20
	local navY = -(opts.topPad + 2)
	-- _deathPin is the death the user stepped to; nil = follow the newest (a death in the same
	-- fight shows up on the next refresh). _deathShown is what the last Refresh drew.
	local function stepDeath(d)
		local n = win._deathCount or 0
		if (n < 2) then return end
		local idx = (win._deathShown or n) + d
		if (idx < 1) then idx = n elseif (idx > n) then idx = 1 end
		win._deathPin = idx
		win:Refresh()
	end
	win._deathPrev = MDM.CreateButton(DF, win.panel, (opts.name or "MDMBreakdown") .. "DeathPrev", function() stepDeath(-1) end, NAVW, 16, iconic and "" or "<")
	if (iconic) then MDM.IconOn(DF, win._deathPrev, "ArrowLeft"); MDM.HintOn(DF, win._deathPrev, L.HINT_DEATH_PREV) end
	win._deathPrev:SetPoint("topleft", win.panel, "topleft", opts.width - 2 * NAVW - 8, navY)
	win._deathNext = MDM.CreateButton(DF, win.panel, (opts.name or "MDMBreakdown") .. "DeathNext", function() stepDeath(1) end, NAVW, 16, iconic and "" or ">")
	if (iconic) then MDM.IconOn(DF, win._deathNext, "ArrowRight"); MDM.HintOn(DF, win._deathNext, L.HINT_DEATH_NEXT) end
	win._deathNext:SetPoint("topleft", win.panel, "topleft", opts.width - NAVW - 4, navY)
	function win:_updateDeathNav()
		local show = (self.bmode == "death") and ((self._deathCount or 0) > 1)
		if (show) then self._deathPrev:Show(); self._deathNext:Show()
		else self._deathPrev:Hide(); self._deathNext:Hide() end
	end

	function win:SetActor(actor)
		if (actor ~= self.actor) then
			self._drawnGraph = nil
			self._deathPin, self._graphRange, self._graphSecond, self._effectOptions = nil, nil, nil, nil
		end
		self.actor = actor
	end
	function win:SetCombat(combat)
		if (combat ~= self.combat) then self._deathPin, self._graphRange, self._graphSecond = nil, nil, nil end
		self.combat = combat
	end
	function win:SetBreakdownMode(mode, temporary)
		self._drawnGraph = nil
		self._graphRange, self._graphSecond, self._effectOptions = nil, nil, nil
		self.bmode = (mode == "targets" or mode == "death" or mode == "taken" or mode == "ff"
			or mode == "graph" or mode == "buffs" or mode == "spelltargets" or mode == "takenspells") and mode or "spells"
		if (not temporary and self._tabs[self.bmode]) then self._lastTab = self.bmode end
		self:_updateTabs()
	end

	-- Opening a regular meter row returns to the chosen tab. A special mode or
	-- drill-down belongs to the row that opened it, even for the same actor.
	function win:SetActorView(actor)
		self:SetActor(actor)
		self.tattr, self._takenSource, self._spellDetail, self._deathPin, self._showHidden = nil, nil, nil, nil, nil
		self:SetBreakdownMode(self._lastTab or "spells")
	end

	-- drill-down (the Details! 3rd level): click a spell row in the Spells view to see that
	-- spell's per-target breakdown; click again (or any tab) to go back up.
	function win:SetSpellDetail(spellId)
		self._spellDetail = spellId
		self:SetBreakdownMode("spelltargets")
	end
	-- ...and the same one level down in the taken view: click who hit to see what they hit with
	-- (Details! damage taken: aggressors, then their spells); click again to go back up.
	-- A pet's spells sit under one row for the pet, which a click opens and closes.
	win._petOpen = {}
	function win:OnRowClick(entry)
		if (self.bmode == "buffs" and entry and entry._effect and opts.toggleEffect) then
			local key = entry._effect
			local kind = entry._effectKind or (self._showHidden and "hidden")
			if (kind) then opts.toggleEffect(kind, key, entry._effectName); self._effectOptions = nil
			else self._effectOptions = (self._effectOptions ~= key) and key or nil end
			self:Refresh()
		elseif (self.bmode == "spells" and entry and entry._petHeader ~= nil) then
			self._petOpen[entry._petHeader] = not self._petOpen[entry._petHeader] or nil
			self:Refresh()
		elseif (self.bmode == "spells" and entry and entry._id ~= nil) then
			self:SetSpellDetail(entry._id); self:Refresh()
		elseif (self.bmode == "spelltargets") then
			self:SetBreakdownMode("spells"); self:Refresh()   -- back up to the spell list
		elseif (self.bmode == "taken" and entry and entry._source ~= nil) then
			self._takenSource = entry._source
			self:SetBreakdownMode("takenspells"); self:Refresh()
		elseif (self.bmode == "takenspells") then
			self:SetBreakdownMode("taken"); self:Refresh()
		end
	end
	-- open straight onto the recap of the actor's LAST death (deaths-mode row click)
	function win:SetDeathRecap(actor, index)
		self:SetActor(actor)
		self._deathPin = index
		self:SetBreakdownMode("death", true)
	end
	-- "who hit/healed this actor, by spell" (Details! damage taken by spell) — the
	-- damage-taken / healing-taken row click. tattr: 1 = damage container, 2 = heal.
	function win:SetTakenView(actor, combat, tattr)
		self:SetActor(actor)
		self:SetCombat(combat)
		self.tattr = tattr or 1
		self:SetBreakdownMode("taken")
	end
	-- per-friend friendly-fire detail (ff-mode row click)
	function win:SetFFView(actor)
		self:SetActor(actor)
		self:SetBreakdownMode("ff")
	end

	-- vertical histogram for the Graph tab: a pool of thin column panels over the rows
	-- area, bottom-aligned, height ∝ the per-second damage bucket
	local GRAPH_COLS = 36

	function win:_ensureGraphCols()
		if (self._graphCols) then return end
		self._graphCols = {}
		for i = 1, GRAPH_COLS do
			local c = DF:CreatePanel(self.panel, 6, 6, (opts.name or "BD") .. "GCol" .. i)
			c:SetBackgroundColor(0.85, 0.45, 0.15, 0.92)
			c:Hide()
			self._graphCols[i] = c
		end
	end
	function win:_hideGraph()
		for _, c in ipairs(self._graphCols or {}) do c:Hide() end
		for _, b in ipairs(self._graphHits or {}) do b:Hide() end
	end

	local function seconds(first, last)
		return (first == last) and tostring(first) or string.format("%d-%d", first, last)
	end

	function win:_drawGraphRange(actor, detail, player, series)
		self:_hideGraph()
		local range = self._graphRange
		local first, last = self._graphSecond or range.first, self._graphSecond or range.last
		local a, b = math.floor(first / detail.step), math.floor(last / detail.step)
		local spells = {}
		for id, bySecond in pairs(series) do
			local amount = 0
			for index = a, b do amount = amount + (bySecond[index] or 0) end
			if (amount > 0) then
				local spell = actor.spells and actor.spells._ActorTable[id]
				local name = (spell and spell.nome) or self._spellName(id)
				if (spell and spell.petName) then name = name .. " (" .. spell.petName .. ")" end
				spells[#spells + 1] = {value = amount, name = name, right = MDM.FormatNumber(amount), icon = self:_iconFor(id)}
			end
		end
		table.sort(spells, byValueDesc)
		local entries = {}
		local lo, hi = MDM.FightDetail.rageAt(player.rage, a, b)
		if (lo ~= nil) then
			entries[#entries + 1] = {value = 0, name = L.GRAPH_RAGE, right = seconds(lo, hi) .. " / 100"}
		end
		local active = MDM.FightDetail.effectsAt(player.effects, first, last)
		if (opts.activeEffects) then opts.activeEffects(self.combat, actor.nome, first, last, active) end
		local rows = {}
		local buffs = actorBuffs(self.combat, actor.nome) or {}
		for key, live in pairs(active) do
			local buf = type(live) == "table" and live or buffs[key]
			local name = buf and buf.name or key
			if (not effects.hidden[key] and not effects.hidden[name]) then
				rows[#rows + 1] = {value = 0, name = name, _effect = key, right = "", color = BUFF_COLOR,
					icon = buf and buf.icon, _tip = buf and {name = name, description = buf.desc}}
			end
		end
		if (#rows > 0) then
			distinguishEffects(rows, buffs)
			table.sort(rows, function(x, y) return x.name < y.name end)
			entries[#entries + 1] = {value = 0, name = L.TAB_BUFFS, right = "", color = BUFF_COLOR}
			for _, row in ipairs(rows) do entries[#entries + 1] = row end
		end
		local from, to = a * detail.step, (b + 1) * detail.step - 1
		entries[#entries + 1] = {value = 0, name = L.TAB_SPELLS, right = string.format(L.GRAPH_RANGE, seconds(from, to))}
		for _, spell in ipairs(spells) do entries[#entries + 1] = spell end
		self:SetHeaderText(actor.nome .. "  -  " .. string.format(L.GRAPH_RANGE, seconds(first, last)))
		self:Render(entries, spells[1] and spells[1].value or 0)
	end

	-- The meter's redraw ticker calls this. Every view change (tab, actor, drill-down, death step)
	-- calls Refresh itself, so from the ticker the window needs redrawing only when the fight it
	-- shows is live (its numbers and clock move) or changed since the last draw — combat.rev, which
	-- the parser bumps on every event of the open fight and the segments on every merge into the
	-- overall. A breakdown left open on the last fight while a new one runs used to be sorted and
	-- rendered four times a second for nothing.
	function win:RefreshIfChanged(live)
		local c = self.combat
		if (c == self._drawnCombat and (c and c.rev) == self._drawnRev) then
			if (not live) then return end
			-- A personal histogram uses event time. Open effects and the Buffs
			-- tab still need the live clock, even without any new hit.
			local graph = self._drawnGraph
			local detail = c and c.detail
			if (graph and detail and detail._graph == graph and graph.step == detail.step
				and graph.firstDirty > detail.last) then return end
		end
		self:Refresh()
	end

	local function columnStart(col, span, count)
		return math.ceil((col - 1) * span / count)
	end

	local function groupGraphSpan(combat, step)
		if (combat.detail) then
			return math.ceil((combat.detail.last + 1) * combat.detail.step / step)
		end
		-- Overall and older fights have no player detail. Either series may contain the last event.
		local span = math.ceil(combat:GetCombatTime() / step)
		for _, series in pairs(combat.timeline) do
			for bucket in pairs(series) do span = math.max(span, bucket + 1) end
		end
		return span
	end

	function win:_plotGraph(cols, colMax, deaths, count, span, playerStep)
		-- plot geometry: the rows area (below the two button rows and the header), bottom edge
		-- fixed. The list knows where its rows start (rowTop, from CreateBarList): a constant here
		-- went stale when the second button row was added, and the tallest column covered it.
		local rowTop = self.rowTop or (opts.topPad + (self.rowHeight + 4))
		local plotH = self.visibleRows * (self.rowHeight + 1) - 2
		local colW = math.floor((self.width - 8) / count)
		local bottom = rowTop + plotH
		for i = 1, count do
			local c = self._graphCols[i]
			local v = cols[i] or 0
			local marked = deaths[i] or false
			local minimum = marked and 5 or 1
			local h = (colMax > 0) and math.max(minimum, math.floor(v / colMax * plotH)) or minimum
			local x = 4 + (i - 1) * colW
			if (c._graphX ~= x or c._graphBottom ~= bottom) then
				c:SetPoint("bottomleft", self.panel, "topleft", x, -bottom)
				c._graphX, c._graphBottom = x, bottom
			end
			if (c.SetSize) then c:SetSize(colW - 1, h) end
			if (c._deathMark ~= marked) then
				if (marked) then c:SetBackgroundColor(0.9, 0.22, 0.24, 1)
				else c:SetBackgroundColor(0.85, 0.45, 0.15, 0.92) end
				c._deathMark = marked
			end
			c:Show()
			if (playerStep) then
				local hit = self._graphHits[i]
				if (not hit) then
					hit = MDM.CreateButton(DF, self.panel, (opts.name or "MDMBreakdown") .. "GraphPick" .. i, function(btn)
						self._graphRange = {first = btn.firstSec, last = btn.lastSec}
						self._graphSecond = nil
						self:Refresh()
					end, colW, plotH)
					self._graphHits[i] = hit
				end
				hit.firstSec = columnStart(i, span, count) * playerStep
				hit.lastSec = columnStart(i + 1, span, count) * playerStep - 1
				hit:SetSize(colW, plotH)
				if (hit._graphX ~= x or hit._graphTop ~= rowTop) then
					hit:SetPoint("topleft", self.panel, "topleft", x, -rowTop)
					hit._graphX, hit._graphTop = x, rowTop
				end
				hit:Show()
			end
		end
		for i = count + 1, GRAPH_COLS do self._graphCols[i]:Hide() end
		for i = playerStep and count + 1 or 1, #(self._graphHits or {}) do self._graphHits[i]:Hide() end
	end

	function win:_graphControls(player, playerGraph, groupCaption)
		local range = playerGraph and self._graphRange
		local stepControls = range and range.first < range.last
		if (stepControls) then
			self._graphPrev:SetText("<"); self._graphNext:SetText(">")
			self._graphPrev:Show(); self._graphNext:Show()
		else
			self._graphPrev:Hide(); self._graphNext:Hide()
		end
		if (player) then
			self._context:SetSize(stepControls and 58 or 102, 18)
			self._context:SetPoint("topleft", self.panel, "topleft", contextX + (stepControls and 44 or 0), -24)
			self._context:SetText(range and L.TAB_GRAPH or (playerGraph and groupCaption or L.GRAPH_PLAYER))
			self._context:Show()
		else
			self._context:Hide()
		end
		return range
	end

	-- the Graph tab: the fight's curve as columns over the rows area
	function win:_drawGraph(actor)
		-- the fight's curve (the Details! segment graph), resampled into GRAPH_COLS columns
		-- from the per-second timeline buckets. The parser fills BOTH series; which one is
		-- meant follows the actor the breakdown was opened for, so a healer opened from the
		-- Healing view charts healing (that series was collected and even persisted, but
		-- nothing ever read it — the tab always drew the damage curve).
		local isHeal = (actor.tipo == MDM.attributes.heal)
		local title = isHeal and L.HDR_HEALING_GRAPH or L.HDR_DAMAGE_GRAPH
		local attr = isHeal and 2 or 1
		local detail = self.combat and self.combat.detail
		local player = detail and detail.players[actor.nome]
		if (player and not self._groupGraph) then MDM.FightDetail.preparePlayer(detail, player) end
		local series = player and (player[attr] or {})
		local playerGraph = series and not self._groupGraph
		local groupCaption = self.combat and self.combat.timelineGroupOnly and L.GRAPH_GROUP or L.GRAPH_FIGHT_SUMMARY
		if (self:_graphControls(player, playerGraph, groupCaption)) then
			self._scrollHidden = false
			self:_drawGraphRange(actor, detail, player, series)
			return
		end
		local tl = self.combat and self.combat.timeline and self.combat.timeline[attr]
		self:Render({})   -- the histogram replaces the bar rows
		if (not playerGraph and (not tl or not next(tl))) then
			self:_hideGraph()
			self:SetHeaderText(title .. "  -  " .. L.GRAPH_NO_DATA)
			return
		end
		self:_ensureGraphCols()
		-- a bucket is one second in a fight; the overall widens its buckets as it grows
		-- (combat.timelineStep, see foldTimeline in classes/merge.lua). The columns only need
		-- the buckets' positions; the peak and the average need the span in real seconds.
		local step = playerGraph and detail.step or ((self.combat and self.combat.timelineStep) or 1)
		local span = playerGraph and (detail.last + 1) or groupGraphSpan(self.combat, step)
		local spanSec = span * step
		local count = playerGraph and math.min(GRAPH_COLS, span) or GRAPH_COLS
		local cols, colMax, total, deaths = {}, 0, 0, {}
		local function column(index) return math.min(count, math.floor(index * count / span) + 1) end
		if (playerGraph) then
			local graph = MDM.FightDetail.graphTotals(detail, series)
			self._drawnGraph = graph
			local prefix = graph.prefix
			total = prefix[span]
			for i = 1, count do
				cols[i] = prefix[columnStart(i + 1, span, count)] - prefix[columnStart(i, span, count)]
			end
			local misc = miscActorOf(self.combat, actor)
			for _, d in ipairs(misc and misc.deathLog or {}) do
				deaths[column(math.floor((d.tFight or 0) / step))] = true
			end
			if (not self._graphHits) then self._graphHits = {} end
		else
			for sec, amount in pairs(tl) do
				local i = column(sec)
				cols[i] = (cols[i] or 0) + amount
				total = total + amount
			end
		end
		for i, value in pairs(cols) do
			local duration = (columnStart(i + 1, span, count) - columnStart(i, span, count)) * step
			local rate = value / duration
			cols[i] = rate
			if (rate > colMax) then colMax = rate end
		end
		self:_plotGraph(cols, colMax, deaths, count, span, playerGraph and step or nil)
		title = (playerGraph and actor.nome or groupCaption) .. "  -  " .. title
		self:SetHeaderText(title .. "  -  " .. string.format(L.GRAPH_PEAK_AVG,
			MDM.FormatNumber(colMax), MDM.FormatNumber(total / spanSec)))
		return
	end

	-- the Buffs tab: the actor's buff uptime over the fight
	function win:_drawBuffs(actor)
		self._context:SetSize(102, 18)
		self._context:SetPoint("topleft", self.panel, "topleft", contextX, -24)
		if (opts.toggleEffect) then
			self._context:SetText(self._showHidden and L.TAB_BUFFS or L.BUFF_EXCLUSIONS)
			self._context:Show()
		end
		if (self._showHidden) then
			self:SetHeaderText(L.BUFF_EXCLUSIONS)
			self:Render(hiddenRows(effects.hidden))
			return
		end
		local entries = {}
		local ct = (self.combat and self.combat.GetCombatTime) and self.combat:GetCombatTime() or 0
		local buffs = actorBuffs(self.combat, actor.nome)
		local detail = self.combat and self.combat.detail
		local player = detail and detail.players[actor.nome]
		local attr = actor.tipo == MDM.attributes.heal and 2 or 1
		local coverage = player and player.coverage and player.coverage[attr]
		for key, b in pairs(buffs or {}) do
			local name = b.name or key
			if (not effects.hidden[key] and not effects.hidden[name]) then
				local pct = ct > 0 and math.min(100, (b.ms or 0) / 1000 / ct * 100) or 0
				local right = string.format("%.1f%% (%d)", pct, b.count or 0)
				local counts = coverage and coverage[key]
				if (counts and counts.total > 0) then
					local label = (attr == 2) and L.BUFF_HEAL_COVERAGE or L.BUFF_HIT_COVERAGE
					right = right .. "  " .. string.format(label, counts.hits * 100 / counts.total)
				end
				entries[#entries + 1] = {value = b.ms or 0, name = name, _effect = key, _effectName = name, right = right,
					icon = b.icon, _tip = {name = name, description = b.desc}}
			end
		end
		distinguishEffects(entries, buffs)
		table.sort(entries, byValueDesc)
		capRows(entries)
		if (self._effectOptions) then addEffectOptions(entries, self._effectOptions, effects.tracked) end
		if (#entries == 0) then entries[1] = {value = 1, name = L.BUFF_NONE, right = ""} end
		if (player and attr == 1 and player[1]) then
			local tags = player.tags
			entries[#entries + 1] = {value = 0, name = L.BUFF_TARGET, right = tags and "" or L.GRAPH_NO_DATA, color = BUFF_COLOR}
			if (tags and tags.total > 0) then
				local rows = {}
				for name, count in pairs(tags.counts) do
					if (not effects.hidden[name]) then
						rows[#rows + 1] = {value = count, name = name, right = string.format(L.BUFF_HIT_COVERAGE, count * 100 / tags.total)}
					end
				end
				table.sort(rows, byValueDesc)
				for _, row in ipairs(rows) do entries[#entries + 1] = row end
			end
		end
		self:Render(entries)
		self:SetHeaderText((actor.nome or "?") .. "  -  " .. L.HDR_BUFF_UPTIME)
		return
	end

	-- Damage / Healing Taken: who hit or healed the actor, then (a click on one) with what
	function win:_drawTaken(actor)
		local entries = {}
		-- who hit/healed this actor, then (a click on one of them) with what. The data lives on
		-- the ATTACKERS (MDM.TakenFrom walks them): their spell tables carry
		-- .targets[victimName]; friendly fire lives in the attacker's per-friend table instead.
		local isHeal = (self.tattr == 2)
		local modeName = isHeal and L.MODE_HEAL_TAKEN or L.MODE_DMG_TAKEN
		local sources, spells, takenTotal = MDM.TakenFrom(self.combat, self.tattr or 1, actor.nome)
		if (self.bmode == "takenspells") then
			local from, fromTotal = self._takenSource, 0
			for _, src in ipairs(sources) do
				if (src.name == from) then fromTotal = src.value; break end
			end
			for _, sp in ipairs(spells) do
				if (sp.source == from) then
					entries[#entries + 1] = {value = sp.value, _school = sp.school, icon = self:_iconFor(sp.id),
						name = (sp.nome or self._spellName(sp.id)) .. (sp.ff and " (ff)" or "")}
				end
			end
			table.sort(entries, byValueDesc)
			capRows(entries)
			for _, e in ipairs(entries) do
				local pct = (fromTotal > 0) and (e.value / fromTotal * 100) or 0
				e.right = MDM.FormatNumber(e.value) .. string.format(" %.1f%%", pct)
				e.color = MDM.SchoolColorFor(e._school)
			end
			self:Render(entries)
			self:SetHeaderText((actor.nome or "?") .. "  -  " .. modeName .. ": " .. tostring(from) .. " " .. MDM.FormatNumber(fromTotal))
			return
		end
		for _, src in ipairs(sources) do
			entries[#entries + 1] = {value = src.value, name = src.name, _source = src.name}
		end
		table.sort(entries, byValueDesc)
		capRows(entries)
		for _, e in ipairs(entries) do
			local pct = (takenTotal > 0) and (e.value / takenTotal * 100) or 0
			e.right = MDM.FormatNumber(e.value) .. string.format(" %.1f%%", pct)
		end
		self:Render(entries)
		self:SetHeaderText((actor.nome or "?") .. "  -  " .. modeName .. " " .. MDM.FormatNumber(takenTotal))
		return
	end

	-- friendly fire, by friend
	function win:_drawFF(actor)
		local entries = {}
		-- friendly fire per friend (the attacker's own friendlyfire table)
		local ffTotal = actor.friendlyfire_total or 0
		for friend, t in pairs(actor.friendlyfire or {}) do
			if ((t.total or 0) > 0) then entries[#entries + 1] = {value = t.total, name = friend} end
		end
		table.sort(entries, byValueDesc)
		capRows(entries)
		for _, e in ipairs(entries) do
			local pct = (ffTotal > 0) and (e.value / ffTotal * 100) or 0
			e.right = MDM.FormatNumber(e.value) .. string.format(" %.1f%%", pct)
		end
		self:Render(entries)
		self:SetHeaderText((actor.nome or "?") .. "  -  " .. L.MODE_FF .. " " .. MDM.FormatNumber(ffTotal))
		return
	end

	-- the Death tab: the recap of one of the actor's deaths
	function win:_drawDeath(actor)
		local entries = {}
		-- death recap (Details! death log): the last death's incoming events,
		-- most recent first, with times relative to the death moment.
		-- Deaths are recorded on the MISC-container actor. The breakdown may have been opened for
		-- the SAME unit's actor in another container (the meter was on Damage/Healing when the row
		-- was clicked), whose deathLog is nil — so resolve the log from the misc container by serial.
		-- This is why the Death tab read empty unless the meter was in Deaths mode.
		-- ...and by NAME when there is no serial to look up: restored fights drop serials on
		-- purpose (session-scoped ObjectId userdata) and the overall keys actors by name too,
		-- so the serial path finds nothing there and the tab read empty on every saved fight.
		local log = actor.deathLog
		if (not log) then
			local miscActor = miscActorOf(self.combat, actor)
			log = miscActor and miscActor.deathLog
		end
		-- which death: the newest unless the < > buttons picked another (clamped: the log grows)
		local n = log and #log or 0
		local idx = self._deathPin
		if (not idx or idx > n or idx < 1) then idx = n end
		self._deathShown, self._deathCount = idx, n
		self:_updateDeathNav()
		local death = log and log[idx]
		if (not death) then
			self:Render({ {value = 1, name = L.DEATH_NONE, right = ""} })
			self:SetHeaderText((actor.nome or "?") .. "  -  " .. L.DEATH_TAG)
			return
		end
		local rows = MDM.DeathRecapRows(death, self._spellName)
		local withHp = false
		for i = 1, #rows do
			local r = rows[i]
			if (r.hp) then withHp = true end
			entries[#entries + 1] = {
				value = r.hp or r.amount,
				icon  = self:_iconFor(r.spellId),
				name  = r.text,
				right = r.right,
				color = (r.kind == "heal") and {0.25, 0.85, 0.3} or {0.85, 0.25, 0.25},
			}
		end
		-- the bars are the HEALTH left after each step when it could be rebuilt (0..100), else
		-- the amounts against the biggest one
		local top = 100
		if (not withHp) then
			top = 1
			for i = 1, #entries do if (entries[i].value > top) then top = entries[i].value end end
		end
		-- what the unit wore when it died
		if (death.buffs and #death.buffs > 0) then
			entries[#entries + 1] = {value = 0, name = L.DEATH_BUFFS, right = "", color = BUFF_COLOR}
			for i = 1, math.min(#death.buffs, DEATH_BUFF_ROWS) do
				local b = death.buffs[i]
				entries[#entries + 1] = {value = 0, name = "  " .. (b.name or "?"), right = "",
					icon = b.icon, color = BUFF_COLOR}
			end
			if (#death.buffs > DEATH_BUFF_ROWS) then
				entries[#entries + 1] = {value = 0, right = "", color = BUFF_COLOR,
					name = "  " .. string.format(L.DEATH_BUFFS_MORE, #death.buffs - DEATH_BUFF_ROWS)}
			end
		end
		self:Render(entries, top)
		-- clock = seconds into the fight (tMs is the wall clock, meaningless on screen)
		local sec = math.floor(death.tFight or ((death.tMs or 0) / 1000))
		self:SetHeaderText((actor.nome or "?")
			.. "  -  " .. string.format(L.DEATH_N_OF, idx, n, math.floor(sec / 60), sec % 60))
		return
	end

	-- one spell drilled into: its statistics, then its targets
	function win:_drawSpellTargets(actor)
		local entries = {}
		-- one spell's per-target split (Details! spell drill-down): spellTable.targets[name].
		-- The same per-target data the "taken" view reads from the attacker side.
		local sp = actor.spells._ActorTable[self._spellDetail]
		local spName = (sp and sp.nome) or self._spellName(self._spellDetail)
		if (not (sp and sp.targets and next(sp.targets))) then
			self:Render({ {value = 1, name = L.TARGET_NONE, right = ""} })
			self:SetHeaderText((actor.nome or "?") .. "  -  " .. spName .. "  (" .. L.BY_TARGET .. ")")
			return
		end
		local spTotal = sp.total or 0
		for tname, amount in pairs(sp.targets) do
			if (amount and amount > 0) then entries[#entries + 1] = {value = amount, name = tname} end
		end
		table.sort(entries, byValueDesc)
		capRows(entries)
		for _, e in ipairs(entries) do
			local pct = (spTotal > 0) and (e.value / spTotal * 100) or 0
			e.right = MDM.FormatNumber(e.value) .. string.format(" %.1f%%", pct)
			e.color = MDM.SchoolColorFor(sp.school)
		end
		-- the statistics block goes first, then the targets
		local rows = spellStatRows(sp, actor.tipo == MDM.attributes.heal)
		for i = 1, #entries do rows[#rows + 1] = entries[i] end
		entries = rows
		self:Render(entries, math.max(1, spTotal))
		self:SetHeaderText((actor.nome or "?") .. "  -  " .. spName .. "  (" .. L.BY_TARGET .. ")")
		return
	end

	-- the Targets tab: who the actor hit or healed
	function win:_drawTargets(actor, actorTotal)
		local entries = {}
		-- actor.targets = { [targetName] = amount } (names already resolved); not seeded.
		for tname, amount in pairs(actor.targets or {}) do
			if (amount and amount > 0) then entries[#entries + 1] = {value = amount, name = tname, _target = tname} end
		end
		table.sort(entries, byValueDesc)
		capRows(entries)
		for _, e in ipairs(entries) do
			local pct = (actorTotal > 0) and (e.value / actorTotal * 100) or 0
			e.right = MDM.FormatNumber(e.value) .. string.format(" %.1f%%", pct)
		end
		self:Render(entries)
		self:SetHeaderText((actor.nome or "?") .. "  -  " .. MDM.FormatNumber(actorTotal))
	end

	-- the Spells tab (and any view without a drawer of its own): the actor's spells, the pets'
	-- under a row each
	function win:_drawSpells(actor, actorTotal)
		local entries = {}
		-- the actor's own spells, and one row per pet with the pet's spells under it (Details!
		-- nests them the same way). A pet's row is the sum of its spells; a click opens it.
		-- Which spells are a pet's is known by the tag the parser put on the spell when it was
		-- first seen (spell.petName): a spell key the owner and the pet share lands wholly on
		-- whoever used it first.
		local pets = {}
		for spellId, spellTable in pairs(actor.spells._ActorTable) do
			if (spellTable.total and spellTable.total > 0) then
				local e = {value = spellTable.total, _id = spellId,
					_counter = spellTable.counter or 0, _nome = spellTable.nome,
					_school = spellTable.school, icon = self:_iconFor(spellId)}
				local petName = spellTable.petName
				if (petName) then
					local pet = pets[petName]
					if (not pet) then
						pet = {value = 0, _counter = 0, _petHeader = petName, _children = {}}
						pets[petName] = pet
						entries[#entries + 1] = pet
					end
					pet.value = pet.value + e.value
					pet._counter = pet._counter + e._counter
					pet._children[#pet._children + 1] = e
				else
					entries[#entries + 1] = e
				end
			end
		end
		table.sort(entries, byValueDesc)
		-- an open pet's spells go right under its row
		local flat = {}
		for _, e in ipairs(entries) do
			flat[#flat + 1] = e
			if (e._petHeader and self._petOpen[e._petHeader]) then
				table.sort(e._children, byValueDesc)
				for _, child in ipairs(e._children) do
					child._indent = true
					flat[#flat + 1] = child
				end
			end
		end
		entries = capRows(flat)
		for _, e in ipairs(entries) do
			local pct = (actorTotal > 0) and (e.value / actorTotal * 100) or 0
			if (e._petHeader) then
				e.name = string.format(self._petOpen[e._petHeader] and L.BD_PET_OPEN or L.BD_PET_CLOSED, e._petHeader, #e._children)
			else
				local nm = e._nome or self._spellName(e._id)   -- event-carried name first
				e.name = e._indent and ("    " .. nm) or nm
				e.color = MDM.SchoolColorFor(e._school)   -- Details!: bars tinted by spell school
			end
			e.right = MDM.FormatNumber(e.value) .. string.format(" %.1f%% (%d)", pct, e._counter)
		end
		self:Render(entries)
		self:SetHeaderText((actor.nome or "?") .. "  -  " .. MDM.FormatNumber(actorTotal))
	end

	-- which drawer a view uses (the spell list for any other)
	local DRAWERS = {graph = win._drawGraph, buffs = win._drawBuffs, taken = win._drawTaken, takenspells = win._drawTaken,
		ff = win._drawFF, death = win._drawDeath, spelltargets = win._drawSpellTargets, targets = win._drawTargets}
	function win:Refresh()
		local actor = self.actor
		if (not actor) then return end
		self._drawnGraph = nil
		self._drawnCombat, self._drawnRev = self.combat, self.combat and self.combat.rev
		local actorTotal = actor.total or 0
		if (self.stripHandle and self.stripHandle.SetSize) then
			local width = (self.bmode == "graph" or self.bmode == "buffs") and (contextX - TABGAP - navX) or stripW
			if (width >= 8) then self.stripHandle:SetSize(width, 18); self.stripHandle:Show()
			else self.stripHandle:Hide() end
		end
		if (self.bmode ~= "graph") then
			self:_hideGraph()
			self._graphPrev:Hide(); self._graphNext:Hide()
			if (self.bmode ~= "buffs") then self._context:Hide() end
		end
		-- the Graph tab draws columns over the rows area; the native scroll container (drawn on top)
		-- would occlude them, so flag it hidden on the graph (syncToPanel toggles the container).
		self._scrollHidden = (self.bmode == "graph")
		local draw = DRAWERS[self.bmode] or win._drawSpells
		draw(self, actor, actorTotal)
	end

	-- rows are clickable for the spell drill-down (the breakdown owns this; the meter window's
	-- own SetRowClick is wired separately in Init for opening the breakdown)
	win:SetRowClick(function(entry) win:OnRowClick(entry) end)

	win:_updateTabs()
	return win
end
