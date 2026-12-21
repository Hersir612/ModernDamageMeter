-- DetailsFramework-Allods :: anchor.lua
-- THE KEYSTONE. On WoW, Blizzard's C engine resolves SetPoint anchor graphs into
-- absolute rects every frame. Allods has no sibling-relative anchoring — only
-- absolute SetPlacementPlain within a parent. This module is the pure-Lua engine
-- that does what Blizzard's C does: it walks a frame's anchor points and resolves
-- an absolute screen rect, then expresses it parent-relative for the backend.
--
-- Coordinate space: y-DOWN (Allods native; screen origin top-left). WoW offsets are
-- y-UP, so every incoming WoW y-offset is negated on the way in (see resolveRect).
-- Pure Lua — fully headless-testable (see tests/test_anchor.lua).
--
-- It runs on every SetPoint/SetSize of every row of a live meter, so it allocates nothing on
-- the way: the cycle-guard stack is one module table, the per-axis constraints are solved as
-- they stream out of the point loop (no constraint lists), and a frame's resolved rect is the
-- frame's own scratch table, rewritten on each pass. A caller holds a returned rect only until
-- the next resolve.

local DF = DetailsFramework
if (not DF) then return end

local Anchor = {}
DF.Anchor = Anchor

-- anchor point name -> {fx, fy} fraction of the frame, y-DOWN (top=0, bottom=1)
local FRAC = {
	topleft     = {0,   0},
	top         = {0.5, 0},
	topright    = {1,   0},
	left        = {0,   0.5},
	center      = {0.5, 0.5},
	right       = {1,   0.5},
	bottomleft  = {0,   1},
	bottom      = {0.5, 1},
	bottomright = {1,   1},
}
Anchor.FRAC = FRAC
local TOPLEFT = FRAC.topleft

local function frac(point)
	return FRAC[point] or TOPLEFT
end

-- One axis from its constraints, each meaning  origin + f * size = c.  The first constraint
-- pins the origin; the first one with a DIFFERENT fraction also determines the size; any
-- further constraint is ignored (Blizzard semantics). With a single fraction the size is the
-- declared one. Fed one constraint at a time by the point loop below.
local function solveAxis(f1, c1, f2, c2, declaredSize)
	if (f1 == nil) then
		return 0, declaredSize
	end
	if (f2 ~= nil) then
		local size = (c2 - c1) / (f2 - f1)
		return c1 - f1 * size, size
	end
	return c1 - f1 * (declaredSize or 0), declaredSize
end

local pass = 0   -- bumped each public resolve so memo (_df_resolvedPass) invalidates
local ORIGIN = {left = 0, top = 0}   -- stand-in parent rect for a parentless frame (never written)
local STACK = {}   -- the cycle guard: the frames on the current resolve path (empty between resolves)

-- Resolve `frame` to an absolute rect {left, top, w, h} in y-down screen space.
local function resolveRect(frame)
	if (not frame) then return nil end

	-- a root frame carries a fixed rect (the host / screen)
	if (frame._df_rect) then return frame._df_rect end

	-- per-pass memoisation
	if (frame._df_resolvedPass == pass) then return frame._df_resolved end

	-- cycle guard: a malformed anchor graph must not recurse forever
	if (STACK[frame]) then
		return {left = 0, top = 0, w = frame._df_w or 0, h = frame._df_h or 0, cycle = true}
	end
	STACK[frame] = true

	local points = frame._df_points
	local declaredW, declaredH = frame._df_w, frame._df_h
	-- the axis constraints: the first, and the first with another fraction
	local hf1, hc1, hf2, hc2
	local vf1, vc1, vf2, vc2

	if (not points or next(points) == nil) then
		-- no explicit points: default to the parent's top-left (Blizzard/DF default)
		local parent = frame.GetParent and frame:GetParent() or nil
		local pr = parent and resolveRect(parent)
		hf1, hc1 = 0, pr and pr.left or 0
		vf1, vc1 = 0, pr and pr.top or 0
	else
		for _, p in pairs(points) do
			local rel = p.relativeTo or (frame.GetParent and frame:GetParent())
			local rr = rel and resolveRect(rel)
			local rl, rt = rr and rr.left or 0, rr and rr.top or 0
			local rw, rh = rr and rr.w or 0, rr and rr.h or 0
			local rf = frac(p.relativePoint)
			-- absolute target point on the relative frame, plus the offset
			local tx = rl + rf[1] * rw + (p.x or 0)
			local ty = rt + rf[2] * rh - (p.y or 0)   -- negate WoW y (up) -> Allods y (down)
			local sf = frac(p.point)
			local fx, fy = sf[1], sf[2]
			if (hf1 == nil) then hf1, hc1 = fx, tx
			elseif (hf2 == nil and fx ~= hf1) then hf2, hc2 = fx, tx end
			if (vf1 == nil) then vf1, vc1 = fy, ty
			elseif (vf2 == nil and fy ~= vf1) then vf2, vc2 = fy, ty end
		end
	end

	STACK[frame] = nil

	local left, w = solveAxis(hf1, hc1, hf2, hc2, declaredW)
	local top, h = solveAxis(vf1, vc1, vf2, vc2, declaredH)

	local rect = frame._df_resolved
	if (not rect) then rect = {}; frame._df_resolved = rect end
	rect.left, rect.top, rect.w, rect.h = left, top, w or 0, h or 0
	frame._df_resolvedPass = pass
	return rect
end

---Public: resolve a frame to its absolute screen rect {left, top, w, h} (y-down). The rect is
---the frame's own scratch table: read it before the next resolve, do not keep or write it.
function Anchor.ResolveRect(frame)
	pass = pass + 1
	return resolveRect(frame)
end

---Public: resolve a frame to a parent-relative placement for the engine, i.e. the
---table accepted by widget:SetPlacementPlain. posX/posY are relative to the frame's
---real Allods parent (its anchor parent may differ — sibling anchors still resolve
---correctly because everything is computed in absolute space first).
---`out` is an optional table to fill instead of allocating one. The backend passes the same
---table every time: this runs on every SetPoint/SetSize of every row of a live meter, and a
---fresh six-field table per call was pure GC fodder.
function Anchor.ResolveLocal(frame, out)
	pass = pass + 1
	-- resolveRect answers nil only for a nil frame, and neither of these is one.
	local r = resolveRect(frame)
	---@cast r table
	local parent = frame.GetParent and frame:GetParent() or nil
	local pr = parent and resolveRect(parent) or ORIGIN
	---@cast pr table
	local x, y = r.left - pr.left, r.top - pr.top
	out = out or {}
	out.posX, out.posY = x, y
	out.highPosX, out.highPosY = x, y
	out.sizeX, out.sizeY = r.w, r.h
	return out
end

return Anchor
