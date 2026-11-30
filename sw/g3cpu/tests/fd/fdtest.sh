#!/bin/sh
# fdtest.sh -- SWIM3 floppy board test (docs/swim3.md "Board tests"). Run under the board lock from
# /media/fat/macg3/main:  OS=86 flock /media/fat/macg3/board.lock sh fd/fdtest.sh
# Boots OS (86 / 922) with fd/run_main.sh (FLOPPY opt-in) from the test core fd/MacG3_swim3.rbf with a fresh copy
# of $FIMG.pristine as the floppy, then, once the Finder is up, drives the Finder with ADB keys:
#   insert the floppy (the ROM ejected it at startup: no boot blocks), type-select it (FDTEST) on the desktop, Cmd-O, type-select random.bin, Cmd-D (duplicate: reads and
#   writes ~300 KB), Cmd-W, select the floppy again, Cmd-E (eject).
# Screenshots after each step (Main_MiSTer `screenshot`, copied to fd/shots/), seam FLOPPY / FLOPPY_CNT (0x84/0x88)
# logged, then run_main's clean Shut Down at SECS. MODE=plain: no floppy (hard-disk regression run only).
# MODE=mount: insert $FIMG after the Finder, screenshots, then eject it from the seam (FLOPPY bit 0); no Finder keys.
# The image is left in $FIMG for checking on Linux / the Mac (md5 + "random.bin copy").
cd /media/fat/macg3/main || exit 1
OS=${OS:-86}; SECS=${SECS:-420}; MODE=${MODE:-floppy}
# seconds after run_main's FINDER mark before any key: 9.2.2's Finder is still loading start-up items at the mark
# (2026-11-30: a Cmd-D then hit the selected hard disk and copied the whole volume to its desktop)
SETTLE=${SETTLE:-$([ "$OS" = 922 ] && echo 90 || echo 20)}
FIMG=${FIMG:-/media/usb0/games/MacG3/fd/fdtest.img}
OUT=fd/out_${OS}_${MODE}_$(date +%H%M%S); mkdir -p $OUT
LOG=$OUT/fdtest.log
log() { echo "$(date +%T) $*" | tee -a $LOG; }
fl() { log "FLOPPY $(devmem 0xFF200084 32) CNT $(devmem 0xFF200088 32) $*"; }
shot() {
  echo screenshot > /dev/MiSTer_cmd; sleep 3
  d=/media/fat/screenshots/$(cat /tmp/CORENAME); f=$(ls -t $d | head -1)
  cp "$d/$f" $OUT/$1.png && log "shot $1 ($f)"
}
key() { ./g3core adb tap $1 > /dev/null; sleep 0.4; }
cmdkey() { ./g3core adb down 0x37 > /dev/null; sleep 0.2; ./g3core adb tap $1 > /dev/null; sleep 0.2; ./g3core adb up 0x37 > /dev/null; sleep 0.5; }
typeit() {   # lower-case letters only
  for c in $(echo "$1" | sed 's/./& /g'); do
    case $c in a) k=0x00;; b) k=0x0B;; c) k=0x08;; d) k=0x02;; e) k=0x0E;; f) k=0x03;; g) k=0x05;; h) k=0x04;;
      i) k=0x22;; j) k=0x26;; k) k=0x28;; l) k=0x25;; m) k=0x2E;; n) k=0x2D;; o) k=0x1F;; p) k=0x23;; q) k=0x0C;;
      r) k=0x0F;; s) k=0x01;; t) k=0x11;; u) k=0x20;; v) k=0x09;; w) k=0x0D;; x) k=0x07;; y) k=0x10;; z) k=0x06;; esac
    ./g3core adb tap $k > /dev/null; sleep 0.15
  done
}

sed "s#<rbf>.*</rbf>#<rbf>macg3/main/fd/MacG3_swim3</rbf>#" macg3_main_$OS.mgl > fd/macg3_fd_$OS.mgl
FL=
if [ "$MODE" != plain ]; then
  cp $FIMG.pristine $FIMG && sync || exit 1
  log "floppy $FIMG md5 $(md5sum < $FIMG | cut -c1-32)"
  FL=$FIMG
fi
log "start OS=$OS MODE=$MODE SECS=$SECS"
OS=$OS SECS=$SECS MGL=fd/macg3_fd_$OS.mgl FLOPPY=$FL sh fd/run_main.sh > $OUT/run_main.out 2>&1 & RM=$!

# wait for the Finder (run_main's progress.txt, newer than this run's log: the old one is moved away by run_main)
fresh() { [ progress.txt -nt $LOG ] && grep -q FINDER progress.txt; }
i=0; while ! fresh 2>/dev/null; do
  sleep 5; i=$((i + 5)); kill -0 $RM 2>/dev/null || { log "run_main ended before the Finder"; break; }
  [ $i -ge 600 ] && { log "no Finder after 600 s"; break; }
done
FOK=0; fresh 2>/dev/null && FOK=1   # once: this script's own log lines make $LOG newer than progress.txt
log "$(grep FINDER progress.txt)"
fl "at Finder"
if [ "$MODE" = floppy ] && [ $FOK = 1 ]; then
  # The ROM ejects a floppy without boot blocks at startup (as a real Mac): insert it again now, as re-selecting
  # it in the OSD would (seam FLOPPY bit 1), and give the Finder time to mount it.
  sleep $SETTLE; shot 0_settled
  sh fd/fdtrc.sh start; fl "before insert"; devmem 0xFF200084 32 2; sleep 25; fl "inserted + 25 s"; shot 1_desktop
  typeit fdtest; sleep 1; cmdkey 0x1F; sleep 8; fl "opened"; shot 2_window
  typeit random; sleep 1; cmdkey 0x02; sleep 30; fl "duplicated"; shot 3_duplicate
  cmdkey 0x0D; sleep 3; typeit fdtest; sleep 1; cmdkey 0x0E; sleep 10; fl "ejected"; shot 4_eject
  log "$(sh fd/fdtrc.sh dump $OUT/swim3.trc)"
fi
if [ "$MODE" = mount ] && [ $FOK = 1 ]; then
  sleep $SETTLE; sh fd/fdtrc.sh start; fl "before insert"; devmem 0xFF200084 32 2; sleep 30; fl "inserted + 30 s"; shot 1_mounted
  devmem 0xFF200084 32 1; sleep 10; fl "seam eject + 10 s"; shot 2_ejected
  log "$(sh fd/fdtrc.sh dump $OUT/swim3.trc)"
fi
wait $RM; log "run_main exit $?"; cat progress.txt >> $LOG
fl "end"
[ "$MODE" != plain ] && log "floppy after: md5 $(md5sum < $FIMG | cut -c1-32)"
log "done: $OUT"
