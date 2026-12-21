-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/fights.lua
-- The fights window: boss journal, comparison and the raid's deaths in one fight.
--   * Bosses  — the boss journal: one row per boss fight (when, whom, how long, raid per second);
--               a click opens that fight's damage ranking as it stood, a second click goes back.
--   * Compare — two fights side by side, per player, in the meter's current mode: A and B, the
--               difference and the change in %. A/B step through the history; "<>" swaps them.
-- The window owns no data: Init hands it providers (getFights / getBosses / getMode), so it reads
-- the parser's live segments and the persisted journal. There is deliberately NO reset button
-- here (TetraMeter's compare-window reset wiped the whole history without a word).

local MDM = _G.MDM

local function mmss(sec)
	sec = math.floor(sec or 0)
	return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end
MDM.FormatMMSS = mmss

-- "Fight -2 | Boss | 3:12": how a fight is named in the selectors. A closed fight's label is
-- built once per position in the history (the list is rebuilt on every draw of the comparison;
-- its labels were formatted again each time); the live fight's clock moves, so its label is not kept.
local labelCache = setmetatable({}, {__mode = "k"})
function MDM.FightLabel(combat, index)
	local cached = combat and labelCache[combat]
	if (cached and cached.i == index) then return cached.s end
	local head = (index == 0) and L.SEG_CURRENT or string.format(L.SEG_FIGHT_N, index)
	local t = (combat and combat.GetCombatTime) and combat:GetCombatTime() or 0
	local s = head .. " | " .. ((combat and combat.contra) or "?") .. " | " .. mmss(t)
	if (combat and combat.end_time) then labelCache[combat] = {i = index, s = s} end
	return s
end

-- Per-player values of one fight in a mode, copied OUT of BuildMeterEntries' shared buffer (the
-- next call reuses it). Rate modes are per second of that fight, so fights of different length
-- compare fairly; the DPS/HPS fields are rates already. No strings are built: only the values are read.
local function valuesOf(combat, attr, sub)
	local out, total = {}, 0
	if (not combat) then return out, total end
	local entries, raidTotal, mode, ct = MDM.BuildMeterEntries(combat, attr, sub, nil, 0)
	local div = (mode.rate and ct > 0) and ct or 1
	for i = 1, #entries do
		local e = entries[i]
		-- SUM by name: the taken / friendly-fire views list every mob, and three "Boar" rows would
		-- otherwise overwrite each other (and stop adding up to the raid row)
		local o = out[e.name]
		if (o) then o.v = o.v + e.value / div
		else out[e.name] = {v = e.value / div, classe = e.actor and e.actor.classe} end
	end
	return out, raidTotal / div
end

-- by B, then A, then the name: one comparator for every compare, not a closure per sort
local function byBThenA(x, y)
	if (x.b ~= y.b) then return x.b > y.b end
	if (x.a ~= y.a) then return x.a > y.a end
	return x.name < y.name
end

-- Compare fights A and B: rows sorted by B (then A), each {name, a, b, delta, pct, classe};
-- pct is nil when A had nothing (a newcomer). Returns rows, totalA, totalB.
function MDM.CompareFights(combatA, combatB, attr, sub)
	local va, ta = valuesOf(combatA, attr, sub)
	local vb, tb = valuesOf(combatB, attr, sub)
	local rows, seen = {}, {}
	local function add(name)
		if (seen[name]) then return end
		seen[name] = true
		local a = va[name] and va[name].v or 0
		local b = vb[name] and vb[name].v or 0
		rows[#rows + 1] = {name = name, a = a, b = b, delta = b - a,
			pct = (a > 0) and ((b - a) / a * 100) or nil,
			classe = (vb[name] and vb[name].classe) or (va[name] and va[name].classe)}
	end
	for name in pairs(vb) do add(name) end
	for name in pairs(va) do add(name) end
	table.sort(rows, byBThenA)
	return rows, ta, tb
end

