#!/bin/sh
# OS X 15 h idle test (HANDOFF 6.02 item 2): kit OS X 10.1 (macg3_main_osx.mgl, MacOSPuma2.img on IDE 0) booted by
# the launcher from the menu, left idle IDLE s, then `macg3_launch.sh shutdown` (the call that failed on 2026-12-19).
# Does not hold board.lock (the launcher session does). Slots + CFG saved with cp -p, restored at the end.
# Runs from its own folder; log idle.log; ends with a "done" line, always.
cd /media/fat/macg3/idle15 || exit 1
M=/media/fat/macg3/main; C=/media/fat/config; IDLE=${IDLE:-55800}
log() { echo "$(date '+%F %T') $*" >> idle.log; }
fin() { log "done"; exit 0; }
log "start IDLE=$IDLE core $(cat /tmp/CORENAME)"
[ -e /tmp/macg3_guest ] && { log "guest state present, refusing"; fin; }
flock -n /media/fat/macg3/board.lock true || { log "board.lock busy, refusing"; fin; }
mkdir -p bak; for f in MacG3.s0 MacG3.s1 MacG3.s2 MacG3.s3 MacG3.CFG; do cp -p $C/$f bak/$f; done
(cd bak && md5sum MacG3.* > before.md5); log "slots saved"
echo "load_core $M/macg3_main_osx.mgl" > /dev/MiSTer_cmd
i=0; until sh $M/macg3_launch.sh status | grep -q "^session"; do sleep 5; i=$((i+5)); [ $i -ge 180 ] && break; done
log "after ${i}s: $(sh $M/macg3_launch.sh status)"; tail -3 $M/logs/launch.log >> idle.log
t0=$(date +%s); n=0
while [ $(( $(date +%s) - t0 )) -lt $IDLE ]; do
  sleep 60; n=$((n+1))
  st=$(sh $M/macg3_launch.sh status)
  case $st in session*) ;; *) log "session gone early: $st"; break ;; esac
  [ $((n % 30)) = 0 ] && log "$(( ($(date +%s) - t0) / 60 )) min: $st"
done
log "idle end ($(( $(date +%s) - t0 )) s): $st"
log "shutdown: $(timeout 900 sh $M/macg3_launch.sh shutdown 2>&1)"
S=$(ls -t $M/logs/session_*.log | head -1); log "session log $S"; tail -6 $S >> idle.log
echo "load_core /media/fat/menu.rbf" > /dev/MiSTer_cmd; sleep 8; log "core $(cat /tmp/CORENAME)"
for f in MacG3.s0 MacG3.s1 MacG3.s2 MacG3.s3 MacG3.CFG; do cp -p bak/$f $C/$f; done
(cd $C && md5sum -c /media/fat/macg3/idle15/bak/before.md5 2>&1 | sed 's/^/  /') >> idle.log
log "slots restored; lock $(flock -n /media/fat/macg3/board.lock true && echo free || echo held)"
fin
