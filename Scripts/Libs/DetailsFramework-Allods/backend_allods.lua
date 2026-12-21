-- DetailsFramework-Allods :: backend_allods.lua
-- The CreateFrame shim + deferred-materialisation backend. Mirrors the AceGUI-Allods
-- backend, adapted to DF's model (CreateFrame + SetPoint anchoring, no AddChild/layout).
--
-- A DF widget is a WRAPPER (FrameMixin+SetPointMixin+ScriptHookMixin from mixins.lua,
-- plus BackendMixin here) that buffers anchor/size/text/scripts. Nothing touches the
-- engine until the wrapper is shown under a materialised parent (or Open()'d as a
-- top-level under the host). On materialise we CreateChildByDesc(template), then write
-- the placement resolved by anchor.lua (SetPlacementPlain), flush text slots, set the
-- pickability colour, and cascade to shown children. Reactions route real->wrapper and
-- fire the wrapper's stored scripts; one RegisterFrameHandler drives all OnUpdate scripts.
--
-- Engine-agnostic: every engine touch goes through globals (common/userMods) and the
-- widget API, so this same file runs headless against a widget mock (tests/widget_mock.lua)
-- and in-game unchanged. Only actual rendering needs the client.

local DF = DetailsFramework
if (not DF) then return end
local Anchor = DF.Anchor

-- frameType -> hidden template child name on the host form. "labelr" is a right-aligned label
-- (DFLabelRight uses a FormatFileRef with alignx="right") — used for value columns.
local TEMPLATES = {panel = "DFPanel", button = "DFButton", label = "DFLabel", labelr = "DFLabelRight", scrollbox = "DFScroll",
	picture = "DFIcon",                          -- a WidgetPanel whose BackLayer is a SimpleTexture
	slider = "DFPanel", textentry = "DFPanel"}   -- input widgets: a panel HOLDER...
-- ...plus a standalone inner template cloned INTO the holder at compose time: a
-- WidgetDiscreteSlider/WidgetEditLine does not survive being a static child of a cloned
-- panel (the AceGUI-Allods lesson), so the host carries them as separate hidden children.
local INNER = {slider = "DFSliderBar", textentry = "DFEdit"}
-- frameType -> { slot -> childWidgetName }  ("" / nil => the widget itself carries text)
local SLOTS = {button = {text = "Caption"}, label = {text = ""}, labelr = {text = ""}, panel = {}, picture = {}}
-- interactive types need a BackLayer colour to become mouse-pickable (Allods gotcha)
local PICKABLE = {button = true}

