-- Luacheck profiles for Allods Online addons.
--
-- Vendored into an addon repository as tools/allods-lua/ by scripts/sync-into.sh
-- of allods-lua-guidelines; the rules these profiles enforce are
-- tools/allods-lua/docs/conventions.md. A repository's .luacheckrc is one line:
--
--   return require("tools.allods-lua.luacheck.allods").config({ globals = {}, external = {} })
--
-- Three profiles, chosen per path by the repository's .allods-lint:
--
--   allods        game code. Exactly the client's global surface (generated
--                 from the AOUIEditor emulator into allods_runtime.lua) minus
--                 what the rules forbid: pcall/xpcall (E.1).
--   allods_probe  probes and repros that run in the client and measure pcall
--                 itself: the surface with pcall/xpcall left in.
--   allods_tests  headless tests under stock LuaJIT: its whole standard library,
--                 and every engine name writable, because a harness builds its
--                 mocks out of exactly those names.
--
-- Globals an addon declares are discovered rather than listed: Global("X", ...)
-- anywhere in game code, and `function X(` at the start of a line (G.2: the
-- client allows implicit global functions, not variables). A top-level
-- `X = <function>` is legal in the client too but cannot be told from a
-- variable by reading it, so those go into config({ globals = {...} }) by name.

local here = (...):gsub("%.allods$", "")
local runtime = require(here .. ".allods_runtime")

local M = {}

-- In the client, forbidden by the rules rather than by the sandbox. Most of the
-- API never raises (the error goes to the client log and the call returns
-- normally, so pcall reports success over a garbage result); the simple API
-- (most widget methods) does raise, and pcall would hide the error the script
-- error handler should log. Either way code that looks guarded is not (E.1).
local POLICY_BANNED = { pcall = true, xpcall = true }

