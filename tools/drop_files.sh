#!/bin/sh
# Makes /tmp/gr-files for GR_LABTEST=files, from any two photos: tools/drop_files.sh a.JPG b.JPG
set -eu
rm -rf /tmp/gr-files; mkdir /tmp/gr-files; cd /tmp/gr-files
cp "$1" "Desk photo.JPG"; echo x >> "Desk photo.JPG"
sips -s format png -Z 1200 "$2" --out shot.png >/dev/null
sips -Z 1500 "$1" --out third.JPG >/dev/null; sips -Z 1400 "$2" --out fourth.JPG >/dev/null; sips -Z 1300 "$2" --out "Drag me.JPG" >/dev/null
echo notes > notes.txt
