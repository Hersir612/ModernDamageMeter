-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless test bootstrap: load the L localization proxy + the English catalog, so Scripts that read
-- L.KEY at load time (window.lua's MODES table, breakdown tabs, etc.) resolve to English. rus.lua is
-- not loaded — English is the default locale headless (no common.GetLocalization). dofile this BEFORE
-- any Scripts/window/*.lua or Scripts/Init.lua in a test.
dofile("Scripts/Locales.lua")
dofile("Scripts/Locales/eng.lua")
