-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/report.lua
-- The report (Details! report window, without the window): what is said, and where to. The lines
-- are built here from the same entries the meter draws; a channel is one entry of
-- MDM.ReportChannels — {key, label, available(), send(line)}.
--
-- There is ONE channel today, the player's own chat. The addon API has no call that says something
-- to the group (userMods.SendSelfChatMessage is not relayed); what the live client offers is being
-- asked by `/mdm probe chat`. A channel found there is one more entry in the table — the menu lists
-- whatever is available, and nothing else has to change.

local MDM = _G.MDM

---@type {key: string, label: string, available: (fun(): boolean), send: fun(line: string)}[]
MDM.ReportChannels = {
	{key = "self", label = L.REPORT_SELF, available = function() return true end, send = function(line) chatSay(line) end},
}

function MDM.ReportChannel(key)
	for _, ch in ipairs(MDM.ReportChannels) do
		if (ch.key == key) then return ch end
	end
	return nil
end
-- the channels a report can go to right now, in the table's order
function MDM.AvailableReportChannels()
	local out = {}
	for _, ch in ipairs(MDM.ReportChannels) do
		if (ch.available()) then out[#out + 1] = ch end
	end
	return out
end

-- the meter's current view as lines: a title (mode / segment (time) - total), then the top n rows
function MDM.BuildMeterReport(combat, attr, sub, n, segmentLabel)
	n = math.max(1, math.min(math.floor(tonumber(n) or 5), MDM.REPORT_MAX))
	local entries, raidTotal, mode, combatTime = MDM.BuildMeterEntries(combat, attr, sub, nil, n)
	local mm, ss = math.floor(combatTime / 60), math.floor(combatTime % 60)
	local lines = {string.format("%s / %s (%02d:%02d) - %s", mode.name, segmentLabel or "?", mm, ss, MDM.FormatNumber(raidTotal))}
	for i = 1, math.min(n, #entries) do
		lines[#lines + 1] = string.format("%d. %s  %s", i, entries[i].name, entries[i].right)
	end
	return lines
end
MDM.REPORT_MAX = 10

-- say the lines on a channel (the player's own chat when the key is unknown or unavailable)
function MDM.SendReport(lines, key)
	local ch = MDM.ReportChannel(key)
	if (not (ch and ch.available())) then ch = MDM.ReportChannels[1] end
	for _, line in ipairs(lines) do ch.send(line) end
	return ch.key
end
