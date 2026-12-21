#!/usr/bin/env bash
# LuaJIT 2.1 parse-check (same runtime as Allods) over the whole tree.
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root" || exit 2
fail=0
while IFS= read -r -d '' f; do
	if ! luajit -bl "$f" /dev/null >/dev/null 2>err.tmp; then
		echo "SYNTAX ERROR: $f"; cat err.tmp; fail=1
	fi
done < <(find . -name '*.lua' -not -path './build/*' -print0)
rm -f err.tmp
if [ "$fail" -eq 0 ]; then echo "OK: all Lua files parse under LuaJIT 2.1"; fi
exit "$fail"
