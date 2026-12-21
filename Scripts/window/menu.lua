-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/menu.lua
-- The addon's two popups: the cascade menu the header buttons open, and the switch grid a right
-- click on a bar lays over the rows.

local MDM = _G.MDM

--------------------------------------------------------------------------------
-- Cascade menu (the Details! title-bar menus): a list, and beside it one more level that opens
-- when the cursor is over an entry with something under it — a submenu, or a few lines ABOUT the
-- entry (the fight a segment row stands for). Open(items, anchor); an item is one of
--   {label, onClick, checked, keepOpen}  an entry ([bracketed] when checked; keepOpen: a click
--                                        runs it and the menu stays)
--   {label, sub = items | function}      opens the second level (a function is called when the
--                                        cursor gets there); with onClick it is an entry too
--                                        (preview = true: the second level only describes the
--                                        entry, so the row carries no ">" mark)
--   {label, header = true}               a section title;  {label, text = true}  a plain line
--   {divider = true}                     a gap
-- anchor = {x, y, w, h}: the box of the button the menu hangs from, in screen units (see
-- Init meterBox). The list opens under it — over it when there is no room below — and the second
-- level to the right of the list, or to the left at the screen's edge.
--
-- Closing. Esc (ONE entry of the Esc stack for both levels: the engine allows five in all); a click
-- on an entry; Close() from whatever else the addon does. And the cursor going away: every row and
-- the owner button say when the cursor enters and leaves them, and the menu closes once it has been
-- over none of them for opts.closeMs. Which of "left A" and "entered B" the client sends first is
-- not known, so nothing depends on it: what is under the cursor is kept per widget, and looked at
-- only when the wait is over. The wait is a delayed call that is never cancelled (a reference is
-- reused after it fires): each one counts itself out, and only the last looks.
--------------------------------------------------------------------------------
function MDM.CreateCascadeMenu(DF, parent, opts)
	opts = opts or {}
	local ROWH = 18
	local PAD = 2
	local closeMs = opts.closeMs or 600
	local delay = opts.delay or function(ms, fn)
		if (not (common and common.DelayedCall)) then return false end
		return pcall(common.DelayedCall, ms, fn) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
	local m = {visible = false, levels = {}, _over = {}, _pending = 0}

	-- With icons a checked entry carries a tick at its left edge and a submenu entry an arrow at
	-- its right; without them (headless, no texture group) the caption says it: "[label]", "label >".
	local iconic = (MDM.HasIcons and MDM.HasIcons(DF)) or false
	local MARK_PX = 12   -- the marks are drawn smaller than a button icon
	local function isChecked(it) return (it.checked and not (it.divider or it.header or it.text)) and true or false end
	local function hasSub(it) return (it.sub and not (it.preview or it.divider or it.header or it.text)) and true or false end
	local function textOf(it)
		if (it.divider) then return "" end
		local label = it.label or ""
		if (it.header) then return "- " .. label .. " -" end
		if (it.text or iconic) then return label end
		if (it.checked) then label = "[" .. label .. "]" end
		if (it.sub and not it.preview) then label = label .. " >" end
		return label
	end
	-- The left column holds the entry's own icon (it.icon, a display's) or, without one, the tick
	-- of a checked entry; an entry with an icon is ticked in the right column, where the submenu
	-- arrow otherwise goes (a display entry has no submenu). Two tick pictures, one per column: a
	-- picture is anchored once, when it materialises, and cannot be moved across afterwards.
	local function show(pic, on) if (on) then pic:Show() else pic:Hide() end end
	local function mark(b, it)
		if (not b._check) then return end
		local tex = it.icon and not (it.divider or it.header or it.text) and MDM.UiIcon(it.icon) or nil
		if (tex) then b._icon:SetTexture(tex) end
		show(b._icon, tex ~= nil)
		local checked, sub = isChecked(it), hasSub(it)
		show(b._check, checked and tex == nil)
		show(b._checkR, checked and tex ~= nil and not sub)
		show(b._arrow, sub)
	end

	local function newLevel(index, maxRows)
		local lv = {index = index, rows = {}, maxRows = maxRows, shown = false, x = 0, y = 0, w = 0, h = 0}
		lv.panel = DF:CreatePanel(parent, 120, maxRows * (ROWH + 1) + 2 * PAD, (opts.name or "MDMCascade") .. index)
		lv.panel:SetBackgroundColor(0.05, 0.05, 0.08, 0.97)
		for i = 1, maxRows do
			local b = MDM.CreateButton(DF, lv.panel, (opts.name or "MDMMenu") .. "Level" .. index .. "Row" .. i, function() m:ClickRow(index, i) end, 116, ROWH, "")
			b:SetPoint("topleft", lv.panel, "topleft", PAD, -(PAD + (i - 1) * (ROWH + 1)))
			b:SetScript("OnEnter", function(_, params) m:HoverRow(index, i, params and params.active) end)
			b:Hide()
			if (iconic) then
				b._check = MDM.IconOn(DF, b, "Check", "left", 2)
				b._arrow = MDM.IconOn(DF, b, "ArrowRight", "right", -2)
				b._checkR = MDM.IconOn(DF, b, "Check", "right", -2)
				b._icon = MDM.IconOn(DF, b, "Check", "left", 2)   -- re-textured per entry
				for _, pic in ipairs({b._check, b._checkR, b._arrow, b._icon}) do pic:SetSize(MARK_PX, MARK_PX); pic:Hide() end
			end
			lv.rows[i] = b
		end
		lv.panel:Hide()
		return lv
	end
	m.levels[1] = newLevel(1, opts.rows or 30)
	m.levels[2] = newLevel(2, opts.subRows or 10)

	-- fill a level and size it to its widest line. More items than rows: the last row says how many
	-- are not shown (Allods has no synchronous text measure — MDM.TextPx estimates per glyph).
	local function fill(lv, items)
		local shown = {}
		local n = #items
		if (n > lv.maxRows) then
			for i = 1, lv.maxRows - 1 do shown[i] = items[i] end
			shown[lv.maxRows] = {label = string.format(L.MENU_MORE_N, n - (lv.maxRows - 1)), text = true}
		else
			for i = 1, n do shown[i] = items[i] end
		end
		lv.items = shown
		local maxW = 0
		for i = 1, #shown do
			local s = textOf(shown[i])
			local px = MDM.TextPx(s)
			if (px > maxW) then maxW = px end
		end
		-- with icons the caption is centred between the two mark columns
		lv.w = math.max(opts.minWidth or 110, math.ceil(maxW) + 16 + (iconic and 2 * (MARK_PX + 2) or 0))
		lv.h = math.max(1, #shown) * (ROWH + 1) + 2 * PAD
		if (lv.panel.SetSize) then lv.panel:SetSize(lv.w, lv.h) end
		for i = 1, lv.maxRows do
			local b, it = lv.rows[i], shown[i]
			m._over[b] = nil   -- a row that is re-used or hidden is not under the cursor until it says so
			if (it) then
				if (b.SetSize) then b:SetSize(lv.w - 2 * PAD, ROWH) end
				b:SetText(textOf(it))
				b:Show()
				mark(b, it)
			else
				b:Hide()
			end
		end
	end
	local function place(lv, x, y)
		lv.x, lv.y = x, y
		lv.panel:SetPoint("topleft", x, -y)
		lv.panel:Show()
		lv.shown = true
	end
	local function screen()
		if (opts.screen) then return opts.screen() end
		return nil, nil
	end
	local function hideSub()
		local lv = m.levels[2]
		if (not lv.shown) then return end
		lv.panel:Hide()
		lv.shown = false
		for i = 1, lv.maxRows do m._over[lv.rows[i]] = nil end
		m._subOf = nil
	end
	local function showSub(i)
		local it = m.levels[1].items[i]
		local sub = it and it.sub
		if (type(sub) == "function") then sub = sub() end
		if (type(sub) ~= "table" or #sub == 0) then hideSub() return end
		local l1, l2 = m.levels[1], m.levels[2]
		fill(l2, sub)
		local sw, sh = screen()
		local x = l1.x + l1.w
		if (sw and x + l2.w > sw) then x = l1.x - l2.w end
		if (x < 0) then x = 0 end
		local y = l1.y + PAD + (i - 1) * (ROWH + 1) - PAD
		if (sh and y + l2.h > sh) then y = sh - l2.h end
		if (y < 0) then y = 0 end
		place(l2, x, y)
		m._subOf = i
	end

	function m:Open(items, anchor, owner)
		anchor = anchor or {}
		hideSub()
		local lv = self.levels[1]
		fill(lv, items)
		local sw, sh = screen()
		local ax, ay, ah = anchor.x or 0, anchor.y or 0, anchor.h or 0
		local x = ax
		if (sw and x + lv.w > sw) then x = sw - lv.w end
		if (x < 0) then x = 0 end
		local y = ay + ah
		if (sh and y + lv.h > sh) then y = ay - lv.h end   -- no room below: over the button
		if (y < 0) then y = 0 end
		place(lv, x, y)
		self.visible, self._owner, self._wantClose = true, owner, false
		MDM.EscArm(self, "_esc", function() self:Close(true) end)
	end

	-- fromEsc=true: the Esc CLOSE handler already popped our stack entry, so don't EscPop again
	function m:Close(fromEsc)
		if (not self.visible) then return end
		hideSub()
		local lv = self.levels[1]
		lv.panel:Hide()
		lv.shown = false
		self.visible, self._owner, self._wantClose = false, nil, false
		self._over = {}
		MDM.EscDisarm(self, "_esc", fromEsc)
	end

	function m:IsOpenFor(owner) return self.visible and self._owner == owner end
	-- a click on the button a menu hangs from: closes its own menu, replaces another button's
	function m:Toggle(owner, items, anchor)
		if (self:IsOpenFor(owner)) then self:Close() else self:Open(items, anchor, owner) end
	end

	function m:ClickRow(level, i)
		local lv = self.levels[level]
		local it = lv and lv.shown and lv.items and lv.items[i]
		if (not it) then return end
		if (it.onClick) then
			if (it.keepOpen) then
				it.onClick(it)
				if (self.visible) then lv.rows[i]:SetText(textOf(it)); mark(lv.rows[i], it) end   -- the click may have re-captioned it
			else
				self:Close()
				it.onClick(it)
			end
		elseif (it.sub and level == 1) then
			-- no hover on this client, or the cursor came from above: a click opens it just as well
			if (self._subOf == i) then hideSub() else showSub(i) end
		end
	end

	-- the cursor entered (active) or left a row
	function m:HoverRow(level, i, active)
		local lv = self.levels[level]
		local b = lv and lv.rows[i]
		if (not (b and self.visible)) then return end
		self:Hover(b, active)
		if (active and level == 1 and self._subOf ~= i) then
			local it = lv.items[i]
			if (it and it.sub) then showSub(i) else hideSub() end
		end
	end
	-- ...or any other widget that counts as "on the menu": the button it hangs from
	function m:Hover(widget, active)
		if (not self.visible) then return end
		if (active) then
			self._over[widget] = true
			self._wantClose = false
			return
		end
		self._over[widget] = nil
		if (closeMs <= 0 or next(self._over) ~= nil) then return end
		self._wantClose = true
		self._pending = self._pending + 1
		if (not delay(closeMs, function() m:_closeTick() end)) then
			self._pending = self._pending - 1
			self._wantClose = false   -- no delayed calls on this client: the menu stays until Esc or a click
		end
	end
	function m:_closeTick()
		self._pending = self._pending - 1
		if (self._pending > 0) then return end   -- a later wait is running: it decides
		if (self.visible and self._wantClose and next(self._over) == nil) then self:Close() end
	end

	return m
end

--------------------------------------------------------------------------------
-- Switch popup (the Details! right-click "switch" panel): a flowing GRID of mode/segment cells
-- that REFLOWS to a given width, so it can overlay the meter window's body in-place (the Details!
-- in-window switcher) instead of floating as a separate popup. Open(items, width) where
--   items[i] = { text = "Damage Done", checked = bool, onClick = fn }
-- lays the cells left-to-right, wrapping into rows that fit `width`. A checked cell shows
-- [bracketed]; clicking one closes the switcher and runs its handler.
--------------------------------------------------------------------------------
function MDM.CreateSwitchPopup(DF, parent, opts)
	opts = opts or {}
	local CELLH = opts.cellH or 19
	local MAXCELLS = opts.maxCells or 24
	local sw = {cells = {}, visible = false}

	sw.panel = DF:CreatePanel(parent, 300, 100, opts.name or "MDMSwitch")
	sw.panel:SetBackgroundColor(0.05, 0.05, 0.08, 0.97)
	for i = 1, MAXCELLS do
		local b = MDM.CreateButton(DF, sw.panel, (opts.name or "MDMSwitch") .. "Cell" .. i, function() sw:_click(i) end, 100, CELLH, "")
		b:Hide()
		sw.cells[i] = b
	end

	function sw:_click(i)
		local it = self._items and self._items[i]
		if (not (it and it.onClick)) then return end
		self:Close()
		it.onClick()
	end

	-- items = flat {text, checked, onClick}; width = the meter's current width (the overlay width)
	function sw:Open(items, width)
		self._items = items
		width = width or 300
		-- columns adapt to the WIDEST cell label so a long RU mode name ("Полученное исцеление")
		-- isn't clipped: with names that wide, drop to a single full-width column; short EN names
		-- still tile 2-up. Per-glyph estimate (no synchronous text measure in Allods).
		local maxLabelW = 0
		for i = 1, MAXCELLS do
			local it = items[i]
			if (it) then
				local rendered = it.checked and ("[" .. it.text .. "]") or it.text
				local px = MDM.TextPx(rendered)
				if (px > maxLabelW) then maxLabelW = px end
			end
		end
		local cols = math.max(1, math.floor(width / (math.ceil(maxLabelW) + 14)))
		local cellW = math.floor((width - 6) / cols)
		local usedRows = 0
		for i = 1, MAXCELLS do
			local b, it = self.cells[i], items[i]
			if (it) then
				local r, c = math.floor((i - 1) / cols), (i - 1) % cols
				usedRows = r + 1
				if (b.SetSize) then b:SetSize(cellW - 2, CELLH) end   -- no-op on mocks without SetSize
				b:SetPoint("topleft", self.panel, "topleft", 3 + c * cellW, -(3 + r * (CELLH + 1)))
				b:SetText(it.checked and ("[" .. it.text .. "]") or it.text)
				b:Show()
			else
				b:Hide()
			end
		end
		if (self.panel.SetSize) then self.panel:SetSize(width, 6 + usedRows * (CELLH + 1)) end
		self.panel:Show()
		self.visible = true
		MDM.EscArm(self, "_esc", function() self:Close(true) end)
	end

	function sw:Close(fromEsc)
		self.panel:Hide(); self.visible = false
		MDM.EscDisarm(self, "_esc", fromEsc)
	end
	function sw:Toggle(items, width) if (self.visible) then self:Close() else self:Open(items, width) end end
	function sw:ClickCell(i) self:_click(i) end   -- index-based shim for headless tests
	return sw
end
