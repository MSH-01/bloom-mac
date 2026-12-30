#!/bin/sh
# Inside the test VM: runs each GR_LABTEST walk named, on a fresh roll and state. Pictures land in /tmp/gr-*-shots.
cd "$(dirname "$0")"; A="$PWD/GR Transfer.app/Contents/MacOS/gr-transfer"
for w in "$@"; do
  for r in gr-roll gr-loupe-roll gr-keys-roll gr-shelf-roll; do rm -rf /tmp/$r; cp -R gr-shelf-roll /tmp/$r; done
  rm -rf /tmp/gr-*-state /tmp/gr-labtest
  [ "$w" != sheets ] || ./sheet_roll.sh gr-shelf-roll/*/*.JPG
  GR_LABTEST=$w "$A" > "$w.log" 2>&1 & p=$!; n=0
  while kill -0 $p 2>/dev/null && [ $n -lt 150 ]; do sleep 1; n=$((n+1)); done
  kill $p 2>/dev/null && echo "$w | failed: timed out"
  grep -o 'gr: .*' "$w.log" | grep -E 'failed|finished' | sed "s/^/$w | /"; echo "$w | ${n}s"
done
