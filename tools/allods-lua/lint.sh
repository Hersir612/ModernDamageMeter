#!/usr/bin/env bash
# The Allods-Lua lint gate: ZERO findings, not "no worse than a baseline".
#
# Vendored into an addon repository as tools/allods-lua/lint.sh by
# allods-lua-guidelines/scripts/sync-into.sh (VENDOR.txt says from which
# commit). The rules it holds code to are tools/allods-lua/docs/conventions.md;
# every exception to them is an entry of the repository's docs/lua-exceptions.md.
#
# usage: tools/allods-lua/lint.sh [<file.lua> ...]
#
# With no files: every Lua file git knows, untracked ones included -- a new file
# is linted before its first commit, not after -- minus the `exclude` prefixes
# of .allods-lint. Five checks, one report:
#
#   luacheck               names: globals, the API surface, unused, shadowing,
#                          complexity
#   lua-language-server    types: arity, nil, fields of the engine's API
#   core-check.lua         language rules of docs/core.md the two above do not
#                          hold, on luacheck's own parser
#   directive audit        every suppression names its exception entry, the
#                          entry exists, and the suppression still suppresses
#   indentation            tabs
#
# Exit: 0 clean, 1 findings, 2 broken configuration or vendored copy,
# 127 a tool is missing. There is no switch that skips a check.
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
root=$(git -C "$here" rev-parse --show-toplevel) || exit 2
cd "$root" || exit 2

missing_tool() {
	printf 'lint: %s is not installed, and the gate does not run without it\n' "$1" >&2
	exit 127
}
broken() {
	printf 'lint: %s\n' "$*" >&2
	exit 2
}

for tool in luacheck jq sha256sum git; do
	command -v "$tool" >/dev/null || missing_tool "$tool"
done
# core-check.lua borrows luacheck's parser, an API internal to luacheck: the
# version it was written against, and the interpreter luacheck itself runs on.
luacheck_version=$(luacheck --version 2>/dev/null | sed -n 's/^Luacheck: //p')
[[ $luacheck_version == 1.2.* ]] ||
	broken "luacheck ${luacheck_version:-of unknown version} is not 1.2.x, which core-check.lua is written against"
core_lua=()
wrapper=$(command -v luacheck)
interpreter=$(sed -nE "s/^.*exec '([^']*lua[^'/]*)' .*$/\\1/p" "$wrapper" 2>/dev/null | head -n 1)
for candidate in ${interpreter:+"$interpreter"} lua5.4 lua5.3 lua5.1 luajit lua; do
	if command -v "$candidate" >/dev/null && "$candidate" -e 'require "luacheck.parser"' 2>/dev/null; then
		core_lua=("$candidate")
		break
	fi
done
((${#core_lua[@]})) || missing_tool "a Lua interpreter that reaches luacheck's modules"
# The real server rather than the /usr/bin wrapper, which leaves an instance
# directory in /tmp behind on every call.
if [[ -x /usr/lib/lua-language-server/bin/lua-language-server ]]; then
	luals=(/usr/lib/lua-language-server/bin/lua-language-server /usr/lib/lua-language-server/main.lua)
elif command -v lua-language-server >/dev/null; then
	luals=(lua-language-server)
else
	missing_tool lua-language-server
fi

# The vendored copy is the one VENDOR.txt names. A gate fixed in place would
# drift from every other repository's; fix it upstream and re-sync.
(cd "$here" && sha256sum --quiet --strict -c MANIFEST.sha256) ||
	broken "tools/allods-lua differs from its MANIFEST.sha256; change allods-lua-guidelines and re-sync instead"

[[ -f .luarc.json ]] || broken ".luarc.json is missing (scripts/sync-into.sh --init lays one out)"
[[ -f docs/lua-exceptions.md ]] || broken "docs/lua-exceptions.md is missing (scripts/sync-into.sh --init lays one out)"

# .allods-lint: `<kind> <path prefix>` per line. luacheck/allods.lua reads the
# same file, so the two cannot disagree about which profile a file is under.
exclude=() tests=() luals_skip=()
if [[ -f .allods-lint ]]; then
	number=0
	while IFS= read -r line || [[ -n $line ]]; do
		number=$((number + 1))
		line=${line%%#*}
		read -r kind prefix extra <<<"$line"
		[[ -z ${kind:-} ]] && continue
		[[ -z ${prefix:-} || -n ${extra:-} ]] && broken ".allods-lint:$number: expected '<kind> <path prefix>'"
		case $kind in
		exclude) exclude+=("$prefix") ;;
		tests) tests+=("$prefix") ;;
		probe) ;; # luacheck's business alone: a probe is game code that may pcall
		luals-skip) luals_skip+=("$prefix") ;;
		*) broken ".allods-lint:$number: unknown kind '$kind'" ;;
		esac
	done <.allods-lint
