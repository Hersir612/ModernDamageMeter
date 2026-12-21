-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: tests/core/test_addondesc.lua — the manifest lists the addon as it is on disk.
-- The client loads only what AddonDesc.(UIAddon).xdb names, and the headless suite loads the same
-- list (tests/boot.lua); a script that exists but is not listed is dead in game and alive in tests.
-- Run from repo root: luajit tests/core/test_addondesc.lua

local boot = require("tests.boot")

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	if (got == want) then print(string.format("  ok   %-56s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-56s = %s (want %s)", label, tostring(got), tostring(want))) end
end

local list = boot.scripts()
local listed, dups = {}, {}
for _, path in ipairs(list) do
	if (listed[path]) then dups[#dups + 1] = path end
	listed[path] = true
end

print("== every listed script exists, once ==")
local missing = {}
for _, path in ipairs(list) do
	local f = io.open(path, "rb")
	if (f) then f:close() elseif (not boot.isLib(path)) then missing[#missing + 1] = path end
end
eq("listed scripts missing on disk", table.concat(missing, ", "), "")
eq("scripts listed twice", table.concat(dups, ", "), "")
eq("Init.lua loads last", list[#list], "Scripts/Init.lua")

print("== every script on disk is listed ==")
local unlisted = {}
local p = assert(io.popen("find Scripts -name '*.lua' -not -path 'Scripts/Libs/*' | sort"))
for path in p:lines() do
	if (not listed[path]) then unlisted[#unlisted + 1] = path end
end
p:close()
eq("scripts on disk the manifest does not load", table.concat(unlisted, ", "), "")

print("== the vendored DF lib: the files scripts/vendor-df.sh copies, in its order ==")
local f = assert(io.open("scripts/vendor-df.sh", "rb"))
local vendor = f:read("*a")
f:close()
local names = assert(vendor:match("for f in ([%w_ ]+); do"), "vendor-df.sh: no file loop")
local want = {}
for name in names:gmatch("[%w_]+") do want[#want + 1] = "Scripts/Libs/DetailsFramework-Allods/" .. name .. ".lua" end
local got = {}
for _, path in ipairs(list) do if (boot.isLib(path)) then got[#got + 1] = path end end
eq("lib entries", table.concat(got, " "), table.concat(want, " "))

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