-- a boss journal entry from a finished fight: when, whom, how long, the raid's damage per second
-- and the damage ranking (top 25) as it stood
function MDM.BossEntry(combat, when)
	local entries, raidTotal, _, ct = MDM.BuildMeterEntries(combat, MDM.attributes.damage, 1, nil, 0)
	local top = {}
	for i = 1, math.min(25, #entries) do
		local e = entries[i]
		top[i] = {n = e.name, cl = e.actor and e.actor.classe, a = e.value}
	end
	return {when = when, tgt = combat.contra, dur = ct, dps = (ct > 0) and (raidTotal / ct) or 0, top = top}
end

local GREEN, RED, GREY = {0.25, 0.7, 0.3}, {0.75, 0.25, 0.25}, {0.45, 0.5, 0.6}

local function latestDeath(a, b)
	if (a.time ~= b.time) then return a.time > b.time end
	if (a.name ~= b.name) then return a.name < b.name end
	return a.index > b.index
end

function MDM.FightDeaths(combat)
	local entries = {}
	local misc = combat and combat:GetContainer(MDM.attributes.misc)
	for _, actor in ipairs(misc and misc._ActorTable or {}) do
		for i, death in ipairs(actor.deathLog or {}) do
			local time = death.tFight or 0
			entries[#entries + 1] = {value = 0, name = actor.nome or "?", right = mmss(time),
				time = time, actor = actor, index = i}
		end
	end
	table.sort(entries, latestDeath)
	return entries
end

function MDM.CreateFightsWindow(DF, parent, opts)
	opts = opts or {}
	local TABS_H = 22
	opts.header = true
	opts.topPad = TABS_H * 2   -- the tab row + the A/B selector row
	opts.dragHandle = true     -- the header strip, under those two rows, drags the window (wired in Init)
	opts.width = opts.width or 380
	opts.icons = false
	local win = MDM.CreateBarList(DF, parent, opts)
	win.view = "bosses"
	win.visible = false
	-- A and B are the COMBATS themselves, not positions in getFights(): the list shifts under the
	-- window (the live fight joins it with its first hit, history rotates, the journal grows at the
	-- top), and a position would silently start pointing at another fight. nil = not chosen yet:
	-- B defaults to the newest, A to the one before it.
	win.ca, win.cb = nil, nil

	local function btnW(s) return math.ceil(MDM.TextPx(s)) + 14 end

	win._tabs = {}
	local x = 4
	local captions = {bosses = L.FIGHTS_TAB_BOSSES, compare = L.FIGHTS_TAB_COMPARE, deathlog = L.FIGHTS_TAB_DEATHS}
	for _, key in ipairs({"bosses", "compare", "deathlog"}) do
		local cap = captions[key]
		local w = btnW("[" .. cap .. "]")
		local b = MDM.CreateButton(DF, win.panel, (opts.name or "MDMFights") .. "Tab" .. key, function() win:SetView(key); win:Refresh() end, w, 18, cap)
		b:SetPoint("topleft", win.panel, "topleft", x, -2)
		b:Show()
		b._cap = cap
		win._tabs[key] = b
		x = x + w + 4
	end
	local iconic = (MDM.HasIcons and MDM.HasIcons(DF)) or false   -- icons instead of the "Close" / "<>" captions
	local closeW = iconic and 20 or btnW(L.BTN_CLOSE)
	win.closeBtn = MDM.CreateButton(DF, win.panel, (opts.name or "MDMFights") .. "Close", function() win:Close() end, closeW, 18, iconic and "" or L.BTN_CLOSE)
	if (iconic) then MDM.IconOn(DF, win.closeBtn, "Close"); MDM.HintOn(DF, win.closeBtn, L.BTN_CLOSE) end
	win.closeBtn:SetPoint("topleft", win.panel, "topleft", opts.width - closeW - 4, -2)
	win.closeBtn:Show()
	-- the free stretch of the tab row, between the last tab and the close button, drags the window too
	local stripW = (opts.width - closeW - 4) - 4 - x
	if (stripW >= 8) then
		win.stripHandle = MDM.CreateButton(DF, win.panel, (opts.name or "MDMFights") .. "Strip", function() end, stripW, 18)
		win.stripHandle:SetPoint("topleft", win.panel, "topleft", x, -2)
		win.stripHandle:Show()
	end

	-- selector row (Compare only): [A: ...] [<>] [B: ...]
	local selW = math.floor((opts.width - 12 - 28) / 2)
	local function indexOf(fights, combat)
		for i = 1, #fights do if (fights[i].combat == combat) then return i end end
		return nil
	end
	win._indexOf = indexOf
	local function step(which)
		local fights = opts.getFights and opts.getFights() or {}
		local n = #fights
		if (n < 2) then return end
		win:_resolvePair(fights)
		if (n == 2) then
			win.ca, win.cb = win.cb, win.ca
		else
			local key = (which == "a") and "ca" or "cb"
			local other = (which == "a") and win.cb or win.ca
			local i = indexOf(fights, win[key]) % n + 1
			if (fights[i].combat == other) then i = i % n + 1 end
			win[key] = fights[i].combat
		end
		win:Refresh()
	end
	win.btnA = MDM.CreateButton(DF, win.panel, (opts.name or "MDMFights") .. "A", function() step("a") end, selW, 18, "A")
	win.btnA:SetPoint("topleft", win.panel, "topleft", 4, -(TABS_H + 2))
	win.btnSwap = MDM.CreateButton(DF, win.panel, (opts.name or "MDMFights") .. "Swap", function() win.ca, win.cb = win.cb, win.ca; win:Refresh() end, 24, 18, iconic and "" or "<>")
	if (iconic) then MDM.IconOn(DF, win.btnSwap, "Swap"); MDM.HintOn(DF, win.btnSwap, L.HINT_SWAP) end
	win.btnSwap:SetPoint("topleft", win.panel, "topleft", 4 + selW + 4, -(TABS_H + 2))
	win.btnB = MDM.CreateButton(DF, win.panel, (opts.name or "MDMFights") .. "B", function() step("b") end, selW, 18, "B")
	win.btnB:SetPoint("topleft", win.panel, "topleft", 4 + selW + 32, -(TABS_H + 2))
	win.btnDeathFight = MDM.CreateButton(DF, win.panel, (opts.name or "MDMFights") .. "DeathFight", function()
		local fights = opts.getFights and opts.getFights() or {}
		if (#fights < 2) then return end
		local i = indexOf(fights, win.deathFight) or 1
		win.deathFight = fights[i % #fights + 1].combat
		win:Refresh()
	end, opts.width - 8, 18, L.BD_SEGMENT)
	win.btnDeathFight:SetPoint("topleft", win.panel, "topleft", 4, -(TABS_H + 2))

	function win:SetView(view)
		view = captions[view] and view or "bosses"
		if (view ~= self.view) then self._cmpA = nil end
		self.view = view
		self.bossSel = nil
		if (self.view == "deathlog") then
			self.deathFight = opts.getActiveFight and opts.getActiveFight() or nil
			self._deathDrawn = nil
		end
		for key, b in pairs(self._tabs) do b:SetText((self.view == key) and ("[" .. b._cap .. "]") or b._cap) end
		local sel = (self.view == "compare")
		for _, b in ipairs({self.btnA, self.btnSwap, self.btnB}) do if (sel) then b:Show() else b:Hide() end end
		if (self.view == "deathlog") then self.btnDeathFight:Show() else self.btnDeathFight:Hide() end
	end

	function win:_refreshBosses()
		local list = opts.getBosses and opts.getBosses() or {}
		local entries = {}
		-- the opened fight is the ENTRY itself (new boss fights go in at the top and shift every
		-- position); one that fell off the end of the journal closes back to the list
		local sel = nil
		if (self.bossSel) then
			for _, b in ipairs(list) do if (b == self.bossSel) then sel = b; break end end
			if (not sel) then self.bossSel = nil end
		end
		if (sel) then
			for i, p in ipairs(sel.top or {}) do
				entries[#entries + 1] = {value = p.a or 0, name = i .. ". " .. (p.n or "?"),
					right = MDM.FormatNumber(p.a or 0) .. " (" .. MDM.FormatNumber((p.a or 0) / math.max(1, sel.dur or 1)) .. ")",
					color = MDM.ClassColorFor and MDM.ClassColorFor(p.cl) or nil}
			end
			self:Render(entries)
			self:SetHeaderText(string.format(L.FIGHTS_BOSS_HDR, sel.tgt or "?", mmss(sel.dur), MDM.FormatNumber(sel.dps or 0)))
			return
		end
		local top = 1
		for _, b in ipairs(list) do if ((b.dps or 0) > top) then top = b.dps end end
		for _, b in ipairs(list) do
			entries[#entries + 1] = {value = b.dps or 0, _boss = b,
				name = (b.when or "?") .. "  " .. (b.tgt or "?"),
				right = mmss(b.dur) .. "  " .. MDM.FormatNumber(b.dps or 0) .. L.FIGHTS_PER_SEC}
		end
		if (#entries == 0) then entries[1] = {value = 0, name = L.FIGHTS_NO_BOSSES, right = ""} end
		self:Render(entries, top)
		self:SetHeaderText(string.format(L.FIGHTS_BOSSES_HDR, #list))
	end

	-- keep A/B pointing at fights that are still in the list; a choice that fell out of the
	-- history (or was never made) takes the default. Nothing is chosen while there are < 2 fights,
	-- so the pair can never collapse onto one fight.
	function win:_resolvePair(fights)
		if (#fights < 2) then self.ca, self.cb = nil, nil; return end
		if (not (self.cb and indexOf(fights, self.cb))) then self.cb = nil end
		if (self.ca == self.cb or not indexOf(fights, self.ca)) then self.ca = nil end
		if (not self.cb) then self.cb = (self.ca ~= fights[1].combat) and fights[1].combat or fights[2].combat end
		if (not self.ca) then self.ca = (self.cb ~= fights[2].combat) and fights[2].combat or fights[1].combat end
	end

	function win:_refreshCompare()
		local fights = opts.getFights and opts.getFights() or {}
		local n = #fights
		self:_resolvePair(fights)
		local ia, ib = indexOf(fights, self.ca), indexOf(fights, self.cb)
		local fa, fb = ia and fights[ia], ib and fights[ib]
		self.btnA:SetText("A: " .. (fa and fa.label or "-"))
		self.btnB:SetText("B: " .. (fb and fb.label or "-"))
		if (not (fa and fb) or n < 2) then
			self:Render({ {value = 0, name = L.FIGHTS_NEED_TWO, right = ""} })
			self:SetHeaderText(L.FIGHTS_TAB_COMPARE)
			self._cmpA = nil
			return
		end
		local attr, sub = 1, 1
		if (opts.getMode) then attr, sub = opts.getMode() end
		-- The comparison on screen is still right when the same two fights, in the same mode, have
		-- not changed since it was drawn (combat.rev: the parser bumps the open fight's on every
		-- event, the overall's moves on every merge) and neither is being collected. The meter's
		-- redraw ticker calls Refresh several times a second during a fight; two closed fights
		-- were compared again on each of those.
		local ca, cb = fa.combat, fb.combat
		local ra, rb = ca.rev or 0, cb.rev or 0
		local live = opts.isLive and (opts.isLive(ca) or opts.isLive(cb))
		if (not live and self._cmpA == ca and self._cmpB == cb and self._cmpRa == ra and self._cmpRb == rb
			and self._cmpAttr == attr and self._cmpSub == sub) then return end
		self._cmpA, self._cmpB, self._cmpRa, self._cmpRb, self._cmpAttr, self._cmpSub = ca, cb, ra, rb, attr, sub
		local rows, ta, tb = MDM.CompareFights(ca, cb, attr, sub)
		local entries = {}
		local top = 1
		for _, r in ipairs(rows) do if (math.max(r.a, r.b) > top) then top = math.max(r.a, r.b) end end
		local function line(name, a, b, pct)
			local d = b - a
			local sign = (d >= 0) and "+" or "-"
			local change = pct and string.format("%s%.0f%%", (pct >= 0) and "+" or "", pct) or L.FIGHTS_NEW
			return {value = b, name = name,
				right = MDM.FormatNumber(a) .. " > " .. MDM.FormatNumber(b) .. "  " .. sign .. MDM.FormatNumber(math.abs(d)) .. " " .. change,
				color = (not pct and GREY) or ((d >= 0) and GREEN or RED)}
		end
		entries[1] = line(L.FIGHTS_RAID, ta, tb, (ta > 0) and ((tb - ta) / ta * 100) or nil)
		for _, r in ipairs(rows) do entries[#entries + 1] = line(r.name, r.a, r.b, r.pct) end
		self:Render(entries, math.max(top, tb))
		local mode = MDM.MODES[attr] and MDM.MODES[attr][sub]
		self:SetHeaderText(string.format(L.FIGHTS_COMPARE_HDR, mode and mode.name or "?"))
	end

	function win:_refreshDeaths()
		local fights = opts.getFights and opts.getFights() or {}
		local i = indexOf(fights, self.deathFight) or 1
		local selected = fights[i]
		local combat = selected and selected.combat
		local rev = combat and (combat.deathRevision or 0)
		self.deathFight = combat
		self.btnDeathFight:SetText((selected and selected.label) or L.BD_SEGMENT)
		if (combat and self._deathDrawn == combat and self._deathRev == rev) then return end
		self._deathDrawn, self._deathRev = combat, rev
		local entries = MDM.FightDeaths(combat)
		self:SetHeaderText(string.format(L.FIGHTS_DEATHS_HDR, #entries))
		if (#entries == 0) then entries[1] = {value = 0, name = L.DEATH_NONE, right = ""} end
		self:Render(entries)
	end

	function win:Refresh()
		if (self.view == "compare") then self:_refreshCompare()
		elseif (self.view == "deathlog") then self:_refreshDeaths()
		else self:_refreshBosses() end
	end

	win:SetRowClick(function(entry)
		if (win.view == "deathlog" and entry and entry.actor and opts.openDeath) then
			win:Close()
			opts.openDeath(entry.actor, win.deathFight, entry.index)
			return
		end
		if (win.view ~= "bosses") then return end
		if (win.bossSel) then win.bossSel = nil
		elseif (entry and entry._boss) then win.bossSel = entry._boss end
		win:Refresh()
	end)

	function win:Open(view)
		if (view) then self:SetView(view) end
		self.panel:Show()
		self.visible = true
		self:Refresh()
		self:SyncScroll()
		MDM.EscArm(self, "_esc", function() self:Close(true) end)
	end
	-- fromEsc=true: the Esc handler already popped our entry (see options.lua)
	function win:Close(fromEsc)
		self.panel:Hide()
		self.visible = false
		self:SyncScroll()
		MDM.EscDisarm(self, "_esc", fromEsc)
	end
	function win:Toggle(view)
		if (self.visible and (not view or view == self.view)) then self:Close() else self:Open(view) end
	end

	win:SetView("bosses")
	win.panel:Hide()
	return win
end
