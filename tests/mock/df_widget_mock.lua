-- Headless mock of the Allods widget + event API, for testing backend_allods.lua.
-- Installs globals `common` and `userMods`; returns helpers to build a host form and
-- to fire reactions / pump the frame tick. Faithfully models CreateChildByDesc cloning
-- (incl. one level of template children) so slot-writing through GetChildChecked works.
--
-- Every engine-facing method counts itself in `calls[name]` (the perf scenarios budget those: a
-- widget write the client has to service is the cost a redraw or a resize is measured by), and
-- every widget ever built is kept in `widgets` so a test can count the ones still alive after a
-- teardown (`liveWidgets()`): a row the backend forgot to destroy is a leak the client keeps paying for.

local W = {}
W.__index = W

local calls = {}
local function bump(k) calls[k] = (calls[k] or 0) + 1 end
local widgets = {}

local function newWidget(name)
	local w = setmetatable({
		_name = name, _children = {}, _parent = nil,
		_shown = nil, _placement = nil, _vals = {}, _bg = nil, _valid = true,
		_elements = {}, _offset = nil, _ensured = nil, _repos = 0,   -- scroll-container state
	}, W)
	widgets[#widgets + 1] = w
	return w
end

function W:GetWidgetDesc()
	bump("GetWidgetDesc")
	local spec = {_tplName = self._name, _childSpecs = {}}
	for _, c in ipairs(self._children) do
		spec._childSpecs[#spec._childSpecs + 1] = {name = c._name}
	end
	return spec
end

function W:CreateChildByDesc(desc)
	bump("CreateChildByDesc")
	local c = newWidget(desc and desc._tplName or "child")
	c._parent = self
	for _, cs in ipairs((desc and desc._childSpecs) or {}) do
		local gc = newWidget(cs.name)
		gc._parent = c
		c._children[#c._children + 1] = gc
	end
	self._children[#self._children + 1] = c
	return c
end

function W:GetChildUnchecked(name)
	bump("GetChildUnchecked")
	for _, c in ipairs(self._children) do
		if (c._name == name) then return c end
	end
	return nil
end

function W:GetChildChecked(name)
	bump("GetChildChecked")
	return self:GetChildUnchecked(name)
end

function W:SetPlacementPlain(p) bump("SetPlacementPlain"); self._placement = p end
-- the engine answers with a fresh table every time; so does the mock, else a caller editing the
-- answer in place would be writing the widget's state behind the engine's back
function W:GetPlacementPlain()
	bump("GetPlacementPlain")
	local p, out = self._placement or {}, {}
	for k, v in pairs(p) do out[k] = v end
	return out
end
function W:SetVal(slot, ws) bump("SetVal"); self._vals[slot] = ws end
function W:Show(b) bump("Show"); self._shown = b end
function W:IsVisible() return self._shown end
function W:SetBackgroundColor(c) bump("SetBackgroundColor"); self._bg = c end
function W:SetBackgroundTexture(t) bump("SetBackgroundTexture"); self._tex = t end
function W:SetName(n) bump("SetName"); self._name = n end
function W:SetPriority(p) bump("SetPriority"); self._priority = p end   -- draw order among siblings
-- the engine destroys the subtree; a child of a destroyed widget is gone too (counted once: the
-- call is the backend's, the subtree is the engine's business)
local function destroyTree(w)
	w._valid = false
	for _, c in ipairs(w._children) do destroyTree(c) end
end
function W:DestroyWidget() bump("DestroyWidget"); destroyTree(self) end
function W:IsValid() return self._valid end

-- DiscreteSlider ops (DFSliderBar inner clone)
function W:SetStepsCount(n) bump("SetStepsCount"); self._steps = n end
function W:GetStepsCount() return self._steps end
function W:SetPos(p) bump("SetPos"); self._pos = p end
function W:GetPos() bump("GetPos"); return self._pos or 0 end

-- EditLine ops (DFEdit inner clone); WS values pass through like the engine's
function W:SetText(ws) bump("SetText"); self._text = ws end
function W:GetText() bump("GetText"); return self._text end

-- free-widget creation (for rows PushBack'd into a scroll container)
function W:CreateWidgetByDesc(desc)
	bump("CreateWidgetByDesc")
	local c = newWidget(desc and desc._tplName or "widget")
	for _, cs in ipairs((desc and desc._childSpecs) or {}) do
		local gc = newWidget(cs.name); gc._parent = c; c._children[#c._children + 1] = gc
	end
	return c   -- unparented until PushBack
end

-- WidgetScrollableContainer API (any mock widget can act as a container)
function W:PushBack(w) bump("PushBack"); self._elements[#self._elements + 1] = w; if (w) then w._parent = self end end
function W:At(i) bump("At"); return self._elements[i + 1] end          -- 0-based, like the engine
function W:GetElementCount() bump("GetElementCount"); return #self._elements end
function W:RemoveItems() bump("RemoveItems"); self._elements = {} end
function W:SetContainerOffset(n) bump("SetContainerOffset"); self._offset = n end
-- how far the container is scrolled, and how far it can be: engine calls, counted like the rest (a
-- test sets _offset / _maxOffset to what the engine would answer for its content)
function W:GetContainerOffset() bump("GetContainerOffset"); return self._offset or 0 end
function W:GetMaxContainerOffset() bump("GetMaxContainerOffset"); return self._maxOffset or 0 end
function W:ForceReposition() bump("ForceReposition"); self._repos = (self._repos or 0) + 1 end
function W:EnsureVisible(w) bump("EnsureVisible"); self._ensured = w end

--------------------------------------------------------------------------------
-- engine globals
--------------------------------------------------------------------------------
local reactions, frames = {}, {}
local frameSubs = {regs = 0, unregs = 0}   -- the client allows ONE frame handler per addon

_G.common = {
	RegisterReactionHandler = function(fn, name) reactions[name] = fn end,
	RegisterFrameHandler = function(fn)
		frameSubs.regs = frameSubs.regs + 1
		frames[1] = fn
	end,
	UnRegisterFrameHandler = function()
		frameSubs.unregs = frameSubs.unregs + 1
		frames[1] = nil
	end,
}
_G.userMods = {
	ToWString = function(s) bump("ToWString"); return {ws = s} end,
	FromWString = function(w) bump("FromWString"); if (type(w) == "table") then return w.ws end return w end,
}

--------------------------------------------------------------------------------
-- a host form carrying one hidden template per frame type (button has a Caption child)
--------------------------------------------------------------------------------
local function newHost()
	local host = newWidget("Host")
	host:CreateChildByDesc({_tplName = "DFPanel"})
	host:CreateChildByDesc({_tplName = "DFButton", _childSpecs = {{name = "Caption"}}})
	host:CreateChildByDesc({_tplName = "DFLabel"})
	host:CreateChildByDesc({_tplName = "DFLabelRight"})
	host:CreateChildByDesc({_tplName = "DFIcon"})
	-- the static scroll-container pool (each carries the engine-internal "__ScrollBar" child);
	-- matches the backend SCROLL_POOL count so several scrollboxes can bind concurrently
	host:CreateChildByDesc({_tplName = "DFScrollStatic1", _childSpecs = {{name = "__ScrollBar"}}})
	host:CreateChildByDesc({_tplName = "DFScrollStatic2", _childSpecs = {{name = "__ScrollBar"}}})
	host:CreateChildByDesc({_tplName = "DFScrollStatic3", _childSpecs = {{name = "__ScrollBar"}}})
	host:CreateChildByDesc({_tplName = "DFScrollStatic4", _childSpecs = {{name = "__ScrollBar"}}})
	host:CreateChildByDesc({_tplName = "DFSliderBar"})
	host:CreateChildByDesc({_tplName = "DFEdit"})
	return host
end

local function liveWidgets()
	local n = 0
	for _, w in ipairs(widgets) do if (w._valid) then n = n + 1 end end
	return n
end

return {
	newWidget = newWidget,
	newHost = newHost,
	fireReaction = function(name, params) local fn = reactions[name]; if (fn) then fn(params) end end,
	tick = function(ms) if (frames[1]) then frames[1](ms, ms) end end,
	frameSubscribed = function() return frames[1] ~= nil end,
	frameSubs = frameSubs,
	-- engine-call accounting
	calls = calls,
	resetCalls = function() for k in pairs(calls) do calls[k] = nil end end,
	callsTotal = function() local n = 0; for _, v in pairs(calls) do n = n + v end; return n end,
	liveWidgets = liveWidgets,
}
