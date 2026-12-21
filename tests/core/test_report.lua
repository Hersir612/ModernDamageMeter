-- SPDX-License-Identifier: GPL-3.0-or-later
-- The report: the lines it builds from the meter's view, and the channel table it goes out by.
-- Run from repo root:  luajit tests/core/test_report.lua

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
dofile("tests/locale_boot.lua")
dofile("Scripts/window/window.lua")
local said = {}
function chatSay(text) said[#said + 1] = text end   -- Utils.lua's global
Locales.eng.REPORT_SELF = "~self"
dofile("Scripts/core/report.lua")

local MDM = _G.MDM
MDM.GetOrderNumber = function() return 0 end

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-52s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-52s = %s (want %s)", label, tostring(got), tostring(want))) end
end

local combat = MDM:NewCombat(false)
combat:SetStartTime(0)
for i = 1, 12 do
	local a = combat:DamageContainer():GetOrCreateActor(100 + i, "Raider" .. i, nil, true)
	a.total = (13 - i) * 1000
	a.grupo = true
	a.start_time, a.end_time = 0, 65
	combat.totals[1] = combat.totals[1] + a.total
end
combat:SetEndTime(65)

print("== the lines ==")
local lines = MDM.BuildMeterReport(combat, MDM.attributes.damage, 1, 3, "Fight -1: Boss")
eq("a title and three rows", #lines, 4)
eq("the title: mode / segment (time) - total", lines[1], MDM.MODES[1][1].name .. " / Fight -1: Boss (01:05) - " .. MDM.FormatNumber(78000))
eq("the first row is the top one", lines[2]:find("1. Raider1 ", 1, true) ~= nil, true)
eq("...with its value as the meter shows it", lines[2]:find(MDM.FormatNumber(12000), 1, true) ~= nil, true)
eq("the last row is the third", lines[4]:find("3. Raider3", 1, true) ~= nil, true)
eq("no more than the cap", #MDM.BuildMeterReport(combat, 1, 1, 99, "x"), 1 + MDM.REPORT_MAX)
eq("at least one", #MDM.BuildMeterReport(combat, 1, 1, 0, "x"), 2)
eq("a size that is not a number: the default", #MDM.BuildMeterReport(combat, 1, 1, nil, "x"), 6)
eq("fewer rows than asked: what there is", #MDM.BuildMeterReport(MDM:NewCombat(false), 1, 1, 5, "x"), 1)

print("== the channels ==")
eq("one channel today", #MDM.ReportChannels, 1)
eq("...the player's own chat, named by the locale", MDM.ReportChannels[1].label, L.REPORT_SELF)
eq("...which is the swapped entry", MDM.ReportChannels[1].label, "~self")
eq("sent to it by key", MDM.SendReport(lines, "self"), "self")
eq("every line said", #said, 4)
eq("in order", said[1] == lines[1] and said[4], lines[4])
said = {}
eq("an unknown channel falls back to it", MDM.SendReport({"a"}, "raid"), "self")
eq("...and still says the line", said[1], "a")
local group = {}
MDM.ReportChannels[2] = {key = "group", label = "Group", available = function() return group.on end,
	send = function(line) group[#group + 1] = line end}
eq("a channel that is not available is not listed", #MDM.AvailableReportChannels(), 1)
eq("...and a report to it goes to the player's chat", MDM.SendReport({"b"}, "group"), "self")
group.on = true
eq("available: listed", #MDM.AvailableReportChannels(), 2)
eq("...and used", MDM.SendReport({"c", "d"}, "group") == "group" and group[2], "d")
eq("no key at all: the first channel", MDM.SendReport({"e"}, nil), "self")

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
