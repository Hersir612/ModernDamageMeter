-- The language checks of the Allods-Lua gate: rules of docs/core.md that
-- luacheck and lua-language-server do not hold, decided on the syntax tree.
--
-- usage: <lua> core-check.lua <file.lua> ...
--
-- Runs on the interpreter luacheck runs on and borrows its parser
-- (luacheck.decoder + luacheck.parser). That API is internal to luacheck, so
-- lint.sh pins the luacheck version this was written against.
--
-- A check here reports only what is wrong whatever the data: a construct that
-- is a bug in every program, not a smell. What needs knowing the data stays a
-- [review] rule of core.md.
--
-- An exception is a directive on the line it excuses, naming its entry:
--   local x = f() and nil or y -- core: ignore Nil.2 (docs/lua-exceptions.md#3)
-- This script reports a directive on a line of its own, one without an entry
-- number, and one that excuses nothing; lint.sh checks that the entry exists.
--
-- Output: `file:line:col: [core:<rule>] message`, one finding per line.
-- Exit: 0 no findings, 1 findings, 2 a file could not be read.

local decoder = require "luacheck.decoder"
local parser = require "luacheck.parser"

local function unparen(node)
	while node and node.tag == "Paren" do
		node = node[1]
	end
	return node
end

-- Every node below `node`, depth first; `enter(child)` returns false to skip
-- the child's subtree.
local function walk(node, enter)
	for index = 1, #node do
		local child = node[index]
		if type(child) == "table" then
			if enter(child) ~= false then
				walk(child, enter)
			end
		end
	end
end

-- The statement lists a statement holds, in source order. Function bodies are
-- not among them: a function is another scope and another time.
local function nested_blocks(statement)
	local tag = statement.tag
	if tag == "Do" then
		return { statement }
	elseif tag == "While" then
		return { statement[2] }
	elseif tag == "Repeat" then
		return { statement[1] }
	elseif tag == "Fornum" or tag == "Forin" then
		return { statement[#statement] }
	elseif tag == "If" then
		local blocks = {}
		for index = 2, #statement, 2 do
			blocks[#blocks + 1] = statement[index]
		end
		if #statement % 2 == 1 then
			blocks[#blocks + 1] = statement[#statement]
		end
		return blocks
	end
	return {}
end

local function is_table_remove(node, aliases)
	node = unparen(node)
	if node.tag == "Index" then
		local base, key = node[1], node[2]
		return base.tag == "Id" and base[1] == "table" and key.tag == "String" and key[1] == "remove"
	end
	return node.tag == "Id" and aliases[node[1]] == true
end

-- F.3: a table built from `...` alone.
local function is_dots_table(node)
	node = unparen(node)
	return node ~= nil and node.tag == "Table" and #node == 1 and node[1].tag == "Dots"
end

local Checker = {}
Checker.__index = Checker

function Checker.new(file, source)
	local self = setmetatable({ file = file, source = source, findings = {}, line_starts = { 1 } }, Checker)
	for position in source:gmatch("\n()") do
		self.line_starts[#self.line_starts + 1] = position
	end
	return self
end

-- Line and column of a byte offset.
function Checker:position(offset)
	local low, high = 1, #self.line_starts
	while low < high do
		local middle = math.floor((low + high + 1) / 2)
		if self.line_starts[middle] <= offset then
			low = middle
		else
			high = middle - 1
		end
	end
	return low, offset - self.line_starts[low] + 1
end

function Checker:report(node, rule, message)
	local line, column = self:position(node.offset)
	self.findings[#self.findings + 1] = { line = line, column = column, rule = rule, message = message }
end

-- Source text of a node, for comparing two expressions by what they say.
function Checker:text(node)
	return self.source:sub(node.offset, node.end_offset)
end

-- Nil.2: `x and nil or y` and `x and false or y` are y whatever x is.
function Checker:check_and_or(node)
	if node.tag ~= "Op" or node[1] ~= "or" then
		return
	end
	local left = unparen(node[2])
	if left.tag == "Op" and left[1] == "and" then
		local middle = unparen(left[3])
		if middle.tag == "Nil" or middle.tag == "False" then
			self:report(node, "Nil.2", ("`and %s or` always yields the right-hand side; write an if")
				:format(middle.tag == "Nil" and "nil" or "false"))
		end
	end
end

-- Tab.3: removing from the sequence an ascending loop walks by its length
-- skips the element that slides into the removed slot. A remove the loop
-- leaves right after (`return` or `break` next in the same block) is fine.
function Checker:check_remove_in_walk(fornum, aliases)
	local limit, body = unparen(fornum[3]), fornum[#fornum]
	local step = fornum[5] and fornum[4] or nil
	local ascending = step == nil or (step.tag == "Number" and (tonumber(step[1]) or 0) > 0)
	if not (ascending and limit.tag == "Op" and limit[1] == "len") then
		return
	end
	local walked = self:text(unparen(limit[2]))
	local function removal_in(statement)
		local found
		local function look(node)
			if node.tag == "Function" then
				return false
			end
			if not found and node.tag == "Call" and is_table_remove(node[1], aliases) and node[2]
				and self:text(unparen(node[2])) == walked then
				found = node
			end
		end
		if look(statement) ~= false then
			walk(statement, look)
		end
		return found
	end
	local function scan(block)
		for index, statement in ipairs(block) do
			local nested = nested_blocks(statement)
			if #nested > 0 then
				for _, inner in ipairs(nested) do
					scan(inner)
				end
			else
				local call = removal_in(statement)
				local after = block[index + 1]
				if call and not (after and (after.tag == "Return" or after.tag == "Break")) then
					self:report(call, "Tab.3",
						("table.remove(%s, ...) inside `for ..., #%s`: walk down from the end, or build a new list")
							:format(walked, walked))
				end
			end
		end
	end
	scan(body)
end

-- F.5: the loop keeps its own counter; assigning the variable changes nothing
-- but the reader's idea of what the next iteration sees.
function Checker:check_loop_variable(fornum)
	local name = fornum[1][1]
	local function binds(names)
		for _, bound in ipairs(names) do
			if bound[1] == name then
				return true
			end
		end
		return false
	end
	local function scan(block)
		for _, statement in ipairs(block) do
			if statement.tag == "Set" then
				for _, target in ipairs(statement[1]) do
					if target.tag == "Id" and target[1] == name then
						self:report(target, "F.5", ("assignment to the loop variable '%s' does not change the iteration"):format(name))
					end
				end
			end
			local rebound = (statement.tag == "Fornum" and statement[1][1] == name)
				or (statement.tag == "Forin" and binds(statement[1]))
			if not rebound then
				for _, inner in ipairs(nested_blocks(statement)) do
					scan(inner)
				end
			end
			-- From a `local` of the same name on, the name is another variable.
			if (statement.tag == "Local" and binds(statement[1]))
				or (statement.tag == "Localrec" and statement[1][1][1] == name) then
				return
			end
		end
	end
	scan(fornum[#fornum])
end

function Checker:check(ast)
	-- `local tremove = table.remove` anywhere in the file: the same function.
	local aliases = {}
	walk(ast, function(node)
		if node.tag == "Local" and node[2] then
			for index, declared in ipairs(node[1]) do
				local value = node[2][index]
				if value and is_table_remove(value, {}) then
					aliases[declared[1]] = true
				end
			end
		end
	end)

	-- F.3 follows `local args = {...}` within one function.
	local function visit(block, dots_tables)
		walk(block, function(node)
			if node.tag == "Function" then
				visit(node[2], {})
				return false
			end
			self:check_and_or(node)
			if node.tag == "Fornum" then
				self:check_remove_in_walk(node, aliases)
				self:check_loop_variable(node)
			elseif node.tag == "Local" and node[2] then
				for index, declared in ipairs(node[1]) do
					dots_tables[declared[1]] = is_dots_table(node[2][index]) or nil
				end
			elseif node.tag == "Op" and node[1] == "len" then
				local operand = unparen(node[2])
				if is_dots_table(operand) or (operand.tag == "Id" and dots_tables[operand[1]]) then
					self:report(node, "F.3", "`#` of a table built from `...` stops at the first nil argument; use select(\"#\", ...)")
				end
			end
		end)
	end
	visit(ast, {})
end

-- Directives: `-- core: ignore <rule>[, <rule>] (docs/lua-exceptions.md#N)`.
-- Returns the findings they leave, plus the directive findings.
function Checker:apply_directives(comments, code_lines)
	local excused = {} -- [line][rule] = true
	local directive_findings = {}
	local function complain(line, message)
		directive_findings[#directive_findings + 1] = { line = line, column = 1, rule = "directive", message = message }
	end
	for _, comment in ipairs(comments) do
		local text = comment.contents
		if text:match("^%s*core:") then
			local line = self:position(comment.offset)
			local rules = text:match("^%s*core:%s*ignore%s+([%w%.,%s]-)%s*%(")
				or text:match("^%s*core:%s*ignore%s+([%w%.,%s]+)$")
			if not code_lines[line] then
				complain(line, "a core directive excuses the line it is on; put it there, not on a line of its own")
			elseif not text:match("lua%-exceptions%.md#%d+") then
				complain(line, "a core directive must name its entry: (docs/lua-exceptions.md#N)")
			end
			if rules and rules:match("%a+%.%d+") then
				excused[line] = excused[line] or {}
				for rule in rules:gmatch("%a+%.%d+") do
					excused[line][rule] = true
				end
			else
				complain(line, "expected `core: ignore <rule> (docs/lua-exceptions.md#N)`")
			end
		end
	end

	local kept, used = {}, {}
	for _, finding in ipairs(self.findings) do
		local rules = excused[finding.line]
		if rules and rules[finding.rule] then
			used[finding.line .. " " .. finding.rule] = true
		else
			kept[#kept + 1] = finding
		end
	end
	-- A directive that excuses nothing is stale, the same as a luacheck one (P.3).
	for line, rules in pairs(excused) do
		for rule in pairs(rules) do
			if not used[line .. " " .. rule] then
				complain(line, ("this directive excuses no %s finding any more; remove it and its entry if unused"):format(rule))
			end
		end
	end
	for _, finding in ipairs(directive_findings) do
		kept[#kept + 1] = finding
	end
	self.findings = kept
end

local function check_file(file)
	local handle = io.open(file, "rb")
	if not handle then
		io.stderr:write(("core-check: cannot read %s\n"):format(file))
		return nil
	end
	local source = handle:read("*a")
	handle:close()
	local checker = Checker.new(file, source)
	-- The parser throws a SyntaxError on broken code; that is luacheck's
	-- finding (E011), not ours, and the gate reports it already.
	local parsed, ast, comments, code_lines = pcall(parser.parse, decoder.decode(source))
	if parsed then
		checker:check(ast)
		checker:apply_directives(comments, code_lines)
	end
	return checker.findings
end

local total, unreadable = 0, false
for index = 1, select("#", ...) do
	local file = (select(index, ...))
	local findings = check_file(file)
	if findings then
		for _, finding in ipairs(findings) do
			local tag = finding.rule == "directive" and "gate:directive" or "core:" .. finding.rule
			io.write(("%s:%d:%d: [%s] %s\n"):format(file, finding.line, finding.column, tag, finding.message))
		end
		total = total + #findings
	else
		unreadable = true
	end
end
os.exit(unreadable and 2 or (total > 0 and 1 or 0))
