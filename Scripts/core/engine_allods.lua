-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/engine_allods.lua
-- The in-game engine adapter: wraps common.* to the interface the parser expects (the same
-- one the mock engine implements in tests). Per the UniverseMeter model, per-unit scoping is
-- done by passing a single-key filter table as the 3rd arg to common.RegisterEventHandler.

local MDM = _G.MDM

local Engine = {}
MDM.AllodsEngine = Engine

function Engine:RegisterEventHandler(handler, event)
	common.RegisterEventHandler(handler, event)
end

-- registerPersonal (4th engine arg, default true): registering with a filter AUTO-enables the
-- personal event for that object when the event is one of the personal ones. Pass false where
-- another registration or an explicit EnablePersonalEvent already owns the enable. The pair
-- limits are 10 per addon and 200 globally. nil leaves the engine default alone.
function Engine:RegisterEventHandlerWithParams(event, handler, filters, registerPersonal)
	for _, f in ipairs(filters or {}) do
		if (registerPersonal == nil) then
			common.RegisterEventHandler(handler, event, f)
		else
			common.RegisterEventHandler(handler, event, f, registerPersonal)
		end
	end
end

-- unregisterPersonal (4th engine arg, default true) is the mirror of registerPersonal: a filtered
-- unregister auto-DISABLES the personal pair. Pass the SAME value the registration used — a pair
-- registered with false and unregistered with the default loses the reference the caller's own
-- EnablePersonalEvent holds, and the caller's DisablePersonalEvent then fails with an engine
-- error ("Fail disable standalone personal event", mods.txt 27.09).
function Engine:UnRegisterEventHandlerWithParams(event, handler, filters, unregisterPersonal)
	for _, f in ipairs(filters or {}) do
		if (unregisterPersonal == nil) then
			common.UnRegisterEventHandler(handler, event, f)
		else
			common.UnRegisterEventHandler(handler, event, f, unregisterPersonal)
		end
	end
end

-- personal-event gating per unit (the UniverseMeter PlayerBuffs model): buff events only
-- arrive for units these were enabled on
function Engine:EnablePersonalEvent(event, unitId)
	common.EnablePersonalEvent(event, unitId)
end

function Engine:DisablePersonalEvent(event, unitId)
	common.DisablePersonalEvent(event, unitId)
end

return Engine
