-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/deaths.lua — the deaths the parser reports: the death watch
-- (/mdm watch: deaths counted per name across a session, its data kept by core/savequeue.lua) and
-- the announcement of a death in a fight (the chat and/or the screen, as the options say).

local MDM = _G.MDM

local markDirty = MDM.SaveQueue.markDirty
local nowStamp, spellNameOf = MDM.Resolve.nowStamp, MDM.Resolve.spellNameOf

local function saveWatch() markDirty("watch") end
local function watchStart()
	MDM._watch.active = true
	MDM._watch.since = MDM._watch.since or nowStamp()
	saveWatch()
	chatSay(L.WATCH_STARTED)
end
local function watchStop()
	MDM._watch.active = false
	saveWatch()
	chatSay(L.WATCH_STOPPED)
end
local function watchReset()
	MDM._watch.counts = {}
	MDM._watch.since = MDM._watch.active and nowStamp() or nil
	saveWatch()
	chatSay(L.WATCH_RESET)
end
local function watchShow()
	local w = MDM._watch
	local rows = {}
	local total = 0
	for n, c in pairs(w.counts) do rows[#rows + 1] = {n = n, c = c}; total = total + c end
	if (not w.since and total == 0) then chatSay(L.WATCH_NONE) return end
	table.sort(rows, function(a, b) if (a.c ~= b.c) then return a.c > b.c end return a.n < b.n end)
	chatSay(string.format(w.active and L.WATCH_HEADER or L.WATCH_HEADER_OFF, w.since or "?", total))
	for i, r in ipairs(rows) do chatSay(string.format(L.WATCH_ROW, i, r.n, r.c)) end
end
MDM._watchApi = {start = watchStart, stop = watchStop, reset = watchReset, show = watchShow}
-- parser onDeathEdge: every alive->dead edge of a roster member, in a fight or between two. The
-- count is written with the other marked sections, once nobody is fighting.
local function onDeathEdge(name)
	if (not MDM._watch.active or type(name) ~= "string") then return end
	MDM._watch.counts[name] = (MDM._watch.counts[name] or 0) + 1
	saveWatch()
end

-- parser onDeath: a group member died in a fight. Announced to the chat and/or on screen as the
-- options say (both off by default). The killing blow is the recap's (see killingBlow).
local function onDeath(d)
	if (not (MDM._opt.deathChat or MDM._opt.deathScreen)) then return end
	local text
	if (d.source or d.ability or d.spellId) then
		local ability = d.ability or (d.spellId ~= nil and spellNameOf(d.spellId)) or "?"
		text = string.format(L.DEATH_ANNOUNCE, d.name or "?", ability,
			MDM.FormatNumber(d.amount or 0), d.source or "?")
	else
		text = string.format(L.DEATH_ANNOUNCE_NOSRC, d.name or "?")
	end
	if (MDM._opt.deathChat) then chatSay(text) end
	if (MDM._opt.deathScreen and MDM.alerts) then
		local sc = common.GetPosConverterParams and common.GetPosConverterParams()
		MDM.alerts:Push(text, MDM:GetTime() * 1000, type(sc) == "table" and sc.fullVirtualSizeX or nil)
	end
end

MDM.Deaths = {onDeath = onDeath, onDeathEdge = onDeathEdge}
