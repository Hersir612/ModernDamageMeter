#!/usr/bin/env bash
# Proves a Lua change does not change what runs: compares the stripped bytecode
# of every Lua file changed since <ref> with the working tree.
#
# usage: tools/allods-lua/bc-neutral.sh <ref>
#
# Stripped bytecode keeps no names of locals and no line numbers, so renaming
# an unused argument to _x, re-indenting, adding a same-line directive or a
# comment leaves it byte-for-byte the same; anything the VM would execute
# differently does not. IDENTICAL for every file is what lets a commit call
# itself `style:` without an in-game check.
#
# The compiler is PUC Lua 5.1's luac, not LuaJIT: LuaJIT seeds its string hash
# per process, so the key order inside a table constructor's template -- and
# with it the bytes of `luajit -b -s` -- changes from run to run on the very
# same file, and its -bl listing does not show those templates at all. A file
# luac5.1 cannot compile (LuaJIT-only syntax) is reported UNPROVEN, never
# IDENTICAL. The line each function starts and ends on survives stripping;
# bc-lines.lua zeroes it, so moving code up or down is not a change of code.
#
# Exit: 0 every changed file identical, 1 at least one differs, is unproven,
# was added or was removed, 2 usage.
set -uo pipefail

(($# == 1)) || { printf 'usage: tools/allods-lua/bc-neutral.sh <ref>\n' >&2; exit 2; }
ref=$1
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
command -v luac5.1 >/dev/null || { printf 'bc-neutral: luac5.1 is not installed\n' >&2; exit 127; }
command -v luajit >/dev/null || { printf 'bc-neutral: luajit is not installed\n' >&2; exit 127; }

# The stripped, line-free bytecode of stdin, hashed. Fails when either step does.
fingerprint() {
	luac5.1 -s -o - - 2>/dev/null | luajit "$here/bc-lines.lua" | sha256sum
	((PIPESTATUS[0] == 0 && PIPESTATUS[1] == 0))
}
root=$(git rev-parse --show-toplevel) || exit 2
cd "$root" || exit 2
git rev-parse --verify --quiet "$ref^{commit}" >/dev/null || { printf 'bc-neutral: no such commit: %s\n' "$ref" >&2; exit 2; }

status=0 compared=0
while IFS=$'\t' read -r change file; do
	if [[ $change != M ]]; then
		printf '%-10s %s\n' "$change" "$file"
		status=1
		continue
	fi
	before=$(git show "$ref:$file" | fingerprint)
	before_status=$?
	after=$(fingerprint <"$file")
	after_status=$?
	compared=$((compared + 1))
	if ((before_status != 0 || after_status != 0)); then
		printf 'UNPROVEN   %s (luac5.1 cannot compile it)\n' "$file"
		status=1
	elif [[ $before == "$after" ]]; then
		printf 'IDENTICAL  %s\n' "$file"
	else
		printf 'DIFFERENT  %s\n' "$file"
		status=1
	fi
done < <(git diff --name-status --no-renames "$ref" -- '*.lua')

((compared)) || [[ $status != 0 ]] || printf 'bc-neutral: no Lua file changed since %s\n' "$ref"
exit "$status"
