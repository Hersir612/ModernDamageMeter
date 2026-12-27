-- SPDX-License-Identifier: GPL-3.0-or-later
local MDM = _G.MDM
local floor = math.floor
local MAX_BUCKETS = 900

local Detail = {}
MDM.FightDetail = Detail

function Detail.new()
	return {step = 1, last = 0, players = {}}
end

function Detail.player(detail, name)
	local p = detail.players[name]
	if (not p) then
		p = {}
		detail.players[name] = p
	end
	return p
end

-- One sparse array per spell keeps an active raid from allocating tables every second.
function Detail.foldAmounts(amounts, factor)
	if (factor == 1) then return amounts end
	local folded = {}
	for index, amount in pairs(amounts) do
		local dest = floor(index / factor)
		folded[dest] = (folded[dest] or 0) + amount
	end
	return folded
end

function Detail.foldRage(series, factor)
	if (not series or factor == 1) then return series end
	local folded, newest = {}, {}
	for index, value in pairs(series) do
		local dest = floor(index / factor)
		if (not newest[dest] or index > newest[dest]) then
			newest[dest], folded[dest] = index, value
		end
	end
	return folded
end

function Detail.factor(last, limit)
	local factor = 1
	while (last >= limit * factor) do factor = factor * 2 end
	return factor
end

local function bucketAt(detail, second)
	local index = floor(second / detail.step)
	if (index >= MAX_BUCKETS) then
		local factor = Detail.factor(index, MAX_BUCKETS)
		-- Change the clock immediately. Each spell folds its own closed buckets
		-- when next used, so one hit never has to convert an entire raid.
		detail._rows = detail._rows or {base = detail.step}
		detail.step = detail.step * factor
		detail.last = floor(detail.last / factor)
		index = floor(index / factor)
	end
	if (index > detail.last) then detail.last = index end
	return index
end

-- The old row is immutable. New events go into a fresh row at the new step,
-- then transfer at most this many entries from its predecessor. If a second
-- boundary passes before a transfer completes, follow the remaining cursor
-- after the newer row. A long jump can skip several steps in a single pass.
local FOLD_BATCH = 16
local function alignRow(detail, series, key, limit, rage)
	local rows, step = detail._rows, detail.step
	local row = series[key]
	local state = row and rows[row]
	if (not state or state.step ~= step) then
		state = {step = step, older = row, latest = rage and {}}
		row = {}
		series[key], rows[row] = row, state
	end
	while (state.older and limit > 0) do
		local older = state.older
		local previous = rows[older]
		local factor = step / (previous and previous.step or rows.base)
		while (limit > 0) do
			local index, value = next(older, state.cursor)
			if (index == nil) then
				rows[older] = nil
				state.older = previous and previous.older
				state.cursor = previous and previous.cursor
				break
			end
			state.cursor, limit = index, limit - 1
			local to = floor(index / factor)
			if (not rage) then
				row[to] = (row[to] or 0) + value
			else
				-- Preserve sample time even if a partially folded row crosses
				-- another boundary before its remaining samples arrive.
				local at = previous and previous.latest[index] or index * rows.base
				if (not state.latest[to] or at > state.latest[to]) then
					row[to], state.latest[to] = value, at
				end
			end
		end
	end
	return row, state
end

-- Only the inspected player needs all spells now. Packing calls this for
-- one player at a time as part of its existing incremental save.
function Detail.preparePlayer(detail, p)
	if (not detail._rows or p._readyStep == detail.step) then return end
	for attr = 1, 2 do
		local series = p[attr]
		if (series) then
			for spell in pairs(series) do alignRow(detail, series, spell, math.huge) end
		end
	end
	if (p.rage) then alignRow(detail, p, "rage", math.huge, true) end
	p._readyStep = detail.step
end

function Detail.markTime(detail, second)
	bucketAt(detail, second)
end

function Detail.record(detail, name, attr, second, spell, amount)
	local index = second
	if (detail.step ~= 1) then index = floor(second / detail.step) end
	if (index >= MAX_BUCKETS) then index = bucketAt(detail, second)
	elseif (index > detail.last) then detail.last = index end
	local p = detail.players[name]
	if (not p) then p = {}; detail.players[name] = p end
	local series = p[attr]
	if (not series) then series = {}; p[attr] = series end
	local amounts
	if (detail._rows) then amounts = alignRow(detail, series, spell, FOLD_BATCH)
	else
		amounts = series[spell]
		if (not amounts) then amounts = {}; series[spell] = amounts end
	end
	amounts[index] = (amounts[index] or 0) + amount
	local graph = detail._graph
	if (graph and graph.series == series and graph.step == detail.step) then
		graph.sums[index] = (graph.sums[index] or 0) + amount
		if (index < graph.firstDirty) then graph.firstDirty = index end
	end
	return p
