#!/usr/bin/env bash
# LuaJIT 2.1 parse-check (same runtime as Allods) over the whole tree.
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root" || exit 2
fail=0
while IFS= read -r -d '' f; do
	if ! listing=$(luajit -bl "$f" 2>&1); then
		echo "SYNTAX ERROR: $f"; printf '%s\n' "$listing"; fail=1
	# Inspect compiled references so comments and test harnesses stay out of E.1.
	elif [[ $f == ./Scripts/* ]] && grep -Eq '(GGET|TGETS|KSTR).*; "x?pcall"$' <<<"$listing"; then
		echo "E.1: forbidden protected call in $f"
		fail=1
	fi
done < <(find . -name '*.lua' -not -path './build/*' -print0)
if [ "$fail" -eq 0 ]; then echo "OK: all Lua files parse under LuaJIT 2.1"; fi
exit "$fail"
