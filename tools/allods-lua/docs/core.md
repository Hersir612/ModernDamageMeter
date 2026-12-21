# Allods-Lua Core: правила языка

Правила кода на Lua, которые верны независимо от клиента Аллодов: про сам язык, его таблицы,
функции, метатаблицы, числа и строки. Формат взят у C++ Core Guidelines: у правила есть суть,
«почему», пример «плохо / хорошо» и «чем держится». Правила платформы — глобалы клиента, виджеты,
события, кадр — живут в [`conventions.md`](conventions.md), это профиль поверх этого свода.

Свод живёт в репозитории `allods-lua-guidelines` и вендорится в аддоны как
`tools/allods-lua/docs/core.md` вместе с `conventions.md`. Правится только там.

## Введение

- **Язык.** Lua 5.1 в том виде, в каком его исполняет LuaJIT (клиент: LuaJIT, собранный с
  `LUAJIT_ENABLE_LUA52COMPAT`, FFI выключен; версия 2.0.5 или 2.1 — открыто, O.7). Правила
  написаны так, чтобы быть верными и в PUC Lua 5.1, и в LuaJIT с compat и без него. Там, где
  compat меняет поведение (`__len`, `__pairs`, `__ipairs` у таблиц, `table.pack/unpack`), правило
  на это поведение не опирается.
- **Откуда правила.** В первую очередь — из багов, которые мы уже оплатили: у такого правила в
  «Почему» стоит коммит (`репозиторий хэш`). Остальное — из «Programming in Lua», руководства
  Lua 5.1, «Lua Performance Tips» и исходников LuaJIT. Такое правило помечено **по источнику**:
  у нас оно пока не стреляло, и выдавать его за оплаченное нельзя.
- **Номера** стабильны, как в `conventions.md`: снятое правило остаётся с пометкой «(снято)», а
  перенесённое — с пометкой «(перенесено в …)». Номер не переиспользуется. Префиксы этого свода
  не пересекаются с префиксами `conventions.md`.

## Как читать

- **Чем держится** — те же пометки, что в `conventions.md`, и ещё две:
  - `[core ID]` — `tools/allods-lua/core-check.lua`, ступень гейта `lint.sh`. Проверяет по
    синтаксическому дереву и ловит только то, что ошибочно при любых данных;
  - `[check]` — `scripts/check.sh` аддона: каждый файл компилируется `luajit -bl`.
- **Отступление** от правила с `[core ID]` — пункт `docs/lua-exceptions.md` и директива на той
  же строке: `x = a and nil or b -- core: ignore Nil.2 (docs/lua-exceptions.md#3)`.
- **Примеры исполняются.** Каждый блок `lua example=<ID> bad|good` из этого файла
  `tests/examples.sh` прогоняет под LuaJIT и под PUC Lua 5.1. Пример «плохо» своими `assert`
  показывает сбой, пример «хорошо» — верный результат. Если пример перестал это показывать,
  тест падает. Функция `fails(f, text)` — помощник прогона: истина, если `f()` бросает ошибку,
  в тексте которой есть `text`. Блок с `run=no` не исполняется, причина указана рядом.
- Примеры — код на стоковом Lua, а не код аддона. В игровом коде `pcall`, `loadstring`,
  `collectgarbage` и `_G` подчиняются `conventions.md`: в клиенте `pcall` запрещён (E.1) —
  большая часть API не бросает вовсе, а там, где бросает, `pcall` прячет ошибку.

## Ph. Философия

Правила ниже выводятся из этих четырёх.

### Ph.1 У значения один смысл
`nil` значит «нет» или «не знаю», `false` значит «выключено», `""` значит «пусто». Когда одно
значение несёт два смысла, код, который читает один смысл, ломает другой.
**Почему:** так появились баги Nil.4 и Nil.5: кэш, где `nil` значил и «перерисовать», и «выключено».
```lua example=Ph.1 bad
local cache = {}             -- nil: «не знаю, перерисуй», и nil же: «метки нет»
local drawn = 0
local function setMark(mark)
	if cache.mark == mark then return end
	cache.mark = mark
	drawn = drawn + 1
end
setMark(nil)                 -- «сними метку» на новой записи
assert(drawn == 0)           -- «не знаю» приняли за «нет»: снятие не нарисовано
```
```lua example=Ph.1 good
local cache = {}             -- nil: «не знаю»; "off": «метки нет»
local drawn = 0
local function setMark(mark)
	if cache.mark == mark then return end
	cache.mark = mark
	drawn = drawn + 1
end
setMark("off")
assert(drawn == 1)
```
**Чем держится:** `[review]`.

### Ph.2 Ошибка — громко и рано
Если значение обязано быть, его отсутствие — ошибка там, где оно обнаружено. `x or 0` и
`tonumber(x) or 0` на обязательных данных превращают ошибку в правдоподобное неверное число,
которое потом приходится искать по экрану.
**Почему:** MSBT `eaaa6c0` — поля события, которого нет, читались как `nil`, `or 0` это прятал, и
урон всегда показывался нулём.
```lua example=Ph.2 bad
local event = { amout = 120 }        -- опечатка в имени поля у источника
local shown = event.amount or 0
assert(shown == 0)                   -- урон «0», а не ошибка
```
```lua example=Ph.2 good
local event = { amout = 120 }
local function amountOf(e)
	return assert(e.amount, "event without amount")
end
assert(fails(function() return amountOf(event) end, "without amount"))
```
Умолчание уместно там, где отсутствие законно (необязательная настройка), и ставится один раз
на границе (Num.2).
**Чем держится:** `[review]`.