-- The runtime std without the names in `drop`.
local function surface_without(drop)
	local read_globals = {}
	for key, value in pairs(runtime.read_globals) do
		if type(key) == "number" then
			if not drop[value] and value ~= "_G" then
				read_globals[#read_globals + 1] = value
			end
		elseif not drop[key] then
			read_globals[key] = value
		end
	end
	-- As luacheck's own stds have it: `local M = _G.M; M.x = 1` writes into a
	-- declared table, which the client allows. A bare `_G.X = 1` goes through
	-- the same door and is caught by review, not here (G.1).
	return { read_globals = read_globals, globals = { _G = { other_fields = true, read_only = false } } }
end

-- Every name of the surface, as writable globals with any fields: what a test
-- harness assigns its mocks to.
local function surface_as_mocks()
	local globals = {}
	for key, value in pairs(runtime.read_globals) do
		globals[#globals + 1] = type(key) == "number" and value or key
	end
	table.sort(globals)
	return { globals = globals }
end

-- .allods-lint: one `<kind> <path prefix>` per line, `#` starts a comment.
-- Kinds: exclude, tests, probe, luals-skip. lint.sh reads the same file, so the
-- two tools cannot disagree about which profile a file is under.
local KINDS = { exclude = true, tests = true, probe = true, ["luals-skip"] = true }

local function read_lint_paths(path)
	local kinds = { exclude = {}, tests = {}, probe = {}, ["luals-skip"] = {} }
	local file = io.open(path, "r")
	if not file then
		return kinds
	end
	local number = 0
	for line in file:lines() do
		number = number + 1
		line = line:gsub("#.*$", "")
		local kind, prefix = line:match("^%s*(%S+)%s+(%S+)%s*$")
		if kind then
			if not KINDS[kind] then
				file:close()
				error(("%s:%d: unknown kind '%s'"):format(path, number, kind))
			end
			table.insert(kinds[kind], prefix)
		elseif line:match("%S") then
			file:close()
			error(("%s:%d: expected '<kind> <path prefix>'"):format(path, number))
		end
	end
	file:close()
	return kinds
end

local function starts_with_any(path, prefixes)
	for _, prefix in ipairs(prefixes) do
		if path:sub(1, #prefix) == prefix then
			return true
		end
	end
	return false
end

-- The repository's Lua files as git sees them, untracked ones included: a new
-- file must be linted before its first commit, not after.
local function lua_files()
	local pipe = io.popen("git ls-files -z --cached --others --exclude-standard -- '*.lua' 2>/dev/null")
	if not pipe then
		return {}
	end
	local listing = pipe:read("*a")
	pipe:close()
	-- Split on NUL with a plain find: a NUL in a pattern is not portable
	-- across the Lua versions luacheck may run on.
	local files, from = {}, 1
	while from <= #listing do
		local nul = listing:find("\0", from, true) or #listing + 1
		files[#files + 1] = listing:sub(from, nul - 1)
		from = nul + 1
	end
	return files
end

-- The file's code with comments blanked out, so a commented-out Global() or
-- function declares nothing.
local function strip_comments(text)
	text = text:gsub("%-%-%[(=*)%[.-%]%1%]", "")
	return (text:gsub("%-%-[^\n]*", ""))
end

local function discover(files, kinds)
	local game, tests = {}, {}
	for _, name in ipairs(files) do
		if not starts_with_any(name, { "tools/allods-lua/" }) then
			local file = io.open(name, "r")
			if file then
				local code = strip_comments(file:read("*a"))
				file:close()
				local in_tests = starts_with_any(name, kinds.tests)
				local into = in_tests and tests or game
				for declared in code:gmatch("Global%s*%(%s*[\"']([%a_][%w_]*)[\"']") do
					into[declared] = true
				end
				for line in code:gmatch("[^\n]+") do
					local fn = line:match("^function%s+([%a_][%w_]*)%s*%(")
					if fn then
						into[fn] = true
					end
					-- A harness shares its helpers between test files through
					-- top-level assignments, and keeps its own state in `__name`
					-- globals or `_G.name` fields set from anywhere; the client's
					-- rule does not apply there (T.4).
					if in_tests then
						local assigned = line:match("^([%a_][%w_]*)%s*=[^=]") or line:match("^%s*(__[%w_]+)%s*=[^=]")
						if assigned then
							into[assigned] = true
						end
						for through_g in line:gmatch("_G%.([%a_][%w_]*)%s*=[^=]") do
							into[through_g] = true
						end
					end
				end
			end
		end
	end
	return game, tests
end

local function sorted_keys(set)
	local list = {}
	for key in pairs(set) do
		list[#list + 1] = key
	end
	table.sort(list)
	return list
end

-- A path prefix as a luacheck glob that matches everything under it.
local function glob(prefix)
	if prefix:sub(-1) == "/" then
		return prefix .. "**"
	end
	return prefix
end

-- The options table a .luacheckrc returns.
--   opts.globals   names this repository declares in a way discovery cannot
--                  see: a top-level `X = <function>`, a wrapper around Global()
--   opts.external  names another addon or library defines before this code
--                  runs (LibStub from a vendored LibAce the tree does not hold)
--   opts.test_globals  names a harness sets from inside a function without the
--                  `__` prefix discovery recognises
function M.config(opts)
	opts = opts or {}
	local kinds = read_lint_paths(".allods-lint")
	local game, tests = discover(lua_files(), kinds)
	for _, name in ipairs(opts.globals or {}) do
		game[name] = true
	end
	for _, name in ipairs(opts.test_globals or {}) do
		tests[name] = true
	end

	local config = {
		stds = {
			allods = surface_without(POLICY_BANNED),
			allods_probe = surface_without({}),
			allods_mocks = surface_as_mocks(),
		},
		std = "allods",
		globals = sorted_keys(game),
		read_globals = opts.external or {},
		-- A leading underscore is how code says "unused on purpose"; an unused
		-- `self`, implicit or spelt out, is a method keeping the shape of its
		-- interface, as is an unused `...` in a signature that accepts extra
		-- arguments; and a method defined inside a method has its own `self`
		-- by the colon syntax alone (NL.2).
		ignore = { "2../_.*", "212/self", "212/%.%.%.", "432/self" },
		-- No line limit: format strings and localized text are wide (NL.3).
		max_line_length = false,
		-- A function past 50 branches is several functions (F.6).
		max_cyclomatic_complexity = 50,
		exclude_files = {},
		files = {},
	}
	for _, prefix in ipairs(kinds.exclude) do
		table.insert(config.exclude_files, glob(prefix))
	end
	config.exclude_files[#config.exclude_files + 1] = "tools/allods-lua/**"
	for _, prefix in ipairs(kinds.probe) do
		config.files[glob(prefix)] = { std = "allods_probe" }
	end
	-- Not allow_defined_top: luacheck carries a global defined that way into
	-- every file of the run, so a harness's `common = {...}` would switch off
	-- the field checks of the game code linted beside it. The harness's own
	-- top-level names come from discovery instead.
	for _, prefix in ipairs(kinds.tests) do
		config.files[glob(prefix)] = {
			std = "luajit+allods_mocks",
			globals = sorted_keys(tests),
			-- A mock repeats the engine function's signature (T.2); the names
			-- it does not use document that signature rather than a slip.
			unused_args = false,
			-- Each `do` block is a scenario of its own, and reusing the file's
			-- names inside one is how it isolates itself.
			ignore = { "421" },
			-- A harness's main chunk is its list of scenarios; its branches
			-- are the cases, not one function's logic (T.4).
			max_cyclomatic_complexity = false,
		}
	end
	return config
end

return M
