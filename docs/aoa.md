# Проверки и выпуск

Выполните `bash scripts/check.sh`, `bash scripts/lint.sh` и `bash scripts/test.sh`.
Зависимости перечислены в [CI](../.github/workflows/ci.yml).
Для получения пакетов на релизном теге выполните следующие команды, указав номер версии.

```bash
tag=v0.16.4
python3 scripts/package.py "$tag"
cmp release/SHA256SUMS dist/SHA256SUMS
mkdir -p build/check
unzip -qo dist/ModernDamageMeter.pak -d build/check
aas --check-release build/check/Mods/Addons/ModernDamageMeter --source . --package dist/ModernDamageMeter.pak --tag "$tag"
aoa registry check addon-manifest.json --tag "$tag" --package dist/ModernDamageMeter.pak
```

Распаковывайте пакет в чистый каталог внутри репозитория. Редактор читает
[исключения проекта](lua-exceptions.md) из родительского дерева.
В основном ZIP и PAK русская локаль использует Windows-1251, в ZIP с суффиксом -utf8 сохраняется UTF-8.
