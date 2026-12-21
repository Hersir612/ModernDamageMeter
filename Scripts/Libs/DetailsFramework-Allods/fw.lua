-- DetailsFramework-Allods :: fw.lua
-- The floor: namespace, LibStub registration, Mixin/Dispatch, and the SetPoint
-- argument normaliser (DF:CheckPoints, ported near-verbatim from upstream fw.lua:2426).
--
-- Allods notes: implicit-global *variables* are forbidden by the runtime, so the
-- only global we publish is the DetailsFramework table itself (declared via Global
-- in-game; here we also self-shim LibStub so the pure-Lua floor runs headless).

-- LibStub: in-game it is loaded first (vendored from LibAce-Allods). Headless (luajit
-- tests) it is absent, so provide a minimal API-identical shim. rawget avoids the Allods
-- "read from undeclared global" warning when LibStub isn't present yet.
local LibStub = rawget(_G, "LibStub")
if (not LibStub) then
	LibStub = {libs = {}, minors = {}}
	function LibStub:NewLibrary(major, minor)
		local old = self.minors[major]
		if (old and old >= minor) then return nil end
		self.minors[major] = minor
		self.libs[major] = self.libs[major] or {}
		return self.libs[major], old
	end
	function LibStub:GetLibrary(major, silent)
		if (not self.libs[major] and not silent) then
			error("Cannot find a library instance of " .. tostring(major) .. ".", 2)
		end
		return self.libs[major], self.minors[major]
	end
	setmetatable(LibStub, {__call = function(self, major, silent) return self:GetLibrary(major, silent) end})
	-- Global is a client function: read it plainly (client 18.0 puts a client global into _G on its first read, so rawget sees nil until then)
	if (type(Global) == "function") then
		Global("LibStub", LibStub)   -- Allods explicit-global declaration
	else
		_G.LibStub = LibStub
	end
end

local MAJOR, MINOR = "DetailsFramework-Allods", 8
local DF = LibStub:NewLibrary(MAJOR, MINOR)
if (not DF) then return end   -- a newer (or equal) copy already loaded

-- Publish the namespace. Allods forbids writing an undeclared global ("Can't write to
-- undeclared global variable") so this must go through Global(); headless luajit has no
-- Global() and uses a plain assignment (same guard as LibStub above).
if (type(Global) == "function") then Global("DetailsFramework", DF) else _G["DetailsFramework"] = DF end

DF.dversion = MINOR
DF.major = MAJOR

--------------------------------------------------------------------------------
-- Mixin / Dispatch
--------------------------------------------------------------------------------

---Copy every key of `mixin` onto `target` (shallow). Returns target.
function DF:Mixin(target, mixin)
	for key, value in pairs(mixin) do
		target[key] = value
	end
	return target
end

---pcall wrapper for user callbacks (upstream uses xpcall+geterrorhandler; on Allods
---we stay silent on failure — a throwing callback inside a frame handler must not
---spam the C log every tick, per reference_allods_widget_gotchas).
function DF:Dispatch(func, ...)
	if (type(func) ~= "function") then return end
	local ok, a, b, c, d = pcall(func, ...) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	if (not ok) then return end
	return a, b, c, d
end

--------------------------------------------------------------------------------
-- SetPoint argument normaliser
--
-- Ported from upstream DF:CheckPoints (fw.lua:2426). Divergences for Allods:
--   * No _G[name] global-frame string lookup (Allods does not register frames in _G).
--   * We DO NOT unwrap a .dframework wrapper to .widget: in this port the anchor
--     graph is resolved at the WRAPPER level (anchor.lua), and only the final
--     resolved rect is written to the underlying engine widget by the backend.
-- Returns the canonical 5-tuple (point, relativeFrame, relativePoint, x, y).
--------------------------------------------------------------------------------
function DF:CheckPoints(point1, point2, point3, point4, point5, object)
	if (not point1 and not point2) then
		return "topleft", object:GetParent(), "topleft", 0, 0
	end

	if (type(point1) == "string" and type(point2) == "table") then
		-- SetPoint("left", frame [, x, y])  -> relativePoint defaults to point1
		if (not point3 or type(point3) == "number") then
			point1, point2, point3, point4, point5 = point1, point2, point1, point3, point4
		end

	elseif (type(point1) == "string" and type(point2) == "number") then
		-- SetPoint("topleft", x, y)  -> anchor to parent
		point1, point2, point3, point4, point5 = point1, object:GetParent(), point1, point2, point3

	elseif (type(point1) == "string" and point2 == nil) then
		-- SetPoint("center")  -> parent, same point, no offset
		point1, point2, point3, point4, point5 = point1, object:GetParent(), point1, 0, 0

	elseif (type(point1) == "number") then
		-- SetPoint(x, y)
		point1, point2, point3, point4, point5 = "topleft", object:GetParent(), "topleft", point1, point2

	elseif (type(point1) == "table") then
		-- SetPoint(frame, x, y)
		point1, point2, point3, point4, point5 = "topleft", point1, "topleft", point2, point3
	end

	if (not point2) then
		point2 = object:GetParent()
	end

	return point1 or "topleft", point2, point3 or "topleft", point4 or 0, point5 or 0
end

return DF