end

-- Only the displayed series needs a cumulative total. A new hit normally
-- changes just the last bucket. An earlier correction invalidates the suffix.
-- Columns can then move with the fight's length without rescanning the spells.
function Detail.graphTotals(detail, series)
	local graph = detail._graph
	if (not graph or graph.series ~= series or graph.step ~= detail.step) then
		local sums = {}
		for _, amounts in pairs(series) do
			for index, value in pairs(amounts) do sums[index] = (sums[index] or 0) + value end
		end
		graph = {series = series, step = detail.step, sums = sums, prefix = {[0] = 0}, firstDirty = 0}
		detail._graph = graph
	end
	local prefix = graph.prefix
	for index = graph.firstDirty, detail.last do
		prefix[index + 1] = prefix[index] + (graph.sums[index] or 0)
	end
	graph.firstDirty = detail.last + 1
	return graph
end

function Detail.recordRage(detail, p, second, value)
	local index = floor(second / detail.step)
	if (detail._rows) then
		local _, state = alignRow(detail, p, "rage", FOLD_BATCH, true)
		if (state.latest[index] and state.latest[index] > second) then return end
		state.latest[index] = second
	elseif (not p.rage) then p.rage = {} end
	p.rage[index] = value or -1
end

-- Locate the first span whose end is at least the supplied coordinate. Both saved
-- inclusive seconds and live half-open milliseconds use pairs in chronological order.
local function spanAt(spans, at)
	local lo, hi = 1, #spans / 2 + 1
	while (lo < hi) do
		local mid = floor((lo + hi) / 2)
		if (spans[mid * 2] < at) then lo = mid + 1 else hi = mid end
	end
	return lo * 2 - 1
end

-- Insert a half-open interval and return the duration added to the union. Normal
-- chronological closures touch only the tail. Earlier overlapping instances use search.
function Detail.addSpan(spans, first, last)
	local n = #spans
	if (n == 0 or first > spans[n]) then
		spans[n + 1], spans[n + 2] = first, last
		return last - first
	end
	if (first >= spans[n - 1]) then
		local previous = spans[n]
		if (last <= previous) then return 0 end
		spans[n] = last
		return last - previous
	end
	local pos = spanAt(spans, first)
	local stop = pos
	local replaced = 0
	while (stop <= n and spans[stop] <= last) do
		replaced = replaced + spans[stop + 1] - spans[stop]
		first, last = math.min(first, spans[stop]), math.max(last, spans[stop + 1])
		stop = stop + 2
	end
	if (stop == pos) then
		table.insert(spans, pos, first)
		table.insert(spans, pos + 1, last)
		return last - first
	end
	spans[pos], spans[pos + 1] = first, last
	local write = pos + 2
	if (write ~= stop) then
		for i = stop, n do spans[write] = spans[i]; write = write + 1 end
		for i = write, n do spans[i] = nil end
	end
	return last - first - replaced
end

function Detail.durationAfter(spans, first)
	local ms = 0
	for i = spanAt(spans, first + 1), #spans, 2 do
		ms = ms + spans[i + 1] - math.max(first, spans[i])
	end
	return ms
end

-- At the end of a fight, trim intervals to the last combat event and derive the
-- inclusive seconds that the graph already stores in saved fights.
function Detail.finishSpans(spans, bound)
	local seconds, ms = {}, 0
	for i = 1, #spans, 2 do
		local first, last = spans[i], math.min(spans[i + 1], bound)
		if (last <= first) then break end
		ms = ms + last - first
		local a, b = floor(first / 1000), floor((last - 1) / 1000)
		local n = #seconds
		if (n > 0 and a <= seconds[n] + 1) then seconds[n] = b
		else seconds[n + 1], seconds[n + 2] = a, b end
	end
	return seconds, ms
end

function Detail.spanIntersects(spans, first, last)
	local i = spanAt(spans, first + 1)
	return spans[i] ~= nil and spans[i] < last
end

function Detail.effectsAt(effects, first, last, into)
	into = into or {}
	for name, spans in pairs(effects or {}) do
		local i = spanAt(spans, first)
		if (spans[i] and spans[i] <= last) then into[name] = true end
	end
	return into
end

function Detail.rageAt(series, first, last)
	if (not series) then return nil end
	local previous, index, lo, hi
	for at, value in pairs(series) do
		if (at <= first and (not index or at > index)) then
			previous, index = value, at
		elseif (at > first and at <= last and value >= 0) then
			lo, hi = math.min(lo or value, value), math.max(hi or value, value)
		end
	end
	if (previous and previous >= 0) then
		lo, hi = math.min(lo or previous, previous), math.max(hi or previous, previous)
	end
	return lo, hi