### Ph.3 Не опираться на неопределённое
Граница `#` у таблицы с дырой, порядок `pairs`, добавление ключей во время обхода — поведение,
которое язык не обещает. Такой код работает, пока повезло с реализацией и сборкой таблицы.
**Почему:** ModernUI `f60a7bc` — `#` палитры с `nil` в `[1]` давал верное число случайно (Tab.2).
```lua example=Ph.3 bad
local list = { "a", "b", nil, "d" }
local n = #list
assert(n ~= 3)                      -- элементов три, а # — любая граница: здесь 4
```
```lua example=Ph.3 good
local palette = { n = 3, [2] = "red", [3] = "green" }  -- длина названа явно
assert(palette.n == 3)
```
**Чем держится:** `[review]`; частные случаи — Tab.1–Tab.5.

### Ph.4 Проверяемое инструментом лучше соглашения
То, что может проверить luacheck, lua-language-server или `core-check.lua`, записывается так,
чтобы проверка работала: локаль, а не глобал; аннотация типа, а не комментарий; явное имя, а не
позиция в списке.
**Почему:** гейт нашёл за один проход два бага MBM (`3c826b8`) и пять копий Nil.2 в ModernUI,
которые ревью пропускало с мая.
```lua example=Ph.4 bad
local function area(size) return size.w * size.h end -- «size: {w, h}» знает только автор
assert(fails(function() return area({ width = 2, height = 3 }) end, "arithmetic"))
```
```lua example=Ph.4 good
---@class Size
---@field w number
---@field h number

---@param size Size
local function area(size) return size.w * size.h end -- LuaLS проверит поля у вызова
assert(area({ w = 2, h = 3 }) == 6)
```
**Чем держится:** `[review]`; `conventions.md` P.8 — аннотация вместо подавления.

## Nil. nil, false и пустота

### Nil.1 Ложны только `nil` и `false`
`0` и `""` истинны. `if count then` проверяет «число есть», а не «число не ноль».
**Почему:** по источнику (руководство Lua 5.1, §2.4.4).
```lua example=Nil.1 bad
local unread = 0
local badge = false
if unread then badge = true end
assert(badge)                     -- «0 непрочитанных» зажёг значок
```
```lua example=Nil.1 good
local unread = 0
local badge = unread > 0
assert(not badge)
```
**Чем держится:** `[review]`.

### Nil.2 `a and b or c` — только при заведомо истинном `b`
Если `b` бывает `nil` или `false`, выражение даёт `c`. Здесь нужен `if`.
Частный случай `a and b or nil`, где `b` — таблица или `nil`, верен всегда: при ложном `b`
результат и так `nil`.
Перенесено из `conventions.md` E.7.
**Почему:** MSBT `41229be` — `v and nil or true` давал `true` при любом `v`, и выключенную
область нельзя было включить обратно. MDM `c578f7e` — `type(m) == "table" and m.id or m`
при `m.id == nil` отдавал саму таблицу вместо id. ModernUI (найдено гейтом 2026-09-28) —
`dead and nil or info` в пяти файлах с мая передавал мёртвому юниту его `info`. В четырёх местах
это маскировала заливка на 100%, о которую обрезается щит поглощения; в рейде маски нет.
Баг прожил четыре месяца именно потому, что его не было видно.
```lua example=Nil.2 bad
local function overrideFor(enabled)
	return enabled and nil or true   -- задумано: включено → nil, выключено → true
end
assert(overrideFor(true) == true)    -- а при «включено» тоже true
```
```lua example=Nil.2 good
local function overrideFor(enabled)
	if enabled then return nil end
	return true
end
assert(overrideFor(true) == nil and overrideFor(false) == true)
-- частный случай: c = nil, b — таблица или nil
local info = { absorb = 5 }
local function absorbInfo(dead) return not dead and info or nil end
assert(absorbInfo(true) == nil and absorbInfo(false) == info)
```
**Чем держится:** `[core Nil.2]` — когда `b` — литерал `nil` или `false`; переменная `b` — `[review]`.

### Nil.3 `x or default` не видит сторожей
Если источник отдаёт на промахе не `nil`, а заглушку (`"?KEY?"` прокси локали, `""`, `0`),
`or` её не заменит. Проверяется сам сторож или спрашивается источник.
**Почему:** MBM `937a91b` — `L[k] or tostring(zoneId)`: прокси локали на промахе отдаёт
`"?KEY?"`, и имя зоны не подставлялось никогда.
```lua example=Nil.3 bad
local strings = {}
local L = setmetatable({}, { __index = function(_, key) return strings[key] or ("?" .. key .. "?") end })
local label = L.ZONE_42 or "Zone 42"
assert(label == "?ZONE_42?")         -- запасной вариант не сработал
```
```lua example=Nil.3 good
local strings = {}
local L = setmetatable({}, { __index = function(_, key) return strings[key] or ("?" .. key .. "?") end })
local function text(key, fallback)
	if strings[key] == nil then return fallback end
	return L[key]
end
assert(text("ZONE_42", "Zone 42") == "Zone 42")
```
**Чем держится:** `[review]`.

