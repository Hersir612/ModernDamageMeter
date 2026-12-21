-- SPDX-License-Identifier: GPL-3.0-or-later
-- Headless proof of the hover tooltip (Details!-style cooltip): blocks one under another, each
-- with a "Title | Amount | %" head and its rows. Run from repo root:
--   luajit tests/window/test_tooltip.lua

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
	if (ok) then print(string.format("  ok   %-40s = %s", label, tostring(got)))
	else fails = fails + 1; print(string.format("  FAIL %-40s = %s (want %s)", label, tostring(got), tostring(want))) end
end

-- mock DF: panel + labels (record text/shown) + pictures (record texture/shown)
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
	function l:SetText(t) self._text = t end
	function l:GetText() return self._text end
	function l:Show() self._shown = true end
	function l:Hide() self._shown = false end
	return l
end
function mockDF:CreatePicture()
	local p = {_shown = false}
	function p:SetPoint() end
	function p:SetTexture(t) self._tex = t end
	function p:GetTexture() return self._tex end
	function p:Show() self._shown = true end
	function p:Hide() self._shown = false end
	return p
end

local tt = MDM.CreateTooltip(mockDF, "TT")

--------------------------------------------------------------------------------
print("== blocks render one under another ==")
tt:SetBlocks({
	{title = "Spells", amountTitle = "Amount", rows = {
		{name = "Fireball", amount = "4.5K", pct = "90.0%", icon = "tex:fb"},
		{name = "Melee",    amount = "500",  pct = "10.0%"},
	}},
	{title = "Targets", amountTitle = "Amount", rows = {
		{name = "Boss", amount = "3.0K", pct = "60.0%"},
		{name = "Add",  amount = "2.0K", pct = "40.0%"},
	}},
})
eq("block 1 title", tt.heads[1].name:GetText(), "Spells")
eq("block 1 amount head", tt.heads[1].amt:GetText(), "Amount")
eq("block 1 percent head, from the locale", tt.heads[1].pct:GetText(), L.TIP_PCT)
eq("row1 name", tt.rows[1].name:GetText(), "Fireball")
eq("row1 percent", tt.rows[1].pct:GetText(), "90.0%")
eq("row1 icon shown", tt.rows[1].icon:GetTexture(), "tex:fb")
eq("row1 icon visible", tt.rows[1].icon._shown, true)
eq("row2 name", tt.rows[2].name:GetText(), "Melee")
eq("row2 icon hidden (no texture)", tt.rows[2].icon._shown, false)
eq("block 2 title shown", tt.heads[2].name._shown and tt.heads[2].name:GetText(), "Targets")
eq("block 2 rows follow block 1's", tt.rows[3].name:GetText(), "Boss")
eq("...amount", tt.rows[3].amt:GetText(), "3.0K")
eq("row 5 hidden", tt.rows[5].name._shown, false)
eq("block 3 head hidden", tt.heads[3].name._shown, false)
eq("rows shown", tt.shownRows, 4)

--------------------------------------------------------------------------------
print("== fewer blocks: the rest hides ==")
tt:SetBlocks({{title = "Spells", amountTitle = "Amount", rows = {{name = "X", amount = "1", pct = ""}}}})
eq("block 2 head hidden", tt.heads[2].name._shown, false)
eq("its rows hidden", tt.rows[2].name._shown or tt.rows[3].name._shown, false)
eq("the one row shown", tt.rows[1].name:GetText(), "X")

print("== a plain block has no column heads (the death recap) ==")
tt:SetBlocks({{title = "Death", plain = true, rows = {{name = "-1.0s  Bite (Wolf)", amount = "-500  12%", pct = ""}}}})
eq("title shown", tt.heads[1].name._shown, true)
eq("no amount head", tt.heads[1].amt._shown, false)
eq("no percent head", tt.heads[1].pct._shown, false)
eq("the row's right text is its amount", tt.rows[1].amt:GetText(), "-500  12%")

print("== the row pool is the ceiling ==")
local many = {}
for i = 1, 20 do many[i] = {name = "r" .. i, amount = "1", pct = ""} end
tt:SetBlocks({{title = "A", rows = many}, {title = "B", rows = many}})
eq("30 rows at most (12 + 8 + 6 + the split's 4)", tt.shownRows, 30)
eq("the second block is cut, not dropped", tt.rows[21].name:GetText(), "r1")

--------------------------------------------------------------------------------
print("== dynamic width: panel sizes to content ==")
tt:SetBlocks({{title = "S", amountTitle = "A", rows = {{name = "X", amount = "1", pct = "2%"}}}})
local narrow = tt.panel._w
eq("narrow tooltip < old fixed 330", narrow < 330, true)
tt:SetBlocks({{title = "S", amountTitle = "A", rows = {{name = string.rep("W", 30), amount = "1", pct = "2%"}}}})
eq("a longer name widens the tooltip", tt.panel._w > narrow, true)
tt:SetBlocks({})
eq("no blocks: nothing shown, nothing breaks", tt.shownRows, 0)

print(string.format("%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