local Backend = {}
DF.Backend = Backend
Backend.host = nil
Backend.screen = {_df_rect = {left = 0, top = 0, w = 1024, h = 768}}  -- UIParent analog
Backend.realToWrapper = setmetatable({}, {__mode = "k"})
-- the wrappers that currently own an engine widget, as a SET: Destroy and Forget remove in O(1), and
-- a list of thousands of dead rows used to be scanned end to end for each one. The keys are strong on
-- purpose (so is realToWrapper's value side, through _df_real): a materialised wrapper is alive until
-- the backend lets go of it, and letting go is Forget's job, never the collector's.
Backend.materialised = {}
Backend._onUpdaters = setmetatable({}, {__mode = "k"})   -- widgets with an OnUpdate script (per-frame)
Backend._descCache = {}
Backend._reactionsRegistered = false
Backend._tickRegistered = false

local function ToWS(s)
	return userMods.ToWString(tostring(s or ""))
end

local function FromWS(ws)
	if (type(ws) == "string") then return ws end
	local ok, s = pcall(userMods.FromWString, ws) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	return (ok and type(s) == "string") and s or ""
end

local floor = math.floor

-- base mixin methods we wrap (captured before BackendMixin overrides them on wrappers)
local baseSetPoint = DF.SetPointMixin.SetPoint
local baseSetAllPoints = DF.SetPointMixin.SetAllPoints
local baseSetSize = DF.FrameMixin.SetSize
local baseSetWidth = DF.FrameMixin.SetWidth
local baseSetHeight = DF.FrameMixin.SetHeight
local baseSetScript = DF.ScriptHookMixin.SetScript

--------------------------------------------------------------------------------
-- BackendMixin: backend-aware overrides of the state-mutators
--------------------------------------------------------------------------------
local BackendMixin = {}

-- Resolve the frame's placement and write it — but only when it actually differs from what the
-- engine already holds. A bar-list row re-Renders several times a second and most of its geometry
-- is unchanged from the previous pass, so this used to be a SetPlacementPlain per row per redraw
-- plus everything Anchor.ResolveLocal allocates on the way (a rect per frame in the anchor chain
-- and the placement table). Resolving into a per-widget scratch table keeps the comparison
-- allocation-free; _df_placed doubles as the record of what the engine was last told.
function BackendMixin.FlushPlacement(self)
	if (not self._df_real) then return end
	local p = Anchor.ResolveLocal(self, self._df_scratch)
	self._df_scratch = p
	local prev = self._df_placed
	if (prev and prev.posX == p.posX and prev.posY == p.posY
		and prev.sizeX == p.sizeX and prev.sizeY == p.sizeY) then return end
	-- the engine gets a table of its own (the scratch one is rewritten on the next resolve, and
	-- nothing here knows whether the client keeps the reference); _df_placed remembers it as the
	-- record of what the engine was last told
	local out = {posX = p.posX, posY = p.posY, highPosX = p.highPosX, highPosY = p.highPosY,
		sizeX = p.sizeX, sizeY = p.sizeY}
	self._df_placed = out
	pcall(self._df_real.SetPlacementPlain, self._df_real, out) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end

local function reflow(self)
	if (self._df_real) then BackendMixin.FlushPlacement(self) end
end

function BackendMixin.SetPoint(self, ...) baseSetPoint(self, ...); reflow(self) end
function BackendMixin.SetAllPoints(self, rel) baseSetAllPoints(self, rel); reflow(self) end
-- the size setters are guarded before the anchor resolve, not after: an unchanged size cannot
-- move the frame, and skipping here avoids the whole resolve, not just the engine write
function BackendMixin.SetSize(self, w, h)
	if (self._df_real and self._df_w == w and self._df_h == h) then return end
	baseSetSize(self, w, h); reflow(self)
end
function BackendMixin.SetWidth(self, w)
	if (self._df_real and self._df_w == w) then return end
	baseSetWidth(self, w); reflow(self)
end
function BackendMixin.SetHeight(self, h)
	if (self._df_real and self._df_h == h) then return end
	baseSetHeight(self, h); reflow(self)
end

-- Resize the engine widget IN PLACE: the size changes, the position stays whatever the engine holds
-- right now. Two kinds of widget need this. A panel the player drags has its position in the
-- engine, not in the anchor graph (LibDnD writes the placement directly), so a SetSize through the
-- wrapper would re-resolve the stale anchor and snap the window back to where it was created. A row
-- pushed into a scroll container is ARRANGED by the container, so its position is the container's
-- too. Hence the read-modify-write on the engine's own placement. The wrapper's size follows, so
-- the children anchored to it resolve against the new width on their next reflow. Nothing to do
-- when the wrapper already holds this size: a resize drag that pauses delivers the same size over
-- and over.
function BackendMixin.SetRealSize(self, w, h)
	local real = self._df_real
	if (real and (w == nil or self._df_w == w) and (h == nil or self._df_h == h)) then return end
	baseSetSize(self, w, h)
	if (not real) then return end
	local p = real:GetPlacementPlain()
	if (w ~= nil) then p.sizeX = w end
	if (h ~= nil) then p.sizeY = h end
	pcall(real.SetPlacementPlain, real, p) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	self._df_placed = p
end
function BackendMixin.SetRealWidth(self, w) BackendMixin.SetRealSize(self, w, nil) end

-- Resize a widget that is anchored by its TOP-LEFT corner, without resolving anything. Such a
-- widget's position does not depend on its own size, so the placement the engine was last told is
-- still right in everything but the size. SetSize would re-resolve the frame's whole anchor chain
-- — itself, its parent, the parent's parent — to arrive at the same corner: for a status bar's
-- fill, whose width follows a number that moves several times a second, that resolve was the
-- largest single cost of redrawing a list (measured in the emulator's profile of a raid pull: two
-- fifths of everything the meter did). Unlike SetRealSize this asks the engine nothing either —
-- the position is the anchor graph's, and _df_placed already holds it.
-- Falls back to SetSize while there is no placement to reuse (not materialised yet). NOT for a
-- widget anchored by any other corner or by its centre: there the position moves with the size.
function BackendMixin.SetPlacedSize(self, w, h)
	local placed = self._df_placed
	if (not (self._df_real and placed)) then return BackendMixin.SetSize(self, w, h) end
	if (self._df_w == w and self._df_h == h) then return end
	baseSetSize(self, w, h)
	local out = {posX = placed.posX, posY = placed.posY, highPosX = placed.highPosX, highPosY = placed.highPosY,
		sizeX = w, sizeY = h}
	self._df_placed = out
	pcall(self._df_real.SetPlacementPlain, self._df_real, out) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end

function BackendMixin.SetText(self, text, slot)
	slot = slot or "text"
	local buf = self._df_textBuf
	-- skip the engine write (SetVal + ToWString alloc) when the slot already holds this text and the
	-- widget is on screen — bar-list rows re-Render every second with mostly-unchanged labels (perf)
	if (buf and buf[slot] == text and self._df_real) then return end
	buf = buf or {}; self._df_textBuf = buf
	buf[slot] = text
	if (self._df_real) then Backend:WriteSlot(self, slot, text) end
end

-- a widget with an OnUpdate script: tracked in _onUpdaters so the per-frame handler iterates ONLY
-- subscribers, not every materialised widget. baseSetScript stores the script; this maintains the set.
function BackendMixin.SetScript(self, scriptType, func)
	baseSetScript(self, scriptType, func)
	if (scriptType == "OnUpdate") then
		if (func) then Backend._onUpdaters[self] = true else Backend._onUpdaters[self] = nil end
		Backend:SyncTick()
	end
end

-- _df_shown is the INTENT (callers read it); _df_appliedShown is what the engine was last told.
-- Render shows every row it draws, several times a second, and all but the first are no-ops the
-- engine still had to service — hence the split.
function BackendMixin.Show(self)
	self._df_shown = true
	if (not self._df_real) then Backend:Materialize(self) end   -- materialise writes visibility itself
	if (self._df_real and self._df_appliedShown ~= true) then
		self._df_appliedShown = true
		pcall(self._df_real.Show, self._df_real, true) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
end

function BackendMixin.Hide(self)
	self._df_shown = false
	if (self._df_real and self._df_appliedShown ~= false) then
		self._df_appliedShown = false
		pcall(self._df_real.Show, self._df_real, false) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
end

function BackendMixin.SetBackgroundColor(self, r, g, b, a)
	local bg = self._df_bg
	if (bg and bg.r == r and bg.g == g and bg.b == b and bg.a == a and self._df_real) then return end
	self._df_bg = {r = r, g = g, b = b, a = a}
	if (self._df_real) then pcall(self._df_real.SetBackgroundColor, self._df_real, self._df_bg) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end

-- Background TEXTURE (the "picture" frame's icon): the template's BackLayer is a
-- WidgetLayerSimpleTexture, so SetBackgroundTexture swaps the picture in. The texture object
-- comes from spellLib.GetIcon / GetBuffTooltipInfo().texture (an engine resource; pass nil to
-- clear). Buffered like _df_bg so a (re)materialise re-applies it. No-op headless (mock real
-- has no SetBackgroundTexture; pcall eats it).
function BackendMixin.SetTexture(self, tex)
	if (self._df_tex == tex and self._df_real) then return end   -- same icon already on screen (perf)
	self._df_tex = tex
	if (self._df_real) then pcall(self._df_real.SetBackgroundTexture, self._df_real, tex) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end
function BackendMixin.GetTexture(self) return self._df_tex end

-- Draw order among SIBLINGS (WidgetBase:SetPriority: of two children of one parent the higher
-- priority is drawn on top). The template's own priority stands until this is called — the DF
-- templates are tiered already (panel 4, label 5, icon 6, button 20), so this is for the one
-- widget that must slip under or over a sibling of its own kind: a bar's fill under the overlay
-- that shows a share of it (v7). Buffered like _df_bg so a (re)materialise re-applies it; written
-- on change only.
function BackendMixin.SetPriority(self, pri)
	if (self._df_priority == pri and self._df_real) then return end
	self._df_priority = pri
	if (self._df_real) then pcall(self._df_real.SetPriority, self._df_real, pri) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end
function BackendMixin.GetPriority(self) return self._df_priority end

-- scroll-container ops (meaningful on a "scrollbox" frame backed by a native
-- WidgetScrollableContainer; mirrors UniverseMeter's PushBack / At / RemoveItems usage)
function BackendMixin.PushRow(self, row)
	if (not self._df_real) then Backend:Materialize(self) end
	if (not self._df_real) then return end
	Backend:Materialize(row, true)   -- free widget, then the container reparents it on PushBack
	if (not row._df_real) then return end
	-- a pushed row is always visible: CreateFrame defaults _df_shown=false, so Materialize would
	-- have Show(false)'d it (the rows were pushed but invisible). Children that opted in via Show()
	-- already cascade-materialised shown; this reveals the row widget itself. Go through the
	-- wrapper, NOT straight at the engine widget: the visibility skip-guard has to see this write,
	-- or a later Hide() thinks the row is already hidden and pooled rows linger on screen.
	BackendMixin.Show(row)
	self._df_rows = self._df_rows or {}
	self._df_rows[#self._df_rows + 1] = row
	pcall(self._df_real.PushBack, self._df_real, row._df_real) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end

-- Destroy the pushed rows. Through their WRAPPERS, not the container's At(i) walk: the wrapper is
-- what has to be let go of (Forget), and the walk was an engine call per row that told the backend
-- nothing _df_rows did not already know.
function BackendMixin.ClearRows(self)
	local rows = self._df_rows
	self._df_rows = {}
	if (self._df_real) then pcall(self._df_real.RemoveItems, self._df_real) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	if (rows) then
		for i = #rows, 1, -1 do Backend:Destroy(rows[i]) end
	end
end

-- Detach the currently-pushed rows from the native container WITHOUT destroying them: RemoveItems
-- clears the container's arrangement but leaves the row widgets valid, so a scrollbox can re-push a
-- pooled subset on a count change instead of DestroyWidget + CreateWidgetByDesc (the frame-handler
-- spike when a raid's actor count shifts). The pool owns the widgets' lifetime; the caller re-Shows
-- and re-PushBacks the rows it keeps and Hides the rest.
function BackendMixin.DetachRows(self)
	if (self._df_real) then pcall(self._df_real.RemoveItems, self._df_real) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	self._df_rows = {}
end

function BackendMixin.GetRowCount(self)
	return (self._df_real and self._df_real.GetElementCount) and self._df_real:GetElementCount() or 0
end

function BackendMixin.EnsureVisible(self, row)
	if (self._df_real and row and row._df_real) then
		pcall(self._df_real.EnsureVisible, self._df_real, row._df_real) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
end

function BackendMixin.SetScrollOffset(self, offset)
	if (self._df_real) then
		pcall(self._df_real.SetContainerOffset, self._df_real, offset) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
		pcall(self._df_real.ForceReposition, self._df_real) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
end

-- show/hide the native scrollbar: a dead scrollbar over a short page reads as broken, so
-- reveal it only when the pushed content is taller than the viewport (mirrors AceGUI CommitScroll).
-- Written on CHANGE only: SetData asks this on every redraw, several times a second, and the
-- answer is the same one nearly every time.
function BackendMixin.UpdateScrollBarVisibility(self, contentH, viewportH)
	local bar = self._df_scrollBar
	if (not bar) then return end
	local want = (contentH or 0) > (viewportH or 0) + 1
	if (self._df_scrollBarShown == want) then return end
	self._df_scrollBarShown = want
	pcall(bar.Show, bar, want) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end

function BackendMixin.GetReal(self) return self._df_real end

--------------------------------------------------------------------------------
-- static scroll-container pool
--------------------------------------------------------------------------------
-- The host XDB carries N hidden WidgetScrollableContainer children (these names); a
-- scrollbox binds one by GetChildChecked and positions it absolutely over its window slot.
-- Static (not cloned) is the ONLY way the engine's native scrollbar drags. Bump the count
-- here AND add a matching child to DFHost.(WidgetPanel).xdb if more concurrent lists are needed.
local SCROLL_POOL = {"DFScrollStatic1", "DFScrollStatic2", "DFScrollStatic3", "DFScrollStatic4"}

function Backend:BindStaticScroll(w)
	if (w._df_real) then return w._df_real end
	if (not self.host) then return nil end
	self._scrollUsed = self._scrollUsed or {}
	local c, name
	for _, nm in ipairs(SCROLL_POOL) do
		if (not self._scrollUsed[nm]) then
			local ok, cand = pcall(self.host.GetChildChecked, self.host, nm, false) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
			if (ok and cand) then self._scrollUsed[nm] = w; name = nm; c = cand; break end
		end
	end
	if (not c) then return nil end   -- pool exhausted or host lacks the static containers
	w._df_real = c
	w._df_poolName = name
	self.realToWrapper[c] = w
	self.materialised[w] = true
	-- the scrollbar is an engine-internal child named by the HARDCODED "__ScrollBar" (not the
	-- slot's XDB <Name>); Show() on it is allowed, rename/reparent/destroy are not.
	local okBar, bar = pcall(c.GetChildChecked, c, "__ScrollBar", true) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	w._df_scrollBar = okBar and bar or nil
	w._df_scrollBarShown = nil   -- whatever a prior user of this slot left the bar at: the first update writes
	pcall(c.RemoveItems, c) -- luacheck: read globals pcall (docs/lua-exceptions.md#1; clear any rows left by a prior user of this pool slot)
	BackendMixin.FlushPlacement(w)     -- absolute position over the window slot (do NOT rename c)
	pcall(c.Show, c, w._df_shown ~= false) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	return c
end

-- return a scrollbox's static container to the pool (call when a scrollbox is permanently
-- discarded; MDM's windows persist, so this is mostly for completeness / churned lists)
function Backend:ReleaseStaticScroll(w)
	if (w and w._df_poolName and self._scrollUsed) then
		self._scrollUsed[w._df_poolName] = nil
		w._df_real, w._df_poolName, w._df_scrollBar = nil, nil, nil
	end
end

--------------------------------------------------------------------------------
-- CreateFrame shim
--------------------------------------------------------------------------------
function Backend:CreateFrame(frameType, name, parent, template)
	local w = {dframework = true}
	DF:Mixin(w, DF.FrameMixin)
	DF:Mixin(w, DF.SetPointMixin)
	DF:Mixin(w, DF.ScriptHookMixin)
	DF:Mixin(w, BackendMixin)   -- override state-mutators with backend-aware versions
	w._df_frameType = frameType
	w._df_name = name
	w._df_template = template or TEMPLATES[frameType]
	w._df_parent = parent or self.screen
	w._df_children = {}
	w._df_shown = false
	if (parent and parent._df_children) then
		parent._df_children[#parent._df_children + 1] = w
	end
	return w
end

function DF:CreateFrame(frameType, name, parent, template)
	return DF.Backend:CreateFrame(frameType, name, parent, template)
end

--------------------------------------------------------------------------------
-- host + materialisation
--------------------------------------------------------------------------------
function Backend:SetHost(form) self.host = form end

function Backend:TemplateDesc(frameType)
	if (self._descCache[frameType]) then return self._descCache[frameType] end
	local tplName = TEMPLATES[frameType]
	if (not (tplName and self.host)) then return nil end
	local tpl = self.host:GetChildChecked(tplName, false)
	if (not tpl) then return nil end
	local desc = tpl:GetWidgetDesc()
	if (desc) then
		self._descCache[frameType] = desc
		pcall(tpl.Show, tpl, false) -- luacheck: read globals pcall (docs/lua-exceptions.md#1; keep the template hidden)
	end
	return desc
end

local function parentReal(self, w)
	local p = w._df_parent
	if ((not p) or p == self.screen) then return self.host end
	return p._df_real
end

function Backend:Materialize(w, free)
	if (w._df_real) then return w._df_real end
	-- a scrollbox binds a STATIC WidgetScrollableContainer from the host pool, never a clone:
	-- the engine's native scrollbar only DRAGS on a static form child (the AceGUI-Allods/
	-- UniverseMeter lesson), so a CreateChildByDesc'd container would have a dead scrollbar.
	if (w._df_frameType == "scrollbox") then return self:BindStaticScroll(w) end
	local desc = self:TemplateDesc(w._df_frameType)
	if (not desc) then return nil end

	local real
	if (free) then
		-- free widget (CreateWidgetByDesc) — used for rows PushBack'd into a scroll
		-- container (cloning into the container directly loses the engine's arrangement)
		if (not self.host) then return nil end
		real = self.host:CreateWidgetByDesc(desc)
	else
		local preal = parentReal(self, w)
		if (not preal) then return nil end       -- parent not materialised yet
		real = preal:CreateChildByDesc(desc)
	end
	if (not (real and real.IsValid and real:IsValid())) then return nil end
	if (w._df_name) then pcall(real.SetName, real, w._df_name) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)

	w._df_real = real
	self.realToWrapper[real] = w
	self.materialised[w] = true
	-- a brand-new engine widget holds none of the previous one's state: the skip-guards below
	-- (placement, visibility) and the slot-child cache must not think it already does
	w._df_placed, w._df_appliedShown, w._df_slotChild = nil, nil, nil

	BackendMixin.FlushPlacement(w)
	if (w._df_bg) then
		pcall(real.SetBackgroundColor, real, w._df_bg) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	elseif (PICKABLE[w._df_frameType]) then
		pcall(real.SetBackgroundColor, real, {r = 0, g = 0, b = 0, a = 0}) -- luacheck: read globals pcall (docs/lua-exceptions.md#1; transparent, but pickable)
	end
	if (w._df_tex) then pcall(real.SetBackgroundTexture, real, w._df_tex) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1; picture: re-apply icon)
	if (w._df_priority ~= nil) then pcall(real.SetPriority, real, w._df_priority) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1; a brand-new widget has the template's)
	if (w._df_textBuf) then
		for slot, txt in pairs(w._df_textBuf) do self:WriteSlot(w, slot, txt) end
	end
	if (INNER[w._df_frameType]) then self:ComposeInner(w) end
	w._df_appliedShown = (w._df_shown ~= false)
	pcall(real.Show, real, w._df_appliedShown) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)

	-- cascade: materialise children already shown (handles parent-Open-after-child)
	for _, child in ipairs(w._df_children) do
		if (child._df_shown) then self:Materialize(child) end
	end
	return real
end

function Backend:WriteSlot(w, slot, text)
	local real = w._df_real
	if (not real) then return end
	local map = SLOTS[w._df_frameType]
	local target = map and map[slot]
	local ws = ToWS(text)
	if (target == "" or target == nil) then
		pcall(real.SetVal, real, "text", ws) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	else
		-- the slot's child, looked up once per engine widget: a button's caption is rewritten on
		-- every redraw, and GetChildChecked is an engine call that answers the same child each time
		-- (false remembers "no such child"; Materialize and Forget drop the cache with the widget)
		local cache = w._df_slotChild
		local child = cache and cache[slot]
		if (child == nil) then
			child = real:GetChildChecked(target, false) or false
			if (not cache) then cache = {}; w._df_slotChild = cache end
			cache[slot] = child
		end
		if (child) then pcall(child.SetVal, child, "text", ws) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
end

--------------------------------------------------------------------------------
-- input widgets: an inner standalone template cloned INTO the holder at compose
--------------------------------------------------------------------------------
function Backend:TemplateDescByName(tplName)
	if (self._descCache[tplName]) then return self._descCache[tplName] end
	if (not self.host) then return nil end
	local tpl = self.host:GetChildChecked(tplName, false)
	if (not tpl) then return nil end
	local desc = tpl:GetWidgetDesc()
	if (desc) then
		self._descCache[tplName] = desc
		pcall(tpl.Show, tpl, false) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
	return desc
end

-- clone the inner widget into the holder's real; (re-)applies the buffered state.
-- A DiscreteSlider bakes its thumb hit-map from the bar width at CLONE time, so a
-- width change re-clones (SliderRefresh) — the AceGUI-Allods lesson.
function Backend:ComposeInner(w)
	local real = w._df_real
	local desc = self:TemplateDescByName(INNER[w._df_frameType])
	if (not (real and desc)) then return end
	local inner = real:CreateChildByDesc(desc)
	if (not inner) then return end
	pcall(inner.Show, inner, true) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	w._df_inner = inner
	self.realToWrapper[inner] = w
	if (w._df_frameType == "slider") then
		w._df_innerW = w._df_w
		self:SliderApply(w)
	else
		if (w._df_entryText ~= nil) then pcall(inner.SetText, inner, ToWS(w._df_entryText)) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
end

function Backend:SliderRefresh(w)
	if (w._df_frameType ~= "slider" or not w._df_real) then return end
	if (w._df_inner and w._df_innerW == w._df_w) then return end
	if (w._df_inner) then
		self.realToWrapper[w._df_inner] = nil
		pcall(w._df_inner.DestroyWidget, w._df_inner) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
		w._df_inner = nil
	end
	self:ComposeInner(w)
end

-- value<->pos mapping: stepsCount = round((max-min)/step); pos = round((v-min)/step)
function Backend:SliderApply(w)
	local bar = w._df_inner
	if (not bar) then return end
	local min, max, step = w._df_smin or 0, w._df_smax or 100, w._df_sstep or 1
	local steps = floor((max - min) / step + 0.5)
	if (steps < 1) then steps = 1 end
	pcall(bar.SetStepsCount, bar, steps) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	local v = w._df_svalue or min
	pcall(bar.SetPos, bar, floor((v - min) / step + 0.5)) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end

function Backend:SliderValueFromPos(w)
	local bar = w._df_inner
	local min, max, step = w._df_smin or 0, w._df_smax or 100, w._df_sstep or 1
	if (bar and bar.GetPos) then
		local ok, p = pcall(bar.GetPos, bar) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
		if (ok and type(p) == "number") then
			local v = min + p * step
			if (v > max) then v = max elseif (v < min) then v = min end
			return v
		end
	end
	return w._df_svalue or min
end

function Backend:EntryText(w)
	local edit = w._df_inner
	if (edit and edit.GetText) then
		local ok, ws = pcall(edit.GetText, edit) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
		if (ok and ws ~= nil) then
			w._df_entryText = FromWS(ws)
		end
	end
	return w._df_entryText or ""
end

-- root a top-level widget under the host and show it
function Backend:Open(w)
	w._df_parent = self.screen
	w._df_shown = true
	self:Materialize(w)
end

-- Let go of a wrapper and everything under it: the engine widget is gone (or about to be), and
-- nothing the backend recorded about it may stay behind. Undoes what Materialize/ComposeInner
-- wrote — the real->wrapper map (weak-keyed, but a wrapper holds its own key through _df_real, so
-- without this the entry lived as long as the wrapper, and the wrapper lived in `materialised`
-- forever), the materialised set, the per-frame subscriber set, the engine-state guards and the
-- slot-child cache — and recurses into the children, which the engine destroyed with their parent.
-- A rebuilt row's wrapper can then be collected, and a later Show() materialises it afresh.
function Backend:Forget(w)
	local real = w._df_real
	if (real) then self.realToWrapper[real] = nil end
	local inner = w._df_inner
	if (inner) then self.realToWrapper[inner] = nil; w._df_inner = nil end
	w._df_real, w._df_placed, w._df_appliedShown, w._df_slotChild = nil, nil, nil, nil
	self.materialised[w] = nil
	self._onUpdaters[w] = nil
	for _, child in ipairs(w._df_children) do self:Forget(child) end
end

-- unlink a wrapper from its parent's children list (the cascade list Materialize walks)
local function detachChild(w)
	local p = w._df_parent
	local siblings = p and p._df_children
	if (not siblings) then return end
	for i = #siblings, 1, -1 do
		if (siblings[i] == w) then table.remove(siblings, i); return end
	end
end

-- Destroy the engine widget (the engine takes the subtree with it) and let go of the wrapper
-- for good: it leaves its parent's children list too, so a scrollbox that rebuilds its rows on
-- every resize does not keep every row it ever had. A scrollbox bound to a STATIC container
-- (BindStaticScroll) gives the container back to the pool instead — it is the host's, not ours to
-- destroy, and the pool has four: a destroyed list used to keep its slot for good.
function Backend:Destroy(w)
	local real = w._df_real
	local slot = w._df_poolName
	if (slot) then
		if (real) then pcall(real.RemoveItems, real) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
		if (self._scrollUsed) then self._scrollUsed[slot] = nil end
		w._df_poolName, w._df_scrollBar = nil, nil
	elseif (real) then
		pcall(real.DestroyWidget, real) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	end
	self:Forget(w)
	detachChild(w)
	self:SyncTick()
end

-- how many wrappers own an engine widget right now (the leak gauge: a redraw or a resize must
-- leave this where it found it)
function Backend:MaterialisedCount()
	local n = 0
	for _ in pairs(self.materialised) do n = n + 1 end
	return n
end

--------------------------------------------------------------------------------
-- reaction routing (real widget -> wrapper -> stored script)
--------------------------------------------------------------------------------
function Backend:RouteReaction(scriptName, params)
	if (not (params and params.widget)) then return end
	local w = self.realToWrapper[params.widget]
	if (not w) then return end
	local script = w:GetScript(scriptName)
	if (script) then DF:Dispatch(script, w, params) end
end

-- Allods requires named global reaction handlers (closures are not honoured in-game)
function DFBackend_OnClick(params) DF.Backend:RouteReaction("OnClick", params) end
function DFBackend_OnRightClick(params) DF.Backend:RouteReaction("OnRightClick", params) end
function DFBackend_OnEnter(params) DF.Backend:RouteReaction("OnEnter", params) end

-- input-widget reactions arrive on the INNER real (bar/edit), mapped to the wrapper
local function wrapperOf(params)
	return params and params.widget and DF.Backend.realToWrapper[params.widget] or nil
end

function DFBackend_OnSlider(params)
	local w = wrapperOf(params)
	if (not w) then return end
	local v = DF.Backend:SliderValueFromPos(w)
	w._df_svalue = v
	local script = w:GetScript("OnValueChanged")
	if (script) then DF:Dispatch(script, w, v) end
end

function DFBackend_OnEditEnter(params)
	local w = wrapperOf(params)
	if (not w) then return end
	local text = DF.Backend:EntryText(w)
	local script = w:GetScript("OnEnterPressed")
	if (script) then DF:Dispatch(script, w, text) end
end

function DFBackend_OnEditChanged(params)
	local w = wrapperOf(params)
	if (not w) then return end
	local text = DF.Backend:EntryText(w)
	local script = w:GetScript("OnTextChanged")
	if (script) then DF:Dispatch(script, w, text) end
end

function DFBackend_OnEditEsc(params)
	local w = wrapperOf(params)
	if (not w) then return end
	local script = w:GetScript("OnEscapePressed")
	if (script) then DF:Dispatch(script, w) end
end

function Backend:RegisterReactions()
	if (self._reactionsRegistered) then return end
	self._reactionsRegistered = true
	common.RegisterReactionHandler(DFBackend_OnClick, "df_click")
	common.RegisterReactionHandler(DFBackend_OnRightClick, "df_rclick")   -- RMB (ButtonVariant ReactionRightClick)
	common.RegisterReactionHandler(DFBackend_OnEnter, "df_hover")
	common.RegisterReactionHandler(DFBackend_OnSlider, "df_slider")
	common.RegisterReactionHandler(DFBackend_OnEditEnter, "df_edit_enter")
	common.RegisterReactionHandler(DFBackend_OnEditChanged, "df_edit_changed")
	common.RegisterReactionHandler(DFBackend_OnEditEsc, "df_edit_esc")
end

--------------------------------------------------------------------------------
-- single frame tick drives every OnUpdate script (Allods: one handler per addon)
--------------------------------------------------------------------------------
-- per-frame: dispatch OnUpdate ONLY to the widgets that have one (the scroll containers), instead of
-- scanning every materialised widget each frame (was O(all widgets) at 60+ Hz — the main FPS cost).
function DFBackend_OnFrame(elapsedMs)
	local dt = (elapsedMs or 0) / 1000
	for w in pairs(DF.Backend._onUpdaters) do
		if (w._df_real) then
			local fn = w:GetScript("OnUpdate")
			if (fn) then DF:Dispatch(fn, w, dt) end
		end
	end
end

-- The frame subscription follows the SUBSCRIBERS: with nothing to dispatch there is no reason to
-- own a per-frame handler, and owning one is not free — the addon pays a Lua call on every frame
-- of the client's life, and per FunctionCommonRegisterFrameHandler an unconditional handler
-- (needHit == false) that overruns its budget a hundred times is removed AND the addon's frame
-- subscription is blocked until the client restarts. The page says 3 ms; the live client enforces
-- 5 ms (mods.txt: "Frame handler execution timeout: [6 ms], limit [5 ms]"). So register on the first OnUpdate script and
-- hand the subscription back when the last one goes. Overwriting a live handler is forbidden by
-- the same page, which is exactly what the register/unregister pairing here avoids.
function Backend:SyncTick()
	if (not self._tickEnabled) then return end        -- the host is not open yet
	local want = (next(self._onUpdaters) ~= nil)
	if (want == (self._tickRegistered and true or false)) then return end
	self._tickRegistered = want
	if (want) then pcall(common.RegisterFrameHandler, DFBackend_OnFrame, false) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	else pcall(common.UnRegisterFrameHandler) end -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end

function Backend:EnableTick()
	self._tickEnabled = true
	self:SyncTick()
end

return Backend
