#!/usr/bin/env bash
# Parse-check + headless test of the ported Details! data model (classes/).
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root" || exit 2
fail=0
for f in Scripts/classes/*.lua; do
	luajit -bl "$f" /dev/null >/dev/null 2>e.tmp || { echo "SYNTAX ERROR: $f"; cat e.tmp; fail=1; }
done
rm -f e.tmp
[ "$fail" -eq 0 ] || exit "$fail"
luajit tests/classes/test_classes.lua
