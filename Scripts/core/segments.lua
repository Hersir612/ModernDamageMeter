-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/segments.lua
-- Segment manager — the meter's multi-fight model (Details! container_segments / UM
-- current+previous+total). Holds the in-progress `current` combat and a capped history of
-- finished fights (most-recent-first). The parser rotates segments on each fight start; the
-- window is segment-agnostic (shows whatever combat it's given via SetCombat).
-- The overall/cumulative segment lives here too (lazy; classes/merge.lua sums fights in);
-- persistence of history+overall across reloads is core/persist.lua.

local MDM = _G.MDM

MDM.OVERALL_NAMES_MAX = 5   -- the overall remembers whom its last few fights were against

function MDM.NewSegmentManager(opts)
	opts = opts or {}
	local mgr = {
		current = nil,
		segments = {},                       -- finished fights, most-recent-first
		overall = nil,                       -- cumulative across all fights (lazy)
		maxSegments = opts.maxSegments or 10,
	}

	-- Rotate: push the finished `current` into history (if any), open a fresh `current`.
	-- Called by the parser at the start of each fight.
	function mgr:StartSegment()
		if (self.current) then
			table.insert(self.segments, 1, self.current)
			while (#self.segments > self.maxSegments) do
				table.remove(self.segments)
			end
		end
		self.current = MDM:NewCombat(false)
		return self.current
	end

	function mgr:GetCurrent() return self.current end

	---@param index number 0 = current, 1..N = previous fights (1 = most recent)
	function mgr:GetSegment(index)
		if (index == 0) then return self.current end
		return self.segments[index]
	end

	function mgr:GetSegments() return self.segments end
	function mgr:GetSegmentCount() return #self.segments end

	-- merge a finished fight into the cumulative overall (created lazily); nameOf: the spell-name
	-- resolver (see combatClass:Merge)
	function mgr:MergeIntoOverall(combat, nameOf)
		local overall = self.overall
		if (not overall) then overall = MDM:NewCombat(false); self.overall = overall end
		-- см. docs/lua-exceptions.md#3
		---@diagnostic disable-next-line: undefined-field
		overall:Merge(combat, nameOf)
		overall.rev = (overall.rev or 0) + 1   -- a window on the overall redraws for this (not packed: PackCombat copies named fields)
		-- what it is made of, for the segment menu: how many fights, and whom the last few were against
		overall.mergedN = (overall.mergedN or 0) + 1
		local names = overall.mergedNames or {}
		overall.mergedNames = names
		table.insert(names, 1, combat.contra or "?")
		while (#names > MDM.OVERALL_NAMES_MAX) do table.remove(names) end
		return overall
	end
	function mgr:GetOverall() return self.overall end

	-- the two partial resets: the finished fights without the overall (a fight still being collected
	-- stays as the current one), and the overall without the fights
	function mgr:ClearFights(keepCurrent)
		self.segments = {}
		if (not keepCurrent) then self.current = nil end
	end
	function mgr:ClearOverall() self.overall = nil end

	return mgr
end
