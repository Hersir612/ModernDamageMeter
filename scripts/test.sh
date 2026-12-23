#!/usr/bin/env bash
# Headless test suite (no engine): every suite's run.sh (tests/perf needs the vendored lib).
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root" || exit 2
fail=0
python3 tests/window/test_df_button.py || fail=1
for r in tests/classes/run.sh tests/core/run.sh tests/window/run.sh tests/addon/run.sh tests/perf/run.sh; do
	[ -e "$r" ] || continue
	echo "=== $r ==="
	if ! bash "$r"; then fail=1; fi
done
exit "$fail"
