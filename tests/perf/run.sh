#!/usr/bin/env bash
# Engine-facing cost of the addon: C calls + event deliveries per scenario, with budgets.
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root" || exit 2
fail=0
luajit tests/perf/test_hot_paths.lua || fail=1
# the display harness drives the REAL DetailsFramework-Allods: vendored by scripts/vendor-df.sh
# (build.sh and CI run it); without the lib there is nothing to measure, and that is a failure,
# not a skip — a gate that silently passes measures nothing
if [ -e Scripts/Libs/DetailsFramework-Allods/fw.lua ] && [ -e tests/mock/df_widget_mock.lua ]; then
	echo "=== tests/perf/test_display.lua ==="
	luajit tests/perf/test_display.lua || fail=1
else
	echo "FAIL: DetailsFramework-Allods is not vendored (run scripts/vendor-df.sh); tests/perf/test_display.lua cannot run"
	fail=1
fi
exit "$fail"
