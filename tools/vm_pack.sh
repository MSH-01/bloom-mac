#!/bin/sh
# Packs the built app, a dated roll and a runner for the test VM: tools/vm_pack.sh SHARED_FOLDER photo.JPG ...
# Then, in the VM: ditto -x -k SHARED/gr.zip /tmp && /tmp/gr-vm/run.sh shelf table loupe shortcuts library 1
set -eu
to=$1; shift
here=$(cd "$(dirname "$0")/.." && pwd); s=$(mktemp -d)/gr-vm; mkdir -p "$s" "$to"
python3 -I "$here/tools/shelf_roll.py" "$@"
ditto "$here/build/GR Transfer.app" "$s/GR Transfer.app"
mv /tmp/gr-shelf-roll "$s/"; rm -rf /tmp/gr-shelf-state
cp "$here/tools/vm_run.sh" "$s/run.sh"; cp "$here/tools/sheet_roll.sh" "$s/"; chmod +x "$s"/*.sh
ditto -c -k --keepParent "$s" "$to/gr.zip"; rm -rf "$(dirname "$s")"
