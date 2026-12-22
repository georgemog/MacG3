#!/bin/sh
# kit smoke after lt7kit install: core-browser load, launcher auto-boot, fixed wait, Shut Down (no board.lock held here: the launcher takes it)
cd /media/fat/macg3/main; L=/media/fat/macg3/lt7kit/smoke.log
log() { echo "$(date '+%F %T') $*" >> $L; }
s0=$(ls -t logs/session_*.log | head -1)
log "load _Computer/MacG3.rbf (was $(cat /tmp/CORENAME))"; echo "load_core /media/fat/_Computer/MacG3.rbf" > /dev/MiSTer_cmd
i=0; until [ "$(ls -t logs/session_*.log | head -1)" != "$s0" ] || [ $i -ge 120 ]; do sleep 1; i=$((i+1)); done
s=$(ls -t logs/session_*.log | head -1); log "core $(cat /tmp/CORENAME), session $s after ${i}s; launch: $(tail -1 logs/launch.log | cut -c21-260)"
log "main: $(ps w | grep "[M]iSTer_MacG3" | head -1 | cut -c1-90); launcher md5 $(md5sum < /media/fat/macg3/main/macg3_launch.sh | cut -c1-8)"
sleep ${1:-240}; log "at +${1:-240}s: $(sh macg3_launch.sh status | head -1); $(grep -E 'mmio|heartbeat' $s | tail -1 | cut -c1-140)"
log "shutdown"; sh macg3_launch.sh shutdown >> $L 2>&1
i=0; until ! sh macg3_launch.sh status | grep -q "^session" || [ $i -ge 240 ]; do sleep 2; i=$((i+2)); done
log "after ${i}s: $(sh macg3_launch.sh status | head -1)"; tail -5 $s >> $L
echo "load_core /media/fat/menu.rbf" > /dev/MiSTer_cmd; sleep 15; log "menu: core $(cat /tmp/CORENAME); done"