fi

under() { # under <path> <prefix>...
	local path=$1 prefix
	shift
	for prefix in "$@"; do
		[[ $path == "$prefix"* ]] && return 0
	done
	return 1
}

files=()
if (($#)); then
	files=("$@")
else
	while IFS= read -r -d '' file; do
		[[ -f $file ]] || continue # deleted in the tree, still in the index
		under "$file" tools/allods-lua/ && continue
		((${#exclude[@]})) && under "$file" "${exclude[@]}" && continue
		files+=("$file")
	done < <(git ls-files -z --cached --others --exclude-standard -- '*.lua')
fi
((${#files[@]})) || broken "no Lua files to lint"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
findings=$scratch/findings
: >"$findings"

# --- luacheck ----------------------------------------------------------------
# 1 is warnings and 2 syntax errors: both are findings. Above that luacheck
# itself failed, and a gate that cannot run must not read as clean.
luacheck --no-cache --codes --no-color --formatter plain -- "${files[@]}" >"$scratch/luacheck" 2>&1
status=$?
if ((status > 2)); then
	cat "$scratch/luacheck" >&2
	broken "luacheck could not run (exit $status)"
fi
sed -nE 's/^([^:]+:[0-9]+:[0-9]+): \(([EW][0-9]+)\) (.*)$/\1: [luacheck:\2] \3/p' "$scratch/luacheck" >>"$findings"

# --- lua-language-server -----------------------------------------------------
# Game code and probes. Tests run under stock LuaJIT against mocks; checking
# them against the engine's types would only measure the mocks.
declare -A checked=()
for file in "${files[@]}"; do
	((${#tests[@]})) && under "$file" "${tests[@]}" && continue
	((${#luals_skip[@]})) && under "$file" "${luals_skip[@]}" && continue
	checked[$file]=1
done
if ((${#checked[@]})); then
	# The ignore list is computed from .allods-lint on every run rather than
	# kept in .luarc.json, so the two cannot drift apart.
	ignored=$(printf '%s\n' tools/allods-lua/ "${exclude[@]}" "${tests[@]}" "${luals_skip[@]}" | jq -R . | jq -s .)
	jq --argjson ignored "$ignored" '.["workspace.ignoreDir"] = $ignored' .luarc.json >"$scratch/luarc.json" ||
		broken ".luarc.json is not valid JSON"
	"${luals[@]}" --check="$root" --checklevel=Warning --check_format=json \
		--check_out_path="$scratch/luals.json" --configpath="$scratch/luarc.json" \
		--logpath="$scratch/luals-log" --metapath="$scratch/luals-meta" >"$scratch/luals.out" 2>&1
	status=$?
	if ((status > 1)) || [[ ! -f $scratch/luals.json ]]; then
		cat "$scratch/luals.out" >&2
		broken "lua-language-server could not run (exit $status)"
	fi
	prefix="file://$root/"
	while IFS= read -r finding; do
		file=${finding%%:*}
		[[ -n ${checked[$file]:-} ]] && printf '%s\n' "$finding" >>"$findings"
	done < <(jq -r --arg prefix "$prefix" '
		to_entries[] | (.key | ltrimstr($prefix) | gsub("%20"; " ")) as $file | .value[] |
		"\($file):\(.range.start.line + 1):\(.range.start.character + 1): [luals:\(.code)] \(.message | split("\n")[0])"
	' "$scratch/luals.json")
fi

# --- core-check.lua ----------------------------------------------------------
# Every file, tests included: the language is the same there. The checker
# reports its own directives that sit on a line of their own, name no entry or
# excuse nothing; whether the entry exists is checked below with the others.
"${core_lua[@]}" "$here/core-check.lua" "${files[@]}" >"$scratch/core" 2>&1
status=$?
if ((status > 1)); then
	cat "$scratch/core" >&2
	broken "core-check.lua could not run (exit $status)"
fi
cat "$scratch/core" >>"$findings"

# --- directive audit ---------------------------------------------------------
# A luacheck directive on a line of its own holds until the end of the
# enclosing function, which is never what the line above it says; only the
# form on the line it excuses is allowed, and it names its exception entry:
#   pcall(f) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
# A lua-language-server one names its entry on the line above.
entry_exists() {
	grep -qE "^## $1\\. " docs/lua-exceptions.md
}
directive='--[[:space:]]*luacheck:'
for file in "${files[@]}"; do
	while IFS=: read -r number text; do
		[[ $text =~ lua-exceptions\.md#([0-9]+) ]] && ! entry_exists "${BASH_REMATCH[1]}" &&
			printf '%s:%s:1: [gate:directive] docs/lua-exceptions.md has no entry #%s\n' "$file" "$number" "${BASH_REMATCH[1]}" >>"$findings"
	done < <(grep -nE -- '--[[:space:]]*core:' "$file")
	grep -qE -e "$directive" -e '---@diagnostic' -- "$file" || continue
	excused=()
	while IFS=: read -r number text; do
		if [[ $text =~ ^[[:space:]]*$directive ]]; then
			printf '%s:%s:1: [gate:directive] a luacheck directive on its own line holds to the end of the function; put it on the line it excuses\n' "$file" "$number" >>"$findings"
			continue
		fi
		if [[ $text =~ lua-exceptions\.md#([0-9]+) ]]; then
			entry_exists "${BASH_REMATCH[1]}" ||
				printf '%s:%s:1: [gate:directive] docs/lua-exceptions.md has no entry #%s\n' "$file" "$number" "${BASH_REMATCH[1]}" >>"$findings"
		else
			printf '%s:%s:1: [gate:directive] a luacheck directive must name its entry: (docs/lua-exceptions.md#N)\n' "$file" "$number" >>"$findings"
		fi
		excused+=("$number")
	done < <(grep -nE -- "$directive" "$file")
	# Stale: with the directives gone, every excused line must say something.
	# The blank before the directive goes too, or the trailing-space warning
	# it leaves would count as the line still saying something.
	if ((${#excused[@]})); then
		sed -E "s/[[:space:]]*$directive.*\$//" -- "$file" |
			luacheck --no-cache --codes --no-color --formatter plain --filename "$file" - >"$scratch/stale" 2>&1
		for number in "${excused[@]}"; do
			grep -q "^$file:$number:" "$scratch/stale" ||
				printf '%s:%s:1: [gate:directive] this directive excuses nothing any more; remove it and its entry if unused\n' "$file" "$number" >>"$findings"
		done
	fi
	while IFS=: read -r number _; do
		above=$(sed -n "$((number - 1))p" -- "$file")
		if [[ $above =~ lua-exceptions\.md#([0-9]+) ]]; then
			entry_exists "${BASH_REMATCH[1]}" ||
				printf '%s:%s:1: [gate:directive] docs/lua-exceptions.md has no entry #%s\n' "$file" "$number" "${BASH_REMATCH[1]}" >>"$findings"
		else
			printf '%s:%s:1: [gate:directive] a ---@diagnostic directive needs "-- see docs/lua-exceptions.md#N" on the line above\n' "$file" "$number" >>"$findings"
		fi
	done < <(grep -n -e '---@diagnostic' -- "$file")
done

# --- indentation -------------------------------------------------------------
for file in "${files[@]}"; do
	grep -nE '^ +[^[:space:]]' -- "$file" | while IFS=: read -r number _; do
		printf '%s:%s:1: [gate:indent] indent with tabs (NL.1)\n' "$file" "$number"
	done >>"$findings"
done

# --- report ------------------------------------------------------------------
if [[ -s $findings ]]; then
	# Unique by the whole line first: `sort -u` with keys compares only the
	# keys, and two tools reporting at one position would lose a finding.
	sort -u "$findings" | sort -t: -k1,1 -k2,2n -k3,3n
	total=$(sort -u "$findings" | wc -l)
	printf '\n%d finding(s) in %d file(s), by file:\n' "$total" "$(cut -d: -f1 "$findings" | sort -u | wc -l)"
	sort -u "$findings" | cut -d: -f1 | sort | uniq -c | sort -rn
	exit 1
fi
printf 'lint: clean, %d file(s) (luacheck, lua-language-server on %d, core-check, directives, indentation)\n' "${#files[@]}" "${#checked[@]}"
