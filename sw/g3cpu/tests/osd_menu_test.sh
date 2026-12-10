#!/bin/sh
# osd_menu_test.sh -- board test helper for the menu-runnable core (docs/osd_menu.md §6). Run from the launcher's
# folder (a test folder, not the kit). Every step logs one line to logs/osdtest.log.
#   load <rbf|mgl>      load_core (as a pick in the core browser / an MGL pick); a path relative to /media/fat
#   menu                load the Menu core (stock Main_MiSTer takes over: no [MacG3] main= for it)
#   wait_core <name> [s]  wait until /tmp/CORENAME is <name> and its Main_MiSTer runs (Linux reboot allowed)
#   wait_session [s]    wait for a launcher session; prints its log
#   finder [s]          wait for "FINDER at" in the current session log (Mac OS 8/9)
#   osx [s]             wait s seconds (OS X has no Finder mark), then a screenshot
#   power | restart     OSD Power key / Restart Mac through the real OSD (osdkey.py)
#   osd <keys...>       any OSD keys (osdkey.py), then prints the OSD register
#   sd [s]              wait for the session to end; prints the Shut Down line
#   shot <name>         Main_MiSTer screenshot, copied to logs/shots/<name>.png
#   lock                processes with board.lock open
#   st                  core, Main_MiSTer, session, seam OSD register, core #1 state
L=$(cd "$(dirname "$0")" && pwd); cd $L || exit 1
LOG=$L/logs/osdtest.log; mkdir -p $L/logs/shots
log() { echo "$(date '+%F %T') $*" | tee -a $LOG; }
sess() { ls -t $L/logs/session_*.log 2>/dev/null | head -1; }
mainp() { ps w | grep -E "[/]MiSTer(_MacG3)? " | head -1 | sed 's/^ *[0-9]* *root *[0-9]* *[A-Z]* *//' | cut -c1-80; }
c1() { [ "$(cat /tmp/CORENAME 2>/dev/null)" = MacG3 ] && ./g3core status 2>/dev/null | head -1 | awk '{print $6}'; }   # only with MacG3 loaded
holders() { for d in /proc/[0-9]*; do ls -l $d/fd 2>/dev/null | grep -q " /media/fat/macg3/board.lock$" && \
  printf "%s " "${d#/proc/}:$(tr '\0' ' ' < $d/cmdline 2>/dev/null | cut -c1-40)"; done; }
osdreg() { [ "$(cat /tmp/CORENAME 2>/dev/null)" = MacG3 ] && devmem 0xFF200094 32; }
case $1 in
  load) log "load_core $2"; echo "load_core /media/fat/$2" > /dev/MiSTer_cmd ;;
  menu) log "load_core menu.rbf"; echo "load_core /media/fat/menu.rbf" > /dev/MiSTer_cmd ;;
  wait_core) t=${3:-120}; i=0
    until [ "$(cat /tmp/CORENAME 2>/dev/null)" = "$2" ] && [ -n "$(mainp)" ] || [ $i -ge $t ]; do sleep 1; i=$((i+1)); done
    log "core $(cat /tmp/CORENAME) after ${i}s, main: $(mainp), up $(cut -d' ' -f1 /proc/uptime)s" ;;
  wait_session) t=${2:-90}; i=0; s0=$(sess)
    until sh macg3_launch.sh status | grep -q "^session" || [ $i -ge $t ]; do sleep 1; i=$((i+1)); done
    log "session: $(sh macg3_launch.sh status | cut -c1-60) after ${i}s; launch: $(tail -1 logs/launch.log | cut -c21-200)" ;;
  finder) t=${2:-240}; i=0; s=$(sess); n0=$(grep -c "FINDER at" $s)
    until [ $(grep -c "FINDER at" $s) -gt 0 ] || [ $i -ge $t ]; do sleep 2; i=$((i+2)); done
    log "finder: $(grep -E 'FINDER at' $s | tail -1 | cut -c1-60) ($(basename $s))" ;;
  finder2) t=${2:-240}; i=0; s=$(sess)   # second Finder in the same session (after a guest Restart)
    until [ $(grep -c "FINDER at" $s) -ge 2 ] || [ $i -ge $t ]; do sleep 2; i=$((i+2)); done
    log "finder2: $(grep -E 'Restart|FINDER at' $s | tail -2 | tr '\n' ' ' | cut -c1-120)" ;;
  osx) sleep ${2:-180}; sh $0 shot ${3:-osx}; log "osx: $(grep -E 'boot [0-9]|derr' $(sess) | tail -1 | cut -c1-90)" ;;
  power) python3 osdkey.py esc esc f12 down down down down enter > /dev/null 2>&1; log "OSD Power key" ;;
  restart) python3 osdkey.py esc esc f12 down down down down down enter > /dev/null 2>&1; log "OSD Restart Mac" ;;
  osd) shift; python3 osdkey.py "$@" > /dev/null 2>&1; log "OSD keys $* -> reg $(osdreg)" ;;
  sd) t=${2:-300}; i=0
    while sh macg3_launch.sh status | grep -q "^session" && [ $i -lt $t ]; do sleep 2; i=$((i+2)); done
    log "end after ${i}s: $(grep -E 'Shut Down|shutdown|powerwatch exit' $(sess) | tail -1 | cut -c1-80); core #1 $(c1); lock: $(sleep 2; holders)" ;;
  shot) rm -f /tmp/shot.lst; ls /media/fat/screenshots/MacG3/ > /tmp/shot.lst 2>/dev/null
    echo screenshot > /dev/MiSTer_cmd; sleep 3
    f=$(ls -t /media/fat/screenshots/MacG3/*.png 2>/dev/null | head -1)
    [ -n "$f" ] && ! grep -q "$(basename $f)" /tmp/shot.lst && cp $f logs/shots/$2.png && log "shot $2" || log "shot $2: none" ;;
  lock) echo "board.lock open in: $(holders)" ;;
  st) echo "core $(cat /tmp/CORENAME) | main $(mainp) | $(sh macg3_launch.sh status | cut -c1-70) | osd $(osdreg) | $(c1) | up $(cut -d' ' -f1 /proc/uptime)" ;;
  *) sed -n '2,17p' $0 ;;
esac
