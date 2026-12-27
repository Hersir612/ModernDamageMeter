-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/commands.lua — /mdm: the slash command (a mode by name, the
-- fight to show, the actions, the probes) and /mdm perf.

local MDM = _G.MDM

local addonName = MDM.SaveQueue.addonName
local Perf, Probes = MDM.Perf, MDM.Probes
local perfOut = Perf.out
local startProbe, startProbeKeys, startProbeChat = Probes.start, Probes.keys, Probes.chat
local startProbeValor = Probes.valor

-- /mdm perf [on|off|mem|size]
local function perfCommand(what)
	if (what == "mem") then
		-- the display's footprint: the wrappers that own an engine widget (the lib's leak gauge)
		-- and the Lua heap. Read it, drag the resize grip for ten seconds, read it again: both
		-- must come back to where they were. (Whether the client's Lua exposes collectgarbage is
		-- one of the things this line finds out.)
		local lib = LibStub("DetailsFramework-Allods", true)
		local held = (lib and lib.Backend and lib.Backend.MaterialisedCount) and lib.Backend:MaterialisedCount() or -1
		local gc = rawget(_G, "collectgarbage")
		local kb = gc and math.floor(gc("count")) or -1
		perfOut(string.format("mem: %d widgets held, Lua heap %d KB", held, kb))
		return
	end
	if (what == "size") then
		-- What this character's sections weigh in the config file. The file itself holds every
		-- character's, and the client rewrites all of it after each section write — so this is
		-- the number to keep small, and the one to compare before and after an evening.
		local names = {"", "_bosses", "_watch", "_overall", "_fights"}
		for slot = 1, MDM.FIGHT_SLOTS do names[#names + 1] = "_fight" .. slot end
		local total, parts = 0, {}
		for _, suffix in ipairs(names) do
			local bytes = MDM.CfgBytes(userMods.GetAvatarConfigSection(addonName() .. suffix))
			if (bytes > 0) then
				total = total + bytes
				parts[#parts + 1] = string.format("%s %d", (suffix == "") and "main" or suffix:sub(2), bytes)
			end
		end
		perfOut(string.format("size: %d bytes in %d sections [%s]", total, #parts, table.concat(parts, ", ")))
		return
	end
	local wasOn = Perf.on
	if (what == "on") then Perf.on = true elseif (what == "off") then Perf.on = false else Perf.on = not Perf.on end
	if (MDM.parser and wasOn ~= Perf.on) then
		MDM.parser.traffic = Perf.on and {hits = 0, peak = 0, shares = 0} or nil
	end
	perfOut(Perf.on and "on: every fight's end prints its cost" or "off")
end

-- /mdm <cmd> -> window mode (attribute, sub-attribute). See window.lua MODES.
local SLASH_MODES = {
	damage = {1, 1}, dmg = {1, 1}, dps = {1, 2}, dtaken = {1, 3}, taken = {1, 3},
	ff = {1, 4}, friendlyfire = {1, 4},
	heal = {2, 1}, hps = {2, 2}, overheal = {2, 3}, oheal = {2, 3},
	htaken = {2, 4}, absorb = {1, 5}, absorbs = {1, 5}, shield = {1, 5}, shields = {1, 5},
	deaths = {4, 5}, death = {4, 5},
}

function ModernDamageMeter_OnSlash(params)
	if (not (params and params.text)) then return end
	local text = FromWS(params.text)
	local cmd, arg, arg2, arg3 = text:match("^/?(%S+)%s*(%S*)%s*(%S*)%s*(%S*)")
	if (cmd ~= "mdm") then return end
	local m = SLASH_MODES[arg]
	local act = MDM.Actions
	if (m) then
		act.setMode(m[1], m[2])
	elseif (arg == "report") then
		act.report(tonumber(arg2))
		return   -- a report is not a view change: no "mode:" echo
	elseif (arg == "probe") then
		if (arg2 == "keys") then startProbeKeys()
		elseif (arg2 == "chat") then startProbeChat(arg3)
		elseif (arg2 == "valor") then startProbeValor(arg3)
		elseif (arg2 == "rage") then Probes.rage(arg3)
		else startProbe(arg2) end
		return
	elseif (arg == "perf") then
		perfCommand(arg2)
		return
	elseif (arg == "bosses" or arg == "compare" or arg == "deathlog") then
		act.toggleFights(arg)
		return
	elseif (arg == "watch") then
		-- the death watch: /mdm watch [start|stop|reset] (no argument = print it)
		local api = MDM._watchApi
		local fn = (arg2 == "start" and api.start) or (arg2 == "stop" and api.stop)
			or (arg2 == "reset" and api.reset) or api.show
		fn()
		return
	elseif (arg == "show" or arg == "hide" or arg == "toggle" or arg == "me") then
		act[arg]()
		return
	elseif (arg == "reset") then
		act.reset(arg2)   -- all | overall | fights; bare, it only says so: nothing here asks twice
		return
	elseif (arg == "options" or arg == "config") then
		act.toggleOptions()
		return
	elseif (arg == "overall") then
		act.selectSegment("overall")
	elseif (arg == "current") then
		act.selectSegment("current")
	elseif (arg == "prev") then   -- older fight
		act.step(1)
	elseif (arg == "next") then   -- newer fight
		act.step(-1)
	end
	chatSay("mode: " .. (arg ~= "" and arg or L.CHAT_USAGE))
end
