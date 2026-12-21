#!/usr/bin/env bash
# Generate the WidgetTextView format files in UTF-16LE-with-BOM (the encoding the
# Allods engine requires for FormatFileRef .txt files). <r name="text"/> is the slot
# the backend fills via SetVal("text", ...). Build tooling: lives in scripts/, writes
# the generated runtime files into Widgets/DF/ (committed: they ship in the archive, so
# regenerate and commit them after editing — see .gitignore).
set -eu
out="$(cd "$(dirname "$0")/.." && pwd)/Widgets/DF"
mkdir -p "$out"
emit() { printf '%s' "$2" | iconv -f UTF-8 -t UTF-16LE | { printf '\xff\xfe'; cat; } > "$out/$1"; }
emit DFText.txt  '<body alignx="left" aligny="middle" shadow="1" fontsize="13" color="0xffe0e0e0"><r name="text"/></body>'
emit DFBtn.txt   '<body alignx="center" aligny="middle" shadow="1" fontsize="13" color="0xffe8e8e8"><r name="text"/></body>'
emit DFValue.txt '<body alignx="right" aligny="middle" shadow="1" fontsize="13" color="0xffe0e0e0"><r name="text"/></body>'
echo "generated: DFText.txt DFBtn.txt DFValue.txt"
