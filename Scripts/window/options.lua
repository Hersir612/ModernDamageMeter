-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/options.lua
-- Options window (a lean Details! options panel) built ONLY from in-game-proven widgets:
-- toggles are checkboxes — the box and the tick of LibAce's Tetra theme (the "uiicons" group) as
-- pictures on a transparent hit button, the label beside them, the way a meter row lays its
-- labels under its hit overlay — or "[x] Label" buttons without the textures; numbers are
-- "- value +" steppers. Dropdowns use the shared cascade menu. Controls are declarative:
--   {key, label, kind = "toggle"}                       -- boolean
--   {key, label, kind = "stepper", min, max, step}      -- number
--   {key, label, kind = "select", values}              -- zero-based list of captions
-- Values flow through opts.get(key)/opts.set(key, value); the caller applies/persists.

local MDM = _G.MDM

function MDM.CreateOptionsWindow(DF, parent, opts)
	opts = opts or {}
	local controls = opts.controls or {}
	local width = opts.width or 250
	local ROWH, TOP = 20, 24
	local win = {visible = false, _rows = {}}

	win.panel = DF:CreatePanel(parent, width, TOP + #controls * ROWH + 30, opts.name or "MDMOptions")
	win.panel:SetBackgroundColor(0.05, 0.05, 0.08, 0.97)
	win.title = DF:CreateLabel(win.panel, L.OPT_TITLE, (opts.name or "MDMOptions") .. "Title", width - 8, 16)
	win.title:SetPoint("topleft", win.panel, "topleft", 6, -4)
	win.title:Show()
	-- the title row drags the window (wired in Init, like the fights window's strip): a captionless
	-- button over it — the title label under it is input-transparent; the first control starts at TOP
	win.dragHandle = MDM.CreateButton(DF, win.panel, (opts.name or "MDMOptions") .. "Drag", function() end, width - 8, 18)
	win.dragHandle:SetPoint("topleft", win.panel, "topleft", 4, -2)
	win.dragHandle:Show()

	local function captionFor(c)
		local v = opts.get and opts.get(c.key)
		if (c.kind == "toggle") then
			return (v and "[x] " or "[  ] ") .. c.label
		elseif (c.kind == "select") then
			return c.values[v]
		end
		return c.label .. ": " .. tostring(v)
	end

	local iconic = (MDM.HasIcons and MDM.HasIcons(DF)) or false   -- icons instead of the "-" / "+" captions
	-- ...and a checkbox instead of the "[x]": both of its textures must be there
	local checkTex = iconic and MDM.UiIcon and MDM.UiIcon("CheckBox") and MDM.UiIcon("CheckMark") and true or false
	local BOX_W = 22   -- the box (16 px at x = 2) and a gap before the label

	for i, c in ipairs(controls) do
		local y = -(TOP + (i - 1) * ROWH)
		local row = {}
		if (c.kind == "toggle") then
			local function flip()
				if (opts.set) then opts.set(c.key, not (opts.get and opts.get(c.key))) end
				win:Refresh()
			end
			if (checkTex) then
				-- the hit button spans the row and carries no caption; the box and the tick are its
				-- pictures (DFIcon, input-transparent), the label a sibling under it (DFLabel, likewise)
				row.btn = MDM.CreateButton(DF, win.panel, (opts.name or "MDMOptions") .. c.key, flip, width - 12, 16, "")
				row.btn:SetPoint("topleft", win.panel, "topleft", 6, y)
				row.box = MDM.IconOn(DF, row.btn, "CheckBox", "left", 2)
				row.tick = MDM.IconOn(DF, row.btn, "CheckMark", "left", 2)
				row.label = DF:CreateLabel(win.panel, c.label, (opts.name or "O") .. "L" .. i, width - 12 - BOX_W, 16)
				row.label:SetPoint("topleft", win.panel, "topleft", 6 + BOX_W, y)
				row.label:Show()
			else
				row.btn = MDM.CreateButton(DF, win.panel, (opts.name or "MDMOptions") .. c.key, flip, width - 12, 16, captionFor(c))
				row.btn:SetPoint("topleft", win.panel, "topleft", 6, y)
			end
			row.btn:Show()
		elseif (c.kind == "select") then
			local menu, x = opts.menu, width - 118
			local function choose(it)
				if (opts.get(c.key) ~= it.value) then opts.set(c.key, it.value) end
				win:Refresh()
			end
			local function toggle()
				if (menu:IsOpenFor(row.btn)) then menu:Close(); return end
				-- Give the dropdown its own place on the Esc stack above options.
				MDM.Popups.closePopups()
				local items, current = {}, opts.get(c.key)
				for value = 0, #c.values do
					items[value + 1] = {label = c.values[value], value = value, checked = value == current, onClick = choose}
				end
				-- LibDnD moves the real panel without changing the wrapper's anchor.
				local px, py = MDM.Drag.panelBox(win.panel)
				menu:Open(items, {x = px + x, y = py - y, w = 112, h = 16}, row.btn)
				win._selectOwner = row.btn
			end
			row.label = DF:CreateLabel(win.panel, c.label, (opts.name or "O") .. "L" .. i, x - 10, 16)
			row.label:SetPoint("topleft", win.panel, "topleft", 6, y)
			row.label:Show()
			row.btn = MDM.CreateButton(DF, win.panel, (opts.name or "MDMOptions") .. c.key, toggle, 112, 16, captionFor(c))
			row.btn:SetPoint("topleft", win.panel, "topleft", x, y)
			row.btn:SetScript("OnEnter", function(btn, params)
				if (menu:IsOpenFor(btn)) then menu:Hover(btn, params and params.active) end
			end)
			if (iconic) then MDM.IconOn(DF, row.btn, "ArrowRight", "right", -2) end
			row.btn:Show()
		else   -- stepper
			local function bump(d)
				local v = (opts.get and opts.get(c.key) or 0) + d * (c.step or 1)
				if (c.min and v < c.min) then v = c.min end
				if (c.max and v > c.max) then v = c.max end
				if (opts.set) then opts.set(c.key, v) end
				win:Refresh()
			end
			row.label = DF:CreateLabel(win.panel, captionFor(c), (opts.name or "O") .. "L" .. i, width - 70, 16)
			row.label:SetPoint("topleft", win.panel, "topleft", 6, y)
			row.label:Show()
			row.minus = MDM.CreateButton(DF, win.panel, (opts.name or "MDMOptions") .. c.key .. "Minus", function() bump(-1) end, 22, 16, iconic and "" or "-")
			if (iconic) then MDM.IconOn(DF, row.minus, "Minus") end
			row.minus:SetPoint("topleft", win.panel, "topleft", width - 58, y)
			row.minus:Show()
			row.plus = MDM.CreateButton(DF, win.panel, (opts.name or "MDMOptions") .. c.key .. "Plus", function() bump(1) end, 22, 16, iconic and "" or "+")
			if (iconic) then MDM.IconOn(DF, row.plus, "Plus") end
			row.plus:SetPoint("topleft", win.panel, "topleft", width - 32, y)
			row.plus:Show()
		end
		row.control = c
		win._rows[i] = row
	end

	win.closeBtn = MDM.CreateButton(DF, win.panel, (opts.name or "MDMOptions") .. "Close", function() win:Close() end, 70, 18, L.BTN_CLOSE)
	win.closeBtn:SetPoint("topleft", win.panel, "topleft", width - 80, -(TOP + #controls * ROWH + 6))
	win.closeBtn:Show()

	function win:Refresh()
		for _, row in ipairs(self._rows) do
			if (row.tick) then
				-- a checkbox: the tick shows the state, the label is the control's name as it is
				local v = opts.get and opts.get(row.control.key)
				if (v) then row.tick:Show() else row.tick:Hide() end
			else
				local cap = captionFor(row.control)
				local target = row.btn or row.label
				target:SetText(cap)
			end
		end
	end

	function win:Open()
		self:Refresh(); self.panel:Show(); self.visible = true
		-- Esc closes it, like the breakdown / menu / switch (the addon owns one EscSequenceManager
		-- registration; window.lua MDM.EscArm)
		MDM.EscArm(self, "_esc", function() self:Close(true) end)
	end
	-- fromEsc=true: the Esc CLOSE handler already popped our stack entry, so do NOT EscPop again —
	-- an unbalanced Notify zombie-bans the addon's Esc until a full client restart
	function win:Close(fromEsc)
		if (self._selectOwner and opts.menu:IsOpenFor(self._selectOwner)) then opts.menu:Close() end
		self.panel:Hide()
		self.visible = false
		MDM.EscDisarm(self, "_esc", fromEsc)
		if (opts.onClose) then opts.onClose() end
	end
	function win:Toggle() if (self.visible) then self:Close() else self:Open() end end

	win.panel:Hide()
	return win
end
