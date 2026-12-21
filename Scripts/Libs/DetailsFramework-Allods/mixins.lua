-- DetailsFramework-Allods :: mixins.lua
-- Port of DF's widget mixins onto the Allods model. Upstream (mixins.lua) forwards
-- SetPoint/SetSize/etc. straight to the Blizzard frame; here they store anchor/size
-- state on the wrapper and let anchor.lua resolve it (the backend then writes the
-- resolved rect to the engine widget via SetPlacementPlain).
--
-- Every DF widget gets these via DF:Mixin(MetaFunctions, DF.SetPointMixin) etc.,
-- exactly as upstream button.lua/panel.lua do.

local DF = DetailsFramework
if (not DF) then return end

local Anchor = DF.Anchor

--------------------------------------------------------------------------------
-- SetPointMixin — anchor graph (resolved by anchor.lua)
--------------------------------------------------------------------------------
local SetPointMixin = {}
DF.SetPointMixin = SetPointMixin

function SetPointMixin.ClearAllPoints(self)
	self._df_points = {}
end

-- anchor names lower-cased once: SetPoint runs per row per resize step, and string.lower
-- allocates a string each time it is asked
local LOWER = setmetatable({}, {__index = function(t, s)
	local l = string.lower(s)
	t[s] = l
	return l
end})

-- SetPoint(point [,relativeTo] [,relativePoint] [,x] [,y]) — all upstream arg forms
-- (normalised by DF:CheckPoints). Points are keyed by their own anchor name, so a
-- second SetPoint("topleft", ...) replaces the first (Blizzard semantics), while
-- distinct points (topleft + bottomright) stack to drive 2-point sizing. A point's
-- record is rewritten in place: re-anchoring a row's value column on every resize step
-- used to allocate a table each time.
function SetPointMixin.SetPoint(self, p1, p2, p3, p4, p5)
	local point, relativeTo, relativePoint, x, y = DF:CheckPoints(p1, p2, p3, p4, p5, self)
	if (not point) then
		error("SetPoint: invalid parameters.")
		return
	end
	point = LOWER[point]
	relativePoint = LOWER[relativePoint or point]

	local points = self._df_points
	if (not points) then points = {}; self._df_points = points end
	local rec = points[point]
	if (not rec) then rec = {}; points[point] = rec end
	rec.point = point
	rec.relativeTo = relativeTo or self:GetParent()
	rec.relativePoint = relativePoint
	rec.x = x or 0
	rec.y = y or 0
end
SetPointMixin.SetPoints = SetPointMixin.SetPoint

function SetPointMixin.SetAllPoints(self, relativeTo)
	relativeTo = relativeTo or self:GetParent()
	self._df_points = {}
	SetPointMixin.SetPoint(self, "topleft", relativeTo, "topleft", 0, 0)
	SetPointMixin.SetPoint(self, "bottomright", relativeTo, "bottomright", 0, 0)
end

-- Resolve helpers (used by the backend and tests).
function SetPointMixin.GetAbsoluteRect(self)
	return Anchor.ResolveRect(self)
end

function SetPointMixin.GetPlacement(self)
	return Anchor.ResolveLocal(self)
end

--------------------------------------------------------------------------------
-- FrameMixin — size / parent / visibility
--------------------------------------------------------------------------------
local FrameMixin = {}
DF.FrameMixin = FrameMixin

function FrameMixin.GetParent(self)
	return self._df_parent
end

-- Pure-state reparent. The backend overrides this to also reparent/materialise in
-- the engine (Allods cannot reparent after creation — see backend deferred model).
function FrameMixin.SetParent(self, parent)
	self._df_parent = parent
end

function FrameMixin.SetSize(self, width, height)
	if (width) then self._df_w = width end
	if (height) then self._df_h = height end
end

function FrameMixin.SetWidth(self, width)
	self._df_w = width
end

function FrameMixin.SetHeight(self, height)
	self._df_h = height
end

-- GetWidth/GetHeight return the RESOLVED dimension (declared size for a 1-point
-- frame; computed size for a 2-point/SetAllPoints frame) — the DF contract.
function FrameMixin.GetWidth(self)
	return Anchor.ResolveRect(self).w
end

function FrameMixin.GetHeight(self)
	return Anchor.ResolveRect(self).h
end

function FrameMixin.GetSize(self)
	local r = Anchor.ResolveRect(self)
	return r.w, r.h
end

function FrameMixin.Show(self)
	self._df_shown = true
end

function FrameMixin.Hide(self)
	self._df_shown = false
end

function FrameMixin.SetShown(self, shown)
	self._df_shown = shown and true or false
end

function FrameMixin.IsShown(self)
	return self._df_shown ~= false
end

--------------------------------------------------------------------------------
-- ScriptHookMixin — frame scripts (OnUpdate/OnClick/...) stored here, wired by the
-- backend to the single RegisterFrameHandler + RegisterReactionHandler.
--------------------------------------------------------------------------------
local ScriptHookMixin = {}
DF.ScriptHookMixin = ScriptHookMixin

function ScriptHookMixin.SetScript(self, scriptType, func)
	self._df_scripts = self._df_scripts or {}
	self._df_scripts[scriptType] = func
end

function ScriptHookMixin.GetScript(self, scriptType)
	return self._df_scripts and self._df_scripts[scriptType]
end

function ScriptHookMixin.HookScript(self, scriptType, func)
	self._df_scripthooks = self._df_scripthooks or {}
	self._df_scripthooks[scriptType] = self._df_scripthooks[scriptType] or {}
	table.insert(self._df_scripthooks[scriptType], func)
end

return {SetPointMixin = SetPointMixin, FrameMixin = FrameMixin, ScriptHookMixin = ScriptHookMixin}
