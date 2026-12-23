-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/core/settings.lua — the options: their defaults, their load from and
-- save to the main section, and their application onto the window and the parser.

local MDM = _G.MDM

local markDirty = MDM.SaveQueue.markDirty

-- The options, one list: the key in MDM._opt, the key in the main section, the default, the kind
-- of row the options window shows (a stepper with its range) and the locale key of its label. The
-- defaults, the load, the save and the window's rows all come from it. The window shows the rows in
-- this order, and the order is a contract: the tests address the rows by number, so a new option
-- goes LAST.
local OPTIONS = {
	{key = "rank",         cfg = "optRank",         default = true,  kind = "toggle",  label = "OPT_RANK"},
	{key = "reportN",      cfg = "optReportN",      default = 5,     kind = "stepper", label = "OPT_REPORTN", min = 1, max = 10},
	{key = "histMax",      cfg = "optHistMax",      default = 10,    kind = "stepper", label = "OPT_HISTMAX", min = 2, max = 25},
	{key = "persistN",     cfg = "optPersistN",     default = 5,     kind = "stepper", label = "OPT_PERSISTN", min = 0, max = 10},
	{key = "recapSec",     cfg = "optRecapSec",     default = 8,     kind = "stepper", label = "OPT_RECAPSEC", min = 3, max = 20},
	{key = "deathChat",    cfg = "optDeathChat",    default = false, kind = "toggle",  label = "OPT_DEATHCHAT"},
	{key = "deathScreen",  cfg = "optDeathScreen",  default = false, kind = "toggle",  label = "OPT_DEATHSCREEN"},
	{key = "tipFull",      cfg = "optTipFull",      default = false, kind = "toggle",  label = "OPT_TIPFULL"},
	{key = "menuHover",    cfg = "optMenuHover",    default = false, kind = "toggle",  label = "OPT_MENUHOVER"},
	{key = "showMe",       cfg = "optShowMe",       default = true,  kind = "toggle",  label = "OPT_SHOWME"},
	-- the Valor split (parser _creditValor, window BuildMeterEntries): off = as before
	{key = "valorSplit",   cfg = "optValorSplit",   default = false, kind = "toggle",  label = "OPT_VALOR"},
	-- the 3 Hz chain fills the rows in sight, the rest once a second (window.lua list:Render)
	{key = "tieredRedraw", cfg = "optTieredRedraw", default = true,  kind = "toggle",  label = "OPT_TIERED"},
	{key = "outline",      cfg = "optOutline",      default = 2,     kind = "select",  label = "OPT_OUTLINE",
		values = {[0] = "OPT_OUTLINE_NONE", "OPT_OUTLINE_THIN", "OPT_OUTLINE_THICK"}},
}
MDM.OPTIONS = OPTIONS

-- options state: defaults <- config <- the options window. Applied via applyOptions().
MDM._opt = {}
for _, o in ipairs(OPTIONS) do MDM._opt[o.key] = o.default end

local effects = {hidden = {}, tracked = {}}
local EFFECT_KEYS = {hidden = "hiddenEffects", tracked = "trackedEffects"}

-- a saved toggle is kept even when false; a stepper is a number whenever it was saved at all
local function loadOptions()
	local cfg, opt = MDM._cfgMain, MDM._opt
	for _, o in ipairs(OPTIONS) do
		local v = cfg[o.cfg]
		if (o.kind == "toggle") then
			if (v ~= nil) then opt[o.key] = v end
		elseif (o.kind == "select") then
			opt[o.key] = o.values[v] and v or o.default
		else
			opt[o.key] = v or opt[o.key]
		end
	end
	for kind, key in pairs(EFFECT_KEYS) do
		local names = effects[kind]
		for name in pairs(names) do names[name] = nil end
		local saved = cfg[key]
		for _, name in ipairs(type(saved) == "table" and saved or {}) do
			if (type(name) == "string" and name ~= "") then names[name] = true end
		end
	end
end

local function toggleEffect(kind, name)
	local names = effects[kind]
	if (names[name]) then names[name] = nil else names[name] = true end
	local saved = {}
	for item in pairs(names) do saved[#saved + 1] = item end
	table.sort(saved)
	MDM._cfgMain[EFFECT_KEYS[kind]] = saved
	if (kind == "tracked" and MDM.parser) then MDM.parser.trackedEffects = #saved > 0 and names or nil end
	markDirty("main")
end
local function saveOptions()
	local cfg, opt = MDM._cfgMain, MDM._opt
	for _, o in ipairs(OPTIONS) do cfg[o.cfg] = opt[o.key] end
	markDirty("main")
end
-- the options window's rows, in OPTIONS' order, their labels in the client's language
local function optionControls()
	local out = {}
	for i, o in ipairs(OPTIONS) do
		out[i] = {key = o.key, label = L[o.label], kind = o.kind, min = o.min, max = o.max}
		if (o.values) then
			local values = {}
			for value, label in pairs(o.values) do values[value] = L[label] end
			out[i].values = values
		end
	end
	return out
end
local function applyOptions()
	if (MDM.window) then
		MDM.window.showRank = MDM._opt.rank
		MDM.window.showMe = MDM._opt.showMe
		MDM.window.tiered = MDM._opt.tieredRedraw and true or false
		MDM.window:SetRowOutline(MDM._opt.outline)
	end
	if (MDM.breakdown) then MDM.breakdown:SetRowOutline(MDM._opt.outline) end
	if (MDM.fights) then MDM.fights:SetRowOutline(MDM._opt.outline) end
	-- the Valor split: the parser writes the shares from now on, the window draws them (window.lua)
	MDM.valorSplit = MDM._opt.valorSplit and true or false
	if (MDM.parser) then
		MDM.parser:GetSegments().maxSegments = MDM._opt.histMax
		MDM.parser.recapWindowMs = (MDM._opt.recapSec or 8) * 1000
		MDM.parser.valorSplit = MDM.valorSplit
	end
end

MDM.Settings = {loadOptions = loadOptions, saveOptions = saveOptions, applyOptions = applyOptions, controls = optionControls,
	effects = effects, toggleEffect = toggleEffect}
