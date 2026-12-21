-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: tests/ui.lua — what a test reads off, and does to, a bar list drawn by the
-- REAL DetailsFramework-Allods (tests/boot.lua boot.ui()). Every reach into the library's insides
-- lives here, so a change there is fixed in one place. Test-only: the addon has no such API (in the
-- client a row is clicked, hovered and right-clicked through the engine's reactions, and that is
-- the path these take too).
--   local ui = require("tests.ui")
--   ui.name(win, 1), ui.click(win, 1), ui.hover(win, 2), ui.place(win.panel).sizeX

local boot = require("tests.boot")

local ui = {}

-- the i-th row the list shows (nil past its end: the list holds no hidden rows)
function ui.row(l, i) return l.scroll:GetRow(i) end

local function partOf(l, i, key)
	local r = l.scroll:GetRow(i)
	return r and r[key]
end
function ui.name(l, i) local p = partOf(l, i, "_nameLabel"); return p and p:GetText() end
function ui.value(l, i) local p = partOf(l, i, "_valueLabel"); return p and p:GetText() end
function ui.fill(l, i) local r = ui.row(l, i); return r and r:GetPercent() end
function ui.amount(l, i) local r = ui.row(l, i); return r and r:GetValue() end
function ui.own(l, i) local r = ui.row(l, i); return r and r:GetSplit() end
function ui.color(l, i) local r = ui.row(l, i); return r and r._df_color end
function ui.entry(l, i) local r = ui.row(l, i); return r and r._entry end
-- the row's icon, when it shows one
function ui.icon(l, i)
	local ic = partOf(l, i, "_icon")
	return ic and ic._df_shown and ic:GetTexture() or nil
end

-- the text a widget was given (a label answers GetText itself; a button keeps its caption here)
function ui.text(w)
	local buf = w and w._df_textBuf
	return buf and buf.text
end

-- a wrapper's own idea of whether it is shown, and the engine widget's
function ui.shown(w) return w and w._df_shown end
function ui.onScreen(w)
	local r = w and w.GetReal and w:GetReal()
	return r and r._shown
end
-- the size the addon asked of a widget (the wrapper's; ui.place has what reached the engine)
function ui.width(w) return w and w._df_w end
function ui.height(w) return w and w._df_h end
-- one of the widget's anchor points as it was set ({point, relativeTo, relativePoint, x, y}), by
-- the widget's own corner ("topleft", "topright", ...); nil when it is not anchored by that corner
function ui.point(w, corner) return w and w._df_points and w._df_points[corner] end
-- where the engine was told the widget is: {posX, posY, sizeX, sizeY}
function ui.place(w)
	local r = w and w.GetReal and w:GetReal()
	return (r and r._placement) or {}
end

-- what the client does on a click / right click / the cursor entering or leaving a widget
local function fire(reaction, w, params)
	params = params or {}
	params.widget = assert(w and w.GetReal and w:GetReal(), "ui: the widget is not on screen")
	boot.mock.fireReaction(reaction, params)
end
function ui.press(btn, params) fire("df_click", btn, params) end
function ui.rpress(btn, params) fire("df_rclick", btn, params) end
function ui.enter(btn, active, params)
	params = params or {}
	params.active = (active ~= false)
	fire("df_hover", btn, params)
end
function ui.click(l, i, params) ui.press(partOf(l, i, "_hit"), params) end
function ui.rclick(l, i, params) ui.rpress(partOf(l, i, "_hit"), params) end
function ui.hover(l, i, active, params) ui.enter(partOf(l, i, "_hit"), active, params) end

-- the list's pinned row ("always show me": a row of its own, outside the container), if built
function ui.pin(l)
	local name = l.panel._df_name .. "Pin"
	for w in pairs(boot.DF.Backend.materialised) do
		if (w._df_name == name) then return w end
	end
end

-- a list's widgets back to the engine. The host has FOUR static scroll containers; a test that
-- builds more lists than that gives the finished ones back.
function ui.dispose(l)
	boot.DF.Backend:Destroy(l.scroll)
	boot.DF.Backend:Destroy(l.panel)
end

return ui
