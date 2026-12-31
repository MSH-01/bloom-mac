#!/bin/sh
# Rebuild the two Display P3 sources, asset catalog and full-size ICNS.
set -eu
cd "$(dirname "$0")"
mkdir -p AppIcon.icon/Assets ../compiled
# Full paths: actool leaves a helper running, which reads relative ones from wherever it was first started.
here=$PWD; out=$(cd ../compiled && pwd)
build=$(mktemp -d "$PWD/.build.XXXXXX")
trap 'rm -rf "$build"' EXIT
swiftc -O -warnings-as-errors draw.swift -o "$build/draw"
export TMPDIR="$build"
"$build/draw" sakura.png

compile_icon() {
    # actool reports asset errors and warnings on stdout. Keep service logs
    # separate (headless Xcode may also try to connect to CoreSimulator).
    xcrun actool "$1" --compile "$out" --platform macosx \
        --minimum-deployment-target 15.0 --app-icon AppIcon \
        --standalone-icon-behavior all --output-partial-info-plist "$out/icon.plist" \
        --output-format human-readable-text --errors --warnings \
        >"$build/report" 2>"$build/services"
}
if ! compile_icon "$here/AppIcon.icon"; then
    # Icon Composer requires Launch Services to identify the .icon package.
    # Only use a flat catalog when that service is unavailable.
    if ! grep -q 'Icon export exited with status 255' "$build/report" ||
       ! grep -q 'AppIcon.icon.*couldn.*be opened' "$build/services"; then
        cat "$build/report" "$build/services" >&2
        exit 1
    fi
    echo 'Using the rounded macOS app icon set (Icon Composer unavailable).'
    setdir="$build/Artwork.xcassets/AppIcon.appiconset"
    mkdir -p "$setdir"
    echo '{"info":{"author":"xcode","version":1}}' > "$build/Artwork.xcassets/Contents.json"
    "$build/draw" sakura.png "$setdir"
    if ! compile_icon "$build/Artwork.xcassets"; then
        cat "$build/report" "$build/services" >&2
        exit 1
    fi
fi
cat "$build/report"
