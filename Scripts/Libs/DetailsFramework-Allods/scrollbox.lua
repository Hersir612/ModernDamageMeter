-- DetailsFramework-Allods :: scrollbox.lua
-- DF:CreateScrollBox — a list backed by the native Allods WidgetScrollableContainer
-- (the engine clips + scrolls the pushed rows; the UniverseMeter model). For the bounded
-- lists a damage meter shows (raid actors, an actor's spells) we push one materialised
-- widget per data row — no offset virtualisation needed. DF's offset/refresh-func
-- virtualisation (for huge lists) can be layered on later for the broad port.
--
-- opts = {
--   width, height,                       -- container size
--   rowType = "button"|"label"|"panel",  -- frame type per row (default "label"); ignored if rowBuilder
--   rowHeight,                           -- per-row height
--   fill = function(rowWidget, dataItem, index) ... end,  -- (re)populate a row from its data
--   assign = function(rowWidget, dataItem, index) ... end,  -- (v8, optional) the cheap part of a fill:
--                                            -- what a click on the row must know (its item), for the
--                                            -- rows a ranged SetData leaves unfilled
--   rowBuilder = function(sb, rowName, index) -> rowWidget,  -- build ONE composite row (bar+labels);
--                                            -- called once per row widget, NOT per refresh
-- }
-- API: SetData(data[, lo, hi]) / FlushStale() / Refresh() / Clear() / GetRowCount() / GetRow(i) /
-- EnsureVisibleRow(i) / SetScrollOffset(n)  (+ all widget methods).
--
-- Row lifetime: SetData does an IN-PLACE refill when the count is unchanged (offset + widgets
-- preserved, no churn); with a range lo..hi (v8) it FILLS those rows alone and ASSIGNS the rest
-- their item, leaving them stale for FlushStale() — a list refilled three times a second fills what
-- is in sight on each tick and the rest once a second. When the list GROWS, the new rows alone are
-- pushed (v8; the pushed rows are the pool's first rows, in order). On a SHRINK it re-syncs from
-- the persistent row POOL — detach (RemoveItems, no destroy) + re-push the kept rows, creating a
-- widget only to grow the pool past its high-water and hiding the tail. This replaces destroy-all +
-- CreateWidgetByDesc-all, which spiked the 5ms frame-handler budget when a raid's actor count moved.
-- Clear() (teardown / width change) does destroy the widgets and drop the pool.

local DF = DetailsFramework
if (not DF) then return end

-- dot-syntax with an ignored first param: callers use DF:CreateScrollBox(...) (the ':'
-- passes DF as the unused first arg), which keeps the inner sb:Method `self` from
-- shadowing an outer method `self`.
local GUTTER = 4   -- a row is this much narrower than its container (room for the scrollbar)

function DF.CreateScrollBox(_, parent, name, opts)
	opts = opts or {}
	local sb = DF.Backend:CreateFrame("scrollbox", name, parent)
	sb._sb_rowType = opts.rowType or "label"
	sb._sb_rowHeight = opts.rowHeight or 20
	sb._sb_width = opts.width or 200
	sb._sb_viewportH = opts.height or 200
	sb:SetSize(sb._sb_width, sb._sb_viewportH)

	-- build one row widget: a caller-supplied composite (rowBuilder) or a plain rowType frame
	local function buildRow(i)
		if (opts.rowBuilder) then return opts.rowBuilder(sb, name .. "Row" .. i, i) end
		local row = DF.Backend:CreateFrame(sb._sb_rowType, name .. "Row" .. i, sb)
		-- size the row BEFORE PushRow: the container reads an element's height AT push and does
		-- not re-measure if it later grows (the AceGUI-Allods lesson)
		row:SetSize(sb._sb_width - GUTTER, sb._sb_rowHeight)
		return row
	end

	-- Resize every pooled row IN PLACE, the hidden tail included (a hidden row is re-pushed at this
	-- width on the next grow), and remember the width for the rows built later. A pushed row is
	-- arranged by the container, so it is never SetSize'd/SetPoint'd: it takes SetRealWidth, and a
	-- composite row's parts, anchored off the row, are the consumer's to restretch — resizeRow(row, w)
	-- does that; without one, the row itself is all there is. This is what a resize drag costs
	-- instead of Clear() + a rebuild of every row on every mouse move.
	function sb:SetRowWidth(w, resizeRow)
		self._sb_width = w + GUTTER
		for _, row in ipairs(self._pool) do
			if (resizeRow) then DF:Dispatch(resizeRow, row, w) else row:SetRealWidth(w) end
		end
	end

	-- the viewport's height, for the scrollbar's overflow test (the container's own placement is
	-- whoever positions it: sb:SetSize/SetPoint, or a consumer gluing it over its panel)
	function sb:SetViewportHeight(h)
		self._sb_viewportH = h
		self:UpdateScrollBarVisibility((self._sb_count or 0) * (self._sb_rowHeight + 1), h)
	end

	-- persistent pool of materialised row widgets, indexed 1..N (high-water mark). Rows are reused
	-- across count changes instead of destroyed + recreated (the frame-handler spike). buildRow runs
	-- only to grow the pool past its high-water; a shrink hides the tail, kept for the next grow.
	sb._pool = {}

	-- re-sync the container to exactly #data rows, reusing the pool. Detach the pushed set (RemoveItems,
	-- no destroy) and re-push 1..n from the pool, building a widget only when the pool must grow. PushRow
	-- re-materialises nothing for a pooled row (Materialize early-returns on _df_real), so the cost is a
	-- PushBack per row, not a CreateWidgetByDesc. Resets the native scroll offset (fine on a count change).
	function sb:SyncPooled(data)
		local n = #data
		local pool = self._pool
		self:DetachRows()
		for i = 1, n do
			local row = pool[i]
			if (not row) then row = buildRow(i); pool[i] = row end
			if (row) then
				if (opts.fill) then DF:Dispatch(opts.fill, row, data[i], i) end
				self:PushRow(row)   -- Show + PushBack into the native container (pooled row: no re-create)
			end
		end
		for i = n + 1, #pool do   -- hide rows left over from a previously longer list
			if (pool[i]) then pool[i]:Hide() end
		end
	end

	-- the list grew from `have` rows to n: the pushed rows are pool[1..have] in order (SyncPooled and
	-- this both push the pool from its start), so the rows have+1..n alone are built, filled and pushed
	-- — no RemoveItems, no re-push of what is there, and the scroll position stays where it was
	-- (every raider's first hit of a pull used to re-arrange the whole container)
	function sb:GrowPooled(data, have, n)
		local pool = self._pool
		for i = have + 1, n do
			local row = pool[i]
			if (not row) then row = buildRow(i); pool[i] = row end
			if (row) then
				if (opts.fill) then DF:Dispatch(opts.fill, row, data[i], i) end
				self:PushRow(row)
			end
		end
	end

	-- lo, hi (v8, optional): the rows to FILL; every other row is assigned its item (opts.assign) and
	-- left stale for FlushStale — nothing is said about a row outside the range until then, so a
	-- consumer that draws three times a second fills what is in sight each time and the rest once a
	-- second. A count change fills every row.
	function sb:SetData(data, lo, hi)
		data = data or {}
		local n = #data
		self._sb_count = n
		local rows = self._df_rows
		local have = rows and #rows or 0
		if (rows and have == n) then
			-- IN-PLACE: row set unchanged -> just refill content (offset + widgets preserved)
			local stale = self._sb_stale
			for i = 1, n do
				if (lo and (i < lo or i > hi)) then
					if (opts.assign) then opts.assign(rows[i], data[i], i) end
					if (not stale) then stale = {}; self._sb_stale = stale end
					stale[i] = data[i]
				else
					if (opts.fill) then DF:Dispatch(opts.fill, rows[i], data[i], i) end
					if (stale) then stale[i] = nil end
				end
			end
		elseif (rows and have > 0 and have < n) then
			for i = 1, have do
				if (opts.fill) then DF:Dispatch(opts.fill, rows[i], data[i], i) end
			end
			self:GrowPooled(data, have, n)   -- the list grew: the new rows alone are pushed
			self._sb_stale = nil
		else
			self:SyncPooled(data)   -- the first draw, or a shrink -> reuse the pool (no widget destroy/create)
			self._sb_stale = nil
		end
		-- reveal the scrollbar only when the content overflows the viewport (+1px/row interval)
		self:UpdateScrollBarVisibility(n * (self._sb_rowHeight + 1), self._sb_viewportH)
	end

	-- the rows a ranged SetData left stale, filled with the items they were assigned; how many
	function sb:FlushStale()
		local stale, rows = self._sb_stale, self._df_rows
		if (not (stale and rows)) then return 0 end
		local n = 0
		for i, item in pairs(stale) do
			local row = rows[i]
			if (row and opts.fill) then DF:Dispatch(opts.fill, row, item, i); n = n + 1 end
		end
		self._sb_stale = nil
		return n
	end

	function sb:Refresh()
		self:FlushStale()
	end

	-- teardown / width change: DESTROY the row widgets (they carry a stale width after a resize) and
	-- drop the pool, so the next SetData rebuilds fresh at the current width. Unlike SetData's count
	-- change, this does not reuse widgets. The WHOLE pool goes, the hidden tail included: a list
	-- that had shrunk kept its pooled rows alive as engine widgets through every Clear, for good.
	function sb:Clear()
		self._sb_count, self._sb_stale = 0, nil
		local pool = self._pool
		self._pool = {}
		self:DetachRows()
		for i = #pool, 1, -1 do DF.Backend:Destroy(pool[i]) end
	end

	function sb:GetRow(i)
		return self._df_rows and self._df_rows[i]
	end

	function sb:EnsureVisibleRow(i)
		self:EnsureVisible(self:GetRow(i))
	end

	return sb
end

return true
