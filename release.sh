#!/bin/sh
# Makes build/GR-Transfer-VERSION.dmg, signed and notarised so it opens on any Apple silicon Mac.
# Needs, once: a "Developer ID Application" certificate in the keychain, and
#   xcrun notarytool store-credentials gr-transfer --apple-id YOU --team-id TEAM
set -eu
cd "$(dirname "$0")"
id=$(security find-identity -v -p codesigning | awk '!/REVOKED/ && /Developer ID Application/ {print $2; exit}')
[ -n "$id" ] || { echo "No Developer ID Application certificate found. Create one in Xcode > Settings > Accounts > Manage Certificates."; exit 1; }
xcrun notarytool history --keychain-profile gr-transfer >/dev/null 2>&1 || { echo "Notary login missing. Run: xcrun notarytool store-credentials gr-transfer"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Commit your changes first."; exit 1; }
"${BLOOD:-$HOME/.blood/bin/blood}" test
SIGN_ID="$id" SIGN_FLAGS="--timestamp" ./build.sh
version=$(plutil -extract CFBundleShortVersionString raw packaging/Info.plist)
dmg="build/GR-Transfer-$version.dmg"
stage=$(mktemp -d); trap 'rm -rf "$stage"' EXIT
ditto "build/GR Transfer.app" "$stage/GR Transfer.app"; ln -s /Applications "$stage/Applications"
hdiutil create -quiet -ov -volname "GR Transfer" -srcfolder "$stage" -format UDZO "$dmg"
codesign --timestamp --sign "$id" "$dmg"
xcrun notarytool submit "$dmg" --keychain-profile gr-transfer --wait
xcrun stapler staple "$dmg"
spctl -a -t open --context context:primary-signature -v "$dmg"
echo "Ready: $dmg"
