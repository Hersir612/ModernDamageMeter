# ModernDamageMeter

Основной ZIP и PAK используют Windows-1251 для русской локали. Для UTF-8 выберите архив `-utf8.zip`. Установите только один вариант.

ModernDamageMeter — счётчик урона и исцеления для Allods Online. Аддон переносит модель данных Details! Damage Meter и использует библиотеку DetailsFramework-Allods. [Details! Damage Meter](https://github.com/Tercioo/Details-Damage-Meter) · [DetailsFramework-Allods](Scripts/Libs/DetailsFramework-Allods)

Счётчик показывает показатели участников группы и рейда, сохраняет историю боёв и формирует сводку за несколько боёв. В подробном разборе доступны данные по умениям и целям, график, время действия эффектов и реконструкция событий перед гибелью.

Сбор данных основан на событиях урона и исцеления юнитов.

![Счётчик рейдового урона и разбор умений ModernDamageMeter в эмуляторе AOUIEditor-qt](docs/screenshot-aouieditor.png)

## Установка

Распакуйте ZIP-архив релиза в каталог `<Allods>/data/Mods/Addons` и включите **ModernDamageMeter** в меню «Дополнения». [Релизы](https://github.com/Hersir612/ModernDamageMeter/releases/latest) · [Инструкции по установке](docs/usage.md#установка)

Чтобы собрать аддон из исходного кода, запустите `bash build.sh`. Скопируйте полученный каталог `build/ModernDamageMeter` в `<Allods>/data/Mods/Addons`. [Сборка и развёртывание](docs/development.md#сборка-и-развёртывание)

Кнопка **mdm** открывает и закрывает счётчик. Шестерёнка после кнопки «Сброс» открывает настройки. Те же действия доступны командами `/mdm toggle` и `/mdm options`. [Настройки](docs/usage.md#настройки)

## Документация

[English guide](docs/usage.en.md) · [История изменений](CHANGELOG.md) · [Сборка и проверка пакета](docs/aoa.md)

- Работа со счётчиком, разбор боёв, настройки и команды. [Руководство пользователя](docs/usage.md)
- Архитектура, сборка и выпуск. [Руководство разработчика](docs/development.md)
- Перерисовка, сохранение данных и результаты измерений. [Производительность](docs/performance.md)
- Диагностические команды, протоколы и сценарии проверок. [Проверка в клиенте и эмуляторе](docs/client-validation.md)

## Лицензия

ModernDamageMeter распространяется на условиях GNU General Public License версии 3 или любой более поздней версии (`GPL-3.0-or-later`). [Текст лицензии](LICENSE)

В сборку входят шесть модулей DetailsFramework-Allods из ревизии `a2413795f61a36c4d25d58960e32eda607f2eb81`. Порт адаптирует [Details-Framework](https://github.com/Tercioo/Details-Framework) к интерфейсу Allods Online. Для исходного кода библиотеки действует [GNU LGPL 2.1 или более поздняя версия](docs/DetailsFramework-LICENSE.txt). Значки классов взяты из Universe (OLDodin), часть значков панели из Details! Damage Meter. В составе аддона сохранены уведомления об авторах LibDnD.
