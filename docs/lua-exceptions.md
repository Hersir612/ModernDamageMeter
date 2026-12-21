# Отступления от правил Allods-Lua

Норма — [`tools/allods-lua/docs/core.md`](../tools/allods-lua/docs/core.md) (язык) и
[`tools/allods-lua/docs/conventions.md`](../tools/allods-lua/docs/conventions.md) (платформа).
Каждое отступление от неё записано здесь отдельным пунктом, а в коде ссылается на
свой пункт:

```lua
pcall(f) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
```

Для lua-language-server ссылка стоит строкой выше:

```lua
-- см. docs/lua-exceptions.md#2
---@diagnostic disable-next-line: need-check-nil
```

Гейт (`tools/allods-lua/lint.sh`) проверяет, что у каждой директивы есть номер,
пункт с этим номером существует, а сама директива ещё что-то подавляет.
**Номера стабильны: на них ссылается код — не перенумеровывать.** Снятый пункт
остаётся с пометкой «(снят)».

## 1. pcall-долг

- Директивы в `Scripts/` помечают прямые вызовы `pcall`. К ним относятся обёртки
  `safeCall` в `Scripts/Utils.lua` и `MDM:Dispatch` в `Scripts/classes/Core.lua`.
  В `Scripts/Init.lua` функция `runSetup` перехватывает ошибку `setup()` и сообщает
  о ней в `mods.txt` и игровом чате.
- **Какое правило:** E.1 — pcall и xpcall в игровом коде запрещены.
- **Почему:** порт писался, когда pcall считался страховкой. pcall не ловит ошибок C-стороны,
  так что для движковых вызовов обёртки защиты не дают, а для ошибок Lua — прячут их.
  Замена обёрток меняет поведение при ошибках, поэтому такие изменения требуют клиентской
  проверки. Исключение зарегистрировано при внедрении проверок Allods-Lua 25.09.2026.
- **Форма:** `-- luacheck: read globals pcall (docs/lua-exceptions.md#1)` на каждой строке с
  вызовом `pcall`. Вызовы `safeCall` директив не требуют, но относятся к этому же долгу.
  Новый `pcall` без директивы гейт не пропустит.
- **Как снять:** отдельной вехой. По каждому вызову: тихий предикат перед бросающим
  C-вызовом (E.3), порядок операций (E.2) или прямой вызов, если он не бросает. `safeCall` и
  `MDM:Dispatch` уходят последними, когда у них не останется вызывающих. После — проверка в игре.

## 2. LibDnD вне гейта

- **Где:** `Scripts/LibDnD.lua`.
- **Какое правило:** Lib.4.
- **Почему:** сторонняя библиотека (SLA/oldodin). В наших аддонах живут три её расходящихся
  форка (здесь — с `InitResize`), и привести любой к правилам — значит поменять поведение
  перетаскивания.
- **Форма:** `exclude` в `.allods-lint`.
- **Как снять:** вехой сведения форков LibDnD в одну копию с проверкой в игре.

## 3. Метод класса, который lua-language-server не находит

- **Где:** `Scripts/core/segments.lua`, `self.overall:Merge(combat)`.
- **Какое правило:** гейт `[luals undefined-field]`.
- **Почему:** `Merge` объявлен как `MDM.combatClass:Merge` в `classes/merge.lua`, а объект
  создаёт `combatClass.NovaTabela` через локальную ссылку на ту же таблицу в
  `classes/class_combat.lua`. Без аннотаций `---@class` сервер не связывает эти две таблицы.
  Метод существует, покрыт тестами `tests/core`.
- **Форма:** строка `-- см. docs/lua-exceptions.md#3` и
  `---@diagnostic disable-next-line: undefined-field` над вызовом.
- **Как снять:** аннотировать классы порта Details! (`---@class`) — вместе с остальными
  классами MDM, одним проходом.

## 4. Устаревший `unit.IsPlayer`

- **Где:** `Scripts/core/resolvers.lua`, `classOf`.
- **Какое правило:** гейт `[luals deprecated]`: карточка `unit.IsPlayer` помечена DEPRECATED
  («устарела и помечена к удалению») и отсылает к `object.IsPlayer( objectId )`.
- **Почему:** замена — другая функция движка, то есть поведенческая правка; вызов к тому же
  стоит под `safeCall` из пункта 1 и уйдёт вместе с ним.
- **Форма:** `---@diagnostic disable-next-line: deprecated` над строкой.
- **Как снять:** вехой снятия pcall-долга (пункт 1): цепочка `IsExist → IsUnit → IsPlayer`
  переписывается на `object.IsPlayer` одной правкой, с проверкой классов в метре в игре.

## 5. Функции сложнее 50 ветвей (снят)

- **Было:** `Scripts/window/breakdown.lua`, `win:Refresh` — одна функция на все вкладки разбивки.
  (`Parser:OnDamage` стоял здесь с 51 ветвью; веха «Смерть по событию и дешёвые события» вынесла
  разбор имён в `_eventName`, и директива снята ещё тогда.)
- **Какое правило:** core.md F.6, гейт `[luacheck W561]` (`max_cyclomatic_complexity = 50`).
- **Снят:** 25.10.2026, ветка `refactor/structure`: по функции на вкладку (`win:_drawGraph`,
  `_drawBuffs`, `_drawTaken`, `_drawFF`, `_drawDeath`, `_drawSpellTargets`, `_drawTargets`,
  `_drawSpells`), `win:Refresh` выбирает нужную по `bmode`; директива снята. В игре — пройти все
  вкладки разбивки.
