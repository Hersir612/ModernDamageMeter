-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/Utils.lua — low-level helpers (WString boundary, safe calls).
-- Global functions are the Allods idiom (implicit-global functions are allowed; variables are not).

-- Lua string -> WString
function ToWS(s)
	if (type(s) == "userdata") then return s end
	return userMods.ToWString(tostring(s or ""))
end

-- WString -> Lua string ("" on failure)
function FromWS(ws)
	if (type(ws) == "string") then return ws end
	local s = userMods.FromWString(ws)
	return s or ""
end

-- pcall wrapper: result, or nil on error (avatar.*/object.* throw before login)
function safeCall(fn, ...)
	if (type(fn) ~= "function") then return nil end
	local ok, a, b, c, d = pcall(fn, ...) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
	if (ok) then return a, b, c, d end
	return nil
end

-- user-facing line in the "Дополнения" chat channel
function chatSay(text)
	pcall(userMods.SendSelfChatMessage, ToWS("[MDM] " .. tostring(text)), "notice") -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
end
