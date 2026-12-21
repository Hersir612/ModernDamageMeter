-- SPDX-License-Identifier: GPL-3.0-or-later
-- ModernDamageMeter :: Scripts/Utils.lua — low-level helpers (WString boundary and chat).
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

-- user-facing line in the "Дополнения" chat channel
function chatSay(text)
	userMods.SendSelfChatMessage(ToWS("[MDM] " .. tostring(text)), "notice")
end
