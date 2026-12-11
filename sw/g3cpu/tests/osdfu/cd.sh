#!/bin/sh
# cd.sh -- OS X installer CD boot from the OSD on the kit (docs/osd_menu.md §7.3). Run on the board from the osdfu
# folder; the session itself is the kit launcher's (main/), started by the OSD (Restart Mac / Power key) or a core load.
#   osd <keys...>   osdkey.py keys on the real OSD, prints the OSD register (seam 0x94) after
#   reg             OSD register
#   watch TAG       wait for the session's "OF ok", screenshots at 90 / 150 / 180 s after it, CD/ATA request counts
#                   (g3disk disk.log) -> res/TAG/
#   stop            end the session the way the ATAPI kit ended installer runs: launcher stop (PRAM saved, g3core stop,
#                   session killed); the CD is read-only, the IDE 0 disk is a test copy
D=$(cd "$(dirname "$0")" && pwd); KL=/media/fat/macg3/main; cd $D || exit 1
reg() { devmem 0xFF200094 32; }
log() { echo "$(date '+%F %T') $*" | tee -a $D/res/cd.log; }
shot() { echo screenshot > /dev/MiSTer_cmd; sleep 3; f=$(ls -t /media/fat/screenshots/MacG3/*.png | head -1); cp $f $1; }
case $1 in
  osd) shift; python3 $KL/osdkey.py "$@" > /dev/null 2>&1; log "OSD keys $* -> reg $(reg)" ;;
  reg) reg ;;
  watch) R=$D/res/$2; mkdir -p $R; i=0
    until grep -q "OF ok" $KL/progress.txt 2>/dev/null || [ $i -ge 300 ]; do sleep 1; i=$((i+1)); done
    t0=$(date +%s); log "$2: $(grep 'OF ok' $KL/progress.txt | cut -c1-110)"
    for t in 90 150 180; do while [ $(( $(date +%s) - t0 )) -lt $t ]; do sleep 1; done; shot $R/t$t.png; done
    cp $KL/progress.txt $KL/disk.log $R/ 2>/dev/null
    log "$2: $(tail -1 $KL/logs/launch.log | cut -c21-200)"
    log "$2: disk.log $(tail -4 $KL/disk.log | tr '\n' ' ' | cut -c1-400)" ;;
  stop) log "stop: $(sh $KL/macg3_launch.sh status | cut -c1-80)"; sh $KL/macg3_launch.sh stop
    log "stop: $(tail -1 $KL/logs/launch.log | cut -c21-120); core #1 $($KL/g3core status | head -1 | awk '{print $6}')" ;;
  *) sed -n 2,12p $0 ;;
esac