### Nil.4 «Не знаю» — отдельно от «пусто»
Кэш, у которого `nil` значит «не знаю, перерисуй», хранит «пусто» или «выключено» своим
значением: `""`, `"off"`, `false`.
**Почему:** ModernUI `4faf3d1` — у новой плашки подпись дебаффов `nil`, у очищенной тоже `nil`,
и плашка из пула приходила с иконками прошлого юнита. ModernUI `1287fd1` — сброс кэша в `nil`
«съедал» команду «снять метку».
```lua example=Nil.4 bad
local rec = { debuffs = "dot" }      -- плашка из пула
local function recycle(r) r.debuffs = nil end
local function paint(r, sig)
	if r.debuffs == sig then return false end  -- false: рисовать не надо
	r.debuffs = sig
	return true
end
recycle(rec)
assert(paint(rec, nil) == false)     -- «без дебаффов» не нарисовано: старые иконки остались
```
```lua example=Nil.4 good
local NONE = ""
local rec = { debuffs = "dot" }
local function recycle(r) r.debuffs = nil end  -- nil: «не знаю»
local function paint(r, sig)
	if r.debuffs == sig then return false end
	r.debuffs = sig
	return true
end
recycle(rec)
assert(paint(rec, NONE) == true)
```
**Чем держится:** `[review]`.

### Nil.5 Трёхзначное значение разбирается явно
Когда хранилище различает `nil` («не задано»), `false` («сброшено») и значение, читающий код
проверяет тип, а не `~= nil`, и не пускает `false` в арифметику.
**Почему:** MSBT `a1cd1a1` — снятое переопределение размера хранится как `false`, и
`profileSize + areaAdjust` превращалось в `26 + false`.
```lua example=Nil.5 bad
local override = false               -- «переопределение снято»
local size = 26
if override ~= nil then size = override end
assert(size == false)                -- false прошёл как размер
```
```lua example=Nil.5 good
local override = false
local size = 26
if type(override) == "number" then size = override end
assert(size == 26)
```
**Чем держится:** `[review]`.

### Nil.6 Ключ `nil`: чтение молчит, запись бросает
`t[nil]` читается как `nil` без ошибки, а `t[nil] = v` бросает. Ключ, который может не прийти,
проверяется до поиска. Кладут и ищут одной функцией ключа.
**Почему:** MDM `17f2ea3` — ADD клал бафф по имени, REMOVE искал по `buffId`, которого не было:
`open[nil]` молча отдавал `nil`, и запись утекала.
```lua example=Nil.6 bad
local open = {}
local buff = { name = "Shield" }     -- buffId в событии не пришёл
open[buff.name] = true               -- ADD: по имени
if open[buff.buffId] then open[buff.buffId] = nil end  -- REMOVE: по id
assert(open.Shield)                  -- запись утекла
```
```lua example=Nil.6 good
local open = {}
local function keyOf(buff) return buff.name end  -- один ключ для ADD и REMOVE
local buff = { name = "Shield" }
open[keyOf(buff)] = true
open[keyOf(buff)] = nil
assert(next(open) == nil)
```
**Чем держится:** `[review]`.

## Tab. Таблицы

### Tab.1 `#` и `ipairs` — только для последовательностей
Последовательность — ключи `1..n` без дыр. `ipairs` останавливается на первом `nil` и не видит
`[0]`; `#` у таблицы с дырой — любая «граница». Массив движка с нуля и разреженная таблица
обходятся `pairs` или явным счётчиком.
**Почему:** ModernUI `5db786b` — цели квеста индексируются с 0, `for j = 0, #objectives`
не видел их, и точки квестов на миникарте не рисовались. ModernUI `a4672a0` — `ipairs`
пропускал `[0]` у ресурсов класса.
```lua example=Tab.1 bad
local objectives = { [0] = "first", "second" }   -- движок нумерует с 0
local seen = 0
for _ in ipairs(objectives) do seen = seen + 1 end
assert(seen == 1 and #objectives == 1)          -- [0] не виден ни ipairs, ни #
```
```lua example=Tab.1 good
local objectives = { [0] = "first", "second" }
local seen = 0
for _ in pairs(objectives) do seen = seen + 1 end
assert(seen == 2)
```
**Чем держится:** `[review]`.

### Tab.2 Длина таблицы с дырой — явным полем
Если в последовательности есть намеренная дыра (сторож `nil`, пустой слот), длина хранится
полем `n` или константой, а не берётся через `#`.
**Почему:** ModernUI `f60a7bc` — `_PALETTE[1]` — сторож `nil`, и `% #_PALETTE` работал, пока
повезло с границей.
```lua example=Tab.2 bad
local slots = {}
slots[2] = "sword"; slots[3] = "shield"  -- слот 1 пуст
local count = #slots
assert(count ~= 2)                       -- занятых два; # даёт 3 в LuaJIT и 0 в PUC 5.1
```
```lua example=Tab.2 good
local SLOT_COUNT = 3
local slots = { [2] = "sword", [3] = "shield" }
local filled = 0
for i = 1, SLOT_COUNT do if slots[i] then filled = filled + 1 end end
assert(filled == 2)
```
**Чем держится:** `[review]`.

### Tab.3 Удаление при обходе — с конца
`table.remove(t, i)` сдвигает хвост влево, и восходящий обход по `#t` перескакивает элемент,
который встал на место удалённого. Обход идёт с конца, или строится новый список. Удаление, после
которого сразу `return` или `break`, безопасно.
**Почему:** MSBT `a25110a` — лимит строк снимал старейшие строки, пропуская соседние.
```lua example=Tab.3 bad
local lines = { "a", "old", "old", "b" }
for i = 1, #lines do
	if lines[i] == "old" then table.remove(lines, i) end
end
assert(table.concat(lines, ",") == "a,old,b")   -- второй "old" перескочен
```
```lua example=Tab.3 good
local lines = { "a", "old", "old", "b" }
for i = #lines, 1, -1 do
	if lines[i] == "old" then table.remove(lines, i) end
end
assert(table.concat(lines, ",") == "a,b")
```
**Чем держится:** `[core Tab.3]` — восходящий `for` по `#t` с `table.remove(t, …)` в теле (и его
локальный псевдоним); остальные формы — `[review]`.

