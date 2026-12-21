-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the ability tooltip (shown on a breakdown spell-icon hover): a gold title + a
-- pixel-wrapped description, the per-glyph width estimate, and the DYNAMIC width (panel + labels
-- size to the widest line). Run from repo root:  luajit tests/window/test_abilitytip.lua

local C = "Scripts/classes/"
dofile(C .. "Core.lua")
dofile("tests/locale_boot.lua")   -- L proxy + English catalog (window/Init read L at load)
dofile("Scripts/window/window.lua")

local MDM = _G.MDM

local fails, checks = 0, 0
local function eq(label, got, want)
	checks = checks + 1
	local ok = (type(got) == "number" and type(want) == "number")
		and math.abs(got - want) < 0.01 or got == want
	if (ok) then print(string.format("  ok   %-46s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-46s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- mock DF: panel + labels record their size (SetSize)
local mockDF = {}
function mockDF:CreatePanel()
	local p = {}
	function p:SetPoint() end
	function p:SetBackgroundColor() end
	function p:SetSize(w, h) self._w, self._h = w, h end
	function p:Show() self._shown = true end
	function p:Hide() self._shown = false end
	return p
end
function mockDF:CreateLabel(parent, text)
	local l = {_text = text or "", _shown = false}
	function l:SetPoint() end
	function l:SetSize(w, h) self._w, self._h = w, h end
	function l:SetText(t) self._text = t end
	function l:GetText() return self._text end
	function l:Show() self._shown = true end
	function l:Hide() self._shown = false end
	return l
end

--------------------------------------------------------------------------------
print("== TextPx: Cyrillic wider than Latin, counts UTF-8 chars ==")
eq("Cyrillic glyph wider than lower-latin", MDM.TextPx("ш") > MDM.TextPx("a"), true)
eq("space is narrow", MDM.TextPx(" ") < MDM.TextPx("a"), true)
eq("4 Cyrillic chars (8.5 each)", MDM.TextPx("один"), 34)        -- 4 chars, not 8 bytes
eq("empty / non-string is 0", MDM.TextPx(nil), 0)

print("== WrapTextPx: lines fit the pixel budget ==")
local lines = MDM.WrapTextPx("один два три четыре пять шесть", 80, 6)
local maxLinePx = 0
for _, ln in ipairs(lines) do local p = MDM.TextPx(ln); if (p > maxLinePx) then maxLinePx = p end end
eq("every line within the px budget", maxLinePx <= 80, true)
eq("wrapped into >1 line", #lines >= 2, true)

--------------------------------------------------------------------------------
print("== ability tip: dynamic width sizes to content, no clip ==")
local at = MDM.CreateAbilityTip(mockDF, "AT")

at:SetContent({name = "Hi", description = "Short."})
local shortW = at.panel._w
eq("short content -> narrow panel", shortW < 120, true)
eq("title shown", at.title._shown, true)

at:SetContent({name = "Адаптивная броня",
	description = "Броня начинает поглощать половину получаемых владельцем повреждений после того, как его здоровье снизится более чем наполовину. Эффект прекратит действовать после разрушения брони."})
local longW = at.panel._w
eq("long content -> wider panel", longW > shortW, true)
eq("wrapped into multiple lines", (function() local n = 0; for _, l in ipairs(at.lines) do if (l._shown) then n = n + 1 end end; return n >= 2 end)(), true)
-- no clip: every shown body line's estimated px fits its label width
local clipped = false
for _, l in ipairs(at.lines) do if (l._shown and MDM.TextPx(l._text) > (l._w or 0)) then clipped = true end end
eq("no line exceeds its label width", clipped, false)
eq("title fits its label too", MDM.TextPx(at.title:GetText()) <= (at.title._w or 0), true)

print("== statistics above the description ==")
at:SetContent({name = "Bite", stats = {"Normal: 15  75.0%", "Critical: 5  25.0%"}, description = "Bites."})
eq("the first lines are the statistics", at.lines[1]:GetText() .. " / " .. at.lines[2]:GetText(), "Normal: 15  75.0% / Critical: 5  25.0%")
eq("a gap, then the description", at.lines[3]:GetText() .. "|" .. at.lines[4]:GetText(), "|Bites.")
at:SetContent({name = "Boss", stats = {"Bite  4.0K  50.0%"}})
eq("statistics alone: no gap, no description", at.lines[1]:GetText(), "Bite  4.0K  50.0%")
eq("...and the next line is hidden", at.lines[2]._shown, false)
local many = {}
for i = 1, 30 do many[i] = "line " .. i end
at:SetContent({name = "Long", stats = many, description = "never shown"})
eq("more lines than the tooltip has: cut at its last one", at.lines[#at.lines]:GetText(), "line " .. #at.lines)

print(string.format("%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
