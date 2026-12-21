-- SPDX-License-Identifier: GPL-3.0-or-later
-- Reads a client config file (data/Mods/Configs/<Addon>/user.cfg) the way the client wrote it: a
-- text tree of `t_b key` ... `t_e key` tables, `i_k_b key` ... `i_k_e key` around a table's integer
-- keys, and `key=value` leaves (a number, true/false, or l"text"), CRLF line ends, one space of
-- indent per level. Returns the per-character sections as plain tables together with the bytes each
-- one takes in the file — the fixture the byte model (MDM.CfgBytes) and the migration are checked
-- against.
--
--   local sections = dofile("tests/mock/cfg_reader.lua").avatarSections(path)
--   sections[i] = {avatar = "(longId, 1195315)", data = {...}, bytes = 12345678}

local M = {}

local function leaf(text)
	if (text == "true") then return true end
	if (text == "false") then return false end
	local s = text:match('^l"(.*)"$')
	if (s) then return s end
	return tonumber(text) or text
end

-- the whole file as one tree; every table node also gets its byte span in `spans[node]`
function M.read(path)
	local f = assert(io.open(path, "rb"))
	local root, spans = {}, {}
	local stack = {{node = root, index = false}}
	local opened = {}   -- [depth] = byte offset its t_b line started at
	local offset = 0
	for raw in f:lines() do
		local lineBytes = #raw + 1
		local line = raw:gsub("\r$", ""):gsub("^\239\187\191", "")
		local body = line:match("^ *(.*)$")
		local top = stack[#stack]
		local kind, key = body:match("^([ti]_[kbe_]+) (.*)$")
		if (kind == "t_b") then
			local node = {}
			top.node[top.index and (tonumber(key) or key) or key] = node
			stack[#stack + 1] = {node = node, index = false}
			opened[#stack] = offset + lineBytes
		elseif (kind == "t_e") then
			spans[top.node] = offset - opened[#stack]
			stack[#stack] = nil
		elseif (kind == "i_k_b") then
			top.index = true
		elseif (kind == "i_k_e") then
			top.index = false
		elseif (body ~= "") then
			local k, v = body:match("^(.-)=(.*)$")
			if (k) then top.node[top.index and (tonumber(k) or k) or k] = leaf(v) end
		end
		offset = offset + lineBytes
	end
	f:close()
	return root, spans
end

-- every character's section of the addon: {avatar, data, bytes}
function M.avatarSections(path)
	local root, spans = M.read(path)
	local out = {}
	for _, account in pairs(root.accounts or {}) do
		for _, shard in pairs(type(account) == "table" and account.shards or {}) do
			for avatarKey, avatar in pairs(type(shard) == "table" and shard.avatars or {}) do
				for name, mod in pairs(type(avatar) == "table" and avatar or {}) do
					if (type(mod) == "table" and type(mod.data) == "table") then
						out[#out + 1] = {avatar = avatarKey, section = name, data = mod.data, bytes = spans[mod.data]}
					end
				end
			end
		end
	end
	table.sort(out, function(a, b)
		if (a.avatar ~= b.avatar) then return a.avatar < b.avatar end
		return a.section < b.section
	end)
	return out, root, spans
end

return M
