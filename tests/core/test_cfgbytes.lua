-- SPDX-License-Identifier: GPL-3.0-or-later
-- Is MDM.CfgBytes the size the CLIENT writes? The whole milestone is steered by that number (the
-- client rewrites the entire config file after every section write, so a section costs its bytes),
-- and a byte model nobody held against a real file is a guess. This reads a config file the client
-- wrote, takes each character's section as a table, and asks the model for its size: it has to
-- match the bytes the section really takes in the file.
--
-- The file is the player's own and lives outside the repo:
--   MDM_USER_CFG=/path/to/data/Mods/Configs/ModernDamageMeter/user.cfg luajit tests/core/test_cfgbytes.lua
-- Without it the synthetic half still runs (the format rules on a hand-written section).

local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile(C .. "class_spelldamage.lua")
dofile(C .. "class_spellhealing.lua")
dofile(C .. "container_spells.lua")
dofile(C .. "class_damage.lua")
dofile(C .. "class_heal.lua")
dofile(C .. "class_misc.lua")
dofile(C .. "container_actors.lua")
dofile(C .. "class_combat.lua")
dofile(C .. "merge.lua")
dofile("Scripts/core/segments.lua")
dofile("Scripts/core/persist.lua")
dofile("Scripts/core/fightdetail.lua")
dofile("Scripts/core/pack.lua")
local reader = dofile("tests/mock/cfg_reader.lua")
local MDM = _G.MDM

local fails, checks = 0, 0
local function ok(label, cond, detail)
	checks = checks + 1
	if (cond) then print(string.format("  ok   %-52s %s", label, detail or ""))
	else fails = fails + 1; print(string.format("  FAIL %-52s %s", label, detail or "")) end
end

print("== the format rules, on a section written out by hand ==")
do
	-- what the client writes for {a = 1, name = "Hero", on = true, list = {10, 20}, t = {x = 0.5}}
	-- at the depth a character's section sits at
	local pad = string.rep(" ", 8)
	local text = table.concat({
		pad .. "a=1",
		pad .. "t_b list",
		pad .. " i_k_b list",
		pad .. "  1=10",
		pad .. "  2=20",
		pad .. " i_k_e list",
		pad .. "t_e list",
		pad .. 'name=l"Hero"',
		pad .. "on=true",
		pad .. "t_b t",
		pad .. " x=0.5",
		pad .. "t_e t",
	}, "\r\n") .. "\r\n"
	local section = {a = 1, name = "Hero", on = true, list = {10, 20}, t = {x = 0.5}}
	ok("a hand-written section", MDM.CfgBytes(section) == #text,
		string.format("%d (the text is %d)", MDM.CfgBytes(section), #text))
	ok("no section, no bytes", MDM.CfgBytes(nil) == 0)
	ok("an empty section", MDM.CfgBytes({}) == 0)
	ok("a fraction is six digits", MDM.CfgBytes({v = 24529412.25}) == #(pad .. "v=2.45294e+07\r\n"))
	ok("a whole number is whole", MDM.CfgBytes({v = 24529412}) == #(pad .. "v=24529412\r\n"))
end

local path = os.getenv("MDM_USER_CFG")
if (not path or path == "") then
	print("== a real config file: skipped (set MDM_USER_CFG) ==")
else
	print("== a real config file: " .. path .. " ==")
	local sections = reader.avatarSections(path)
	ok("the file has character sections", #sections > 0, tostring(#sections))
	for _, s in ipairs(sections) do
		local model = MDM.CfgBytes(s.data)
		local off = math.abs(model - s.bytes) / math.max(1, s.bytes)
		ok("model = file, " .. s.avatar, off <= 0.01,
			string.format("%d vs %d bytes (%.2f%% off)", model, s.bytes, off * 100))
	end

	-- ...and what the same characters weigh once the addon has taken their sections over: the
	-- fights and the overall restored from whatever layout the file holds, the overall brought
	-- under its ceilings, everything written back in the current form (rows).
	print("== the same characters, taken over ==")
	local function deepCopy(v)
		if (type(v) ~= "table") then return v end
		local out = {}
		for k, vv in pairs(v) do out[k] = deepCopy(vv) end
		return out
	end
	local before, after = 0, 0
	for _, s in ipairs(sections) do
		-- the character's config as the client would hand it over, section by section
		local stored = {}
		for name, value in pairs(s.data) do
			if (name:find("^fight%d") or name == "fights" or name == "overall") then stored[name] = value end
		end
		local store = MDM.NewSegmentStore({
			get = function(name) return deepCopy(stored[name]) end,
			set = function(name, section) stored[name] = section end,
		})
		local mgr, legacy = store:Load(deepCopy(s.data.segments))
		local fights = mgr:GetSegmentCount()
		MDM.TrimOverall(mgr:GetOverall())
		while (store:MigrateStep()) do end
		store:SaveOverall(mgr:GetOverall())
		local main = deepCopy(s.data)
		for name in pairs(stored) do main[name] = nil end
		if (legacy) then main.segments = nil end
		local bosses = MDM.PackBossLog(MDM.UnpackBossLog(main.bossLog))
		main.bossLog = nil
		local now = MDM.CfgBytes(main) + MDM.CfgBytes(bosses)
		for _, section in pairs(stored) do now = now + MDM.CfgBytes(section) end
		before, after = before + s.bytes, after + now
		ok("taken over, " .. s.avatar, now < s.bytes * 0.25 and fights > 0,
			string.format("%d fights: %d -> %d bytes (%.1f%%)", fights, s.bytes, now, now / s.bytes * 100))
		-- and it reads back: the same fights, newest first, nothing left to rewrite
		local again = MDM.NewSegmentStore({get = function(name) return deepCopy(stored[name]) end, set = function() end})
		local mgr2 = again:Load(nil)
		ok("...reads back whole", mgr2:GetSegmentCount() == math.min(fights, MDM.FIGHT_SLOTS) and not again:HasWork()
			and math.abs(mgr2:GetSegment(1).totals[1] - mgr:GetSegment(1).totals[1]) < 1)
	end
	print(string.format("  · all characters: %d -> %d bytes (%.1f%%)", before, after, after / math.max(1, before) * 100))
end

print(string.format("\n%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
