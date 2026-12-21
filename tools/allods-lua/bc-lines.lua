-- Reads the output of `luac5.1 -s` on stdin and writes it back with every
-- function's linedefined and lastlinedefined set to zero.
--
-- Stripped PUC bytecode drops line info and local names but keeps those two
-- fields in each function header, so a comment line added or removed above a
-- function would otherwise read as a change of code. Nothing else is touched:
-- the walk checks that it consumed the input exactly, so a format it does not
-- understand fails loudly instead of being compared half-read.
--
-- Used by bc-neutral.sh; runs under luajit or any Lua 5.1.

local data = io.read("*a")
assert(data:sub(1, 4) == "\27Lua" and data:byte(5) == 0x51, "not Lua 5.1 bytecode")
local little = data:byte(7) == 1
local size_int, size_t, size_instruction, size_number = data:byte(8), data:byte(9), data:byte(10), data:byte(11)
local HEADER = 12

local pos = HEADER + 1
local copied = pos
local out = { data:sub(1, HEADER) }

local function unsigned(bytes)
	local value = 0
	for i = 0, bytes - 1 do
		local b = data:byte(pos + i)
		value = little and value + b * 256 ^ i or value * 256 + b
	end
	pos = pos + bytes
	return value
end

-- Writes what was read so far unchanged, then `bytes` zero bytes in place of
-- the next field.
local function zeroed(bytes)
	out[#out + 1] = data:sub(copied, pos - 1)
	out[#out + 1] = string.rep("\0", bytes)
	pos = pos + bytes
	copied = pos
end

local CONSTANT_SIZE = { [0] = 0, [1] = 1, [3] = size_number } -- nil, boolean, number
local STRING = 4

-- Skips a length-prefixed block of `unit`-byte items. The count is read into
-- a local first: `pos = pos + unsigned(...)` would add to the pos from before
-- the read, since Lua evaluates the left operand first.
local function skip(count_size, unit)
	local count = unsigned(count_size)
	pos = pos + count * unit
end

local function prototype()
	skip(size_t, 1) -- source: empty when stripped
	zeroed(size_int) -- linedefined
	zeroed(size_int) -- lastlinedefined
	pos = pos + 4 -- upvalue count, parameter count, vararg flag, stack size
	skip(size_int, size_instruction) -- code
	for _ = 1, unsigned(size_int) do
		local kind = data:byte(pos)
		pos = pos + 1
		if kind == STRING then
			skip(size_t, 1)
		else
			pos = pos + assert(CONSTANT_SIZE[kind], "unknown constant type " .. tostring(kind))
		end
	end
	for _ = 1, unsigned(size_int) do
		prototype()
	end
	skip(size_int, size_int) -- line info
	for _ = 1, unsigned(size_int) do -- local names, each with its start and end pc
		skip(size_t, 1)
		pos = pos + 2 * size_int
	end
	for _ = 1, unsigned(size_int) do -- upvalue names
		skip(size_t, 1)
	end
end

prototype()
assert(pos == #data + 1, "bytecode not consumed exactly")
out[#out + 1] = data:sub(copied)
io.write(table.concat(out))
