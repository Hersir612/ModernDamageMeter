-- SPDX-License-Identifier: GPL-3.0-or-later
-- One event crossing a graph boundary must not fold the rest of the raid.
require("tests.boot").load({upto = "Scripts/core/parser.lua"})
local MDM = _G.MDM
local Detail = MDM.FightDetail
local combat = MDM:NewCombat(false)
local detail = Detail.new()
combat.detail = detail
local names = {}
for i = 1, 24 do names[i] = "Raider" .. i end

local function hit(i, second)
	local p = Detail.record(detail, names[i], 1, second, second % 12 + 1, i)
	Detail.recordRage(detail, p, second, second % 101)
end

local function countedHit(second)
	local instructions = 0
	debug.sethook(function() instructions = instructions + 1 end, "", 1)
	hit(1, second)
	debug.sethook()
	return instructions
end

local jitApi = rawget(_G, "jit")
if (jitApi) then jitApi.off() end
local peak = 0
for second = 0, 1801 do
	if (math.abs(second - 900) <= 1 or math.abs(second - 1800) <= 1) then
		peak = math.max(peak, countedHit(second))
	else hit(1, second) end
	for i = 2, #names do hit(i, second) end
end
assert(peak < 2000, "one hit with a rage update at the boundary cost " .. peak .. " instructions")
assert(detail.step == 4 and detail.last == 450)
local function checkRaid(graph)
	for i, name in ipairs(names) do
		local p = graph.players[name]
		local sum = 0
		for _, amounts in pairs(p[1]) do
			for index, value in pairs(amounts) do
				assert(index <= graph.last)
				sum = sum + value
			end
		end
		assert(sum == i * 1802, name .. " lost an amount")
		for index = 0, graph.last do
			local second = math.min(1801, (index + 1) * graph.step - 1)
			assert(p.rage[index] == second % 101, name .. " lost the newest rage sample")
		end
	end
end
-- One player reads the graph immediately, the other players are first read by the packer.
Detail.preparePlayer(detail, detail.players[names[1]])
local restored = MDM.RestoreCombat(MDM.PackCombat(combat))
checkRaid(detail)
checkRaid(restored.detail)

-- A long gap with unfinished rows and a late correction. A missing reading (-1)
-- supersedes a positive value just like an ordinary sample.
local sparse = Detail.new()
local player
for second = 0, 899 do
	player = Detail.record(sparse, "A", 2, second, "Heal", 1)
	Detail.recordRage(sparse, player, second, second % 101)
end
for _, second in ipairs({900, 1800, 7200}) do
	Detail.record(sparse, "A", 2, second, "Heal", 20)
	Detail.recordRage(sparse, player, second, 5)
end
Detail.recordRage(sparse, player, 7201, nil)
Detail.record(sparse, "A", 2, 14, "Heal", 7)
Detail.preparePlayer(sparse, player)
assert(sparse.step == 16 and sparse.last == 450)
assert(player[2].Heal[0] == 23 and player[2].Heal[56] == 24 and player[2].Heal[450] == 20)
assert(player.rage[0] == 15 and player.rage[55] == 895 % 101 and player.rage[450] == -1)
print("  ok   graph folds at 900 and 1800 seconds, peak for one hit and rage update = " .. peak)