end

-- BuffId is a value-indexed ResourceId. Only settings, saved fights and
-- duplicate UI labels need the integer form. Some resources have none.
local resourceNumbers = {}
function Detail.effectNumber(key)
	if (type(key) == "number") then return key end
	if (type(key) ~= "userdata") then return nil end
	if (resourceNumbers[key] == nil) then resourceNumbers[key] = key:GetIntId() or false end
	return resourceNumbers[key] or nil
end

local resources = {}
function Detail.effectResource(id)
	if (type(id) ~= "number" or id <= 0 or id > 2147483647 or id ~= floor(id)) then return nil end
	if (resources[id]) then return resources[id] end
	if (not common or not common.GetResourceFromIntId) then return id end
	local resource = common.GetResourceFromIntId(id)
	-- An unavailable resource still has an identity. Keep its number in the
	-- archive and settings until the resource appears.
	if (not resource or apitype(resource) ~= "BuffId") then return id end
	resources[id] = resource
	return resource
end

-- A saved number can be unresolved at login. Keep references only to
-- selections that still need a live BuffId, including hidden-only ones.
function Detail.watchEffectIds(effects)
	local pending
	for _, choices in pairs(effects) do
		for key in pairs(choices) do
			if (type(key) == "number") then
				pending = pending or {}
				local refs = pending[key] or {}
				refs[#refs + 1] = choices
				pending[key] = refs
			end
		end
	end
	Detail.pendingEffectIds = pending
end

function Detail.bindEffect(key)
	if (type(key) ~= "userdata") then return end
	local id = Detail.effectNumber(key)
	local pending = Detail.pendingEffectIds
	if (not pending or not id) then return end
	local refs = pending[id]
	if (not refs) then return end
	resources[id], pending[id] = key, nil
	if (not next(pending)) then Detail.pendingEffectIds = nil end
	for _, choices in ipairs(refs) do
		choices[key], choices[id] = choices[id], nil
	end
	return id
end

-- Discovery may happen after a player's last hit or heal. Give the
-- resource the name's denominator immediately, even for an idle player.
function Detail.discoverEffect(detail, group, name, key)
	if (group[key]) then return end
	group[key] = true
	if (not detail) then return end
	for _, player in pairs(detail.players) do
		if (player.coverage) then
			for _, coverage in pairs(player.coverage) do
				local previous = coverage[name]
				if (previous and not coverage[key]) then
					coverage[key] = {name = name, hits = 0, total = previous.total}
				end
			end
		end
	end
end

-- Switching between individual IDs and a name in mid-fight keeps all
-- earlier eligible hits, including misses before the resource first appeared.
function Detail.updateCoverageSelection(detail, tracked, groups)
	for _, player in pairs(detail.players) do
		if (player.coverage) then
			for _, coverage in pairs(player.coverage) do
				if (groups) then
					for key, count in pairs(coverage) do
						local group = groups[count.name]
						if (group and key ~= count.name) then Detail.discoverEffect(detail, group, count.name, key) end
					end
				end
				for key, label in pairs(tracked) do
					local previous = coverage[label]
					if (previous and not coverage[key]) then
						coverage[key] = {name = label, hits = 0, total = previous.total}
					end
				end
			end
		end
	end
end

function Detail.recordCoverage(p, attr, tracked, active, groups)
	if (not p.coverage) then p.coverage = {} end
	local coverage = p.coverage[attr]
	if (not coverage) then coverage = {}; p.coverage[attr] = coverage end
	for key, label in pairs(tracked) do
		local count = coverage[key]
		if (not count) then
			count = {hits = 0, total = 0, name = type(label) == "string" and label or nil}
			coverage[key] = count
		end
		count.total = count.total + 1
		if (active and active[key]) then count.hits = count.hits + 1 end
	end
	if (not groups) then return end
	for name, resourcesByName in pairs(groups) do
		for key in pairs(resourcesByName) do
			if (not tracked[key]) then
				local count = coverage[key]
				if (not count) then
					-- Late discoveries also missed the hits before their first application.
					count = {hits = 0, total = coverage[name].total - 1, name = name}
					coverage[key] = count
				end
				count.total = count.total + 1
				if (active and active[key]) then count.hits = count.hits + 1 end
			end
		end
	end
end

function Detail.recordTags(p, tags, resolve)
	local names = {}
	for _, tag in ipairs(tags) do
		local name, helpful = resolve(tag)
		if (not name or type(helpful) ~= "boolean") then return end
		if (not helpful) then names[name] = true end
	end
	if (not p.tags) then p.tags = {total = 0, counts = {}} end
	p.tags.total = p.tags.total + 1
	for name in pairs(names) do p.tags.counts[name] = (p.tags.counts[name] or 0) + 1 end
end
