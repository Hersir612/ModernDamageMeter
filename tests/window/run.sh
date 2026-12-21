#!/usr/bin/env bash
# Parse-check Scripts/window + run every headless window test.
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root" || exit 2
fail=0
for f in Scripts/window/*.lua; do
	luajit -bl "$f" /dev/null >/dev/null 2>e.tmp || { echo "SYNTAX ERROR: $f"; cat e.tmp; fail=1; }
done
rm -f e.tmp
[ "$fail" -eq 0 ] || exit "$fail"
for t in tests/window/test_*.lua; do
	echo "--- $t ---"
	luajit "$t" || fail=1
done
exit "$fail"
