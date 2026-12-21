#!/usr/bin/env bash
# Assemble a CLEAN, deployable ModernDamageMeter addon under build/ModernDamageMeter:
#   - vendor the DetailsFramework-Allods lib into Scripts/Libs (also used in-place by the
#     headless test suite + CI),
#   - generate the UTF-16LE widget format files into Widgets/DF,
#   - stage ONLY the runtime addon (manifest + Scripts + Widgets) — NO build/test tooling.
# Copy build/ModernDamageMeter into <Allods>/data/Mods/Addons (press "Перезагрузить").
set -eu
here="$(cd "$(dirname "$0")" && pwd)"

# 1. vendor the DF lib in place (tests + CI consume Scripts/Libs directly; the display harness gets
#    the lib's widget mock under tests/mock) — scripts/vendor-df.sh, the same step CI runs
bash "$here/scripts/vendor-df.sh"

# 2. generate the format files into Widgets/DF
bash "$here/scripts/gen-formats.sh"

# 3. stage the runtime addon only (tests live in tests/, build tooling in scripts/ -
#    neither is under Scripts/ or Widgets/, so a plain copy is already clean)
stage="$here/build/ModernDamageMeter"
rm -rf "$stage"
mkdir -p "$stage"
cp "$here/AddonDesc.(UIAddon).xdb" "$stage/"
cp -r "$here/Scripts" "$here/Widgets" "$stage/"

cp "$here/addon-manifest.json" "$stage/"
# A release always comes from a tag. Local installs still identify the working copy.
tag="${CI_COMMIT_TAG:-}"
if [[ -n "$tag" ]]; then
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid release tag: $tag" >&2; exit 2; }
    version=${tag#v}
else
    version="local $(git -C "$here" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    if ! git -C "$here" diff --quiet HEAD -- 2>/dev/null; then version+="+"; fi
fi
sed -i "s|<Version>[^<]*</Version>|<Version>$version</Version>|;s|<version>[^<]*</version>|<version>$version</version>|" "$stage/AddonDesc.(UIAddon).xdb"
sed -i "s/^MDM.VERSION = .*/MDM.VERSION = \"$version\"/" "$stage/Scripts/classes/Core.lua"
echo "ModernDamageMeter $version assembled in $stage"
