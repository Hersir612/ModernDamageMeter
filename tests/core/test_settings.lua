-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: tests/core/test_settings.lua — the options, one list (Scripts/core/settings.lua):
-- the defaults, the load from the main section (a saved false toggle kept, a stepper never saved
-- falls back), the save of every optX key, the options window's rows in the list's order — the
-- order the tests of the whole addon address the rows by. Run from repo root:
--   luajit tests/core/test_settings.lua

dofile("Scripts/Utils.lua")
dofile("Scripts/classes/Core.lua")
dofile("tests/locale_boot.lua")
local MDM = _G.MDM
local marked = {}
MDM.SaveQueue = {markDirty = function(name) marked[name] = true end}   -- what settings.lua takes at load
dofile("Scripts/core/settings.lua")

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-56s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-56s = %s (want %s)", label, tostring(got), tostring(want))) end
end

print("== the defaults ==")
local want = {rank = true, reportN = 5, histMax = 10, persistN = 5, recapSec = 8, deathChat = false, deathScreen = false,
	tipFull = false, menuHover = false, showMe = true, valorSplit = false, tieredRedraw = true, outline = 2}
local n = 0
for k, v in pairs(want) do
	n = n + 1
	eq("default " .. k, MDM._opt[k], v)
end
local seen = 0
for _ in pairs(MDM._opt) do seen = seen + 1 end
eq("no option beyond those", seen, n)

print("== the window's rows: the list, in its order ==")
local order = {"rank", "reportN", "histMax", "persistN", "recapSec", "deathChat", "deathScreen", "tipFull",
	"menuHover", "showMe", "valorSplit", "tieredRedraw", "outline"}
eq("all options", #MDM.OPTIONS, #order)
local got = {}
for i, o in ipairs(MDM.OPTIONS) do got[i] = o.key end
eq("in the order the tests address them by", table.concat(got, ","), table.concat(order, ","))
eq("row 10 is always show me", MDM.OPTIONS[10].key, "showMe")
eq("row 11 is the Valor split", MDM.OPTIONS[11].key, "valorSplit")
eq("row 12 is the tiered redraw", MDM.OPTIONS[12].key, "tieredRedraw")
local controls = MDM.Settings.controls()
eq("a control per option", #controls, #order)
eq("a toggle row", controls[1].key .. "/" .. controls[1].kind .. "/" .. controls[1].label, "rank/toggle/" .. L.OPT_RANK)
eq("a stepper row with its range", controls[3].kind .. " " .. controls[3].min .. ".." .. controls[3].max, "stepper 2..25")
eq("labels in the client's language", controls[11].label, L.OPT_VALOR)
eq("outline selector", controls[13].kind, "select")
eq("zero is a named choice", controls[13].values[0], L.OPT_OUTLINE_NONE)

print("== the load: what was saved, else the default ==")
MDM._cfgMain = {optRank = false, optReportN = 7, optShowMe = false, optTieredRedraw = false, optRecapSec = 12}
MDM.Settings.loadOptions()
eq("a toggle saved off stays off", MDM._opt.rank, false)
eq("...another", MDM._opt.showMe, false)
eq("a stepper saved", MDM._opt.reportN, 7)
eq("...another", MDM._opt.recapSec, 12)
eq("a stepper never saved keeps its default", MDM._opt.histMax, 10)
eq("a toggle never saved keeps its default", MDM._opt.deathChat, false)
eq("thick outline on upgrade", MDM._opt.outline, 2)
for _, bad in ipairs({-1, 3, 0.5, "1", false}) do
	MDM._cfgMain.optOutline = bad
	MDM.Settings.loadOptions()
	eq("invalid outline falls back to thick", MDM._opt.outline, 2)
end
for v = 2, 0, -1 do
	MDM._cfgMain.optOutline = v
	MDM.Settings.loadOptions()
	eq("load outline " .. v, MDM._opt.outline, v)
end

print("== the save: every optX key, the main section marked ==")
MDM._cfgMain = {}
MDM._opt.persistN = 3
MDM.Settings.saveOptions()
local keys = {}
for k in pairs(MDM._cfgMain) do keys[#keys + 1] = k end
table.sort(keys)
eq("the saved keys", table.concat(keys, ","),
	"optDeathChat,optDeathScreen,optHistMax,optMenuHover,optOutline,optPersistN,optRank,optRecapSec,optReportN,optShowMe,optTieredRedraw,optTipFull,optValorSplit")
eq("save no outline", MDM._cfgMain.optOutline, 0)
eq("with the values", MDM._cfgMain.optPersistN .. "/" .. tostring(MDM._cfgMain.optRank), "3/false")
eq("the main section is marked for the quiet write", marked.main, true)

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
