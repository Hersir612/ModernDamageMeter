-- DetailsFramework-Allods :: widgets.lua
-- Tier-1 DF widget constructors on the backend (CreateFrame + materialisation + reactions).
-- Label / Button / Panel reuse the host's panel/button/label templates; Bar (the meter-row
-- primitive) is a background panel + a fill panel whose width tracks the value — no new XDB.
-- Faithful to DF's public signatures so Details!'s frames/ port maps cleanly.
--
-- Dot-syntax with an ignored first arg: callers use DF:CreateX(...) (':' passes DF as the
-- unused first arg); this keeps the inner widget methods' `self` from shadowing a method self.

local DF = DetailsFramework
if (not DF) then return end
local Backend = DF.Backend
local floor = math.floor

--------------------------------------------------------------------------------
-- Label
--------------------------------------------------------------------------------
function DF.CreateLabel(_, parent, text, name, width, height)
	local label = Backend:CreateFrame("label", name, parent)
	-- A label MUST carry a size: the anchor resolver derives sizeX/sizeY from _df_w/_df_h,
	-- and an unsized frame resolves to 0x0 (SetPlacementPlain collapses it -> text invisible).
	label:SetSize(width or 200, height or 18)
	if (text ~= nil) then label:SetText(text) end
	function label:GetText() return self._df_textBuf and self._df_textBuf.text end
	return label
end

-- Right-aligned label (frameType "labelr" -> DFLabelRight, a TextView whose format file is
-- alignx="right"). The text hugs the label's RIGHT edge, so a value sized to a fixed column
-- always ends flush-right regardless of length. Same signature as CreateLabel.
function DF.CreateLabelR(_, parent, text, name, width, height)
	local label = Backend:CreateFrame("labelr", name, parent)
	label:SetSize(width or 200, height or 18)
	if (text ~= nil) then label:SetText(text) end
	function label:GetText() return self._df_textBuf and self._df_textBuf.text end
	return label
end

--------------------------------------------------------------------------------
-- Button — callback(self, mouseButton, param1, param2)
--------------------------------------------------------------------------------
function DF.CreateButton(_, parent, callback, width, height, text, param1, param2, _texture, _member, name)
	local button = Backend:CreateFrame("button", name, parent)
	button:SetSize(width or 100, height or 20)
	if (text ~= nil) then button:SetText(text) end
	button._df_callback = callback
	button._df_param1, button._df_param2 = param1, param2

	-- callback(self, mouseButton, param1, param2, reactionParams) — the raw reaction params are
	-- forwarded as the 5th arg so callers can read params.kbFlags (KBF_SHIFT/CTRL/ALT) for
	-- modifier-aware clicks. Existing callbacks ignore the extra arg.
	button:SetScript("OnClick", function(self, p)
		if (self._df_callback) then
			DF:Dispatch(self._df_callback, self, (p and p.button) or "left", self._df_param1, self._df_param2, p)
		end
	end)

	function button:SetClickFunction(fn, p1, p2)
		self._df_callback = fn
		if (p1 ~= nil) then self._df_param1 = p1 end
		if (p2 ~= nil) then self._df_param2 = p2 end
	end
	return button
end

--------------------------------------------------------------------------------
-- Panel (plain container)
--------------------------------------------------------------------------------
function DF.CreatePanel(_, parent, width, height, name)
	local panel = Backend:CreateFrame("panel", name, parent)
	panel:SetSize(width or 100, height or 100)
	return panel
end

--------------------------------------------------------------------------------
-- Picture — a small icon panel (frameType "picture" -> DFIcon, a WidgetPanel whose
-- BackLayer is a SimpleTexture). SetTexture(tex) swaps the icon in (tex from
-- spellLib.GetIcon / GetBuffTooltipInfo().texture); nil clears it. SetTexture/GetTexture
-- come from BackendMixin (buffered, re-applied on materialise).
--------------------------------------------------------------------------------
function DF.CreatePicture(_, parent, width, height, name)
	local pic = Backend:CreateFrame("picture", name, parent)
	pic:SetSize(width or 16, height or 16)
	return pic
end