### Tab.4 В обходе `pairs` не добавлять ключей
Во время `pairs`/`next` можно менять и обнулять существующие поля. Добавлять новые нельзя:
поведение `next` становится неопределённым.
**Почему:** по источнику (руководство Lua 5.1, `next`).
```lua example=Tab.4 bad run=no
-- Не исполняется: результат зависит от раскладки хэша и может быть любым,
-- от «обошли не всё» до ошибки «invalid key to 'next'».
for key, value in pairs(t) do
	t[key .. "_copy"] = value
end
```
```lua example=Tab.4 good
local t = { a = 1, b = 2 }
local added = {}
for key, value in pairs(t) do added[key .. "_copy"] = value end
for key, value in pairs(added) do t[key] = value end
local n = 0
for _ in pairs(t) do n = n + 1 end
assert(n == 4)
```
**Чем держится:** `[review]`.

### Tab.5 Порядок `pairs` не определён
Он меняется между реализациями, между сборками таблицы и в LuaJIT — между запусками: сид
строкового хэша выбирается на процесс. Нужен порядок — отсортированный список ключей.
**Почему:** по источнику; заодно наш `bc-neutral.sh` — из-за этого сида байткод LuaJIT одного и того
же файла разный от запуска к запуску, и нейтральность доказывается через `luac5.1`.
```lua example=Tab.5 bad run=no
-- Не исполняется: порядок меняется от запуска к запуску, и assert был бы случайным.
local names = {}
for name in pairs(areas) do names[#names + 1] = name end
renderInOrder(names)             -- порядок на экране прыгает между сессиями
```
```lua example=Tab.5 good
local areas = { outgoing = 1, incoming = 2, notification = 3 }
local names = {}
for name in pairs(areas) do names[#names + 1] = name end
table.sort(names)
assert(table.concat(names, ",") == "incoming,notification,outgoing")
```
**Чем держится:** `[review]`.

### Tab.6 Таблица-ключ — это идентичность, а не содержимое
Две таблицы с одинаковыми полями — два разных ключа. Если объект-ключ может быть заменён
(настройки пересобраны, профиль переключён), ключом служит стабильное имя или id.
**Почему:** MSBT `c853e36` и `91668d4` — пулы строк ключевались таблицей настроек области;
`SetOption` заменял таблицу, строки уходили в мёртвую корзину и утекали. MSBT `2e77f34` —
`firedTimes` по пересоздаваемым таблицам рос всю сессию.
```lua example=Tab.6 bad
local lines = {}
local area = { name = "Incoming" }
lines[area] = { "hit 100" }
area = { name = "Incoming" }         -- настройки пересоздали таблицу области
assert(lines[area] == nil)           -- строки остались в мёртвой корзине
```
```lua example=Tab.6 good
local lines = {}
local area = { name = "Incoming" }
lines[area.name] = { "hit 100" }
area = { name = "Incoming" }
assert(lines[area.name][1] == "hit 100")
```
**Чем держится:** `[review]`.

### Tab.7 Кэш по объекту — со слабыми ключами
Таблица, ключ которой — чужой объект, держит его живым. Кэш «по объекту» объявляется с
`__mode = "k"`, чтобы сборщик мог забрать ключ вместе с записью.
**Почему:** MSBT `aa8cae1` — `differentialMap` стал слабым вместо периодической очистки целиком.
```lua example=Tab.7 bad
local cache = {}
for _ = 1, 100 do cache[{}] = true end   -- ключи — временные объекты
collectgarbage(); collectgarbage()
local n = 0
for _ in pairs(cache) do n = n + 1 end
assert(n == 100)                          -- кэш держит всё
```
```lua example=Tab.7 good
local cache = setmetatable({}, { __mode = "k" })
for _ = 1, 100 do cache[{}] = true end
collectgarbage(); collectgarbage()
assert(next(cache) == nil)
```
**Чем держится:** `[review]`; `conventions.md` C.4 — то же для профилей.

## F. Функции

### F.1 Вызов — тем же синтаксисом, что объявление
`function T:m()` вызывается `obj:m()`, `function T.f()` — `T.f()`. Лишний или недостающий `self`
сдвигает все аргументы на одну позицию.
**Почему:** MDM `764666c` — лишний `nil` в вызове `DF:CreateScrollBox(nil, nil, name .. "Scroll", …)`
сдвинул параметры, `name` стал `nil`, и вызов падал каждый тик.
```lua example=F.1 bad
local Counter = { value = 0 }
function Counter:add(n) self.value = self.value + n end
assert(fails(function() Counter.add(5) end, "index local 'self'"))  -- self = 5, n = nil
```
```lua example=F.1 good
local Counter = { value = 0 }
function Counter:add(n) self.value = self.value + n end
Counter:add(5)
assert(Counter.value == 5)
```
**Чем держится:** `[luals redundant-parameter]`, `[luals missing-parameter]` — где тип вызываемого
известен; остальное — `[review]`.

