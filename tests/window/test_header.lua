-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the meter's header buttons and of what their menus hold: the strip sits above
-- the drag handle, the captions shorten when the window is narrow, the handlers reach Init's
-- wiring; the menu lists (window/menus.lua) mark the current view, hold fights by reference and
-- describe them. Captions are read through L after swapping the catalog's entries, so a string
-- left hard-coded in English would fail here. Run from repo root:  luajit tests/window/test_header.lua

local boot = require("tests.boot")
local ui = require("tests.ui")
local DF = boot.ui()   -- the lib + its widget mock (vendored by scripts/vendor-df.sh)
dofile("Scripts/Utils.lua")
local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile(C .. "class_spelldamage.lua")
dofile(C .. "class_spellhealing.lua")
dofile(C .. "container_spells.lua")
dofile(C .. "class_damage.lua")
dofile(C .. "class_heal.lua")
dofile(C .. "class_misc.lua")
dofile(C .. "container_actors.lua")
dofile(C .. "class_combat.lua")
dofile(C .. "merge.lua")
dofile("tests/locale_boot.lua")
dofile("Scripts/core/segments.lua")
-- the catalog's entries, swapped BEFORE the window code reads them
for _, key in ipairs({"HB_MODE", "HB_SEG", "HB_REPORT", "HB_RESET", "HB_MODE_SHORT", "HB_SEG_SHORT", "HB_REPORT_SHORT",
	"HB_RESET_SHORT", "HB_OPTIONS_SHORT", "HB_CLOSE", "OPT_TITLE", "MENU_TOOLS", "MENU_DAMAGE", "RESET_ALL", "RESET_ALL_CONFIRM", "RESET_OVERALL", "RESET_FIGHTS",
	"SEG_CURRENT", "SEG_OVERALL", "SEG_BOSS_MARK", "PREV_ENEMY", "PREV_END", "PREV_MERGED_N", "PREV_LAST_FIGHTS", "MENU_REPORT_TOP"}) do
	local was = Locales.eng[key]
	Locales.eng[key] = "~" .. was
end
dofile("Scripts/window/window.lua")
dofile("Scripts/window/fights.lua")
dofile("Scripts/window/menu.lua")
dofile("Scripts/window/menus.lua")
function chatSay() end   -- Utils.lua's, silenced: what the report channel says through
dofile("Scripts/core/report.lua")

local MDM = _G.MDM
boot.watch(MDM)

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-56s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-56s = %s (want %s)", label, tostring(got), tostring(want))) end
end

--------------------------------------------------------------------------------
print("== the header buttons ==")
local win = MDM.CreateMeterWindow(DF, nil, {name = "W", rows = 10, width = 320})
win.panel:SetPoint("topleft", 40, -220)
DF.Backend:Open(win.panel)   -- on screen: the buttons are pressed through the engine's reactions
local HB = win.headerBtns
eq("six of them", (HB.mode and HB.seg and HB.report and HB.reset and HB.options and HB.close) ~= nil, true)
eq("no Menu button", win.menuBtn, nil)
eq("lock and size stay in the footer", win.lockBtn ~= nil and win.resizeGrip ~= nil, true)
eq("captions come from the locale", ui.text(HB.mode) .. ui.text(HB.seg) .. ui.text(HB.report) .. ui.text(HB.reset),
	L.HB_MODE .. L.HB_SEG .. L.HB_REPORT .. L.HB_RESET)
eq("...the swapped one, not a literal", ui.text(HB.mode):sub(1, 1), "~")
eq("options uses the window title", ui.text(HB.options), L.OPT_TITLE)
-- the strip and the drag handle below it
local strip = win:HeaderBox("mode")
eq("the buttons end where the drag handle starts", strip.y + strip.h <= -ui.point(win.dragHandle, "topleft").y, true)
eq("the rows start below both", win.rowTop, 22 + 18 + 4)
local title = win.titleBackdrop
local titleRect = title:GetReal():GetPlacementPlain()
local dragRect = win.dragHandle:GetReal():GetPlacementPlain()
eq("title backdrop starts with the handle", titleRect.posY, dragRect.posY)
eq("title backdrop covers the handle", titleRect.sizeX == dragRect.sizeX and titleRect.sizeY == dragRect.sizeY, true)
eq("title backdrop starts subdued", title:GetReal()._bg.r, 32 / 255)
ui.enter(win.dragHandle, true)
eq("the handle highlights on hover", title:GetReal()._bg.r, 42 / 255)
win:SetLockCaption(L.BTN_UNLOCK, true)
eq("locking restores the subdued color", title:GetReal()._bg.r, 32 / 255)
ui.enter(win.dragHandle, false)
ui.enter(win.dragHandle, true)
eq("a locked handle stays subdued under the pointer", title:GetReal()._bg.r, 32 / 255)
win:SetLockCaption(L.BTN_LOCK, false)
ui.enter(win.dragHandle, false)
eq("the subdued color returns on leave", title:GetReal()._bg.r, 32 / 255)
-- left to right without overlap; close at the right edge
local order = {"mode", "seg", "report", "reset", "options"}
local okFlow = true
for i = 2, #order do
	local a, b = win:HeaderBox(order[i - 1]), win:HeaderBox(order[i])
	if (b.x < a.x + a.w) then okFlow = false end
