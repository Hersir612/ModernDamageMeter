-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: classes/class_misc.lua
-- Minimal energy + misc actor (containers [3] and [4]). Details! splits these into
-- class_resources.lua + class_utility.lua (energy gains, interrupts, dispels, CC, deaths,
-- buff/debuff uptime). For the meter MVP only damage/heal are elaborated; this keeps the
-- 4-container shape valid so combat construction and iteration work. Expand in a later phase.

local MDM = _G.MDM
local miscClass = MDM.miscClass

function miscClass.NovaTabela(_, _serial, _nome)
	local alphabetical = MDM:GetOrderNumber()
	local newActor = {
		tipo = MDM.attributes.misc,
		total = alphabetical,
		custom = 0,
		start_time = 0,
		end_time = nil,
		on_hold = false,
		delay = 0,
		pets = {},
		targets = {},
		spells = MDM.spellContainerClass:NovoContainer(MDM.container_type.CONTAINER_MISC_CLASS),
	}
	setmetatable(newActor, miscClass)
	return newActor
end

miscClass.Tempo = MDM.damageClass.Tempo