### F.2 Множественный возврат: одно значение — в скобках
Вызов в конце списка аргументов или конструктора раскрывается во все свои значения, в середине —
усекается до одного. Нужно ровно одно значение — вызов берётся в скобки. Лишние значения
заполняют следующие переменные.
**Почему:** ModernUI `3fd2109` — после последнего аргумента `GetArgs` отдаёт позицию разбора
(1e9), она попадала в следующую переменную, и `/mui dumpopts` работал с фильтром `1000000000`.
```lua example=F.2 bad
local function pair() return 1, 2 end
local args = { pair(), pair() }
assert(#args == 3)                -- первый вызов усечён до 1, последний раскрыт в 2
```
```lua example=F.2 good
local function pair() return 1, 2 end
local args = { (pair()), (pair()) }
assert(#args == 2)
```
**Чем держится:** `[review]`.

### F.3 Число аргументов — `select("#", ...)`
`#{...}` считает до границы, и `nil` среди аргументов — граница. Число аргументов даёт
`select("#", ...)`; сохранить их — `{ n = select("#", ...), ... }`.
**Почему:** по источнику («Programming in Lua», varargs).
```lua example=F.3 bad
local function count(...) return #{ ... } end
assert(count(1, nil, 3, nil) ~= 4)  -- аргументов четыре
```
```lua example=F.3 good
local function count(...) return select("#", ...) end
assert(count(1, nil, 3, nil) == 4)
```
**Чем держится:** `[core F.3]` — `#{...}` и `#` локали, собранной из `{...}`.

### F.4 Локальная функция объявляется до вызова
Локаль видна со следующей инструкции после объявления. Вызов раньше обращается к глобалу с тем
же именем. Рекурсивная локальная функция пишется `local function f`, а не `local f = function`:
во втором случае внутри тела `f` — ещё глобал. Взаимная рекурсия — предобъявление `local g`.
Перенесено из `conventions.md` SF.2.
**Почему:** в клиенте чтение необъявленного глобала — ошибка (`conventions.md` G.2), в стоковом Lua —
вызов `nil`.
```lua example=F.4 bad
local function run() return helper() end   -- helper здесь — глобал
local function helper() return 1 end
assert(fails(run, "global 'helper'"))
```
```lua example=F.4 good
local function helper() return 1 end
local function run() return helper() end
assert(run() == 1)
```
**Чем держится:** `[luacheck W113]`.

### F.5 Переменную числового `for` не присваивать
Цикл ведёт свой скрытый счётчик. Присваивание меняет только копию на текущую итерацию, и
следующая итерация его не видит. Нужно управлять шагом — `while` со своим счётчиком.
**Почему:** по источнику (руководство Lua 5.1, §2.4.5).
```lua example=F.5 bad
local visited = {}
for i = 1, 5 do
	visited[#visited + 1] = i
	if i == 2 then i = 4 end         -- «перепрыгнуть» 3
end
assert(#visited == 5)                -- цикл этого не заметил
```
```lua example=F.5 good
local visited = {}
local i = 1
while i <= 5 do
	visited[#visited + 1] = i
	if i == 2 then i = 4 else i = i + 1 end
end
assert(table.concat(visited, ",") == "1,2,4,5")
```
**Чем держится:** `[core F.5]`.

### F.6 Цикломатическая сложность функции — не выше 50
Функция с полусотней ветвей — несколько функций. Диспетчер команд — таблица обработчиков,
а не цепочка `elseif`.
**Почему:** замер 2026-09-28: выше 50 — 12 функций в 7 репозиториях (до 191); почти все — обработчики
слэш-команд, диагностики и `Init`, в которых правка одной ветки требует читать все.
```lua example=F.6 bad
local function handle(command)
	if command == "show" then return 1
	elseif command == "hide" then return 2
	elseif command == "reset" then return 3
	end                              -- … и ещё полсотни веток
end
assert(handle("hide") == 2)
```
```lua example=F.6 good
local handlers = {
	show = function() return 1 end,
	hide = function() return 2 end,
	reset = function() return 3 end,
}
local function handle(command)
	local handler = handlers[command]
	return handler and handler()
end
assert(handle("hide") == 2)
```
**Чем держится:** `[luacheck W561]` (`max_cyclomatic_complexity = 50`). Главный чанк харнесса тестов —
список сценариев, у профиля `tests` проверка выключена (`conventions.md` T.4). Существующие
функции выше порога — пункты реестра; распил меняет поведение и идёт отдельной вехой с игрой.

## Mt. Метатаблицы и классы

### Mt.1 Прокси только для чтения закрывает запись
Прокси с `__index` без `__newindex` принимает запись: поле ложится сырым на прокси и навсегда
затеняет `__index`. Прокси, в который не пишут, объявляет бросающий `__newindex`.
**Почему:** ModernUI `d509d7c` — `L.KEY = "…"` в прокси локали ложилось сырым полем, и
последняя загруженная локаль (английская) побеждала для всех.
```lua example=Mt.1 bad
local strings = { HELLO = "Привет" }
local L = setmetatable({}, { __index = strings })
L.HELLO = "Hello"                    -- «переопределили» через прокси
strings.HELLO = "Здравствуйте"       -- загрузилась другая локаль
assert(L.HELLO == "Hello")           -- сырое поле затенило __index
```
```lua example=Mt.1 good
local strings = { HELLO = "Привет" }
local L = setmetatable({}, {
	__index = strings,
	__newindex = function(_, key) error("L is read-only: " .. tostring(key), 2) end,
})
assert(fails(function() L.HELLO = "Hello" end, "read-only"))
```
**Чем держится:** `[review]`; `conventions.md` L.2 — то же для локалей аддона.

