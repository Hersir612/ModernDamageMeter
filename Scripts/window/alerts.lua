-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/alerts.lua
-- On-screen death alerts (TetraMeter's "гибель на экран"): up to SLOTS red strips near the top of
-- the screen, newest on top, each living TTL_MS. A new alert with every slot taken pushes the
-- oldest out. Driven by the caller's clock (Push/Tick take "now" in ms) so the headless tests can
-- step it; in game Init ticks it from EVENT_SECOND_TIMER — nothing here runs per frame.
-- Built only from proven primitives (DFPanel + DFLabel). The label format is fixed, so the text
-- is the normal size on a strong strip rather than a big font.

local MDM = _G.MDM

local SLOTS = 3
local TTL_MS = 5000
local ROWH = 20

function MDM.CreateDeathAlerts(DF, parent, opts)
	opts = opts or {}
	local width = opts.width or 420
	local name = opts.name or "MDMAlerts"
	local a = {slots = {}, items = {}, shown = false}

	a.panel = DF:CreatePanel(parent, width, SLOTS * ROWH, name)
	a.panel:SetBackgroundColor(0, 0, 0, 0)
	for i = 1, SLOTS do
		local bg = DF:CreatePanel(a.panel, width, ROWH - 2, name .. "Bg" .. i)
		bg:SetBackgroundColor(0.45, 0.04, 0.04, 0.88)
		bg:SetPoint("topleft", a.panel, "topleft", 0, -((i - 1) * ROWH))
		local label = DF:CreateLabel(bg, "", name .. "L" .. i, width - 8, ROWH - 2)
		label:SetPoint("topleft", bg, "topleft", 4, -1)
		label:Show()
		bg:Hide()
		a.slots[i] = {bg = bg, label = label}
	end

	-- centre on the CURRENT screen each time something shows (the resolution can change between
	-- alerts). screenW: the caller's measure of the screen width in placement units; nil keeps
	-- the last position.
	function a:_place(screenW)
		if (type(screenW) ~= "number" or screenW <= 0) then return end
		self.panel:SetPoint("topleft", math.floor((screenW - width) / 2), -(opts.top or 140))
	end

	function a:_render()
		for i = 1, SLOTS do
			local it, s = self.items[i], self.slots[i]
			if (it) then s.label:SetText(it.text); s.bg:Show() else s.bg:Hide() end
		end
		-- the empty container is hidden too: nothing on screen while there is nothing to say
		local any = (#self.items > 0)
		if (any ~= self.shown) then
			self.shown = any
			if (any) then self.panel:Show() else self.panel:Hide() end
		end
	end

	function a:Push(text, nowMs, screenW)
		table.insert(self.items, 1, {text = text, untilMs = (nowMs or 0) + TTL_MS})
		while (#self.items > SLOTS) do table.remove(self.items) end
		self:_place(screenW)
		self:_render()
	end

	-- drop what expired; returns whether anything changed
	function a:Tick(nowMs)
		local changed = false
		for i = #self.items, 1, -1 do
			if (self.items[i].untilMs <= (nowMs or 0)) then table.remove(self.items, i); changed = true end
		end
		if (changed) then self:_render() end
		return changed
	end

	a.panel:Hide()
	return a
end
