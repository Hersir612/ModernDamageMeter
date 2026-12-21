#!/usr/bin/env bash
# The assembled addon (Init wiring under a mock engine): every tests/addon/test_*.lua.
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root" || exit 2
fail=0
for t in tests/addon/test_*.lua; do
	echo "--- $t ---"
	luajit "$t" || fail=1
done
exit "$fail"
