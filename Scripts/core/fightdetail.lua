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
		for _, p in pairs(detail.players) do
			for attr = 1, 2 do
				if (p[attr]) then
					for spell, amounts in pairs(p[attr]) do p[attr][spell] = Detail.foldAmounts(amounts, factor) end
				end
			end
			p.rage = Detail.foldRage(p.rage, factor)
		end
		detail.step = detail.step * factor
		detail.last = floor(detail.last / factor)
		index = floor(index / factor)
	end
	if (index > detail.last) then detail.last = index end
	return index
end

function Detail.markTime(detail, second)
	bucketAt(detail, second)
end

function Detail.record(detail, name, attr, second, spell, amount)
	local index = (detail.step == 1) and second or floor(second / detail.step)
	if (index >= MAX_BUCKETS) then index = bucketAt(detail, second)
	elseif (index > detail.last) then detail.last = index end
	local p = detail.players[name]
	if (not p) then p = {}; detail.players[name] = p end
	local series = p[attr]
	if (not series) then series = {}; p[attr] = series end
	local amounts = series[spell]
	if (not amounts) then amounts = {}; series[spell] = amounts end
	amounts[index] = (amounts[index] or 0) + amount
	return p
end

function Detail.recordRage(detail, p, second, value)
	local index = floor(second / detail.step)
	if (not p.rage) then p.rage = {} end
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

function Detail.recordCoverage(p, attr, names, open)
	if (not p.coverage) then p.coverage = {} end
	local coverage = p.coverage[attr]
	if (not coverage) then coverage = {}; p.coverage[attr] = coverage end
	for name in pairs(names) do
		local count = coverage[name]
		if (not count) then count = {hits = 0, total = 0}; coverage[name] = count end
		count.total = count.total + 1
		for _, effect in pairs(open or {}) do
			if (effect.name == name) then count.hits = count.hits + 1; break end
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
