-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/window/window.lua
-- The meter's display logic, on a generic bar-list. CreateBarList builds a stack of bar-rows
-- (+ optional header) and renders a pre-sorted entry list; it also dispatches row clicks.
-- CreateMeterWindow feeds it a combat's actors (breakdown.lua feeds an actor's spells).
-- Built against the DetailsFramework widget API (DF:CreatePanel/CreateBar/CreateLabel),
-- injected as `DF` — the real DetailsFramework-Allods in-game, a mock in tests.

local MDM = _G.MDM

-- Name the hit target at creation, before DF materialises it. LibDnD persists the
-- movable panel's path, so its name (and existing position/size keys) stay intact.
function MDM.CreateButton(DF, parent, name, callback, width, height, caption)
	return DF:CreateButton(parent, callback, width, height, caption, nil, nil, nil, nil, name)
end

-- An icon on a button: a 16px picture centred on it, from the "uiicons" group (MDM.UiIcon, set by
-- Init.lua). Returns the picture, or nil when icons are not available (headless, a mock without
-- CreatePicture, a missing texture) — the caller then keeps the button's text caption.
-- point, x: where on the button instead of its centre ("left", 2). Said here and not by a second
-- SetPoint afterwards: two points with different names stack, and stretch the picture between them.
local ICON_PX = 16
local function iconOn(DF, button, name, point, x)
	local tex = MDM.UiIcon and MDM.UiIcon(name)
	if (not (tex and DF.CreatePicture)) then return nil end
	local pic = DF:CreatePicture(button, ICON_PX, ICON_PX)
	point = point or "center"
	pic:SetPoint(point, button, point, x or 0, 0)
	pic:SetTexture(tex)
	pic:Show()
	return pic
end
MDM.IconOn = iconOn
-- A window on the Esc stack (Scripts/Esc.lua): one handle while it is open, pushed when it opens
-- and is not on the stack yet, popped when it closes — unless Esc closed it (fromEsc), in which case
-- the stack has already let go of it, and popping again unbalances the client's count (the addon's
-- Esc is then banned until a client restart). holder[key] keeps the handle. EscPush / EscPop are
-- looked up at the call: Esc.lua loads after the windows, and headless they may not exist at all.
function MDM.EscArm(holder, key, onEsc)
	if (MDM.EscPush and not holder[key]) then holder[key] = MDM.EscPush(onEsc) end
end
function MDM.EscDisarm(holder, key, fromEsc)
	if (not fromEsc and MDM.EscPop) then MDM.EscPop(holder[key]) end
	holder[key] = nil
end

-- true when the windows can show icons instead of captions (decided once per window build)
function MDM.HasIcons(DF) return (DF.CreatePicture and MDM.UiIcon and MDM.UiIcon("Close")) and true or false end

-- The hint of an icon button: one line naming it, shown just above the button while the cursor
-- is on it (an icon has no caption to read). One panel for every button of every window. Allods
-- has no cursor position, so it is placed from the hovered widget's on-screen box, converted to
-- placement coordinates the way the row tooltip does; without that box (headless) nothing shows.
local HINT_H = 18
local hint
local function hintPanel(DF)
	if (not hint) then
		hint = {panel = DF:CreatePanel(nil, 80, HINT_H, "MDMHint")}
		hint.panel:SetBackgroundColor(0.03, 0.03, 0.05, 0.96)
		hint.label = DF:CreateLabel(hint.panel, "", "MDMHintL", 80, HINT_H)
		hint.label:SetPoint("topleft", hint.panel, "topleft", 5, 0)
		hint.label:Show()
		hint.panel:Hide()
	end
	return hint
end
function MDM.HideHint() if (hint and hint.shown) then hint.shown = false; hint.panel:Hide() end end
-- params: the hover reaction's (params.widget is the real button). Returns true when shown.
function MDM.ShowHint(DF, text, params)
	if (not (text and text ~= "" and params and params.widget and params.widget.GetRealRect)) then return false end
	local r = params.widget:GetRealRect()
	local sc = common and common.GetPosConverterParams and common.GetPosConverterParams()
	if (not (type(r) == "table" and type(sc) == "table" and (sc.realSizeX or 0) > 0)) then return false end
	local x = (r.x1 or 0) * sc.fullVirtualSizeX / sc.realSizeX
	local top = (r.y1 or 0) * sc.fullVirtualSizeY / sc.realSizeY
	local bottom = (r.y2 or 0) * sc.fullVirtualSizeY / sc.realSizeY
	local h = hintPanel(DF)
	local w = math.ceil(MDM.TextPx(text)) + 10
	local y = top - HINT_H - 2                 -- above the button: its menu opens below it
	if (y < 0) then y = bottom + 2 end
	h.label:SetText(text)
	if (h.label.SetSize) then h.label:SetSize(w - 6, HINT_H) end
	if (h.panel.SetSize) then h.panel:SetSize(w, HINT_H) end
	h.panel:SetPoint("topleft", math.floor(x), -math.floor(y))
	h.panel:Show()
	h.shown = true
	return true
end
-- give an icon button a hint; text may be a function (a caption that changes, like the lock's)
function MDM.HintOn(DF, button, text)
	button:SetScript("OnEnter", function(_, params)
		if (params and params.active) then
			MDM.ShowHint(DF, (type(text) == "function") and text() or text, params)
		else
			MDM.HideHint()
		end
	end)
end

-- short number formatting (DF.FormatNumber analog)
local floor, format = math.floor, string.format
-- The digits that number SHOWS, as one number: two values with the same key print the same text
-- (the tenth of a thousand or of a million, with halves rounded up; the whole number below a
-- thousand). The formatter uses this same key when a row's text needs rebuilding.
local function numberKey(n)
	n = n or 0
	if (n >= 1e6) then return floor(n / 1e5 + 0.5) + 2e9 end
	if (n >= 1e3) then return floor(n / 100 + 0.5) + 1e9 end
	if (n < 0) then return math.ceil(n) end
	return floor(n)
end
MDM.NumberKey = numberKey
local function formatKey(key)
	if (key >= 2e9) then return format("%.1fM", (key - 2e9) / 10)
	elseif (key >= 1e9) then return format("%.1fK", (key - 1e9) / 10)
	else return format("%d", key) end
end
local function formatNumber(n) return formatKey(numberKey(n)) end
MDM.FormatNumber = formatNumber
-- "12. " for the row labels, made once
local RANKS = {}
for i = 1, 60 do RANKS[i] = i .. ". " end
-- a row's label, "<rank>. <name>", kept on the entry while rank and name hold (a concat per row
-- per redraw otherwise)
local function rowLabel(e)
	local name = e.name or "?"
	local rank = e.rank
	if (not rank) then return name end
	if (e._lr ~= rank or e._ln ~= name) then
		e._lbl, e._lr, e._ln = (RANKS[rank] or (rank .. ". ")) .. name, rank, name
	end
	return e._lbl
end
local function entryRightText(e, _) return e.right or "" end

-- Match DFText / DFValue (scripts/gen-formats.sh). Only bar labels override their
-- format. Other labels, including headers and tips, keep the shared XDB templates.
local rowFormats = {}
local function rowFormat(align, outline)
	local formats = rowFormats[outline]
	if (not formats) then formats = {}; rowFormats[outline] = formats end
	if (not formats[align]) then
		local attr = outline > 0 and (' outline="' .. outline .. '"') or ""
		formats[align] = userMods.ToWString('<body alignx="' .. align ..
			'" aligny="middle" shadow="1" fontsize="13" color="0xffe0e0e0"' .. attr .. '><r name="text"/></body>')
	end
	return formats[align]
end

local function formatLabel(label, align, outline, text)
	local real = label:GetReal()
	if (not real) then
		-- Once the bar exists, pushing it again does not recreate missing children.
		label:Show()
		real = label:GetReal()
		label._outline = nil
	end
	if (not real) then
		if (text) then label:SetText(text) end   -- DF can still buffer the text
		return false
	end
	if ((label._outline or 0) == outline) then
		if (text) then label:SetText(text) end
		return true
	end
	real:SetFormat(rowFormat(align, outline))
	label._outline = outline
	local old = label:GetText()
	if (text and text ~= old) then
		label:SetText(text)
	elseif (old) then
		-- SetFormat can clear the substitution. DF skips a SetText of the same string.
		real:SetVal("text", userMods.ToWString(old))
	end
	return true
end

-- fallback per-row palette (used when the actor has no resolved class, e.g. enemies/headless)
local ROW_COLORS = {
	{0.80, 0.20, 0.20}, {0.20, 0.60, 0.85}, {0.30, 0.75, 0.30},
	{0.80, 0.70, 0.20}, {0.70, 0.40, 0.80}, {0.50, 0.60, 0.70},
}