end
eq("laid out left to right without overlap", okFlow, true)
eq("close is anchored to the right edge", ui.point(HB.close, "topright") ~= nil, true)
local closeBox = win:HeaderBox("close")
eq("...and its box says where that is", closeBox.x + closeBox.w, 320 - 3)
eq("at this width nothing overlaps the close button", win:HeaderBox("options").x + win:HeaderBox("options").w <= closeBox.x, true)

print("== the free stretch of the strip drags the window ==")
local sh = win.stripHandle
eq("a second handle exists", sh ~= nil and ui.shown(sh), true)
eq("it starts after options", ui.point(sh, "topleft").x >= win:HeaderBox("options").x + win:HeaderBox("options").w, true)
eq("...and ends before the close button", ui.point(sh, "topleft").x + ui.width(sh) <= closeBox.x, true)
eq("it is as tall as the buttons, in their row", ui.height(sh) == strip.h and -ui.point(sh, "topleft").y, strip.y)
eq("it does not reach down into the header's own handle", strip.y + ui.height(sh) <= -ui.point(win.dragHandle, "topleft").y, true)
local wideW = ui.width(sh)
win:Resize(420, 300)
eq("a wider window: a longer handle", ui.width(sh), wideW + 100)

print("== a narrow window: one letter each ==")
win:Resize(180, 300)
eq("the title backdrop follows the narrow window", title:GetReal():GetPlacementPlain().sizeX, 180)
eq("short captions", ui.text(HB.mode) .. ui.text(HB.seg) .. ui.text(HB.report) .. ui.text(HB.reset),
	L.HB_MODE_SHORT .. L.HB_SEG_SHORT .. L.HB_REPORT_SHORT .. L.HB_RESET_SHORT)
eq("short options caption", ui.text(HB.options), L.HB_OPTIONS_SHORT)
eq("the buttons shrink with them", ui.width(HB.mode) < strip.w, true)
closeBox = win:HeaderBox("close")
eq("still no overlap with close at the minimum width", win:HeaderBox("options").x + win:HeaderBox("options").w <= closeBox.x, true)
eq("the close box follows the width", closeBox.x + closeBox.w, 180 - 3)
eq("the handle still fits beside the short captions", ui.shown(sh) and ui.point(sh, "topleft").x + ui.width(sh) <= closeBox.x, true)
win:Resize(320, 300)
eq("wide again: the words are back", ui.text(HB.mode), L.HB_MODE)
eq("wide again: full options caption", ui.text(HB.options), L.OPT_TITLE)
eq("...and the boxes", win:HeaderBox("mode").w, strip.w)

print("== the handlers ==")
local got = {}
win:SetHeaderHandler("mode", function(btn, params) got.click = (btn == HB.mode) and params.kbFlags end)
win:SetHeaderRightHandler("seg", function(btn) got.right = (btn == HB.seg) end)
win:SetHeaderHover(function(key, btn, active) got.hover = key .. tostring(active) .. tostring(btn == HB.report) end)
ui.press(HB.mode, {kbFlags = 1})
eq("left click, with its params", got.click, 1)
ui.rpress(HB.seg)
eq("right click", got.right, true)
ui.enter(HB.report, true)
eq("hover enter", got.hover, "reporttruetrue")
ui.enter(HB.report, false)
eq("hover leave", got.hover, "reportfalsetrue")
ui.press(HB.reset)
eq("a button nobody wired does nothing", true, true)