### Mt.2 `pairs`, `next`, `#` и `rawget` видят только собственные ключи
Унаследованное через `__index` обходится явным слиянием. `__pairs` из compat 5.2 в клиенте не
проверен (O.7) и не используется.
**Почему:** MSBT `30fdedf` и `73faf24` — `pairs(cp.triggers)` по профилю, наследующему
встроенные триггеры, не видел их, и они молча перестали срабатывать.
```lua example=Mt.2 bad
local builtIn = { lowHealth = true }
local triggers = setmetatable({ custom = true }, { __index = builtIn })
local names = {}
for name in pairs(triggers) do names[#names + 1] = name end
assert(#names == 1)                  -- встроенный lowHealth не виден
```
```lua example=Mt.2 good
local builtIn = { lowHealth = true }
local triggers = setmetatable({ custom = true }, { __index = builtIn })
local function mergedKeys(t, base)
	local keys = {}
	for key in pairs(base) do keys[key] = true end
	for key in pairs(t) do keys[key] = true end
	return keys
end
local n = 0
for _ in pairs(mergedKeys(triggers, builtIn)) do n = n + 1 end
assert(n == 2)
```
**Чем держится:** `[review]`.

### Mt.3 Метатаблица отвязывается вместе с хозяином
Если `__index` читает состояние, которое может исчезнуть (мастер профиля, родитель), то при
отвязке метатаблица снимается (`setmetatable(t, nil)`), а сам `__index` проверяет, что хозяин есть.
**Почему:** MSBT `aa8cae1` — у осиротевших таблиц остался `__index`, чей мастер удалён, и любое
чтение индексировало `nil`.
```lua example=Mt.3 bad
local masterOf = {}
local view = setmetatable({}, { __index = function(t, key) return masterOf[t][key] end })
masterOf[view] = { size = 12 }
masterOf[view] = nil                 -- профиль удалён, вид остался в кэше
assert(fails(function() return view.size end, "index"))
```
```lua example=Mt.3 good
local masterOf = {}
local view = setmetatable({}, { __index = function(t, key)
	local master = masterOf[t]
	return master and master[key]
end })
masterOf[view] = { size = 12 }
masterOf[view] = nil
setmetatable(view, nil)
assert(view.size == nil)
```
**Чем держится:** `[review]`.

### Mt.4 Одна форма класса
Класс — таблица методов, у которой `Class.__index = Class`. Экземпляр — `setmetatable(o, Class)`,
методы объявляются и вызываются через `:`. В репозитории одна эта форма, без смеси с классами на
замыканиях.
**Почему:** по источнику («Programming in Lua», гл. 16). Забытый `__index` даёт ошибку на первом
же вызове метода.
```lua example=Mt.4 bad
local Timer = {}
function Timer.new() return setmetatable({}, Timer) end  -- Timer.__index не задан
function Timer:start() return true end
assert(fails(function() return Timer.new():start() end, "method 'start'"))
```
```lua example=Mt.4 good
local Timer = {}
Timer.__index = Timer
function Timer.new() return setmetatable({}, Timer) end
function Timer:start() return true end
assert(Timer.new():start())
```
**Чем держится:** `[review]`.

## Num. Числа

### Num.1 Деление на ноль не бросает
`x / 0` даёт `±inf`, `0 / 0` — `nan`, который не равен даже себе. Делитель, пришедший извне
(настройка, скорость, лимит), зажимается до деления.
**Почему:** MSBT `13cb5b0` — скорость анимации 0 давала `inf` без ошибки, и отображение
ломалось молча.
```lua example=Num.1 bad
local speed = 0                      -- из настроек
local duration = 3 / speed
assert(duration == math.huge)        -- не ошибка: inf уехал дальше
local ratio = 0 / 0
assert(ratio ~= ratio)               -- nan
```
```lua example=Num.1 good
local MIN_SPEED = 0.1
local function durationFor(speed) return 3 / math.max(MIN_SPEED, speed) end
assert(durationFor(0) == 30)
```
**Чем держится:** `[review]`.

### Num.2 Умолчание — при создании, не при чтении
Поле, которое читает арифметика, получает умолчание там, где объект создаётся или загружается
(конструктор, миграция настроек), а не в каждом выражении. Арифметика над `nil` или `false` бросает.
**Почему:** MSBT `2e77f34` — сторонний стиль оставлял `scrollTime = nil`, и `scrollTime / speed`
падал; умолчание теперь ставится до обработчика инициализации.
```lua example=Num.2 bad
local style = {}                     -- сторонний стиль без scrollTime
assert(fails(function() return style.scrollTime / 2 end, "arithmetic"))
```
```lua example=Num.2 good
local DEFAULTS = { scrollTime = 3 }
local function loadStyle(style)
	for key, value in pairs(DEFAULTS) do
		if style[key] == nil then style[key] = value end
	end
	return style
end
assert(loadStyle({}).scrollTime / 2 == 1.5)
```
**Чем держится:** `[review]`; `conventions.md` C.2 — миграции настроек.

### Num.3 Порог — по тому, что действительно лежит в поле
Если к числу подмешана служебная дробь (сид сортировки, эпсилон), `> 0` истинно всегда.
Служебное хранится отдельным полем.
**Почему:** MDM `a79d094` — каждое поле засеивалось крошечной дробью для порядка сортировки, и
`srcActor.total > 0` был истинен у всех.
```lua example=Num.3 bad
local actor = { total = 0 + 1e-6 }   -- сид порядка сортировки
assert(actor.total > 0)              -- «урон есть» у всех
```
```lua example=Num.3 good
local actor = { total = 0, sortSeed = 1e-6 }
assert(not (actor.total > 0))
```
**Чем держится:** `[review]`.

