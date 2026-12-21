---@meta
-- What lua-language-server should know beyond allods_api.lua, the stubs
-- generated from the API cards.
--
-- The client's LuaJIT carries the math and table extensions of the OpenResty
-- fork. No API card documents them, so the generator cannot produce them; the
-- signatures follow the emulator's implementation (AOUIEditor-qt,
-- src/emu/host_common.cpp), which follows the client.
--
-- Anything else belongs in the generator: a card it misreads is fixed there
-- (AOUIEditor-qt, src/io/api_card.cpp), not patched over here. A function the
-- client has and no card documents already gets a stub taking anything.

---@param value number
---@return number
function math.sign(value) end

---@param value number
---@param limit? integer digits after the point; 0 rounds to an integer
---@return number
function math.round(value, limit) end

---@param value number
---@param low? number
---@param high? number
---@return number
function math.clamp(value, low, high) end

--- Cyclic within [low, high): wrap(5, 0, 5) is 0.
---@param value number
---@param low number
---@param high number
---@return number
function math.wrap(value, low, high) end

--- A shallow copy.
---@generic T: table
---@param source T
---@return T
function table.clone(source) end

--- A shallow copy.
---@generic T: table
---@param source T
---@return T
function table.sclone(source) end

--- Every key, the hash part included: # counts the array part only.
---@param source table
---@return integer
function table.nkeys(source) end