--------------------------------------------------------------------------------
-- the menus
--------------------------------------------------------------------------------
local segs = MDM.NewSegmentManager({maxSegments = 5})
local function fight(name, dmg, boss, wallEnd)
	local c = segs:StartSegment()
	c:SetStartTime(0); c:SetEndTime(60)
	c.totals[1], c.totals[2] = dmg, dmg / 10
	c.contra, c.isBoss, c.wallEnd = name, boss, wallEnd
	local a = c:DamageContainer():GetOrCreateActor(1, "Hero", nil, true)
	a.total = dmg
	segs:MergeIntoOverall(c)
	return c
end
local f1 = fight("Wolf", 6000, false, "08.10 21:40")
local f2 = fight("Dragon", 120000, true, nil)
local cur = fight("Rat", 300, false, "08.10 21:50")   -- f1, f2 are history now; this one is current
eq("the fixture: two fights back, one current", segs:GetSegment(2) == f1 and segs:GetSegment(1) == f2 and segs:GetCurrent(), cur)

local view = {attr = MDM.attributes.damage, sub = 2}
local sel = {kind = "current", combat = nil}
local last = {}
local done = {}
local closed = 0
local actions = {
	setMode = function(a, s) done[#done + 1] = "mode " .. a .. "/" .. s end,
	selectSegment = function(kind, c) done[#done + 1] = "seg " .. kind .. " " .. tostring(c and c.contra) end,
	report = function(n) done[#done + 1] = "report " .. n end,
	reset = function(what) done[#done + 1] = "reset " .. what end,
	toggleFights = function(v) done[#done + 1] = "fights " .. v end,
	watchToggle = function() done[#done + 1] = "watch" end,
	watchShow = function() done[#done + 1] = "watchshow" end,
}
local watch = false
local menus = MDM.BuildHeaderMenus({
	actions = actions,
	view = function() return view.attr, view.sub end,
	selection = function() return sel.kind, sel.combat end,
	segments = function() return segs end,
	lastSub = function(a) return last[a] end,
	watchActive = function() return watch end,
	reportN = function() return 7 end,
	closeMenu = function() closed = closed + 1 end,
})
local function find(items, text)
	for i, it in ipairs(items) do
		if (it.label and it.label:find(text, 1, true)) then return it, i end
	end
	return nil
end
local function subOf(it) return (type(it.sub) == "function") and it.sub() or it.sub end

print("== the mode menu ==")
local mode = menus.mode()
local dmg = find(mode, L.MENU_DAMAGE)
eq("the damage group is marked (the view is DPS)", dmg.checked, true)
eq("...under its locale name", dmg.label, L.MENU_DAMAGE)
eq("its sub-displays: all of MODES[1]", #subOf(dmg), #MDM.MODES[1])
eq("DPS is the marked one", subOf(dmg)[2].checked and not subOf(dmg)[1].checked, true)
subOf(dmg)[3].onClick()
eq("a sub-display sets the mode", done[#done], "mode 1/3")
dmg.onClick()
eq("the group with no history goes to its first", done[#done], "mode 1/1")
last[1] = 4
find(menus.mode(), L.MENU_DAMAGE).onClick()
eq("...and to the one it was last shown in", done[#done], "mode 1/4")
local misc = mode[3]
eq("misc holds Deaths, whose sub is 5", #subOf(misc) == 1 and subOf(misc)[1].label, MDM.MODES[4][5].name)
misc.onClick()
eq("a click on misc goes there", done[#done], "mode 4/5")
local tools = find(mode, L.MENU_TOOLS)
eq("the tools are a submenu, not an entry", tools.onClick, nil)
eq("the tools list both journals, comparison and the two death watch actions", #subOf(tools), 5)
find(subOf(tools), L.FIGHTS_DEATHS_MENU).onClick()
eq("the death journal opens from the tools", done[#done], "fights deathlog")
eq("the death watch offers to start", subOf(tools)[3].label, L.MENU_WATCH_START)
watch = true
eq("...or to stop, when it runs", subOf(find(menus.mode(), L.MENU_TOOLS))[3].label, L.MENU_WATCH_STOP)
eq("options is outside the tools submenu", find(subOf(tools), L.OPT_TITLE), nil)

print("== the segment menu ==")
local seg = menus.segment()
eq("current, two fights, a gap, overall", #seg, 5)
eq("current is marked", seg[1].checked and seg[1].label, L.SEG_CURRENT)
eq("the newest fight first", seg[2].label:find("Dragon", 1, true) ~= nil, true)
eq("a boss fight is marked as one", seg[2].label:sub(1, #L.SEG_BOSS_MARK), L.SEG_BOSS_MARK)
eq("...a plain one is not", seg[3].label:sub(1, #L.SEG_BOSS_MARK) ~= L.SEG_BOSS_MARK, true)
eq("the gap", seg[4].divider, true)
eq("overall last", seg[5].label, L.SEG_OVERALL)
seg[3].onClick()
eq("a row picks the fight itself", done[#done], "seg fight Wolf")
sel.kind, sel.combat = "fight", f1
seg = menus.segment()
eq("the pinned fight is the marked one", seg[3].checked and not seg[2].checked and not seg[1].checked, true)
-- the history shifts under an open menu: the row still means the same fight
local stale = menus.segment()
fight("Bear", 10, false, nil)
stale[3].onClick()
eq("a row of a menu built before a pull still picks its fight", done[#done], "seg fight Wolf")
eq("...which is now further back", segs:GetSegment(3), f1)
eq("the rebuilt menu marks it where it is", menus.segment()[4].checked, true)
-- the previews
local p = subOf(stale[3])
local function has(lines, text)
	for _, l in ipairs(lines) do if (l.label:find(text, 1, true)) then return true end end
	return false
end
eq("a preview is plain lines", p[1].text, true)
eq("the enemy", has(p, string.format(L.PREV_ENEMY, "Wolf")), true)
eq("the damage", has(p, MDM.FormatNumber(6000)), true)
eq("when it ended", has(p, string.format(L.PREV_END, "08.10 21:40")), true)
eq("a fight saved without a clock: no such line", has(subOf(stale[2]), L.PREV_END:gsub("%%s", "")), false)
eq("a preview row carries no arrow mark", stale[2].preview, true)
local op = subOf(seg[5])
eq("the overall: how many fights — read when the cursor gets there, not when the menu opened", has(op, string.format(L.PREV_MERGED_N, 4)), true)
eq("...and whom the last ones were against", has(op, "Bear") and has(op, "Dragon") and has(op, L.PREV_LAST_FIGHTS), true)
for i = 1, 6 do fight("Mob" .. i, 1, false, nil) end
eq("it remembers only the last few", #segs:GetOverall().mergedNames, MDM.OVERALL_NAMES_MAX)
eq("...newest first", segs:GetOverall().mergedNames[1], "Mob6")
-- nothing yet
local empty = MDM.BuildHeaderMenus({actions = actions, view = function() return 1, 1 end,
	selection = function() return "current", nil end, segments = function() return MDM.NewSegmentManager() end,
	lastSub = function() return nil end, watchActive = function() return false end, reportN = function() return 5 end,
	closeMenu = function() end})
local es = empty.segment()
eq("no fights at all: current, a gap, overall", #es, 3)
eq("...with nothing to say about either", es[1].sub == nil and es[3].sub, nil)

print("== the report and reset menus ==")
local rep = menus.report()
eq("the options' size first, then the usual ones", #rep, 4)
eq("...by its locale format", rep[1].label, string.format(L.MENU_REPORT_TOP, 7))
rep[1].onClick()
eq("reports that many", done[#done], "report 7")
eq("one channel: a size is an entry, nothing under it", rep[1].sub, nil)
-- a second channel appears (what /mdm probe chat is looking for)
MDM.ReportChannels[2] = {key = "group", label = "~group", available = function() return true end, send = function() end}
rep = menus.report()
eq("two channels: each size opens them", #rep[1].sub, 2)
eq("...by their labels", rep[1].sub[1].label .. rep[1].sub[2].label, L.REPORT_SELF .. "~group")
actions.report = function(size, key) done[#done + 1] = "report " .. size .. " " .. tostring(key) end
rep[2].sub[2].onClick()
eq("a channel entry reports that size there", done[#done], "report 3 group")
MDM.ReportChannels[2].available = function() return false end
eq("a channel that is not available now is not offered", menus.report()[1].sub, nil)
MDM.ReportChannels[2] = nil
local rst = menus.reset()
find(rst, L.RESET_OVERALL).onClick()
eq("reset the overall", done[#done], "reset overall")
find(rst, L.RESET_FIGHTS).onClick()
eq("remove the fights", done[#done], "reset fights")
local all = find(rst, L.RESET_ALL)
eq("reset everything stays open on a click", all.keepOpen, true)
local n = #done
all.onClick(all)
eq("the first click resets nothing", #done, n)
eq("...and asks in the row", all.label, L.RESET_ALL_CONFIRM)
all.onClick(all)
eq("the second does", done[#done], "reset all")
eq("...and closes the menu itself", closed, 1)
eq("a menu built anew asks anew", find(menus.reset(), L.RESET_ALL) ~= nil, true)

boot.done(checks, fails)