-- Allods class -> bar colour, keyed by unit.GetClass(id).className (the 11 classes). Palette
-- from ModernUI's classColors; the parser stamps actor.classe at actor creation.
local CLASS_COLORS = {
	WARRIOR     = {143/255, 119/255,  75/255},
	PALADIN     = {207/255, 220/255, 155/255},
	MAGE        = {126/255, 159/255, 255/255},
	DRUID       = {255/255, 118/255,  60/255},
	PSIONIC     = {221/255, 123/255, 245/255},
	STALKER     = {150/255, 204/255,  86/255},
	PRIEST      = {255/255, 207/255, 123/255},
	NECROMANCER = {208/255,  69/255,  75/255},
	BARD        = { 51/255, 230/255, 230/255},
	ENGINEER    = {127/255, 128/255, 178/255},
	WARLOCK     = {125/255, 101/255, 219/255},
}
local function classColorFor(classe) return classe and CLASS_COLORS[classe] or nil end
MDM.ClassColorFor = classColorFor   -- the fights window colours its snapshot rows by class too

-- spell-school palette for the breakdown rows (params.sysSubElement — the full set from
-- UniverseMeter's enumSubElementIndex)
local SCHOOL_COLORS = {
	ENUM_SubElement_PHYSICAL  = {0.78, 0.61, 0.43},
	ENUM_SubElement_FIRE      = {1.00, 0.49, 0.04},
	ENUM_SubElement_COLD      = {0.41, 0.80, 0.94},
	ENUM_SubElement_LIGHTNING = {0.85, 0.90, 1.00},
	ENUM_SubElement_HOLY      = {1.00, 0.84, 0.26},
	ENUM_SubElement_SHADOW    = {0.58, 0.51, 0.79},
	ENUM_SubElement_ASTRAL    = {0.69, 0.31, 0.91},
	ENUM_SubElement_POISON    = {0.67, 0.83, 0.45},
	ENUM_SubElement_DISEASE   = {0.62, 0.60, 0.34},
	ENUM_SubElement_ACID      = {0.41, 0.80, 0.40},
}
function MDM.SchoolColorFor(school) return school and SCHOOL_COLORS[school] or nil end

--------------------------------------------------------------------------------
-- generic vertical bar-list: optional header label + the rows, in a native scroll container (one
-- composite row per entry: bar, icon, name, value, click overlay); Render renders a pre-sorted entry
-- list (entries[i] = {value, name, right, color?}). Row clicks dispatch through SetRowClick(fn) ->
-- fn(entry, index); the rows' overlay buttons carry the client's clicks, right clicks and hovers
-- (ClickRow(i) is an index shim for the headless suite).
--------------------------------------------------------------------------------

function MDM.CreateBarList(DF, parent, opts)
	opts = opts or {}
	local visibleRows = opts.rows or 10            -- rows shown initially (and the initial height)
	local rowHeight = opts.rowHeight or 18
	local width = opts.width or 240
	local name = opts.name or "BarList"
	local hasHeader = opts.header and true or false
	local topPad = opts.topPad or 0   -- reserved space above the header (breakdown puts tabs here)
	local footerH = opts.footer and 28 or 0   -- bottom strip for the 24px corner buttons (lock/menu/resize)
	local VAL_W = 128   -- right-aligned value column width; pinned 4px off the row's right edge
	-- optional left icon slot (breakdown spell rows): the name column shifts right to clear it.
	-- The slot is always reserved when on, so the name x stays stable whether or not a given row
	-- has an icon (the fill shows/hides the icon per row).
	local hasIcons = opts.icons and true or false
	local ICON = opts.iconSize or 14
	local NAME_X = hasIcons and (4 + ICON + 3) or 4
	local NAME_INSET = NAME_X + VAL_W + 12   -- space outside the name column, constant across resizes
	local rowTop = (hasHeader and (rowHeight + 4) or 2) + topPad

	local list = {DF = DF, shownCount = 0, rowHeight = rowHeight, width = width, visibleRows = visibleRows}
	list.rowTop = rowTop   -- where the rows start under the panel's top: what overlays the rows is placed by it
	list.panel = DF:CreatePanel(parent, width, rowTop + visibleRows * (rowHeight + 1) + 2 + footerH, name)
	-- Tint the backdrop: the panel template's BackLayer (EmptyScalingLayer) renders WHITE
	-- until SetBackgroundColor is called (the ModernUI idiom). Without this the window is a
	-- blank white rectangle and the light-grey row text is invisible on it.
	list.panel:SetBackgroundColor(0.06, 0.06, 0.07, 0.88)

	if (hasHeader) then
		list.header = DF:CreateLabel(list.panel, "", name .. "Header", width - 8, rowHeight)
		list.header:SetPoint("topleft", list.panel, "topleft", 4, -(2 + topPad))
		list.header:Show()   -- always visible; cascade-materialises with the panel
	end

	-- optional drag handle: a transparent, pickable button over the header strip. CreateMeterWindow
	-- sets opts.dragHandle so the header acts as a title bar (Init.lua wires LibDnD to it). A
	-- DFButton is the ONLY reliably pickable element here — a DFLabel/EmptyScalingLayer panel never
	-- fires EVENT_DND_PICK_ATTEMPT, which is why dragging the header label itself did nothing.
	if (opts.dragHandle) then
		list.dragHandle = MDM.CreateButton(DF, list.panel, name .. "Drag", function() end, width, rowHeight + 4)
		list.dragHandle:SetPoint("topleft", list.panel, "topleft", 0, -topPad)
		list.dragHandle:Show()
	end

	--------------------------------------------------------------------------------
	-- The rows live in a native WidgetScrollableContainer with the invisible scrollbar (mouse
	-- wheel + drag). The container is a host child (its native scrollbar only drags when static), so
	-- it is glued over the panel's row area by hand (syncToPanel; the panel is dragged and resized).
	--------------------------------------------------------------------------------
	local rowAreaH = visibleRows * (rowHeight + 1)
	list.visibleRows = visibleRows
	local valueText = opts.valueText or entryRightText
	local rowOutline = 0

	-- A closed fight (meter/breakdown) or a comparison normally skips identical
	-- draws. Let it retry after a container or a text template becomes available.
	local function retryDraw()
		list._drawnCombat, list._cmpA = nil, nil
	end

	-- A newly pushed row needs the text of its entry. An option change just
	-- restyles what's on screen, even for an unchanged fight that skips redraws.
	local function formatBar(bar, entry)
		if (not bar) then return end
		-- A fresh bar already carries the default (0), even when a template
		-- failed to materialise. Only skip it if both labels actually exist.
		if (bar._outline == rowOutline and bar._nameLabel:GetReal() and bar._valueLabel:GetReal()) then return end
		local left = formatLabel(bar._nameLabel, "left", rowOutline, entry and rowLabel(entry))
		local right = formatLabel(bar._valueLabel, "right", rowOutline, entry and valueText(entry, list._rateDivisor))
		bar._outline = left and right and rowOutline or nil
		if (not bar._outline) then retryDraw() end
	end

	local function fillRow(bar, e, idx)
		bar._entry, bar._index = e, idx
		-- one fill move, not two; the fourth argument is the Valor split's own share (DF v7: the
		-- first `own` units in the bar's colour, the rest dimmed; nil = one segment)
		bar:SetMinMaxAndValue(0, list._topValue or e.value or 0, e.value or 0, e.own)
		local c = e.color or classColorFor(e.classe) or ROW_COLORS[((idx - 1) % #ROW_COLORS) + 1]
		bar:SetStatusBarColor(c[1], c[2], c[3], 1)
		-- DF calls fill before PushRow. If the format will change, write text
		-- once after the labels materialise, in formatBar below SetData.
		if (bar._outline == rowOutline) then
			bar._nameLabel:SetText(rowLabel(e))
			bar._valueLabel:SetText(valueText(e, list._rateDivisor))
		elseif (not bar._outline) then
			formatBar(bar, e)   -- a native label was unavailable last time
		end
		-- left icon slot (meter: the actor's class icon): show it when the entry carries a texture
		if (bar._icon) then
			if (e.icon) then bar._icon:SetTexture(e.icon); bar._icon:Show() else bar._icon:Hide() end
		end
	end

	-- one row: the bar and its parts. The container's rows are built by it, and so is the pinned
	-- row (see SetPinned), which is nobody's child
	-- Share the handlers across the pool. Recycled bars always carry the current entry.
	local function clickRow(button, _, _, _, params)
		local bar = button._bar
		if (bar._entry and list._rowClick) then list._rowClick(bar._entry, bar._index, params) end
	end
	local function hoverRow(button, params) list:_hoverBar(button._bar, params) end
	local function rightClickRow(button, params) list:_rclickBar(button._bar, params) end

	local function buildBar(sb, rowName)
			local w = list.width
			local bar = DF:CreateBar(sb, rowName, w - 4, rowHeight)
			-- class-icon slot at the row's left (opt-in opts.icons), name shifted right of it
			local icon = (hasIcons and DF.CreatePicture) and DF:CreatePicture(bar, ICON, ICON) or nil
			if (icon) then icon:SetPoint("topleft", bar, "topleft", 3, -math.floor((rowHeight - ICON) / 2)) end
			-- The labels already have distinct template names under their own bar
			-- (DFLabel and DFLabelRight). Only the hit target is addressed by name.
			local nameLabel = DF:CreateLabel(bar, nil, nil, w - NAME_INSET, rowHeight)
			nameLabel:SetPoint("topleft", bar, "topleft", NAME_X, -1)
			local valueLabel = (DF.CreateLabelR and DF:CreateLabelR(bar, nil, nil, VAL_W, rowHeight))
				or DF:CreateLabel(bar, nil, rowName .. "V", VAL_W, rowHeight)
			valueLabel:SetPoint("topleft", bar, "topleft", w - 8 - VAL_W, -1)
			local hit = DF:CreateButton(bar, clickRow, w - 4, rowHeight, nil, nil, nil, nil, nil, rowName .. "Hit")
			hit._bar = bar
			hit:SetPoint("topleft", bar, "topleft", 0, 0)
			hit:SetScript("OnEnter", hoverRow)
			hit:SetScript("OnRightClick", rightClickRow)
			-- mark the children shown so they cascade-materialise VISIBLE when the bar is pushed
			-- into the container (Show() on the bar itself would materialise it non-free; PushRow
			-- reveals the bar). The bar's fill is already Show()'d by CreateBar.
			nameLabel:Show(); valueLabel:Show(); hit:Show()
			bar._outline = 0   -- the template format
			bar._nameLabel, bar._valueLabel, bar._hit, bar._icon = nameLabel, valueLabel, hit, icon
			return bar
	end
	-- the cheap part of a fill, for the rows a tiered draw leaves as they are (DF v8): a click on
	-- such a row must open the actor the row stands for NOW
	local function assignRow(bar, e, idx) bar._entry, bar._index = e, idx end
	list.scroll = DF:CreateScrollBox(nil, name .. "Scroll", {
		width = width, height = rowAreaH, rowHeight = rowHeight,
		rowBuilder = buildBar,
		fill = fillRow,
		assign = assignRow,
	})
	DF.Backend:Open(list.scroll)

	-- Keep the container glued over the panel's row area (panel drag/resize move it). Reposition
	-- ONLY when the panel actually moved/resized: a per-frame SetPlacementPlain re-triggers the
	-- container's reposition every frame and fights the native scroll — the wheel offset snapped
	-- back each frame, so the meter wouldn't scroll (a static-placement container scrolled fine).
	--
	-- This used to run as an OnUpdate script, i.e. a GetPlacementPlain (an engine call returning
	-- a fresh table) EVERY FRAME, for the meter AND for the breakdown even while the breakdown
	-- was closed. It is now driven by the things that can actually move the panel: Render,
	-- Resize, and the DND drag/drop events (see MDM.SyncScrolls in Init.lua).
	--
	-- The panel's placement is read from the engine (GetPlacementPlain answers a fresh table) only
	-- when something could have moved it: a drag event, a resize, the interface hidden/shown, a
	-- resolution change (each marks the geometry dirty through SyncScroll). A redraw with nothing of
	-- the kind in between used to ask anyway, three times a second through every fight.
	list._geomDirty = true   -- the first draw glues the container

	-- The pinned row ("always show me"): one more row, outside the container, laid over the last
	-- row the window fits whenever the entry it stands for is not among the rows in sight. It
	-- does not scroll and does not wait for a redraw to stay put; the list under it is untouched,
	-- so the row it covers is one wheel notch away. Built on first use. Like the container it is
	-- a host child, glued to the panel by hand, and sits above the container.
	local pin, pinShown, pinX, pinY, pinW = nil, false, nil, nil, nil
	-- An unchanged fight can skip the entire redraw. Update the existing widgets
	-- directly, including rows outside the viewport and the separate pinned bar.
	function list:SetRowOutline(outline)
		if (rowOutline == outline or not self.scroll.GetReal) then return end
		rowOutline = outline
		for i = 1, self.shownCount do formatBar(self.scroll:GetRow(i)) end
		if (pin) then formatBar(pin) end
	end
	local resizeRow   -- defined below, with Resize
	local function hidePin()
		if (pin and pinShown) then
			pinShown = false
			pin._entry, pin._index = nil, nil
			pin:Hide()
		end
	end
	-- the first row in sight, from how far the container is scrolled (the engine's own number,
	-- taken as a share of its maximum: its unit is not documented); 1 when it cannot be asked —
	-- and 1 without asking when the list fits its window (two engine calls per redraw otherwise,
	-- for an answer that could not matter)
	local function firstInSight()
		local hiddenRows = (list.shownCount or 0) - list.visibleRows
		if (hiddenRows <= 0) then return 1 end
		local sr = list.scroll.GetReal and list.scroll:GetReal()
		if (not (sr and sr.GetContainerOffset and sr.GetMaxContainerOffset)) then return 1 end
		local off, max = sr:GetContainerOffset(), sr:GetMaxContainerOffset()
		if (type(off) ~= "number" or type(max) ~= "number" or max <= 0) then return 1 end
		return math.floor(off / max * hiddenRows + 0.5) + 1
	end
	-- fresh: ask the engine where the list stands (the second timer, a size change); otherwise the
	-- last answer stands — the wheel is the only thing that moves the list between two redraws,
	-- and PollPinned asks for that once a second, not the 3 Hz chain
	local function updatePin(fresh)
		local e, idx = list._pinEntry, list._pinIndex
		local vis = list.visibleRows
		local want = e and list._scrollShown and list._syncX and true or false
		if (want) then
			local first = 1
			if (idx <= (list.shownCount or 0)) then
				first = (not fresh and list._firstSeen) or firstInSight()
				list._firstSeen = first
			end
			want = (idx < first) or (idx > first + vis - 1)
		end
		if (not want) then hidePin() return end
		if (not pin) then
			pin = buildBar(nil, name .. "Pin")
			pin:SetBackgroundColor(0.10, 0.10, 0.11, 1)   -- opaque: the row under it must not show through
			DF.Backend:Open(pin)
			formatBar(pin)
			local r = pin.GetReal and pin:GetReal()
			if (r and r.SetPriority) then r:SetPriority(opts.pinPriority or 55) end   -- above the container (50)
			pinShown, pinW = true, list.width
		end
		local x, y, w = list._syncX, list._syncY + (vis - 1) * (rowHeight + 1), list.width
		if (pinW ~= w) then pinW = w; resizeRow(pin) end
		if (pinX ~= x or pinY ~= y) then pinX, pinY = x, y; pin:SetPoint("topleft", x, -y) end
		fillRow(pin, e, idx)
		if (not pinShown) then pinShown = true; pin:Show() end
	end
	-- entry: what to keep in sight (nil: nothing), index: its place in the list just rendered, or
	-- past its end for an entry the list was cut short of
	function list:SetPinned(entry, index)
		self._pinEntry, self._pinIndex = entry, index
		updatePin(false)
	end
	-- the wheel scrolls the container without telling anybody: ask now and then (Init, once a
	-- second). With the tiered redraw the rows out of sight are stale between the full draws: when
	-- the list was scrolled since the last ask, they catch up now rather than at the next full draw
	function list:PollPinned()
		local fresh = true
		local sb = self.scroll
		if (self.tiered and sb._sb_stale and sb.FlushStale) then
			local before = list._firstSeen
			local first = firstInSight()
			list._firstSeen, fresh = first, false
			if (first ~= before) then sb:FlushStale() end
		end
		if (self._pinEntry) then updatePin(fresh) end
	end

	local function syncToPanel()
		local pr = list.panel.GetReal and list.panel:GetReal()
		local sr = list.scroll.GetReal and list.scroll:GetReal()
		if (not (pr and sr and pr.GetPlacementPlain and sr.GetPlacementPlain and sr.SetPlacementPlain)) then return end
		-- the container is a separate host child, so it must follow the panel's visibility (the
		-- breakdown opens/closes) and hide on the breakdown's Graph tab (list._scrollHidden) — else
		-- its rows linger over a closed window or occlude the graph. Only toggle on change.
		local wantShown = (list.panel._df_shown ~= false) and (list._scrollHidden ~= true)
		if (list._scrollShown ~= wantShown) then
			list._scrollShown = wantShown
			sr:Show(wantShown)
			if (list._pinEntry or pinShown) then updatePin(false) end   -- the pinned row shows and hides with the list
		end
		-- a hidden window's geometry is nobody's business until it is shown again (its SyncScroll
		-- then finds it still dirty): a drag of ANY window re-glues all three
		if (not list._geomDirty or not wantShown) then return end
		list._geomDirty = false
		local pp = pr:GetPlacementPlain()
		local x, y = (pp.posX or 0) + 2, (pp.posY or 0) + rowTop
		local w, h = (pp.sizeX or list.width) - 4, (pp.sizeY or 0) - rowTop - 2 - footerH
		if (list._syncX == x and list._syncY == y and list._syncW == w and list._syncH == h) then return end
		list._syncX, list._syncY, list._syncW, list._syncH = x, y, w, h
		local sp = sr:GetPlacementPlain()
		sp.posX, sp.posY, sp.sizeX, sp.sizeY = x, y, w, h
		sr:SetPlacementPlain(sp)
		if (list._pinEntry) then updatePin(false) end   -- ...and follows the panel
	end
	-- the panel may have moved or changed visibility: re-glue now
	function list:SyncScroll() list._geomDirty = true; syncToPanel() end

	-- on-screen position of a row (Allods has no cursor API), for tooltip/menu anchoring. Use the
	-- row's RIGHT edge (x2): anchoring at the LEFT edge put the tooltip OVER
	-- the bar, so hovering the bar's lower half landed on the tooltip -> flicker. To the right of
	-- the bar it never overlaps the cursor.
	local function rowXY(params)
		if (not (params and params.widget and params.widget.GetRealRect)) then return nil, nil end
		local r = params.widget:GetRealRect()
		local sc = common and common.GetPosConverterParams and common.GetPosConverterParams()
		if (type(r) == "table" and type(sc) == "table" and (sc.realSizeX or 0) > 0) then
			return (r.x2 or 0) * sc.fullVirtualSizeX / sc.realSizeX,
			       (r.y1 or 0) * sc.fullVirtualSizeY / sc.realSizeY
		end
	end

	function list:SetHeaderText(text) if (self.header) then self.header:SetText(text) end end
	function list:SetRowClick(fn) self._rowClick = fn end
	function list:SetRowRightClick(fn) self._rowRightClick = fn end
	function list:SetRowHover(fn) self._rowHover = fn end
	function list:_hoverBar(bar, params)
		if (not self._rowHover) then return end
		if (params and params.active) then params.x, params.y = rowXY(params) end
		self._rowHover(bar._entry, params)
	end
	function list:_rclickBar(bar, params)
		if (not self._rowRightClick) then return end
		local x, y = rowXY(params)
		self._rowRightClick(bar._entry, bar._index, x, y, params)   -- params: kbFlags (modifiers)
	end
	-- quick: a draw of the 3 Hz chain. With the tiered redraw (list.tiered, the option; DF v8) such
	-- a draw fills the rows in sight and two on either side of them; the rows further off are
	-- assigned their entry (a click on them is right) and filled by the full draws — once a second
	-- from the chain, every view change, the fight's end — or when the list is scrolled (PollPinned).
	-- A raid of twenty-five in a ten-row window used to refill twenty-five rows three times a second.
	function list:Render(entries, topValue, quick)
		self._topValue = topValue or (entries[1] and entries[1].value) or 0
		local n, previous = #entries, self.shownCount
		if (n ~= previous) then list._firstSeen = nil end   -- a count change re-arranges the container: ask where it stands
		self.shownCount = n
		local sb = self.scroll
		if (quick and self.tiered and sb.FlushStale and n > self.visibleRows) then
			local first = list._firstSeen or firstInSight()
			list._firstSeen = first
			sb:SetData(entries, math.max(1, first - 2), first + self.visibleRows + 1)
		else
			sb:SetData(entries)
		end
		-- DF creates the real labels after fillRow, when pushing each row. This
		-- also catches pooled rows that were detached during an outline change.
		if (n > previous and sb.GetReal) then
			for i = previous + 1, n do
				local bar = sb:GetRow(i)
				-- The static container pool can be exhausted. Retry the missing
				-- rows on the next draw, even if the entry count hasn't changed.
				if (not bar) then
					self.shownCount = i - 1
					retryDraw()
					break
				end
				formatBar(bar, entries[i])
			end
		end
		syncToPanel()   -- the panel may have been dragged/hidden since the last draw
	end
	-- one row restretched to the window's current width: the row itself in place (a pushed row is
	-- arranged by the container, so never SetSize/SetPoint on it), the fill's basis, and the parts
	-- anchored off the row — the hit overlay, the name column, the value column pinned right
	resizeRow = function(bar)
		local w = list.width
		bar:SetRealWidth(w - 4)
		bar:SetBarWidth(w - 4)
		bar._hit:SetSize(w - 4, rowHeight)
		bar._nameLabel:SetSize(w - NAME_INSET, rowHeight)
		bar._valueLabel:SetPoint("topleft", bar, "topleft", w - 8 - VAL_W, -1)
	end
	-- LibDnD calls this on EVERY mouse move of the resize grip. It used to destroy all the rows
	-- and rebuild them at the new width (300 widgets created and 1700 engine writes per pixel for
	-- 50 rows, and until DF v2 the old rows' wrappers were kept for good). Now: the backdrop in
	-- place, the rows restretched in place (the whole pool, so a hidden row comes back right),
	-- the viewport re-tested for the scrollbar — and nothing at all when the size is the one we
	-- already have (a paused drag delivers it over and over). No Refresh: the data did not change,
	-- and every row is pushed whatever the height (the container clips).
	function list:Resize(newW, newH)
		newW = math.max(math.floor(newW or self.width), 160)
		local chrome = rowTop + 2 + footerH
		local rows = math.max(1, math.floor((math.max(newH or 0, chrome + (rowHeight + 1)) - chrome) / (rowHeight + 1)))
		local widthChanged, rowsChanged = (newW ~= self.width), (rows ~= self.visibleRows)
		if (not (widthChanged or rowsChanged)) then return end
		self.width, self.visibleRows = newW, rows
		local actualH = rowTop + rows * (rowHeight + 1) + 2 + footerH
		self.panel:SetRealSize(newW, actualH)   -- the position is the engine's (the panel was dragged there)
		if (widthChanged) then
			if (self.header) then self.header:SetSize(newW - 8, rowHeight) end
			if (self.dragHandle) then self.dragHandle:SetSize(newW, rowHeight + 4) end
			self.scroll:SetRowWidth(newW - 4, resizeRow)
		end
		if (rowsChanged) then self.scroll:SetViewportHeight(rows * (rowHeight + 1)) end
		self._geomDirty = true   -- the backdrop changed shape: the container follows
		syncToPanel()
		if (self._pinEntry) then updatePin(true) end   -- the last row in sight is another one now
		if (self._onResized) then self._onResized(newW, self.panel) end
	end
	function list:SetResizedHandler(fn) self._onResized = fn end
	-- index-based shims (headless API parity; in-game clicks route via the hit closures)
	function list:ClickRow(i, params) local r = self.scroll:GetRow(i); if (r and r._entry and self._rowClick) then self._rowClick(r._entry, r._index, params) end end
	return list
end

--------------------------------------------------------------------------------
-- meter window: a combat's actors by amount, with a header (mode · segment — raid total)
--------------------------------------------------------------------------------
-- display modes, ported from Details! sub_atributos (internal modes): (attribute -> sub -> mode).
-- mode.field is the actor field to read; rate => append per-second. Limited to the sub-modes
-- whose field MDM's parser already populates (no extra data capture needed).
local MODES = {
	[1] = {  -- damage container
		-- groupOnly: enemies now reach the parser through the incoming-stream
		-- filters (boss hits create a boss ACTOR with .total) — the "done"
		-- leaderboards stay group-only like Details!; the taken views show all.
		-- valor: the Valor split applies (MDM.valorSplit, the option) — the bar in two segments, see
		-- BuildMeterEntries
		[1] = {field = "total",              name = L.MODE_DAMAGE, icon = "ModeDamage",    short = L.SHORT_DONE,   rate = true,  groupOnly = true, valor = true},
		[2] = {field = "last_dps",           name = L.MODE_DPS, icon = "ModeDps",       short = L.SHORT_DPS,    rate = false, groupOnly = true, valor = true},
		[3] = {field = "damage_taken",       name = L.MODE_DMG_TAKEN, icon = "ModeTaken", short = L.SHORT_TAKEN,  rate = true},
		[4] = {field = "friendlyfire_total", name = L.MODE_FF, icon = "ModeFriendlyFire",        short = L.SHORT_FF,     rate = true},
		-- what each member's shields soaked up (absorb + barrier + toMount of the hits they TOOK).
		-- It used to be heal [5] reading params.isLifeSteal, which marks lifesteal, not shields.
		[5] = {field = "totalabsorbed",      name = L.MODE_ABSORB, icon = "ModeAbsorb",    short = L.SHORT_ABSORB, rate = true,  groupOnly = true},
	},
	[2] = {  -- heal container
		[1] = {field = "total",         name = L.MODE_HEAL, icon = "ModeHeal",       short = L.SHORT_DONE,   rate = true,  groupOnly = true},
		[2] = {field = "last_hps",      name = L.MODE_HPS, icon = "ModeHps",        short = L.SHORT_HPS,    rate = false, groupOnly = true},
		[3] = {field = "totalover",     name = L.MODE_OVERHEAL, icon = "ModeOverheal",   short = L.SHORT_OVER,   rate = true,  groupOnly = true},
		[4] = {field = "healing_taken", name = L.MODE_HEAL_TAKEN, icon = "ModeHealTaken", short = L.SHORT_TAKEN,  rate = true},
	},
	[4] = {  -- misc container
		[5] = {field = "dead",          name = L.MODE_DEATHS, icon = "ModeDeaths",     short = L.SHORT_DEATHS, rate = false},
	},
}
MDM.MODES = MODES
local function modeOf(attribute, sub) return (MODES[attribute] and MODES[attribute][sub]) or MODES[1][1] end

-- The Valor split (the option; applyOptions sets it): in the damage and DPS modes a member's bar
-- shows its own damage and, dimmed, the part a support's Valor added (the bar keeps its length:
-- the member's total); a support's bar grows by what its Valor gave the others and shows that part
-- dimmed too (the row's number and its place in the sort follow). The header's raid total does
-- not take the given part — it is already in the members' totals. Off: the rows as before.
MDM.valorSplit = false

-- A live container is indexed by object id, the overall and saved fights by name.
-- An object id can be reused and a name index holds only the last namesake.
function MDM.FindMeterActor(combat, attribute, was)
	local container = combat:GetContainer(attribute)
	if (not container) then return end
	local actor = was.serial and container:GetActor(was.serial)
	if (actor and actor.nome == was.nome and (not actor.grupo) == (not was.grupo)) then return actor end
	if (not was.nome) then return end
	local found
	for _, candidate in ipairs(container._ActorTable) do
		if (candidate.nome == was.nome and (not candidate.grupo) == (not was.grupo)) then
			if (found) then return end
			found = candidate
		end
	end
	return found
end

-- Shared by the meter window's Refresh and /mdm report: build the sorted row
-- list for (combat, attribute, sub). Returns entries, raidTotal, mode, combatTime.
-- The window re-runs BuildMeterEntries three times a second in a live fight (window/refresh.lua,
-- the delayed-call chain). Allocating a fresh entries array + one subtable + a formatNumber string
-- PER ACTOR every tick fed constant garbage — a GC step landing on a refresh frame was one of the
-- two causes of the old frame-handler timeout. Reuse a
-- persistent buffer and a per-actor entry pool (weak-keyed so dead actors' entries are collected),
-- and rebuild the `right` string only when its inputs (value / combat time / rate flag) changed.
-- The buffer is consumed synchronously by the caller (Refresh -> Render), so aliasing is safe.
MDM.METER_ROWS_MAX = 50   -- rows the meter window shows at most (see win:Refresh)
local entryBuf = {}
-- The entries, pooled per COMBAT (actor -> entry), and the pool goes with its combat. One pool for
-- every combat, weak-keyed by actor, held every actor ever shown for the whole session: its entry
-- held the actor (e.actor), and a weak key that its own value refers to is never collected in this
-- Lua. A pool is swept when the overall's pruning leaves it with more entries than actors.
local entryPools = setmetatable({}, {__mode = "k"})
local function byValueDesc(a, b)
	local av, bv = a.value, b.value
	if (av ~= bv) then return av > bv end
	if (a.name ~= b.name) then return a.name < b.name end
	return a._order < b._order
end

-- A spell's targets are keyed by display name, including in saved fights.
-- Match that scope in the two taken lists. Leave the actors and outgoing
-- rankings alone and sum before sorting, formatting and cutting the rows.
local function groupTaken(entries, count)
	local byName, n = {}, 0
	for i = 1, count do
		local entry = entries[i]
		local row = byName[entry.name]
		if (row) then
			row.value = row.value + entry.value
		else
			n = n + 1
			entries[n], byName[entry.name] = entry, entry
		end
	end
	return n
end
-- an entry's right-hand text: the amount, and the rate beside it in a rate mode. Rebuilt only when
-- the digits it shows moved (numberKey): a live rate changes with every tick, its text seldom.
local function stampRight(e, rateDivisor)
	local v = e.value
	local kv = numberKey(v)
	local kr = rateDivisor and numberKey(v / rateDivisor)
	if (e._kv ~= kv or e._kr ~= kr) then
		e.right = kr and (formatKey(kv) .. " (" .. formatKey(kr) .. ")") or formatKey(kv)
		e._kv, e._kr = kv, kr
	end
	return e.right
end
local function poolFor(combat, classIcon)
	local pool = entryPools[combat]
	if (not pool or pool.iconOf ~= classIcon) then
		pool = {n = 0, by = {}, iconOf = classIcon}
		entryPools[combat] = pool
	end
	local live = #combat[1]._ActorTable + #combat[2]._ActorTable + #combat[4]._ActorTable
	if (pool.n > 2 * live + 32) then
		local fresh = {n = 0, by = {}, iconOf = classIcon}
		for attr = 1, 4 do
			for _, actor in ipairs(combat[attr]._ActorTable) do
				local e = pool.by[actor]
				if (e) then fresh.by[actor] = e; fresh.n = fresh.n + 1 end
			end
		end
		entryPools[combat] = fresh
		return fresh
	end
	return pool
end

-- now: the clock as the caller read it (seconds), or nil — a closed fight never needs it, a live one
-- is asked once per redraw by refreshWindow and handed down here rather than read again.
-- formatN: how many of the SORTED entries get their `right` string (the window shows at most
-- METER_ROWS_MAX of them, a chat report n, the fight comparison none); nil = all. Past that count an
-- entry's `right` is whatever an earlier call left there — read value/name/actor only.
function MDM.BuildMeterEntries(combat, attribute, sub, now, formatN)
	local mode = modeOf(attribute, sub)
	local field = mode.field
	-- the rate fields (last_dps / last_hps) are computed for every actor of their container only
	-- when a mode shows them; every other mode reads a total and needs the clock alone (both
	-- containers used to be refreshed on every redraw whatever the mode)
	local combatTime = combat:GetCombatTime(now)
	if (field == "last_dps") then
		MDM.damageClass:ContainerRefreshDps(combat[1]._ActorTable, combatTime)
	elseif (field == "last_hps") then
		MDM.healingClass:ContainerRefreshHps(combat[2]._ActorTable, combatTime)
	end
	local container = combat:GetContainer(attribute)
	local classIcon = MDM.ClassIcon
	local pool = poolFor(combat, classIcon)
	local buf, n, raidTotal = entryBuf, 0, 0
	-- the Valor split: the row's value is total + what this actor's Valor gave, its own share total -
	-- what it received; in the DPS mode both over the fight's clock, as last_dps is for a group actor
	local split = MDM.valorSplit and mode.valor
	local perSecond = (field == "last_dps")
	local by, groupOnly = pool.by, mode.groupOnly
	for index, actor in ipairs(container._ActorTable) do
		local plain = actor[field] or 0
		if (groupOnly and not actor.grupo) then plain = 0 end
		local v, own = plain, nil
		if (split and actor.grupo) then
			local given, recv = actor.valor_given or 0, actor.valor_recv or 0
			if (given > 0 or recv > 0) then
				local base = actor.total or 0
				v, own = base + given, base - recv
				if (perSecond) then v, own = v / combatTime, own / combatTime end
			end
		end
		if (v >= 1) then
			raidTotal = raidTotal + plain
			local e = by[actor]
			if (not e) then e = {actor = actor, _order = index}; by[actor] = e; pool.n = pool.n + 1 end
			e.value = v
			e.own = own   -- nil: one segment
			e.name = actor.nome or "?"
			-- the colour and the class icon follow the class, which an actor changes once at most
			-- (the first event that resolves it)
			local classe = actor.classe
			if (e._classe ~= classe) then
				e._classe = classe
				e.color = classColorFor(classe)   -- nil -> Render falls back to ROW_COLORS
				e.icon = (classIcon and classe) and classIcon(classe) or nil
			end
			-- (e.rank is the meter window's: its Refresh stamps every entry it renders, rank or none)
			n = n + 1
			buf[n] = e
		end
	end
	if (field == "damage_taken" or field == "healing_taken") then n = groupTaken(buf, n) end
	for i = #buf, n + 1, -1 do buf[i] = nil end   -- drop stale trailing refs so #buf / ipairs see exactly n
	table.sort(buf, byValueDesc)
	-- Reports format the entries they return. The meter passes 0 and formats when a row is filled.
	local m = formatN and math.min(formatN, n) or n
	if (m > 0) then
		local rateDivisor = (mode.rate and combatTime > 0) and combatTime or nil
		for i = 1, m do stampRight(buf[i], rateDivisor) end
	end
	return buf, raidTotal, mode, combatTime
end

local function paintTitleBackdrop(panel, hovered)
	if (hovered) then
		panel:SetBackgroundColor(42 / 255, 44 / 255, 51 / 255, 0.94)
	else
		panel:SetBackgroundColor(32 / 255, 33 / 255, 39 / 255, 0.94)
	end
end

function MDM.CreateMeterWindow(DF, parent, opts)
	opts = opts or {}
	opts.valueText = stampRight
	opts.header = (opts.header ~= false)   -- meter windows have a header by default
	opts.dragHandle = true                 -- the header strip is the drag handle (DnD wired in Init)
	opts.footer = true                     -- bottom strip for the lock + resize buttons
	-- A strip of buttons ABOVE the header (Details! title-bar buttons). Not IN the header: its whole
	-- width is the drag handle, a transparent button, and every DFButton has the same priority — which
	-- of two overlapping ones gets the click is not defined.
	local STRIP_H = 22
	opts.topPad = STRIP_H
	opts.icons = (opts.icons ~= false)     -- meter rows reserve a left class-icon slot (BuildMeterEntries)
	local win = MDM.CreateBarList(DF, parent, opts)
	win.attribute = MDM.attributes.damage
	win.sub = 1

	local titleHovered, titleLocked = false, false
	if (win.header) then
		local titleH = win.rowHeight + 4
		local backdrop = DF:CreatePanel(win.panel, win.width, titleH, "MDMTitleBackdrop")
		backdrop:SetPoint("topleft", win.panel, "topleft", 0, -STRIP_H)
		paintTitleBackdrop(backdrop, false)
		backdrop:Show()
		win.titleBackdrop = backdrop
		-- The panel template sits below the label and the pickable button.
		win.dragHandle:SetScript("OnEnter", function(_, params)
			titleHovered = params and params.active
			paintTitleBackdrop(backdrop, titleHovered and not titleLocked)
		end)
	end

	-- lock button (bottom-left, Details!-style): Init wires _onLock to toggle DnD on both windows.
	-- A captioned DFButton for now (no icon widget yet); the caption reflects the action.
	-- The DFCaption fills the button (WIDGET_ALIGN_BOTH), so a SHORT button clips the glyphs'
	-- descenders (20px did, even in English) — use a taller button (the footer, footerH=28, fits it).
	-- WIDTH is content-sized via MDM.TextPx (Cyrillic is wider — "Закрепить"/"Размер" overflowed the
	-- old fixed 54/44). lockBtn fits the WIDER of its two captions (Lock/Unlock toggle).
	local BTN_H, BTN_PAD = 24, 16
	local function btnW(...)
		local m = 0
		for _, s in ipairs({...}) do local p = MDM.TextPx(s); if (p > m) then m = p end end
		return math.ceil(m) + BTN_PAD
	end
	-- With icons (Details' look) the footer and header buttons are icon squares; without them
	-- (headless, no texture group) they keep the text captions below.
	local iconic = MDM.HasIcons(DF)
	local lockW, sizeW = btnW(L.BTN_LOCK, L.BTN_UNLOCK), btnW(L.BTN_SIZE)
	if (iconic) then lockW, sizeW = BTN_H, BTN_H end

	win.lockBtn = MDM.CreateButton(DF, win.panel, (opts.name or "MDMWindow") .. "Lock", function() if (win._onLock) then win._onLock() end end, lockW, BTN_H, iconic and "" or L.BTN_LOCK)
	win.lockBtn:SetPoint("bottomleft", win.panel, "bottomleft", 3, 2)
	win.lockBtn:Show()
	if (iconic) then
		win.lockIcon = iconOn(DF, win.lockBtn, "Unlock")
		win._lockHint = L.BTN_LOCK   -- what a click will do, as the text button says it
		MDM.HintOn(DF, win.lockBtn, function() return win._lockHint end)
	end
	function win:SetLockHandler(fn) self._onLock = fn end
	-- t: the caption for the text button ("Lock" when unlocked); locked: the state the padlock
	-- icon shows (closed = locked)
	function win:SetLockCaption(t, locked)
		titleLocked = locked
		if (self.titleBackdrop) then paintTitleBackdrop(self.titleBackdrop, titleHovered and not titleLocked) end
		if (self.lockIcon) then
			self.lockIcon:SetTexture(MDM.UiIcon(locked and "Lock" or "Unlock"))
			self._lockHint = t
		elseif (self.lockBtn) then
			self.lockBtn:SetText(t)
		end
	end

	-- Mode, fight, report and reset open menus. Options toggles its window, and close sits at
	-- the right edge. With the "uiicons" textures the buttons have fixed widths. Text captions
	-- use their full or abbreviated form according to the available space.
	-- Laid out by arithmetic from the left edge, so only the close button moves with the width.
	local HB_H, HB_GAP, HB_PAD, HB_MARGIN = 20, 2, 10, 3
	local HB_KEYS = {"mode", "seg", "report", "reset", "options", "close"}
	local HB_FULL = {mode = L.HB_MODE, seg = L.HB_SEG, report = L.HB_REPORT, reset = L.HB_RESET,
		options = L.OPT_TITLE, close = L.HB_CLOSE}
	local HB_SHORT = {mode = L.HB_MODE_SHORT, seg = L.HB_SEG_SHORT, report = L.HB_REPORT_SHORT,
		reset = L.HB_RESET_SHORT, options = L.HB_OPTIONS_SHORT, close = L.HB_CLOSE}
	local HB_ICON = {mode = "Mode", seg = "Segment", report = "Report", reset = "Reset", options = "Settings", close = "Close"}
	-- what an icon button is called when hovered: the words the text buttons carry
	local HB_HINT = {mode = L.HB_MODE, seg = L.HB_SEG, report = L.HB_REPORT, reset = L.HB_RESET,
		options = L.OPT_TITLE, close = L.BTN_CLOSE}
	if (iconic) then
		for _, key in ipairs(HB_KEYS) do HB_FULL[key], HB_SHORT[key] = "", "" end
	end
	local function hbW(s)
		if (iconic) then return HB_H + 2 end   -- an icon square, whatever the width
		return math.ceil(MDM.TextPx(s)) + HB_PAD
	end
	local fullRowW = 2 * HB_MARGIN + (#HB_KEYS - 1) * HB_GAP
	for _, key in ipairs(HB_KEYS) do fullRowW = fullRowW + hbW(HB_FULL[key]) end
	win.headerBtns = {}
	win._hbHandlers, win._hbRight, win._hbBox = {}, {}, {}
	for _, key in ipairs(HB_KEYS) do
		local b = MDM.CreateButton(DF, win.panel, (opts.name or "MDMWindow") .. key, function(_, _, _, _, params)
			MDM.HideHint()
			local fn = win._hbHandlers[key]
			if (fn) then fn(win.headerBtns[key], params) end
		end, hbW(HB_FULL[key]), HB_H, HB_FULL[key])
		b:SetScript("OnRightClick", function(_, params)
			local fn = win._hbRight[key]
			if (fn) then fn(win.headerBtns[key], params) end
		end)
		b:SetScript("OnEnter", function(_, params)
			local active = params and params.active and true or false
			if (iconic) then
				if (active) then MDM.ShowHint(DF, HB_HINT[key], params) else MDM.HideHint() end
			end
			if (win._hbHover) then win._hbHover(key, win.headerBtns[key], active) end
		end)
		b:Show()
		if (iconic) then iconOn(DF, b, HB_ICON[key]) end
		win.headerBtns[key] = b
	end
	-- The free space between options and close is another drag handle. Keep it clear of the
	-- buttons, since overlapping buttons of the same priority can intercept each other's clicks.
	win.stripHandle = MDM.CreateButton(DF, win.panel, (opts.name or "MDMWindow") .. "Strip", function() end, 10, HB_H)
	local STRIP_HANDLE_MIN = 8
	-- place the buttons for a width; the captions change only when the width crosses the full row's
	local function layoutHeader(w)
		local short = not iconic and w < fullRowW
		local captions = short and HB_SHORT or HB_FULL
		local x = HB_MARGIN
		for _, key in ipairs(HB_KEYS) do
			local b = win.headerBtns[key]
			local bw = hbW(captions[key])
			if (win._hbShort ~= short) then
				b:SetText(captions[key])
				if (b.SetSize) then b:SetSize(bw, HB_H) end   -- no-op on mocks without SetSize
			end
			if (key == "close") then
				b:SetPoint("topright", win.panel, "topright", -HB_MARGIN, -1)
				win._hbBox[key] = {x = w - HB_MARGIN - bw, y = 1, w = bw, h = HB_H}
			else
				if (win._hbShort ~= short) then b:SetPoint("topleft", win.panel, "topleft", x, -1) end
				win._hbBox[key] = {x = x, y = 1, w = bw, h = HB_H}
				x = x + bw + HB_GAP
			end
		end
		win._hbShort = short
		local from = x
		local free = win._hbBox.close.x - HB_GAP - from
		win._stripBox = {x = from, y = 1, w = math.max(0, free), h = HB_H}
		local sh = win.stripHandle
		if (free >= STRIP_HANDLE_MIN) then
			if (sh.SetSize) then sh:SetSize(free, HB_H) end
			sh:SetPoint("topleft", win.panel, "topleft", from, -1)
			sh:Show()
		else
			sh:Hide()
		end
	end
	layoutHeader(win.width)
	function win:SetHeaderHandler(key, fn) self._hbHandlers[key] = fn end        -- fn(button, params): a left click
	function win:SetHeaderRightHandler(key, fn) self._hbRight[key] = fn end     -- ...a right click
	function win:SetHeaderHover(fn) self._hbHover = fn end                      -- fn(key, button, active)
	-- a header button's box inside the panel {x, y, w, h}: a menu is hung from it
	function win:HeaderBox(key) return self._hbBox[key] end

	-- resize grip (bottom-right): Init wires LibDnD's resize mode to it (drag -> win:Resize). On
	-- each resize we re-anchor the footer buttons to the panel's moved edges and re-render the rows.
	win.resizeGrip = MDM.CreateButton(DF, win.panel, (opts.name or "MDMWindow") .. "Resize", function() end, sizeW, BTN_H, iconic and "" or L.BTN_SIZE)
	win.resizeGrip:SetPoint("bottomright", win.panel, "bottomright", -3, 2)
	win.resizeGrip:Show()
	if (iconic) then
		iconOn(DF, win.resizeGrip, "Grip")
		MDM.HintOn(DF, win.resizeGrip, L.BTN_SIZE)
	end
	-- the list restretched its rows in place and the data did not change, so there is nothing to
	-- redraw (the pinned row follows the height in list:Resize)
	win:SetResizedHandler(function(w, panel)
		if (win.titleBackdrop) then win.titleBackdrop:SetSize(w, win.rowHeight + 4) end
		if (win.lockBtn) then win.lockBtn:SetPoint("bottomleft", panel, "bottomleft", 3, 2) end
		if (win.resizeGrip) then win.resizeGrip:SetPoint("bottomright", panel, "bottomright", -3, 2) end
		layoutHeader(w or win.width)
	end)

	function win:SetMode(attribute, sub)
		self.attribute = attribute or MDM.attributes.damage
		self.sub = sub or 1
	end
	function win:SetAttribute(attribute) self:SetMode(attribute, 1) end   -- back-compat: the "done" sub-mode
	function win:SetCombat(combat) self.combat = combat end
	function win:SetSegmentLabel(label) self.segmentLabel = label end

	-- The redraw ticker calls this several times a second. With redrawGate on (Init sets it), a
	-- fight that is not live — a past one, the overall while another fight runs — is drawn again only
	-- when it, its revision (combat.rev: the parser bumps the open fight's on every event, the
	-- segments the overall's on every merge) or the view changed since the last draw: the meter on
	-- the overall used to re-sort and re-render every actor three times a second through a pull it
	-- was not even showing. `now` is passed for a LIVE fight only (refreshWindow): that one is drawn
	-- every time. View changes that do not pass through here (an option, a resize) are in the key.
	-- the key of the last gated draw: true when nothing of it moved since (and the key kept otherwise)
	local function drawnAlready(self, combat)
		local rev = combat.rev or 0
		local view = (self.attribute or 0) * 100 + (self.sub or 0)
		local rows = self.visibleRows or 0
		local showRank, showMe = (self.showRank ~= false), (self.showMe and true or false)
		local split = MDM.valorSplit and true or false
		if (self._drawnCombat == combat and self._drawnRev == rev and self._drawnView == view
			and self._drawnRows == rows and self._drawnRank == showRank and self._drawnMe == showMe
			and self._drawnSplit == split and self._drawnSeg == self.segmentLabel and self._drawnMeId == self.meId) then return true end
		self._drawnCombat, self._drawnRev, self._drawnView, self._drawnRows = combat, rev, view, rows
		self._drawnRank, self._drawnMe, self._drawnSplit, self._drawnSeg, self._drawnMeId = showRank, showMe, split, self.segmentLabel, self.meId
		return false
	end
	-- quick: a draw of the 3 Hz chain between two full ones (see list:Render) — meaningful for a live
	-- fight only
	function win:Refresh(now, quick)
		local combat = self.combat
		if (not combat) then return end
		if (self.redrawGate and now == nil) then
			if (drawnAlready(self, combat)) then return end
		else
			self._drawnCombat = nil   -- a live draw: the next gated one draws
		end
		local entries, raidTotal, mode, combatTime =
			MDM.BuildMeterEntries(combat, self.attribute, self.sub, now, 0)
		self._rateDivisor = (mode.rate and combatTime > 0) and combatTime or nil
		-- rank (Details!: "1. Name", "2. Name", ...) — meter rows only; Render prefixes the label,
		-- leaving entry.name pure for the hover/tooltip path (which keys off entry.actor anyway).
		-- showRank is the options toggle (default on). Every entry is stamped, rank or none: the
		-- entries are shared with the report and the comparison, which never touch the rank.
		if (self.showRank ~= false) then
			for i = 1, #entries do entries[i].rank = i end
		else
			for i = 1, #entries do entries[i].rank = nil end
		end
		-- "Always show me" (Details!): the player's row stays in sight, on the window's last row,
		-- with the rank it earned. The player is told by unit id, or by name in a fight restored
		-- from another session (its actors are keyed by name). It is a row of its own laid over the
		-- last one (SetPinned: it stays put while the list scrolls under it).
		local vis = self.visibleRows or 0
		local meAt
		local meId, meName = self.meId, self.meName
		if (self.showMe and vis >= 1 and (meId ~= nil or meName)) then
			for i = 1, #entries do
				local a = entries[i].actor
				if ((meId ~= nil and a.serial == meId) or (meName and a.nome == meName)) then meAt = i; break end
			end
		end
		local me = meAt and entries[meAt]
		-- The list is not virtualised: every row is a real widget (six of them, in fact), built
		-- the first time it is needed and refilled on every redraw, three times a second in a
		-- fight. The group modes never get near the cap; Damage Taken and Healing Taken list every
		-- mob, and on the overall that was hundreds of rows nobody scrolls to. The header total
		-- above still counts everyone (raidTotal is summed before this cut).
		for i = #entries, MDM.METER_ROWS_MAX + 1, -1 do entries[i] = nil end
		self:Render(entries, nil, quick and now ~= nil)
		self:SetPinned(me, meAt)

		-- header (Details! title shape): "MM:SS  <mode>[ / <segment>]  —  <raidTotal>". Leads with
		-- the fight timer; the per-row rate already lives on each row, so the title omits it. Built
		-- again only when a digit of it moves (the second, the total's three digits, the mode, the
		-- segment): five concatenations and two formats per redraw otherwise.
		local sec, totalKey = floor(combatTime), numberKey(raidTotal)
		if (self._hdrSec ~= sec or self._hdrTotal ~= totalKey or self._hdrMode ~= mode or self._hdrSeg ~= self.segmentLabel) then
			self._hdrSec, self._hdrTotal, self._hdrMode, self._hdrSeg = sec, totalKey, mode, self.segmentLabel
			self:SetHeaderText(format("%02d:%02d", floor(combatTime / 60), floor(combatTime % 60)) .. "  " .. mode.name
				.. (self.segmentLabel and (" / " .. self.segmentLabel) or "")
				.. "  -  " .. formatKey(totalKey))
		end
	end

	return win
end

--------------------------------------------------------------------------------
-- hover tooltip (Details!-style cooltip): a dark panel of up to three blocks, each a title line
-- with its column heads ("Spells | Amount | %") and its rows — name, amount, share. What the
-- blocks are depends on the meter's mode (window/tipdata.lua builds them). Columns sit at x
-- measured from the content (Allods has no synchronous text measurement — MDM.TextPx estimates);
-- the DFLabel template has ellipsis, so a long name clips with "…" before the Amount column (no
-- manual truncation, which would risk splitting a multi-byte glyph). Sized to the rows shown.
--------------------------------------------------------------------------------
function MDM.CreateTooltip(DF, name)
	name = name or "MDMTip"
	local ROWH, HEADTOP, ICON = 17, 3, 14      -- row height / header top / left icon column (spell icons)
	local GAP, PAD_R = 16, 10                   -- inter-column gap / right padding (dynamic layout)
	local NAME_X = 24                           -- the name sits right of the icon
	-- tipdata's TIP_FULL adds up to the row pool (the fourth block, the Valor split, never expands:
	-- 12 + 8 + 6 + 4)
	local MAX_ROWS, MAX_BLOCKS = 30, 4
	local NAME_MIN, NAME_MAX = 50, 300
	local tt = {DF = DF, heads = {}, rows = {}}
	tt.panel = DF:CreatePanel(nil, 200, 200, name)
	tt.panel:SetBackgroundColor(0.03, 0.03, 0.05, 0.96)

	local function mklabel(suffix) return DF:CreateLabel(tt.panel, "", name .. suffix, 200, ROWH) end
	local function place(w, x, y) w:SetPoint("topleft", tt.panel, "topleft", x, y); return w end
	for k = 1, MAX_BLOCKS do
		tt.heads[k] = {name = mklabel("H" .. k .. "N"), amt = mklabel("H" .. k .. "A"), pct = mklabel("H" .. k .. "P")}
	end
	for i = 1, MAX_ROWS do
		local icon = DF.CreatePicture and DF:CreatePicture(tt.panel, ICON, ICON, name .. "I" .. i) or nil
		tt.rows[i] = {icon = icon, name = mklabel("N" .. i), amt = mklabel("A" .. i), pct = mklabel("P" .. i)}
	end
	local function hideLine(line)
		line.name:Hide(); line.amt:Hide(); line.pct:Hide()
		if (line.icon) then line.icon:Hide() end
	end

	-- blocks = { {title, amountTitle, rows = {{name, icon, amount, pct}, ...}, plain}, ... }
	-- (plain: a block without column heads — the death recap, whose right column is not an amount)
	function tt:SetBlocks(blocks)
		blocks = blocks or {}
		local TextPx = MDM.TextPx
		local nameW, amtW, pctW = 0, 0, 0
		for k = 1, math.min(#blocks, MAX_BLOCKS) do
			local b = blocks[k]
			nameW = math.max(nameW, TextPx(b.title or ""))
			if (not b.plain) then
				amtW = math.max(amtW, TextPx(b.amountTitle or ""))
				pctW = math.max(pctW, TextPx(L.TIP_PCT))
			end
			for _, e in ipairs(b.rows) do
				nameW = math.max(nameW, TextPx(e.name or ""))
				amtW = math.max(amtW, TextPx(e.amount or ""))
				pctW = math.max(pctW, TextPx(e.pct or ""))
			end
		end
		-- clamp the name column: never tiny, never runaway (a too-long name clips via the label ellipsis)
		local NAME_W = math.min(math.max(math.ceil(nameW), NAME_MIN), NAME_MAX)
		local AMT_X = NAME_X + NAME_W + GAP
		local PCT_X = AMT_X + math.ceil(amtW) + GAP
		local W = PCT_X + math.ceil(pctW) + PAD_R

		local y = HEADTOP
		local used = 0
		for k = 1, MAX_BLOCKS do
			local b, head = blocks[k], self.heads[k]
			if (b and used < MAX_ROWS) then
				if (k > 1) then y = y + 4 end
				if (head.name.SetSize) then head.name:SetSize(NAME_W, ROWH) end
				place(head.name, NAME_X, -y):SetText(b.title or ""); head.name:Show()
				if (b.plain) then
					head.amt:Hide(); head.pct:Hide()
				else
					place(head.amt, AMT_X, -y):SetText(b.amountTitle or ""); head.amt:Show()
					place(head.pct, PCT_X, -y):SetText(L.TIP_PCT); head.pct:Show()
				end
				y = y + ROWH + 2
				for _, e in ipairs(b.rows) do
					if (used >= MAX_ROWS) then break end
					used = used + 1
					local row = self.rows[used]
					if (row.icon) then
						place(row.icon, 5, -(y + math.floor((ROWH - ICON) / 2)))
						if (e.icon) then row.icon:SetTexture(e.icon); row.icon:Show() else row.icon:Hide() end
					end
					if (row.name.SetSize) then row.name:SetSize(NAME_W, ROWH) end
					place(row.name, NAME_X, -y):SetText(e.name or "?"); row.name:Show()
					place(row.amt, AMT_X, -y):SetText(e.amount or ""); row.amt:Show()
					place(row.pct, PCT_X, -y):SetText(e.pct or ""); row.pct:Show()
					y = y + ROWH
				end
			else
				hideLine(head)
			end
		end
		for i = used + 1, MAX_ROWS do hideLine(self.rows[i]) end
		self.shownRows = used
		if (self.panel.SetSize) then self.panel:SetSize(W, y + 4) end
	end
	-- place near the hovered row; x,y are placement/virtual coords from HoverRow (row top-right)
	function tt:SetPos(x, y) self.panel:SetPoint("topleft", (x or 0) + 12, -((y or 0) + 8)) end
	function tt:Show() self.panel:Show() end
	function tt:Hide() self.panel:Hide() end
	return tt
end

--------------------------------------------------------------------------------
-- ability tooltip (the native-style spell/ability tip shown on icon hover): a gold title + a
-- wrapped grey description. DFLabel clips (ellipsis, no wrap) and Allods has no SYNCHRONOUS text
-- measurement (GetTextRect is only valid a frame later), so the description is word-wrapped in Lua
-- by ESTIMATED pixel width — Cyrillic glyphs are wider than Latin, so a char count clipped. The tip
-- then sizes its panel + labels to the widest line, giving a content-fitted (dynamic) width.
--------------------------------------------------------------------------------
-- rough px width of one glyph at the body font (fontsize 13), by class. UPPER-bound estimates so a
-- line never under-shoots its label width and clips; the panel is sized to these estimates.
local function glyphPx(b)
	if (b >= 0x80) then return 8.5 end          -- multibyte (Cyrillic etc.) — the wide case
	if (b == 32) then return 4 end              -- space
	if (b >= 48 and b <= 57) then return 7.5 end -- digits
	if (b >= 65 and b <= 90) then return 8.5 end -- UPPER latin
	if (b >= 97 and b <= 122) then return 6.5 end -- lower latin
	return 6.5                                   -- punctuation / other ASCII
end
-- estimated px width of a UTF-8 string (sum of per-glyph estimates; counts chars, skips
-- continuation bytes)
local function textPx(s)
	if (type(s) ~= "string") then return 0 end
	local px, i, n = 0, 1, #s
	while (i <= n) do
		local b = s:byte(i)
		px = px + glyphPx(b)
		i = i + 1
		if (b >= 0xC0) then while (i <= n and s:byte(i) >= 0x80 and s:byte(i) < 0xC0) do i = i + 1 end end
	end
	return px
end
MDM.TextPx = textPx
-- word-wrap into <= maxLines lines each <= maxPx estimated px (breaking on spaces)
local function wrapPx(s, maxPx, maxLines)
	local lines, cur, curPx = {}, "", 0
	local sp = glyphPx(32)
	for word in s:gmatch("%S+") do
		local wp = textPx(word)
		if (curPx > 0 and curPx + sp + wp > maxPx) then
			lines[#lines + 1] = cur; cur, curPx = word, wp
		else
			cur = (curPx > 0) and (cur .. " " .. word) or word
			curPx = curPx + (curPx > 0 and sp or 0) + wp
		end
		if (#lines >= maxLines) then break end
	end
	if (cur ~= "" and #lines < maxLines) then lines[#lines + 1] = cur end
	return lines
end
MDM.WrapTextPx = wrapPx

function MDM.CreateAbilityTip(DF, name)
	name = name or "MDMAbilityTip"
	local PAD, TITLEH, LINEH, MAXLINES, MAXBODY, MARGIN = 8, 18, 15, 14, 360, 12
	local at = {DF = DF, lines = {}}
	at.panel = DF:CreatePanel(nil, MAXBODY + 2 * PAD, 100, name)
	at.panel:SetBackgroundColor(0.03, 0.03, 0.05, 0.97)
	at.title = DF:CreateLabel(at.panel, "", name .. "T", MAXBODY, TITLEH)
	at.title:SetPoint("topleft", at.panel, "topleft", PAD, -PAD)
	for i = 1, MAXLINES do
		local l = DF:CreateLabel(at.panel, "", name .. "L" .. i, MAXBODY, LINEH)
		l:SetPoint("topleft", at.panel, "topleft", PAD, -(PAD + TITLEH + 2 + (i - 1) * LINEH))
		at.lines[i] = l
	end

	-- info = { name = "...", description = "..."?, stats = {"...", ...}? } — sizes the panel + labels to the content width
	function at:SetContent(info)
		local nm = (info and info.name) or "?"
		-- info.stats: plain lines shown above the description (a spell's statistics, the spells used
		-- on a target); the description takes the lines that are left
		local lines = {}
		for _, ln in ipairs((info and info.stats) or {}) do
			if (#lines < MAXLINES) then lines[#lines + 1] = ln end
		end
		if (info and info.description and #lines < MAXLINES - 1) then
			if (#lines > 0) then lines[#lines + 1] = "" end
			for _, ln in ipairs(wrapPx(info.description, MAXBODY, MAXLINES - #lines)) do lines[#lines + 1] = ln end
		end
		-- widest line (incl. the title) -> the body width; clamp to MAXBODY, + a safety margin
		local widest = textPx(nm)
		for _, ln in ipairs(lines) do local p = textPx(ln); if (p > widest) then widest = p end end
		local bodyW = math.min(MAXBODY, widest) + MARGIN
		self.title:SetText(nm); if (self.title.SetSize) then self.title:SetSize(bodyW, TITLEH) end; self.title:Show()
		local shown = 0
		for i, l in ipairs(self.lines) do
			if (lines[i]) then
				if (l.SetSize) then l:SetSize(bodyW, LINEH) end
				l:SetText(lines[i]); l:Show(); shown = i
			else
				l:Hide()
			end
		end
		if (self.panel.SetSize) then self.panel:SetSize(bodyW + 2 * PAD, PAD + TITLEH + 2 + shown * LINEH + PAD) end
	end
	function at:SetPos(x, y) self.panel:SetPoint("topleft", (x or 0) + 14, -((y or 0) + 6)) end
	function at:Show() self.panel:Show() end
	function at:Hide() self.panel:Hide() end
	return at
end
