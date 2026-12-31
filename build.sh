#!/bin/sh
# Builds "Bloom.app" into ./build. Pass --install to copy it to /Applications.
set -eu
cd "$(dirname "$0")"
app="build/Bloom.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
"${BLOOD:-$HOME/.blood/bin/blood}" build bloom.main -o "$app/Contents/MacOS/bloom"
cp packaging/Info.plist "$app/Contents/Info.plist"
cp -R resources/* packaging/compiled/Assets.car packaging/compiled/AppIcon.icns "$app/Contents/Resources/"
# A real identity keeps macOS permissions across rebuilds; "-" (ad hoc) works but re-asks.
id="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '!/REVOKED/ && /Apple Development/ {print $2; exit}')}"
codesign --force --options runtime --entitlements packaging/entitlements.plist ${SIGN_FLAGS:-} --sign "${id:--}" "$app"
codesign --verify --strict "$app"
if [ "${1:-}" = --install ]; then
    mkdir -p "/Applications"
    rm -rf "/Applications/Bloom.app"
    ditto "$app" "/Applications/Bloom.app"
fi