### Num.4 Число — double
Целые точны до 2^53; дробные не сравниваются на равенство. Накопление шага — целым счётчиком.
**Почему:** по источнику.
```lua example=Num.4 bad
local progress = 0
for _ = 1, 10 do progress = progress + 0.1 end
assert(progress ~= 1)                -- 0.9999999999999999, а печатается «1»
```
```lua example=Num.4 good
local steps = 0
for _ = 1, 10 do steps = steps + 1 end
assert(steps / 10 == 1)
```
**Чем держится:** `[review]`.

### Num.5 Строка и число не сравниваются
`"10" == 10` — молча `false`, `"10" > 5` — ошибка. Значение, пришедшее строкой, приводится
`tonumber` на границе.
**Почему:** по источнику (руководство Lua 5.1, §2.5.2).
```lua example=Num.5 bad
local level = "10"                   -- пришло строкой
assert(level ~= 10)
assert(fails(function() return level > 5 end, "compare"))
```
```lua example=Num.5 good
local level = tonumber("10")
assert(level == 10 and level > 5)
```
**Чем держится:** `[review]`.

## Str. Строки

### Str.1 `#s` — это байты
`#s` и `string.len` считают байты. В UTF-8 кириллица — два байта на символ. Ширину и длину в
символах считают по символам.
**Почему:** ModernUI `acb3b1a` и LibAce `4994a82` — одна и та же ошибка дважды: ширина подсказок
и надписей по `#line` выходила вдвое больше.
```lua example=Str.1 bad
local label = "Ёж"
assert(#label == 4)                  -- «4 символа» — вдвое больше
```
```lua example=Str.1 good
local function charCount(s)
	return select(2, s:gsub("[\1-\127\194-\244]", ""))  -- первые байты символов UTF-8
end
assert(charCount("Ёж") == 2)
```
**Чем держится:** `[review]`.

### Str.2 `lower`, `upper` и классы `%a`, `%l`, `%u` — только ASCII
Строковые функции работают в C-локали. Кириллица сворачивается явной таблицей.
**Почему:** ModernUI `a94f2d5` — `string.lower` не сворачивал кириллицу, и фильтр по русскому
тексту не совпадал. В клиенте текст в cp1251 — `conventions.md` S.3.
```lua example=Str.2 bad
assert(("ЁЖ"):lower() == "ЁЖ")        -- не свёрнуто
```
```lua example=Str.2 good
local LOWER = { ["Ё"] = "ё", ["Ж"] = "ж" }  -- в деле — весь алфавит
local folded = ("ЁЖ"):gsub("\208[\128-\191]", LOWER)
assert(folded == "ёж")
```
**Чем держится:** `[review]`.

### Str.3 Поиск подстроки — с `plain`
`find` без четвёртого аргумента `true` читает образец как паттерн: `.`, `-`, `%`, `(` — магия.
Литеральный поиск — `s:find(needle, 1, true)`; паттерн, собранный из данных, экранируется
(`needle:gsub("%p", "%%%0")`).
**Почему:** по источнику; в наших репозиториях так уже пишут. Замер 2026-09-28: нелитеральных
образцов без `plain` — 11. Среди них API, которые намеренно принимают паттерн (MSBT `SplitString(text, "%.")`),
поэтому на гейте правила нет.
```lua example=Str.3 bad
assert(("v1.2"):find(".") == 1)      -- «.» — любой символ
assert(fails(function() return ("50%"):find("%") end, "malformed"))
```
```lua example=Str.3 good
assert(("v1.2"):find(".", 1, true) == 3)
assert(("50%"):find("%", 1, true) == 3)
```
**Чем держится:** `[review]`.

### Str.4 `gsub` возвращает два значения
Строку и число замен. В вызов и в конструктор `gsub` передаётся в скобках (F.2).
**Почему:** по источнику; в наших репозиториях скобки ставят намеренно
(`return (message:gsub(pat, value))`).
```lua example=Str.4 bad
local out = {}
assert(fails(function() table.insert(out, ("a-b"):gsub("-", "+")) end, "insert"))
```
```lua example=Str.4 good
local out = {}
table.insert(out, (("a-b"):gsub("-", "+")))
assert(out[1] == "a+b")
```
**Чем держится:** `[review]`.

### Str.5 Конкатенация `nil` и `boolean` бросает
`..` принимает строки и числа. Значение, которое может отсутствовать, проходит через `tostring`
или проверку.
**Почему:** MDM `764666c` — «attempt to concatenate upvalue 'name' (a nil value)» каждый тик
после сдвига аргументов (F.1).
```lua example=Str.5 bad
local name = nil
assert(fails(function() return name .. "Scroll" end, "concatenate"))
```
```lua example=Str.5 good
local name = nil
assert(tostring(name) .. "Scroll" == "nilScroll")
```
**Чем держится:** `[review]`.

## Sc. Области видимости и пределы

