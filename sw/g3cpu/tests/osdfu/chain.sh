#!/bin/sh
# chain.sh -- mmidle A/B chain (docs/osd_menu.md §7.3): run on the board with nohup.  OS=922|86 IMG=<test image> sh chain.sh PREFIX
# Phase A (MiSTer.ini WITHOUT the [MacG3] section, temporary): K x x K x K K x  (stock Main_MiSTer, shim vs none)
# Phase B (MiSTer.ini restored from bak/MiSTer.ini):            M L L M L M M L  (MiSTer_MacG3: scripted / launcher session)
# Every scripted run under `flock -w 1800 board.lock`; L runs are launcher sessions (they take board.lock themselves).
# LOCKED=1: the caller holds board.lock for the whole chain (`flock board.lock sh chain.sh P`, no foreign job between
# the runs while MiSTer.ini is changed); no inner flock, and phase B is ARMS_B (default "M L L M L M M L"; L needs the
# lock free, so with LOCKED=1 use e.g. ARMS_B="M M M M").
D=/media/fat/macg3/osdfu; cd $D || exit 1; P=${1:-c}; LOG=$D/res/$P.chain.log; LK=/media/fat/macg3/board.lock
log() { echo "$(date '+%F %T') $*" >> $LOG; }
FL="flock -w 1800 $LK"; [ "$LOCKED" = 1 ] && FL=
ini_off() { $FL sh -c "grep -v -e '^\[MacG3\]\$' -e '^main=macg3/main/MiSTer_MacG3\$' $D/bak/MiSTer.ini > /media/fat/MiSTer.ini.osdfu && mv /media/fat/MiSTer.ini.osdfu /media/fat/MiSTer.ini && sync"
  log "MiSTer.ini [MacG3] section REMOVED (temporary): $(grep -c MacG3 /media/fat/MiSTer.ini) MacG3 lines"; }
ini_on() { cp $D/bak/MiSTer.ini /media/fat/MiSTer.ini; sync; log "MiSTer.ini restored: $(md5sum /media/fat/MiSTer.ini | cut -c1-8) (bak $(md5sum $D/bak/MiSTer.ini | cut -c1-8))"; }
trap 'ini_on; cp -p $D/bak/MacG3.s? /media/fat/config/; log "chain end (trap): slot files restored $(md5sum /media/fat/config/MacG3.s? | cut -c1-8 | tr "\n" " ")"' EXIT
run() { a=$1; t=$P${2}_$a
  if [ $a = L ]; then sh ab.sh $a $t; else $FL sh ab.sh $a $t; fi
  log "$(grep RESULT res/$t/info.txt || echo "$t no result: $(tail -1 res/$t/info.txt)")"; sleep 5; }
log "chain $P start OS=$OS IMG=$IMG"
# a MacG3 load under the stock Main first (run_main.sh refuses to start from the Menu core; its MMIDLE restart needs
# a process named MiSTer): no [MacG3] section now, so the stock Main stays and no launcher runs
ini_off; echo "load_core $D/ab_$OS.mgl" > /dev/MiSTer_cmd; sleep 20; log "MacG3 loaded under the stock Main: $(pidof MiSTer MiSTer_MacG3) $(cat /tmp/CORENAME)"
n=0; for a in K x x K x K K x; do n=$((n+1)); run $a $n; done
ini_on   # M and L runs load the MGL themselves (stock Main -> exec MiSTer_MacG3); no load here (it would autostart)
# no CD / floppy in the launcher sessions (as the scripted runs): slots 2 and 3 emptied (bak/ restored at the end)
for s in 2 3; do dd if=/dev/zero of=/media/fat/config/MacG3.s$s bs=1024 count=1 2>/dev/null; done; log "slots s2 s3 emptied"
for a in ${ARMS_B:-M L L M L M M L}; do n=$((n+1)); run $a $n; done
log "chain $P done"
