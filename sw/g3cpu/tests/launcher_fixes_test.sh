#!/bin/sh
# launcher_fixes_test.sh -- board checks for the 2026-12-18 launcher fixes (docs/osd_menu.md §2, docs/user_testing.md
# UT-3). Run from a private launcher folder T (a copy of the kit folder /media/fat/macg3/main with this branch's
# macg3_launch.sh, run_main.sh, g3ossniff.py), never the live one, under the real board.lock:
#   cd $T && flock -n /media/fat/macg3/board.lock sh launcher_fixes_test.sh <test> [img86] [imgosx]
# The launcher runs with LOCK=$T/test.lock (its own lock, inside the held board.lock) and CFG=$T/cfg (fake
# Main_MiSTer slot files): the board's OSD state and config/ are never touched. Defaults: MiSTer2's images.
#   sniff    g3ossniff.py on both images: 89 / osx (no bridge access)
#   auto     UT-3 launcher: 8/9 image on IDE 0 alone, OS Auto and forced X -> "not booting", no session; Auto with
#            the X image on IDE 0 too and the 8/9 one on SCSI 0 (mounted last) -> boots 8/9 (OSDO: no bridge access)
#   loop     UT-3 run_main: OS=osx with the 8/9 image on IDE 0 (g3disk, NOLOAD=1 MGL=-) -> "boot loop" after 3
#            restarts, core #1 stopped (core MacG3 loaded, no load; LOOPOF=reset-all: OS=922 with that OF command)
#   reload   MacG3 -> MacG3 core reload by run_main.sh (OS=86, kit MGL): "core load: /tmp/CORENAME ... rewritten",
#            CORENAME mtime vs first devmem time; SECS=60 then clean Shut Down
#   ide89    2026-12-21 Mac OS 8/9 from IDE 0 (HDBUS=ide0): I89A = an 8/9 image with Apple_Driver_ATA (env, needed):
#            Auto/forced 8/9 with it alone on IDE 0 -> "booting Mac OS 89 from IDE 0"; I86 (no ATA driver) alone on IDE 0
#            -> "no ATA driver ... not booting"; forced X with I89A -> refused; both disks: the one mounted last; IX alone
#            on IDE 0 -> X. Each boot is stopped 5 s after it starts (OSDO: no bridge access for the choice)
#   restart  launcher session (8/9 on SCSI 0), dummy job blocked on test.lock, OSD-style `restart`: same session pid
#            keeps test.lock, new run_main.sh, dummy still waiting; then `shutdown` and the dummy gets the lock
T=$(cd "$(dirname "$0")" && pwd); cd $T || exit 1
I86=${2:-/media/usb0/games/MacG3/macos86_scsi.img}; IX=${3:-/media/usb0/games/MacG3/MacOSPuma2.img}
TL=$T/test.lock; C=$T/cfg; mkdir -p $C logs
say() { echo "$(date '+%T') $*"; }
fail() { say "FAIL: $*"; exit 1; }
slot() { printf '%s\000' "$2" > $C/MacG3.s$1; }   # as Main_MiSTer stores a mounted slot
L() { LOCK=$TL CFG=$C OSDO=$OSDO sh $T/macg3_launch.sh "$@"; }
rmp() { for d in /proc/[0-9]*; do tr '\0' ' ' < $d/cmdline 2>/dev/null | grep -q "^sh $T/run_main.sh" && { echo ${d#/proc/}; return; }; done; }
waitre() {   # waitre <file> <regex> <s>
  i=0; while ! grep -qE "$2" $1 2>/dev/null && [ $i -lt $3 ]; do sleep 1; i=$((i+1)); done; grep -qE "$2" $1
}
case $1 in
  sniff)
    a=$(python3 g3ossniff.py "$I86"); b=$(python3 g3ossniff.py "$IX"); say "sniff: $I86 = $a, $IX = $b"
    [ "$a" = 89 ] && [ "$b" = osx ] || fail sniff; say PASS ;;
  auto)
    rm -f $C/MacG3.s*; slot 0 ""; slot 1 "$I86"; rm -f state/last_error
    for o in 0 0x400; do
      OSDO=$o; export OSDO; L power; m=$(tail -1 logs/launch.log); say "OSD 0x$o: $m"
      echo "$m" | grep -q "not booting" || fail "booted"; L status | grep -q "^no session: " || fail "status"
    done
    say "status: $(OSDO=0 L status)"
    slot 1 "$IX"; sleep 1; slot 0 "$I86"   # both, SCSI 0 mounted last: 8/9; refused 8/9 on IDE 0 never reached
    OSDO=0; L power
    tail -1 logs/launch.log | grep -q "booting Mac OS 89 from SCSI 0" || fail "both: $(tail -1 logs/launch.log)"
    say "both: $(tail -1 logs/launch.log | cut -c1-160)"
    sleep 3; L stop; sleep 1; L status | grep -q "^no session" || fail "stop"; say "stopped; PASS" ;;
  loop)
    [ "$(cat /tmp/CORENAME)" = MacG3 ] || fail "core not MacG3"
    # LOOPOF=reset-all: OF restarts the machine at once (any disk; boards without an 8.6 image)
    if [ -n "$LOOPOF" ]; then OS=922 IMGOVR=$I86 OFCMD=$LOOPOF NOLOAD=1 MGL=- MMIDLE=0 SECS=240 MAXBOOTS=20 NET=0 KIT=$T sh run_main.sh > logs/t_loop.log 2>&1
    else OS=osx IMGOVR=$I86 NOLOAD=1 MGL=- MMIDLE=0 SECS=240 MAXBOOTS=20 NET=0 KIT=$T sh run_main.sh > logs/t_loop.log 2>&1; fi
    grep -E "guest Restart|boot loop|MAXBOOTS" progress.txt
    grep -q "boot loop: 3 guest restarts" progress.txt || fail "no boot loop stop"
    ./g3core status | head -1; ./g3core status | head -1 | grep -q RUNNING && fail "core #1 still running"; say PASS ;;
  reload)
    [ "$(cat /tmp/CORENAME)" = MacG3 ] || fail "core not MacG3 (this is the MacG3 -> MacG3 case)"
    M=${MGLT:-macg3_main_${ROS:-86}.mgl}; [ -e $M ] || fail "no $M"
    c0=$(stat -c %y /tmp/CORENAME); say "CORENAME before: $c0"
    OS=${ROS:-86} MGL=$M MMIDLE=0 SECS=${RSECS:-60} NET=0 KIT=$T sh run_main.sh > logs/t_reload.log 2>&1
    grep -E "core load|seam" logs/t_reload.log; say "CORENAME after: $(stat -c %y /tmp/CORENAME)"
    grep -q "core load: /tmp/CORENAME = MacG3 rewritten" logs/t_reload.log || fail "no reload wait"
    grep -E "OF ok|FINDER|shutdown" progress.txt; say PASS ;;
  ide89)
    [ -n "$I89A" ] && [ -f "$I89A" ] || fail "set I89A to an 8/9 image with an ATA driver"
    [ "$(python3 g3ossniff.py --ata "$I89A")" = yes ] || fail "$I89A: no Apple_Driver_ATA"
    [ "$(python3 g3ossniff.py --ata "$I86")" = no ] || fail "$I86 has an ATA driver: pick a SCSI-only 8/9 image"
    rm -f state/last_error
    chk() {   # chk <name> <osd> <regex>: L power, last launch.log line must match, then stop any session
      OSDO=$2; export OSDO; L power; m=$(tail -1 logs/launch.log); say "$1 (OSD $2): $(echo "$m" | cut -c21-220)"
      echo "$m" | grep -qE "$3" || fail "$1"
      if echo "$m" | grep -q booting && ! echo "$m" | grep -q "not booting"; then
        sleep 5; grep -q "export HDBUS=" state/session.env || fail "$1: no HDBUS in session.env"
        say "  session.env: $(grep -E 'OS=|HDBUS=|IMGOVR=' state/session.env | tr '\n' ' ')"; L stop; sleep 2
      fi
    }
    rm -f $C/MacG3.s*; slot 0 ""; slot 1 "$I89A"
    chk ata-auto 0 "booting Mac OS 89 from IDE 0"
    chk ata-89 0x200 "booting Mac OS 89 from IDE 0"
    chk ata-x 0x400 "Mac OS X chosen but IDE 0 .* is Mac OS 8/9.*not booting"
    slot 1 "$I86"
    chk noata-auto 0 "no ATA driver.*not booting"
    chk noata-89 0x200 "no ATA driver.*not booting"
    slot 0 "$I86"; sleep 1; slot 1 "$I89A"
    chk both-ide-last 0 "booting Mac OS 89 from IDE 0"
    slot 1 "$I89A"; sleep 1; slot 0 "$I86"
    chk both-scsi-last 0 "booting Mac OS 89 from SCSI 0"
    chk both-89 0x200 "booting Mac OS 89 from SCSI 0"
    slot 0 ""; slot 1 "$IX"
    chk x-auto 0 "booting Mac OS osx from IDE 0"
    L status | grep -q "^no session" || fail "session left"; say PASS ;;
  restart)
    rm -f $C/MacG3.s*; slot 0 "$I86"; slot 1 ""; OSDO=0; rm -f state/restart.req
    L power; waitre progress.txt "boot 1: bye sent" 120 || fail "no boot"; p=$(cat state/session.pid)
    r1=$(rmp); say "session $p, run_main $r1: $(tail -1 logs/launch.log | cut -c1-120)"
    ( flock $TL sh -c "echo \"\$(date +%T) dummy job got test.lock\"" >> logs/t_dummy.log ) & DJ=$!
    sleep 2; kill -0 $DJ || fail "dummy job did not wait"
    t0=$(date +%s); L restart; say "restart ($(( $(date +%s) - t0 )) s): $(tail -1 logs/launch.log | cut -c1-220)"
    sleep 2; r2=$(rmp)
    [ "$(cat state/session.pid)" = $p ] && kill -0 $p || fail "session pid changed"
    [ -n "$r2" ] && [ "$r2" != "$r1" ] || fail "no new run_main ($r1 -> $r2)"
    kill -0 $DJ 2>/dev/null || fail "dummy job got the lock during the restart: $(cat logs/t_dummy.log)"
    waitre progress.txt "FINDER at" 180 && say "after restart: $(grep FINDER progress.txt | tail -1)"
    kill -0 $DJ 2>/dev/null || fail "dummy job got the lock after the restart"
    say "dummy job still waiting; shutdown"; L shutdown
    i=0; while kill -0 $DJ 2>/dev/null && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
    cat logs/t_dummy.log; kill -0 $DJ 2>/dev/null && { kill $DJ; fail "dummy job never got the lock"; }; say PASS ;;
  *) echo "usage: $0 sniff|auto|loop|reload|restart|ide89 [img86] [imgosx]"; exit 1 ;;
esac
