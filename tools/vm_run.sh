#!/bin/sh
# Inside the test VM: runs each GR_LABTEST walk named, on a fresh roll and state. Pictures land in /tmp/gr-*-shots.
cd "$(dirname "$0")"; A="$PWD/GR Transfer.app"
for w in "$@"; do
  for r in gr-roll gr-loupe-roll gr-keys-roll gr-shelf-roll; do rm -rf /tmp/$r; cp -R gr-shelf-roll /tmp/$r; done
  rm -rf /tmp/gr-*-state /tmp/gr-labtest
  [ "$w" != sheets ] || ./sheet_roll.sh gr-shelf-roll/*/*.JPG
  # Opened like Finder does, so it comes to the front: macOS keeps clicks on the title bar of a window that isn't.
  rm -f "$w.log"; touch "$w.log"
  open -n -W --env GR_LABTEST=$w --stdout "$PWD/$w.log" --stderr "$PWD/$w.log" "$A" & p=$!; n=0
  while kill -0 $p 2>/dev/null && [ $n -lt 150 ]; do sleep 1; n=$((n+1)); done
  kill $p 2>/dev/null && { pkill -f "$A/Contents/MacOS/gr-transfer"; echo "$w | failed: timed out"; }
  grep -o 'gr: .*' "$w.log" | grep -E 'failed|finished|skipped' | sed "s/^/$w | /"; echo "$w | ${n}s"
done
