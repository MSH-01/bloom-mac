#!/bin/bash
# Imports from a misbehaving simulated camera and checks what reached the disk. Needs a folder of JPEGs in /tmp/gr-fake/src.
cd "$(dirname "$0")/.."; F=/tmp/gr-fake; APP="build/GR Transfer.app/Contents/MacOS/gr-transfer"; bad=0
run() { # name, port, env... ; prints the app's own words
  local port=$1; shift; env "$@" python3 -I tools/fake_camera.py $F/src $port >/dev/null 2>&1 & local s=$!; sleep 0.5
  SAID=$(GR_FAKE=127.0.0.1:$port GR_AUTOTEST=1 timeout 40 "$APP" 2>&1 | grep -o 'gr: .*' | tr '\n' '|'); kill $s; wait $s 2>/dev/null; }
expect() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1   [$SAID]"; bad=1; fi; }
count() { find $F/out/ -type f -name "$1" 2>/dev/null | wc -l | tr -d ' '; }
rm -rf $F/out $F/cache
run 8801 FLAKY=1;  expect "cut-off transfers are retried" '[ $(count "*") = 12 ] && [[ $SAID == *"Copied 12 files"* ]]'
run 8802 X=1;      expect "the same photos are recognised" '[ $(count "*") = 12 ] && [[ $SAID == *"already on your Mac"* ]]'
run 8803 SHIFT=1;  expect "reused numbers are new photos" '[ $(count "* 2.*") = 12 ] && [ $(count "*") = 24 ]'
expect "the first set is untouched" 'cmp -s $F/out/100RICOH/R0000053.JPG $F/src/R0000053.JPG && cmp -s "$F/out/100RICOH/R0000052 2.JPG" $F/src/R0000053.JPG'
rm -rf $F/out; run 8804 HTML=1; expect "an error page is never saved as a photo" '[ $(count "*") = 0 ] && [[ $SAID == *"copied"*"Still selected"* ]]'
rm -rf $F/out; run 8805 NOCARD=1; expect "an unreadable card is reported" '[[ $SAID == *"ready: 2 shots The memory card"* ]]'
rm -rf $F/out; hdiutil create -quiet -size 1m -fs HFS+ -volname grfull -ov $F/full.dmg && hdiutil attach -quiet -nobrowse -mountpoint $F/vol $F/full.dmg
dd if=/dev/zero of=$F/vol/filler bs=1k count=560 2>/dev/null; ln -s $F/vol $F/out
run 8806 X=1; expect "a full disk is explained" '[[ $SAID == *"the disk is full"* ]]'
expect "and leaves no scraps" '[ $(find $F/vol -name "*.part" | wc -l) = 0 ]'
hdiutil detach -quiet $F/vol; rm -f $F/out $F/full.dmg
exit $bad
