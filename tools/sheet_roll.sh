#!/bin/sh
# Makes the throwaway roll for GR_LABTEST=sheets: 37 copies of the photos given, and one file that isn't a photo.
#   tools/sheet_roll.sh photo.DNG photo.JPG ...
set -eu
[ $# -gt 0 ] || { sed -n 2,3p "$0"; exit 2; }
roll=/tmp/gr-sheets-roll
rm -rf "$roll" /tmp/gr-sheets-state
mkdir -p "$roll/100RICOH" /tmp/gr-sheets-shots
n=101
while [ $n -le 137 ]; do
    f=$1; shift; set -- "$@" "$f"
    cp -c "$f" "$roll/100RICOH/R0000$n.${f##*.}" 2>/dev/null || cp "$f" "$roll/100RICOH/R0000$n.${f##*.}"
    n=$((n + 1))
done
echo "not a photo" > "$roll/100RICOH/R0000138.DNG"
