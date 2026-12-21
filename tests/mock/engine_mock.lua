-- SPDX-License-Identifier: GPL-3.0-or-later
-- Reusable headless mock of the Allods event engine. Faithfully models per-unit param
-- filtering: a handler registered with RegisterEventHandlerWithParams only fires for events
-- whose params match one of its single-key filter tables (the mechanism UniverseMeter / our
-- parser rely on to scope damage/heal to roster units). Returns an Engine with .new().

local function filterId(f)
	local _, v = next(f)
	return v
end

-- full filter identity (key+value): the live client keys registrations by (event, params),
-- so {sourceId=A} and {targetId=A} are distinct but {sourceId=A} twice is a rejected duplicate
local function filterKV(f)
	local k, v = next(f)
	return tostring(k) .. "=" .. tostring(v)
end

-- the events the client routes through the personal-event table (FunctionCommonEnablePersonalEvent).
-- Registering one of these WITH a filter auto-enables the pair unless registerPersonal == false.
-- (client 18.0: heal split into unit/device, the UNIT_MANA pair gone, mana events need a filter)
local PERSONAL = {
	EVENT_UNIT_HEAL_RECEIVED = true, EVENT_DEVICE_HEAL_RECEIVED = true, EVENT_UNIT_DAMAGE_RECEIVED = true,
	EVENT_DEVICE_DAMAGE_RECEIVED = true, EVENT_OBJECT_MANA_CHANGED = true,
	EVENT_MANA_RECEIVED = true, EVENT_OBJECT_HEALTH_CHANGED = true,
	EVENT_OBJECT_BUFFS_CHANGED = true, EVENT_OBJECT_BUFF_ADDED = true,
	EVENT_OBJECT_BUFF_REMOVED = true, EVENT_OBJECT_BUFF_CHANGED = true,
}

local Engine = {}
Engine.__index = Engine

function Engine.new()
	return setmetatable({regs = {}, pe = {}, peFails = {}, personalAutoEnables = {}}, Engine)
end

-- personal-event gating (UniverseMeter model): tests assert the enable/disable
-- bookkeeping; Fire itself stays unconditional (the real engine gates delivery).
-- pe[event][id] is a REFCOUNT, like the client's (FunctionCommonEnablePersonalEvent: 0-5 per
-- addon and pair). Disabling a pair already at 0 is what the live client logs as
-- "Game::LuaCommonDisablePersonalEvent: Fail disable standalone personal event" — an engine
-- error pcall can't suppress, counted against the calling handler; recorded in peFails.
function Engine:EnablePersonalEvent(event, unitId)
	self.pe[event] = self.pe[event] or {}
	self.pe[event][unitId] = (self.pe[event][unitId] or 0) + 1
end

function Engine:DisablePersonalEvent(event, unitId)
	local n = self.pe[event] and self.pe[event][unitId] or 0
	if (n <= 0) then
		self.peFails[#self.peFails + 1] = event .. ":" .. tostring(unitId)
		return
	end
	self.pe[event][unitId] = (n > 1) and (n - 1) or nil
end

function Engine:RegisterEventHandler(handler, event)
	self.regs[#self.regs + 1] = {event = event, handler = handler, filter = nil}
end

function Engine:RegisterEventHandlerWithParams(event, handler, filters, registerPersonal)
	for _, f in ipairs(filters or {}) do
		-- the real client rejects a second registration of the same (event, params) with a
		-- console error pcall can't suppress ("Handler for [...] with same params already
		-- registered!"); model it so duplicate-subscription regressions are caught headless
		local kv, dup = filterKV(f), false
		for _, r in ipairs(self.regs) do
			if (r.event == event and r.filter and filterKV(r.filter) == kv) then dup = true; break end
		end
		if (dup) then
			self.dupRejects = (self.dupRejects or 0) + 1
		else
			self.regs[#self.regs + 1] = {event = event, handler = handler, filter = f,
				registerPersonal = registerPersonal}
			-- a filtered registration on a personal event ALSO enables the pair, unless the
			-- caller opted out; the counters are what the addon's refcount budget is spent on
			if (PERSONAL[event] and registerPersonal ~= false) then
				self.personalAutoEnables[event] = (self.personalAutoEnables[event] or 0) + 1
				self:EnablePersonalEvent(event, filterId(f))
			end
		end
	end
end

function Engine:UnRegisterEventHandlerWithParams(event, handler, filters, unregisterPersonal)
	for _, f in ipairs(filters or {}) do
		-- key AND value, like the live client: registrations are keyed by (event, params), so
		-- {objectId=A} must not cancel {sourceId=A} even when the same handler owns both
		local kv = filterKV(f)
		for i = #self.regs, 1, -1 do
			local r = self.regs[i]
			if (r.event == event and r.handler == handler and r.filter and filterKV(r.filter) == kv) then
				table.remove(self.regs, i)
				-- the mirror of the auto-enable: unregisterPersonal defaults to true
				-- (FunctionCommonUnRegisterEventHandler), so a filtered unregister on a personal
				-- event ALSO disables the pair — whoever enabled it, the registration or a manual
				-- EnablePersonalEvent. Unregistering with other params than the registration
				-- used eats the manual reference, and the manual Disable that follows fails.
				if (PERSONAL[event] and unregisterPersonal ~= false) then
					self:DisablePersonalEvent(event, filterId(f))
				end
			end
		end
	end
end

-- dispatch an event; returns how many handlers it was delivered to
function Engine:Fire(event, params)
	local delivered = 0
	for _, r in ipairs(self.regs) do
		if (r.event == event) then
			if (r.filter == nil) then
				r.handler(params); delivered = delivered + 1
			else
				local match = true
				for k, v in pairs(r.filter) do
					if (params[k] ~= v) then match = false end
				end
				if (match) then r.handler(params); delivered = delivered + 1 end
			end
		end
	end
	return delivered
end

return Engine
