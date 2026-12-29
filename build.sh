#!/bin/sh
# Builds "GR Transfer.app" into ./build. Pass --install to copy it to ~/Applications.
set -eu
cd "$(dirname "$0")"
app="build/GR Transfer.app"
mkdir -p "$app/Contents/MacOS"
"${BLOOD:-$HOME/.blood/bin/blood}" build gr_transfer.main -o "$app/Contents/MacOS/gr-transfer"
cp packaging/Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp resources/* "$app/Contents/Resources/"
# A real identity keeps macOS permissions across rebuilds; "-" (ad hoc) works but re-asks.
id="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '!/REVOKED/ && /Apple Development/ {print $2; exit}')}"
codesign --force --sign "${id:--}" "$app"
if [ "${1:-}" = --install ]; then
    mkdir -p "$HOME/Applications"
    ditto "$app" "$HOME/Applications/GR Transfer.app"
fi