### Sc.1 Всё `local` по умолчанию
Переменная без `local` — глобал. В стоковом Lua он молча появляется, в клиенте запись
необъявленного глобала — ошибка (`conventions.md` G.1). Глобал объявляется осознанно, остальное — локали.
**Почему:** восемь коммитов в пяти репозиториях: ModernUI `be07cd4`, `0c14734`, `cbede79`,
`cc4b436`, `88afd40`; MBM `3c826b8`, `7beed3e`.
```lua example=Sc.1 bad
local function reset() counter = 0 end   -- забыт local
reset()
assert(rawget(_G, "counter") == 0)       -- в стоковом Lua — новый глобал
counter = nil
```
```lua example=Sc.1 good
local counter
local function reset() counter = 0 end
reset()
assert(counter == 0 and rawget(_G, "counter") == nil)
```
**Чем держится:** `[luacheck W111/W113]`.

### Sc.2 Не затенять
Локаль с именем внешней переменной — вторая переменная под тем же именем. Присваивание ей не
меняет внешнюю.
**Почему:** по источнику.
```lua example=Sc.2 bad
local total = 0
for _, v in ipairs({ 1, 2, 3 }) do
	local total = total + v          -- новая переменная
end
assert(total == 0)
```
```lua example=Sc.2 good
local total = 0
for _, v in ipairs({ 1, 2, 3 }) do total = total + v end
assert(total == 6)
```
**Чем держится:** `[luacheck W421–W433]`; в тестах W421 разрешён (`conventions.md` T.4).

### Sc.3 Пределы компилятора: 200 локалей, 60 upvalue
Функция — и главный чанк файла тоже — держит не больше 200 локалей; замыкание — не больше
60 upvalue. Когда предел близок, локали собираются в таблицу модуля.
**Почему:** по источнику (LuaJIT `LJ_MAX_LOCVAR`, `LJ_MAX_UPVAL`; проверено на 2.1 и PUC 5.1).
Файл, перешедший предел, не загружается целиком.
```lua example=Sc.3 bad
local lines = {}
for i = 1, 201 do lines[i] = "local v" .. i .. " = " .. i end
local chunk, err = loadstring(table.concat(lines, "\n"))
assert(chunk == nil and err:find("200 local", 1, true))
```
```lua example=Sc.3 good
local lines = { "local C = {}" }
for i = 1, 201 do lines[#lines + 1] = "C.v" .. i .. " = " .. i end
assert(loadstring(table.concat(lines, "\n")))
```
**Чем держится:** `[check]`.

## NR. Не-правила

Советы, которые звучат как правила, но для Lua неверны или верны только отчасти.

### NR.1 «Замыкание в цикле делит переменную цикла» — не в `for`
Каждая итерация `for` (числового и `for … in`) создаёт новую переменную, и замыкание видит свою.
Общая переменная есть только у `while`/`repeat` со счётчиком, объявленным снаружи.
```lua example=NR.1 good
local getters = {}
for i = 1, 3 do getters[i] = function() return i end end
assert(getters[1]() == 1 and getters[3]() == 3)
```
```lua example=NR.1 bad
local getters = {}
local i = 1
while i <= 3 do
	getters[i] = function() return i end   -- одна i на все замыкания
	i = i + 1
end
assert(getters[1]() == 4)
```

### NR.2 «Локализовать всё ради скорости»
`local floor = math.floor` окупается только на горячем пути (`conventions.md` Per.9) и только по
замеру (Per.10). Вне его это шум, приближающий предел Sc.3.

### NR.3 «`if x` короче, чем `if x ~= nil`»
Короче, но это другая проверка, если `false` — законное значение (Nil.1, Nil.5).
```lua example=NR.3 bad
local settings = { showAbsorb = false }
local function option(key, default)
	if settings[key] then return settings[key] end
	return default
end
assert(option("showAbsorb", true) == true)   -- выбор пользователя потерян
```
```lua example=NR.3 good
local settings = { showAbsorb = false }
local function option(key, default)
	if settings[key] ~= nil then return settings[key] end
	return default
end
assert(option("showAbsorb", true) == false)
```

### NR.4 «Один `return` в конце функции»
Ранний `return` на охране короче и уменьшает вложенность и сложность (F.6).

## Соответствие C++ Core Guidelines

| C++ CG | Здесь | Примечание |
|---|---|---|
| In, P — введение и философия | Введение, Ph | |
| I — интерфейсы | F.1–F.3, Ph.4 | контракт вызова: синтаксис, арность, множественный возврат; типы — аннотации LuaLS |
| F — функции | F | |
| C — классы | Mt | класс в Lua — договорённость поверх метатаблиц |
| Enum | — | перечислений в языке нет; константы движка — `conventions.md` |
| R — ресурсы | Tab.7 | RAII нет, у таблиц в 5.1 нет `__gc`; уборка явная (`conventions.md` SF.4) |
| ES — выражения и инструкции | Nil, Num, Str, F.5, Sc.2 | |
| Per — производительность | `conventions.md` Per | горячий путь клиента |
| CP — конкурентность | — | `coroutine` в клиенте нет (O.8) |
| E — ошибки | Ph.2, `conventions.md` E | `pcall` запрещён платформой (E.1): полное API не бросает, упрощённое бросает и его ошибку глотать нельзя |
| Con — константы | Mt.1 | `const` нет; только для чтения — прокси с `__newindex` |
| T — шаблоны | — | неприменимо: типизация динамическая |
| SF — исходные файлы | F.4, Sc.3, `conventions.md` SF | |
| SL — стандартная библиотека | Tab, Str | |
| NL — имена и оформление | `conventions.md` NL | |
| NR — не-правила | NR | |
| Pro — профили | профили luacheck `allods` / `allods_probe` / `tests` | |
| GSL — библиотека поддержки | — | своей нет |