--------------------------------------------------------------------------------
-- Bar / StatusBar — the meter-row primitive. Background panel + a fill panel whose width
-- tracks SetValue between SetMinMaxValues. (DF's CreateBar API: SetValue/SetMinMaxValues/
-- SetStatusBarColor.)
-- The split (v7, this port's): a bar that reads as TWO segments — the value's first `own` units
-- in the bar's colour, the rest of it in the same colour dimmed. A damage meter shows a player's
-- own damage and the part a support's buff added to it that way, or a support's own damage and
-- what its buff gave the others. The second layer is an overlay panel over the fill's left end,
-- born on the first split (a bar never split costs nothing more than before), hidden when the
-- split goes. Both layers hang by the bar's top-left corner, so a refill writes sizes only.
--------------------------------------------------------------------------------
local SPLIT_DIM = 0.5   -- the dimmed fill behind the overlay: the same hue at half the light

function DF.CreateBar(_, parent, name, width, height)
	width = width or 200
	height = height or 20

	local bar = Backend:CreateFrame("panel", name, parent)
	bar:SetSize(width, height)
	bar:SetBackgroundColor(0.18, 0.18, 0.20, 0.55)   -- track behind the fill (untinted layer = white)

	local fill = Backend:CreateFrame("panel", name and (name .. "Fill") or nil, bar)
	fill:SetPoint("topleft", bar, "topleft", 0, 0)
	fill:SetSize(width, height)
	fill:SetBackgroundColor(0.8, 0.1, 0.1, 1)
	fill:Show()   -- mark shown so it cascade-materialises when the bar is shown/opened

	bar._df_fill = fill
	bar._df_barW, bar._df_barH = width, height
	bar._df_min, bar._df_max, bar._df_value = 0, 1, 0
	bar._df_color = {0.8, 0.1, 0.1, 1}
	bar._df_own = nil        -- the split: the value's first `own` units are "own"; nil = no split
	bar._df_overlay = nil    -- the second layer, once a split asked for it

	-- the bar's colour on its layers: whole on the fill while there is no split; with one, the fill
	-- dims and the overlay carries the colour. Every write is skip-guarded by the backend.
	local function applyColor(self)
		local c = self._df_color
		if (self._df_own ~= nil) then
			self._df_fill:SetBackgroundColor(c[1] * SPLIT_DIM, c[2] * SPLIT_DIM, c[3] * SPLIT_DIM, c[4])
			if (self._df_overlay) then self._df_overlay:SetBackgroundColor(c[1], c[2], c[3], c[4]) end
		else
			self._df_fill:SetBackgroundColor(c[1], c[2], c[3], c[4])
		end
	end

	local function apply(self)
		local range = self._df_max - self._df_min
		local pct = (range > 0) and (self._df_value - self._df_min) / range or 0
		if (pct < 0) then pct = 0 elseif (pct > 1) then pct = 1 end
		self._df_pct = pct
		-- The fill's width in WHOLE pixels: the engine places in integers, so a change below one
		-- pixel is a placement write that moves nothing on screen — and in a list that is refilled
		-- several times a second, most values move by less than that. Skip the write when the
		-- fill is already this wide and on screen.
		local w = floor(self._df_barW * pct + 0.5)
		if (not (self._df_appliedW == w and self._df_fill._df_real)) then
			self._df_appliedW = w
			-- the fill hangs by its top-left corner off the bar: only its size changes (SetPlacedSize)
			self._df_fill:SetPlacedSize(w, self._df_barH)
		end
		-- the overlay: the own share, in whole pixels too, over the fill's left end
		local own = self._df_own
		if (own == nil) then
			self._df_ownPct = nil
			if (self._df_overlay) then self._df_overlay:Hide() end
			return
		end
		local ownPct = (range > 0) and (own - self._df_min) / range or 0
		if (ownPct < 0) then ownPct = 0 elseif (ownPct > pct) then ownPct = pct end
		self._df_ownPct = ownPct
		local ow = floor(self._df_barW * ownPct + 0.5)
		local overlay = self._df_overlay
		if (not overlay) then
			-- the first split on this bar. Of two siblings the higher priority draws on top, and both
			-- layers are DFPanel clones (template priority 4): the fill steps down to 3 — still over
			-- the bar's own track, still under the row's labels (5) — and the overlay keeps the 4.
			self._df_fill:SetPriority(3)
			overlay = Backend:CreateFrame("panel", name and (name .. "Own") or nil, self)
			overlay:SetPoint("topleft", self, "topleft", 0, 0)
			overlay:SetSize(ow, self._df_barH)
			self._df_overlay = overlay
			self._df_appliedOwnW = ow
			applyColor(self)
			overlay:Show()   -- materialises under the bar (or waits for it, like the fill)
			return
		end
		if (not (self._df_appliedOwnW == ow and overlay._df_real)) then
			self._df_appliedOwnW = ow
			overlay:SetPlacedSize(ow, self._df_barH)
		end
		overlay:Show()   -- a no-op once shown (the backend's visibility guard)
	end

	-- the split's own share changes with it; the colour moves between the layers only when a
	-- split appears or goes
	local function setOwn(self, own)
		local had = (self._df_own ~= nil)
		self._df_own = own
		apply(self)
		if (had ~= (own ~= nil)) then applyColor(self) end
	end

	function bar:SetMinMaxValues(mn, mx) self._df_min = mn or 0; self._df_max = mx or 1; apply(self) end
	function bar:GetMinMaxValues() return self._df_min, self._df_max end
	function bar:SetValue(v) self._df_value = v or 0; apply(self) end
	-- range and value in ONE apply: a row refill sets both, and SetMinMaxValues followed by SetValue
	-- moved the fill twice when the range changed (to the old value's share of the new range, then
	-- to the new value's) — two placement writes for one on-screen result. The fourth argument is
	-- the split's own share (nil = no split), set in the same apply: a pooled row refilled with
	-- another entry would otherwise size the overlay to the old entry's share first.
	function bar:SetMinMaxAndValue(mn, mx, v, own)
		self._df_min, self._df_max, self._df_value = mn or 0, mx or 1, v or 0
		setOwn(self, own)
	end
	function bar:GetValue() return self._df_value end
	function bar:GetPercent() return self._df_pct end
	-- the split on its own: the first `own` units of the value in the bar's colour, the rest dimmed;
	-- nil clears it
	function bar:SetSplit(own) setOwn(self, own) end
	function bar:GetSplit() return self._df_own end
	function bar:GetOwnPercent() return self._df_ownPct end
	function bar:GetOverlay() return self._df_overlay end   -- nil until the first split
	-- the width the fill's 100% stands for (the bar's own size is the wrapper's SetSize/SetRealWidth
	-- business); re-applies the layers at the new width
	function bar:SetBarWidth(w) self._df_barW = w; apply(self) end
	function bar:GetBarWidth() return self._df_barW end
	function bar:SetStatusBarColor(r, g, b, a)
		local c = self._df_color
		if (c[1] == r and c[2] == g and c[3] == b and c[4] == a) then return end
		c[1], c[2], c[3], c[4] = r, g, b, a
		applyColor(self)
	end
	function bar:GetFill() return self._df_fill end

	apply(bar)
	return bar
end

--------------------------------------------------------------------------------
-- Slider — a holder panel + a native WidgetDiscreteSlider cloned into it at compose.
-- value<->pos maps in the backend (steps = (max-min)/step); OnValueChanged(self, value)
-- fires from the df_slider reaction on thumb drag.
--------------------------------------------------------------------------------
function DF.CreateSlider(_, parent, width, height, minValue, maxValue, step, defaultValue, onChanged, name)
	local slider = Backend:CreateFrame("slider", name, parent)
	slider:SetSize(width or 180, height or 20)
	slider:SetBackgroundColor(0.04, 0.04, 0.05, 0.4)   -- dim holder track area
	slider._df_smin, slider._df_smax = minValue or 0, maxValue or 100
	slider._df_sstep = (step and step > 0) and step or 1
	slider._df_svalue = defaultValue or minValue or 0
	if (onChanged) then slider:SetScript("OnValueChanged", function(self, v) DF:Dispatch(onChanged, self, v) end) end

	function slider:SetMinMaxValues(mn, mx, st)
		self._df_smin, self._df_smax = mn or 0, mx or 100
		if (st and st > 0) then self._df_sstep = st end
		Backend:SliderApply(self)
	end
	function slider:SetValue(v)
		local mn, mx = self._df_smin, self._df_smax
		if (v < mn) then v = mn elseif (v > mx) then v = mx end
		-- snap to the step grid so GetValue always matches what the bar shows
		local stp = self._df_sstep
		v = self._df_smin + math.floor((v - self._df_smin) / stp + 0.5) * stp
		if (v > mx) then v = mx end
		self._df_svalue = v
		Backend:SliderApply(self)
	end
	function slider:GetValue() return Backend:SliderValueFromPos(self) end
	-- the thumb hit-map bakes at clone width: re-clone after any width change
	function slider:RefreshBar() Backend:SliderRefresh(self) end
	return slider
end

--------------------------------------------------------------------------------
-- TextEntry — a holder panel + a native WidgetEditLine cloned into it at compose.
-- OnEnterPressed(self, text) on Enter; OnTextChanged(self, text) while typing.
--------------------------------------------------------------------------------
function DF.CreateTextEntry(_, parent, onEnter, width, height, name)
	local entry = Backend:CreateFrame("textentry", name, parent)
	entry:SetSize(width or 140, height or 20)
	entry:SetBackgroundColor(0.04, 0.04, 0.05, 0.4)
	if (onEnter) then entry:SetScript("OnEnterPressed", function(self, text) DF:Dispatch(onEnter, self, text) end) end

	function entry:SetText(text)
		self._df_entryText = tostring(text or "")
		local inner = self._df_inner
		if (inner) then pcall(inner.SetText, inner, userMods.ToWString(self._df_entryText)) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
	function entry:GetText() return Backend:EntryText(self) end
	return entry
end

--------------------------------------------------------------------------------
-- Switch — a checkbox-style toggle on the proven button template (no new XDB):
-- caption flips [x]/[  ]; OnValueChanged-style callback(self, state).
--------------------------------------------------------------------------------
function DF.CreateSwitch(_, parent, onChanged, defaultState, width, height, label, name)
	local sw   -- forward ref for the click closure
	sw = DF:CreateButton(parent, function()
		sw._df_state = not sw._df_state
		sw:_refreshCaption()
		DF:Dispatch(onChanged, sw, sw._df_state)
	end, width or 120, height or 18, "", nil, nil, nil, nil, name)
	sw._df_state = defaultState and true or false
	sw._df_label = label or ""

	function sw:_refreshCaption()
		self:SetText((self._df_state and "[x] " or "[  ] ") .. self._df_label)
	end
	function sw:SetValue(state)
		self._df_state = state and true or false
		self:_refreshCaption()
	end
	function sw:GetValue() return self._df_state end
	function sw:SetLabel(text) self._df_label = text or ""; self:_refreshCaption() end
	sw:_refreshCaption()
	return sw
end

--------------------------------------------------------------------------------
-- Dropdown — a value button + a popup panel of option buttons (proven templates, no
-- new XDB; the popup-list pattern from the meter menu). optionsFunc() returns
-- { {label=..., value=..., onclick=...?}, ... } (the DF dropdown contract).
--------------------------------------------------------------------------------
function DF.CreateDropdown(_, parent, optionsFunc, defaultValue, width, height, name)
	width = width or 150
	height = height or 18
	local drop   -- forward ref
	drop = DF:CreateButton(parent, function() drop:Toggle() end, width, height, "", nil, nil, nil, nil, name)
	drop._df_options = optionsFunc
	drop._df_value = defaultValue

	local ROWS = 12
	local popup = DF:CreatePanel(parent, width, ROWS * 17 + 4, name and (name .. "Pop") or nil)
	popup:SetPoint("topleft", drop, "bottomleft", 0, -1)
	popup:SetBackgroundColor(0.05, 0.05, 0.08, 0.97)
	drop._df_popup = popup
	drop._df_rows = {}
	for i = 1, ROWS do
		local b = DF:CreateButton(popup, function() drop:_pick(i) end, width - 4, 15, "")
		b:SetPoint("topleft", popup, "topleft", 2, -(2 + (i - 1) * 17))
		drop._df_rows[i] = b
	end

	local function labelFor(self, value)
		-- lazy-fetch so the initial caption can resolve labels before the first Open
		if (not self._df_list) then
			self._df_list = (type(self._df_options) == "function") and self._df_options() or self._df_options or {}
		end
		for _, o in ipairs(self._df_list) do
			if (o.value == value) then return o.label end
		end
		return value ~= nil and tostring(value) or ""
	end

	function drop:_refreshCaption() self:SetText(labelFor(self, self._df_value) .. "  v") end

	function drop:_pick(i)
		local o = self._df_list and self._df_list[i]
		self:Close()
		if (not o) then return end
		self._df_value = o.value
		self:_refreshCaption()
		if (o.onclick) then DF:Dispatch(o.onclick, self, o.value) end
		local script = self:GetScript("OnValueChanged")
		if (script) then DF:Dispatch(script, self, o.value) end
	end

	function drop:Open()
		self._df_list = (type(self._df_options) == "function") and self._df_options() or self._df_options or {}
		for i, b in ipairs(self._df_rows) do
			local o = self._df_list[i]
			if (o) then
				b:SetText((o.value == self._df_value) and ("[" .. o.label .. "]") or o.label)
				b:Show()
			else
				b:Hide()
			end
		end
		self._df_popup:Show()
		self._df_open = true
	end
	function drop:Close() self._df_popup:Hide(); self._df_open = false end
	function drop:Toggle() if (self._df_open) then self:Close() else self:Open() end end
	function drop:Select(value) self._df_value = value; self:_refreshCaption() end
	function drop:GetValue() return self._df_value end

	popup:Hide()
	drop:_refreshCaption()
	return drop
end

return true
