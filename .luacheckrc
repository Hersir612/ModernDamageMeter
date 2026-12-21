-- Profiles and rules: tools/allods-lua (allods-lua-guidelines, see VENDOR.txt).
--   globals   names this repository declares where discovery cannot see them
--   external  names another addon or library defines before this code runs
return require("tools.allods-lua.luacheck.allods").config({
	-- Declared through Locales.lua's declare() wrapper around Global().
	globals = { "L", "Locales" },
	-- DetailsFramework-Allods, copied into Scripts/Libs/ by build.sh.
	external = { "LibStub" },
})
