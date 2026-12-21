-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the icon buttons: with the "uiicons" textures available the header and footer
-- buttons are icon squares without captions, the padlock follows the lock state, the breakdown-
-- style marks of the cascade menu replace "[label]" and "label >"; without the textures every
-- caption stays as text (what the other window tests run on). Drawn by the REAL
-- DetailsFramework-Allods on its widget mock (tests/boot.lua, tests/ui.lua).
-- Run from repo root:  luajit tests/window/test_icons.lua

local boot = require("tests.boot")
local ui = require("tests.ui")
local DF = boot.ui()   -- the lib + its widget mock (vendored by scripts/vendor-df.sh)
dofile("Scripts/Utils.lua")
local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile("tests/locale_boot.lua")
dofile("Scripts/window/window.lua")
dofile("Scripts/window/menu.lua")
dofile("Scripts/window/options.lua")

local MDM = _G.MDM
boot.watch(MDM)

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-56s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-56s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- the pictures a widget carries (MDM.IconOn hangs one on a button), in the order they were made
local function pics(w)
	local out = {}
	for _, c in ipairs((w and w._df_children) or {}) do
		if (c._df_frameType == "picture") then out[#out + 1] = c end
	end
	return out
end
local function iconOf(button) local p = pics(button)[1]; return p and p:GetTexture() end
-- the one corner a widget is anchored by (nil when it has none or several: a picture that got two
-- points was stretched across its button — D10 in tests/perf/test_display.lua)
local function cornerOf(w)
	local corner, n = nil, 0
	for k in pairs((w and w._df_points) or {}) do corner, n = k, n + 1 end
	return (n == 1) and corner or nil
end
-- a meter window as Init builds it: placed and opened
local function meterWin(df, name)
	local w = MDM.CreateMeterWindow(df, nil, {name = name, rows = 10, width = 300})
	w.panel:SetPoint("topleft", 40, -220)
	DF.Backend:Open(w.panel)
	return w
end
-- a DF with no pictures (an older lib): what the windows fall back to
local DFnoPic = setmetatable({CreatePicture = false}, {__index = DF})

--------------------------------------------------------------------------------
print("== no textures: captions stay text ==")
MDM.UiIcon = function() return nil end
local plain = meterWin(DF, "P")
eq("the header button has its caption", ui.text(plain.headerBtns.mode), L.HB_MODE)
eq("...and no picture", #pics(plain.headerBtns.mode), 0)
eq("the options button uses the full English caption", ui.text(plain.headerBtns.options), "Options")
plain:Resize(180, 300)
eq("the narrow options button uses the English initial", ui.text(plain.headerBtns.options), "O")
eq("the lock button says Lock", ui.text(plain.lockBtn), L.BTN_LOCK)
plain:SetLockCaption(L.BTN_UNLOCK, true)
eq("...and is re-captioned by text", ui.text(plain.lockBtn), L.BTN_UNLOCK)
ui.dispose(plain)   -- the host has four scroll containers; this test builds five meters

dofile("Scripts/Locales/rus.lua")
local english = L
_G.L = Locales.rus
local russian = meterWin(DF, "RU")
_G.L = english
russian:Resize(340, 300)
eq("the options button uses the full Russian caption", ui.text(russian.headerBtns.options), "Настройки")
russian:Resize(180, 300)
eq("the narrow options button uses the Russian initial", ui.text(russian.headerBtns.options), "Н")
local ruOptions, ruClose = russian:HeaderBox("options"), russian:HeaderBox("close")
eq("Russian captions fit at the minimum width", ruOptions.x + ruOptions.w <= ruClose.x, true)
ui.dispose(russian)

print("== textures but a DF without pictures: still text ==")
MDM.UiIcon = function(name) return "tex:" .. name end
local noPic = meterWin(DFnoPic, "N")
eq("captions stay", ui.text(noPic.headerBtns.close), L.HB_CLOSE)
ui.dispose(noPic)

--------------------------------------------------------------------------------
print("== with textures: icon squares ==")
local win = meterWin(DF, "W")
local HB = win.headerBtns
eq("no caption on a header button", ui.text(HB.mode), "")
eq("mode shows Details' sword", iconOf(HB.mode), "tex:Mode")
eq("segment", iconOf(HB.seg), "tex:Segment")
eq("report", iconOf(HB.report), "tex:Report")
eq("reset", iconOf(HB.reset), "tex:Reset")
eq("options", iconOf(HB.options), "tex:Settings")
eq("the gear uses the centred 16px icon slot", cornerOf(pics(HB.options)[1]) == "center" and ui.width(pics(HB.options)[1]), 16)
eq("close", iconOf(HB.close), "tex:Close")
eq("the icon is centred on its button", cornerOf(pics(HB.mode)[1]), "center")
eq("...16px", ui.width(pics(HB.mode)[1]), 16)
local a, b = win:HeaderBox("mode"), win:HeaderBox("seg")
eq("a header button is a square of the row's height + 2", a.w, a.h + 2)
eq("the squares do not overlap", b.x >= a.x + a.w, true)
local c = win:HeaderBox("close")
eq("close keeps the right edge", c.x + c.w, 300 - 3)
eq("the resize grip is an icon", iconOf(win.resizeGrip), "tex:Grip")
eq("...on a square button", ui.width(win.resizeGrip), ui.height(win.resizeGrip))
eq("the lock starts as an open padlock", iconOf(win.lockBtn), "tex:Unlock")
win:Resize(180, 300)
local gear, close = win:HeaderBox("options"), win:HeaderBox("close")
eq("gear clears close at the minimum width", gear.x + gear.w <= close.x, true)
eq("the narrow strip can still be dragged", ui.shown(win.stripHandle), true)
win:SetLockCaption(L.BTN_UNLOCK, true)
eq("locked: the padlock closes", iconOf(win.lockBtn), "tex:Lock")
eq("...and no text is written on it", ui.text(win.lockBtn), "")
win:SetLockCaption(L.BTN_LOCK, false)
eq("unlocked: it opens again", iconOf(win.lockBtn), "tex:Unlock")

--------------------------------------------------------------------------------
print("== the cascade menu: marks instead of brackets ==")
local items = {
	{label = "Damage", checked = true},
	{label = "Healing", sub = {{label = "HPS"}}},
	{label = "Section", header = true, checked = true},
}
local m = MDM.CreateCascadeMenu(DF, nil, {rows = 5, subRows = 3, delay = function() return false end})
m:Open(items, {x = 10, y = 10, w = 40, h = 20}, {})
local rows = m.levels[1].rows
eq("a checked entry is not bracketed", ui.text(rows[1]), "Damage")
eq("...it shows the tick", ui.shown(rows[1]._check), true)
eq("...and no arrow", ui.shown(rows[1]._arrow), false)
eq("a submenu entry has no '>' in its caption", ui.text(rows[2]), "Healing")
eq("...it shows the arrow", ui.shown(rows[2]._arrow), true)
eq("...and no tick", ui.shown(rows[2]._check), false)
eq("a header line carries neither", ui.shown(rows[3]._check) or ui.shown(rows[3]._arrow), false)
eq("the tick sits at the left edge", cornerOf(rows[1]._check), "left")
eq("the arrow at the right", cornerOf(rows[1]._arrow), "right")

print("== the cascade menu: a display's own icon ==")
local m3 = MDM.CreateCascadeMenu(DF, nil, {rows = 5, subRows = 3, delay = function() return false end})
m3:Open({{label = "DPS", icon = "ModeDps", checked = true}, {label = "Damage", icon = "ModeDamage"}},
	{x = 10, y = 10, w = 40, h = 20}, {})
local r3 = m3.levels[1].rows
eq("the entry shows its icon in the left column", ui.shown(r3[1]._icon) and r3[1]._icon:GetTexture(), "tex:ModeDps")
eq("...so its tick moves to the right column", ui.shown(r3[1]._checkR), true)
eq("...and the left tick stays hidden", ui.shown(r3[1]._check), false)
eq("an unchecked display shows the icon alone", r3[2]._icon:GetTexture() .. "|" .. tostring(ui.shown(r3[2]._checkR)), "tex:ModeDamage|false")
eq("every display has an icon", (function()
	local n, with = 0, 0
	for _, group in pairs(MDM.MODES) do for _, mode in pairs(group) do n = n + 1; if (mode.icon) then with = with + 1 end end end
	return n .. "/" .. with
end)(), "10/10")

--------------------------------------------------------------------------------
print("== hints: an icon button names itself on hover ==")
common.GetPosConverterParams = function() return {realSizeX = 1000, realSizeY = 500, fullVirtualSizeX = 2000, fullVirtualSizeY = 1000} end
-- the hint is one panel and one label for every button, made on the first hover: catch them by name
local made = {}
local DFh = setmetatable({}, {__index = DF})
function DFh.CreatePanel(_, parent, w, h, name) local p = DF:CreatePanel(parent, w, h, name); made[name or "?"] = p; return p end
function DFh.CreateLabel(_, parent, text, name, w, h) local l = DF:CreateLabel(parent, text, name, w, h); made[name or "?"] = l; return l end
local hw = meterWin(DFh, "H")
-- the client knows where a button is on screen (Allods has no cursor position): the real widget's box
local function hoverAt(btn, x1, y1, x2, y2)
	btn:GetReal().GetRealRect = function() return {x1 = x1, y1 = y1, x2 = x2, y2 = y2} end
	ui.enter(btn, true)
end
local function hintAt()
	local pt = ui.point(made.MDMHint, "topleft")
	return pt and pt.x, pt and pt.y
end
hoverAt(hw.headerBtns.seg, 100, 100, 110, 110)
eq("hovering a header icon shows the hint", ui.shown(made.MDMHint), true)
eq("...it says what the text button said", made.MDMHintL:GetText(), L.HB_SEG)
local hx, hy = hintAt()
eq("...at the button's left edge, in placement units", hx, 200)
eq("...just above it", hy, -(200 - 18 - 2))
ui.enter(hw.headerBtns.seg, false)
eq("leaving hides it", ui.shown(made.MDMHint), false)
hoverAt(hw.headerBtns.mode, 100, 2, 110, 12)
hy = select(2, hintAt())
eq("a button at the very top gets its hint below", hy, -(24 + 2))
ui.press(hw.headerBtns.mode)
eq("a click hides the hint (the menu opens there)", ui.shown(made.MDMHint), false)
hoverAt(hw.headerBtns.options, 150, 100, 160, 110)
eq("the gear's hint names the options window", made.MDMHintL:GetText(), L.OPT_TITLE)
hoverAt(hw.lockBtn, 10, 300, 22, 312)
eq("the lock's hint says what a click will do", made.MDMHintL:GetText(), L.BTN_LOCK)
hw:SetLockCaption(L.BTN_UNLOCK, true)
hoverAt(hw.lockBtn, 10, 300, 22, 312)
eq("...and follows the state", made.MDMHintL:GetText(), L.BTN_UNLOCK)
hoverAt(hw.resizeGrip, 280, 300, 292, 312)
eq("the grip has one too", made.MDMHintL:GetText(), L.BTN_SIZE)
hw.resizeGrip:GetReal().GetRealRect = nil
ui.enter(hw.resizeGrip, true)
eq("no on-screen box (headless): nothing to place, no error", true, true)
MDM.HideHint()

MDM.UiIcon = function() return nil end
local plainH = meterWin(DF, "PH")
eq("text buttons carry no hint", plainH.lockBtn:GetScript("OnEnter"), nil)

local mt = MDM.CreateCascadeMenu(DF, nil, {rows = 5, subRows = 3, delay = function() return false end})
mt:Open(items, {x = 10, y = 10, w = 40, h = 20}, {})
eq("without textures the caption says it", ui.text(mt.levels[1].rows[1]) .. "|" .. ui.text(mt.levels[1].rows[2]), "[Damage]|Healing >")

--------------------------------------------------------------------------------
print("== the options window: a toggle is a checkbox ==")
do
	local savedIcon = MDM.UiIcon
	MDM.UiIcon = function(name) return "tex:" .. name end   -- (the hints section above left its own)
	local state = {a = true, n = 5, b = false}
	local sets = {}
	local ow = MDM.CreateOptionsWindow(DF, nil, {name = "O", width = 250,
		controls = {{key = "a", label = "A", kind = "toggle"}, {key = "n", label = "N", kind = "stepper", min = 1, max = 9},
			{key = "b", label = "B", kind = "toggle"}},
		get = function(k) return state[k] end, set = function(k, v) state[k] = v; sets[#sets + 1] = k end})
	DF.Backend:Open(ow.panel)   -- as Init does: on screen, so a click goes through the engine
	local r1, r3 = ow._rows[1], ow._rows[3]
	eq("the hit button spans the row without a caption", ui.text(r1.btn), "")
	eq("...with the box and the tick as its pictures", #pics(r1.btn), 2)
	eq("...the box (LibAce's Tetra theme)", pics(r1.btn)[1]:GetTexture(), "tex:CheckBox")
	eq("...the tick", pics(r1.btn)[2]:GetTexture(), "tex:CheckMark")
	eq("...both at the row's left", tostring(cornerOf(pics(r1.btn)[1])) .. "/" .. tostring(cornerOf(pics(r1.btn)[2])), "left/left")
	eq("the label beside them, the control's name as it is", r1.label:GetText(), "A")
	eq("...placed right of the box", (ui.point(r1.label, cornerOf(r1.label) or "?") or {}).x, 6 + 22)
	ow:Open()
	eq("on: the tick shown", ui.shown(pics(r1.btn)[2]), true)
	eq("off: the tick hidden", ui.shown(pics(r3.btn)[2]), false)
	eq("the box always", ui.shown(pics(r3.btn)[1]), true)
	ui.press(r3.btn)
	eq("a click: the value set", state.b, true)
	eq("...the tick appears", ui.shown(pics(r3.btn)[2]), true)
	eq("...the label unchanged", r3.label:GetText(), "B")
	ui.press(r1.btn)
	eq("a click on a checked one: the tick goes", ui.shown(pics(r1.btn)[2]), false)
	eq("the stepper keeps its icons", iconOf(ow._rows[2].plus) .. "/" .. iconOf(ow._rows[2].minus), "tex:Plus/tex:Minus")
	eq("...and its caption", ow._rows[2].label:GetText(), "N: 5")
	-- the textures missing: the proven "[x] Label" button (what tests/window/test_options.lua runs on)
	MDM.UiIcon = function(name) return (name ~= "CheckMark") and ("tex:" .. name) or nil end
	local plainOw = MDM.CreateOptionsWindow(DF, nil, {name = "O2", width = 250,
		controls = {{key = "a", label = "A", kind = "toggle"}}, get = function(k) return state[k] end})
	eq("no tick texture: the [x] button", ui.text(plainOw._rows[1].btn), "[  ] A")
	eq("...and no pictures on it", #pics(plainOw._rows[1].btn), 0)
	MDM.UiIcon = savedIcon
end

boot.done(checks, fails)
