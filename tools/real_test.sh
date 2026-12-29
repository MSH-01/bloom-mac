#!/bin/sh
# Drives the built app against the real camera: copies the newest shot, disconnects, and always restores Wi-Fi.
cd "$(dirname "$0")/.."; L=/tmp/gr-real.log; rm -f $L /tmp/gr-autotest-2.png /tmp/gr-autotest-4.png; T0=$(date +%s)
GR_AUTOTEST=1 "build/GR Transfer.app/Contents/MacOS/gr-transfer" 2>$L & P=$!
last=x; i=0; while [ $i -lt 130 ] && kill -0 $P 2>/dev/null; do ip=$(ipconfig getifaddr en0); [ "$ip" != "$last" ] && echo "$(( $(date +%s)-T0 ))s en0=$ip"; last=$ip; i=$((i+1)); sleep 1; done
kill $P 2>/dev/null && echo "killed by guard"; sleep 1
case "$(ipconfig getifaddr en0)" in 192.168.0.*|"") echo "restoring wifi"; networksetup -setairportpower en0 off; sleep 1; networksetup -setairportpower en0 on; sleep 8;; esac
echo "$(( $(date +%s)-T0 ))s wifi=$(ipconfig getifaddr en0)"; tail -45 $L
find /tmp/ -maxdepth 1 -name 'gr-autotest*'; find "$HOME/Pictures/Ricoh GR" -type f -exec ls -la {} \; 2>/dev/null; true
