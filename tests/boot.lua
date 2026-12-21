-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: tests/boot.lua — load the addon the way the client does: in the order of
-- AddonDesc.(UIAddon).xdb's <ScriptFileRefs>, read from the manifest itself. Hand-written load lists
-- in the tests drifted from the manifest (LibDnD and Esc were never loaded, report.lua sat before
-- options.lua); a file added to the addon is now loaded by every test that boots it.
-- Run from the repo root (paths in the manifest are relative to it):
--   local boot = require("tests.boot")   -- one instance per process (tests/ui.lua shares it)
--   boot.load{}                                  -- everything but the vendored DF lib
--   boot.load{skip = {["Scripts/Esc.lua"] = true}, upto = "Scripts/window/fights.lua"}

local boot = {}

local MANIFEST = "AddonDesc.(UIAddon).xdb"
local LIB_PREFIX = "Scripts/Libs/"

-- The manifest's script list, in load order (XML comments inside the block are dropped first).
function boot.scripts()
	local f = assert(io.open(MANIFEST, "rb"), "boot: " .. MANIFEST .. " not found — run from the repo root")
	local text = f:read("*a")
	f:close()
	local refs = assert(text:match("<ScriptFileRefs>(.-)</ScriptFileRefs>"), "boot: no <ScriptFileRefs> in " .. MANIFEST)
	refs = refs:gsub("<!%-%-.-%-%->", "")
	local list = {}
	for href in refs:gmatch('<Item%s+href="([^"]+)"') do list[#list + 1] = href end
	return list
end

function boot.isLib(path) return path:sub(1, #LIB_PREFIX) == LIB_PREFIX end

-- Load the manifest's scripts in order.
--   lib  = true   also load the vendored DF lib (default: skipped; a test brings its own DF)
--   skip = {[path] = true}   leave these out
--   from = path   start at this one (inclusive);  upto = path   stop after this one (inclusive)
-- The client declares globals through Global(); headless there is none, and LibDnD calls it bare.
function boot.load(opts)
	opts = opts or {}
	if (rawget(_G, "Global") == nil) then
		rawset(_G, "Global", function(name, value) rawset(_G, name, value) end)
	end
	local started = (opts.from == nil)
	for _, path in ipairs(boot.scripts()) do
		if (path == opts.from) then started = true end
		if (started) then
			if (not ((boot.isLib(path) and not opts.lib) or (opts.skip and opts.skip[path]))) then dofile(path) end
			if (path == opts.upto) then return end
		end
	end
end

-- Callback errors the libraries swallow (DF:Dispatch, MDM:Dispatch drop them silently, as the
-- client needs): a test that runs through them must still see them. boot.watch(tbl) makes
-- tbl:Dispatch record and print what it swallows; boot.done() counts them as failures.
boot.swallowed = {}
function boot.watch(tbl)
	if (not tbl or tbl._bootWatched) then return end
	tbl._bootWatched = true
	tbl.Dispatch = function(_, fn, ...)
		if (type(fn) ~= "function") then return end
		local res = {pcall(fn, ...)}
		if (not res[1]) then
			boot.swallowed[#boot.swallowed + 1] = tostring(res[2])
			print("  !! a callback threw (swallowed by Dispatch): " .. tostring(res[2]))
			return
		end
		return res[2], res[3], res[4], res[5]   -- what the original hands back: four values at most
	end
end

-- The REAL DetailsFramework-Allods on its widget mock (both vendored by scripts/vendor-df.sh; a
-- test that needs them fails without them — a skipped UI test measures nothing). Loads the lib in
-- the manifest's order, the mock before the backend (it installs `common` and `userMods`), opens a
-- host and the reaction table. Returns DF and the mock.
local MOCK = "tests/mock/df_widget_mock.lua"
function boot.ui()
	local probe = io.open(MOCK, "rb")
	assert(probe, "boot.ui: DetailsFramework-Allods is not vendored — run scripts/vendor-df.sh")
	probe:close()
	local mock
	for _, path in ipairs(boot.scripts()) do
		if (boot.isLib(path)) then
			if (path:match("/backend_allods%.lua$")) then mock = dofile(MOCK) end
			assert(io.open(path, "rb"), "boot.ui: " .. path .. " missing — run scripts/vendor-df.sh"):close()
			dofile(path)
		end
	end
	local DF = assert(rawget(_G, "DetailsFramework"), "boot.ui: the lib did not load")
	local host = mock.newHost()
	-- what LibDnD asks of an engine widget to name its saved place (DnD.GetWidgetTreePath)
	local W = getmetatable(host)
	W.GetName = W.GetName or function(self) return self._name end
	W.GetParent = W.GetParent or function(self) return self._parent end
	DF.Backend:SetHost(host)
	DF.Backend:RegisterReactions()
	DF.Backend:EnableTick()
	boot.watch(DF)
	boot.DF, boot.mock, boot.host = DF, mock, host
	return DF, mock
end

-- The scoreboard's last line, with the swallowed callback errors counted in; exits the process.
function boot.done(checks, fails)
	checks = checks + 1
	if (#boot.swallowed > 0) then
		fails = fails + 1
		print(string.format("  FAIL %-56s = %d", "callback errors swallowed by Dispatch", #boot.swallowed))
	else
		print(string.format("  ok   %-56s = 0", "callback errors swallowed by Dispatch"))
	end
	print(string.format("\n%d checks, %d failures", checks, fails))
	os.exit(fails == 0 and 0 or 1)
end

return boot
