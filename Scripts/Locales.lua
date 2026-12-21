-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/Locales.lua — the `L` localization proxy (ModernUI's model, minus
-- AceLocale). Scripts/Locales/eng.lua and rus.lua each fill a `Locales.<lang>` table; `L.KEY`
-- returns the active client language's string (chosen by common.GetLocalization()), falling back to
-- English, then to the key itself for a missing entry. The active language resolves once, lazily.
--
-- ENCODING: every script ships UTF-8 EXCEPT Scripts/Locales/rus.lua, which the release CI re-encodes
-- to Windows-1251 for the `-cp1251` zip (legacy clients read source bytes in that codepage). So put
-- Cyrillic string LITERALS only in rus.lua — a UTF-8 Cyrillic literal anywhere else renders as
-- mojibake on cp1251 clients (and never byte-matches a game string read via FromWString there).

local function declare(name, value)
	-- a plain read: client 18.0 puts a client global into _G on its first read, so rawget sees nil until then
	if (type(Global) == "function") then Global(name, value) else _G[name] = value end
end

declare("Locales", rawget(_G, "Locales") or {})

local activeLang   -- resolved lazily: the Locales.<lang> key matching the client language, or "eng"
local function resolve()
	local lang
	local c = common
	if (type(c) == "table" and c.GetLocalization) then
		local ok, r = pcall(c.GetLocalization) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
		if (ok) then lang = r end
	end
	activeLang = (lang and Locales[lang]) and lang or "eng"
end

-- Read through `Locales` live each access (cache only the resolved language string), so the eng/rus
-- tables being assigned AFTER this file loads is fine, and a missing key falls back eng -> key.
declare("L", setmetatable({}, {
	__index = function(_, k)
		if (not activeLang) then resolve() end
		local t = Locales[activeLang]
		local v = t and t[k]
		if (v == nil and activeLang ~= "eng") then v = Locales.eng and Locales.eng[k] end
		if (v == nil) then return tostring(k) end   -- untranslated: show the key (visible in dev)
		return v
	end,
}))
