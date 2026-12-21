-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the L localization proxy (Scripts/Locales.lua): the active language is chosen by
-- common.GetLocalization(), a key missing in the active locale falls back to English, and a key
-- missing everywhere returns the key itself. The proxy resolves the language once (lazily), so this
-- test fixes it to "rus" before the first L access. Run from repo root: luajit tests/core/test_locales.lua

-- mock the client language BEFORE the first L.* access (the proxy resolves once, then caches)
_G.common = { GetLocalization = function() return "rus" end }

dofile("Scripts/Locales.lua")
dofile("Scripts/Locales/eng.lua")
dofile("Scripts/Locales/rus.lua")

Locales.eng.ONLY_ENG = "only-eng"   -- a key present only in English, to prove the eng fallback

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-40s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-40s = %s (want %s)", label, tostring(got), tostring(want))) end
end

print("== rus locale active ==")
eq("rus value", L.MODE_DAMAGE, "Урон")
eq("DPS localized to УВС", L.MODE_DPS, "УВС")
eq("HPS stays ASCII in rus", L.MODE_HPS, "HPS")
eq("eng fallback for an eng-only key", L.ONLY_ENG, "only-eng")
eq("missing key -> the key itself", L.NOPE_MISSING, "NOPE_MISSING")
eq("eng and rus have the same key count",
	(function() local n = 0; for _ in pairs(Locales.rus) do n = n + 1 end
	 local m = 0; for _ in pairs(Locales.eng) do m = m + 1 end; return n end)(),
	(function() local m = 0; for _ in pairs(Locales.eng) do m = m + 1 end; return m - 1 end)())  -- -1: ONLY_ENG

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
