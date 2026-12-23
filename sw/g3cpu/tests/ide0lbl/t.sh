#!/bin/sh
# t.sh -- test a core and MiSTer_MacG3 from this private folder (docs/osd_menu.md §7.11). Not in main/.
# This folder is a copy of the kit (main/'s top-level files + state/, then the MiSTer_MacG3 under test), so the
# launcher here runs with KIT = this folder; ../p1/beige.rom as in main/. No board.lock held here: the launcher
# takes it (as in main/). Run detached on the board from /media/fat/macg3/ide0lbl.
#   before            md5 of MiSTer.ini, config/MacG3.s0-s3, MacG3.CFG -> res/before.md5
#   ini on|off        MiSTer.ini [MacG3] main= -> this folder's MiSTer_MacG3 / back to the saved copy (Menu core only)
#   start TAG RBF     load_core RBF (like the core browser), wait for the launcher's session, CONF_STR text
#                     from MiSTer_MacG3's memory (confgrep.py), wait for FINDER (or Dock), screenshot
#   osd FILE KEYS..   osdkey.py keys, then the OSD buffer -> FILE (render on the Mac: osdrender.py)
#   stop TAG          launcher shutdown (clean Shut Down), wait, Menu core
#   check             md5s again (after ini off), compared with before
D=/media/fat/macg3/ide0lbl; KL=$D; cd $D || exit 1; mkdir -p res
log() { echo "$(date '+%F %T') $*" >> $D/res/t.log; }
sums() { cd /media/fat && md5sum MiSTer.ini config/MacG3.s0 config/MacG3.s1 config/MacG3.s2 config/MacG3.s3 config/MacG3.CFG 2>/dev/null; cd $D; }
case $1 in
  before) sums > res/before.md5; log "before: $(cat /tmp/CORENAME), $(wc -l < res/before.md5) files" ;;
  ini) [ "$(cat /tmp/CORENAME)" = MENU ] || { log "ini $2: core $(cat /tmp/CORENAME), not changed"; exit 1; }
    if [ "$2" = on ]; then [ -e res/MiSTer.ini.orig ] || cp -p /media/fat/MiSTer.ini res/MiSTer.ini.orig
      sed 's|^main=macg3/main/MiSTer_MacG3|main=macg3/ide0lbl/MiSTer_MacG3|' res/MiSTer.ini.orig > /media/fat/MiSTer.ini
    else cp -p res/MiSTer.ini.orig /media/fat/MiSTer.ini; fi; sync
    log "ini $2: $(grep '^main=' /media/fat/MiSTer.ini | tr '\n' ' ')" ;;
  start) T=$2; rm -f $KL/progress.txt; s0=$(ls -t $KL/logs/session_*.log | head -1); t0=$(date +%s)
    log "$T: load_core $3 (md5 $(md5sum < $3 | cut -c1-8); was $(cat /tmp/CORENAME))"; echo "load_core $3" > /dev/MiSTer_cmd
    i=0; until [ "$(ls -t $KL/logs/session_*.log | head -1)" != "$s0" ] || [ $i -ge 120 ]; do sleep 1; i=$((i+1)); done
    s=$(ls -t $KL/logs/session_*.log | head -1); log "$T: core $(cat /tmp/CORENAME), session $s after ${i}s; launch: $(tail -1 $KL/logs/launch.log | cut -c21-260)"
    log "$T: main $(ps w | grep "[M]iSTer_MacG3" | head -1 | cut -c1-80)"
    python3 $D/confgrep.py > res/$T.conf 2>&1; log "$T: confgrep: $(tr '\n' '|' < res/$T.conf)"
    i=0; until grep -qE "FINDER|DOCK" $KL/progress.txt 2>/dev/null || [ $i -ge 420 ]; do sleep 2; i=$((i+2)); done
    log "$T: $(grep -E 'OF ok|FINDER|DOCK' $KL/progress.txt | cut -c1-120 | tr '\n' '|') (+$(( $(date +%s) - t0 ))s from load)"
    sleep 20; echo screenshot > /dev/MiSTer_cmd; sleep 3; f=$(ls -t /media/fat/screenshots/MacG3/*.png | head -1); cp $f res/$T.png; log "$T: shot $f" ;;
  osd) F=$2; shift 2; python3 $KL/osdkey.py "$@" > /dev/null 2>&1; sleep 0.5; python3 $D/osddump.py res/$F $OSDADDR; log "osd $* -> res/$F" ;;
  stop) T=$2; log "$T: status $(sh $KL/macg3_launch.sh status | head -1 | cut -c1-100)"; t0=$(date +%s)
    sh $KL/macg3_launch.sh shutdown >> res/t.log 2>&1
    i=0; until ! sh $KL/macg3_launch.sh status | grep -q "^session" || [ $i -ge 240 ]; do sleep 2; i=$((i+2)); done
    log "$T: after $(( $(date +%s) - t0 ))s: $(sh $KL/macg3_launch.sh status | head -1); $(tail -1 $KL/logs/launch.log | cut -c21-200)"
    s=$(ls -t $KL/logs/session_*.log | head -1); tail -4 $s >> res/t.log
    echo "load_core /media/fat/menu.rbf" > /dev/MiSTer_cmd; sleep 15; log "$T: menu: core $(cat /tmp/CORENAME)" ;;
  check) sums > res/after.md5; if cmp -s res/before.md5 res/after.md5; then log "check: md5 = before"; else log "check: md5 DIFF"; diff res/before.md5 res/after.md5 >> res/t.log; fi ;;
  *) sed -n 2,9p $0 ;;
esac
