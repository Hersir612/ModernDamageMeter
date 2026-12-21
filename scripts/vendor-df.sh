#!/usr/bin/env bash
# The pinned dependency is already included in the public tree.
set -eu
cd "$(dirname "$0")/.."
for f in fw anchor mixins backend_allods scrollbox widgets; do
    test -s "Scripts/Libs/DetailsFramework-Allods/$f.lua"
done
test -s tests/mock/df_widget_mock.lua
