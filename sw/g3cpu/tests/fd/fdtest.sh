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
# MODE=osd: DISABLED (needs OSD_MGL=1). It mounted $FIMG mid-session with Main_MiSTer `load_core` of an MGL naming the
#   already-loaded rbf + a slot-3 file, hoping for "no reprogram, only the mount". 2026-12-01 MiSTer2 8.6: the board
#   died at that load_core (no log line after it, offline until power-cycled) while core #1 ran the guest: treat any
#   load_core under a running core #1 as an FPGA reprogram (run_main.sh header). Use MODE=watch + the real OSD.
# MODE=watch: boot with no floppy, then for WATCH s (default 900) log seam FLOPPY / FLOPPY_CNT whenever they change
#   (every 2 s) and take a screenshot every SHOTEVERY s (default 30), while a person uses the MiSTer OSD (Floppy entry:
#   insert, swap, eject) and the Finder. SECS must cover it (run_main's Shut Down comes at SECS).
# FDDIR (default fd): job dir with run_main.sh + fdtrc.sh; RBF (default $FDDIR/MacG3_swim3): the core.
# The image is left in $FIMG for checking on Linux / the Mac (md5 + "random.bin copy").
cd /media/fat/macg3/main || exit 1
OS=${OS:-86}; SECS=${SECS:-420}; MODE=${MODE:-floppy}
# seconds after run_main's FINDER mark before any key: 9.2.2's Finder is still loading start-up items at the mark
# (2026-11-30: a Cmd-D then hit the selected hard disk and copied the whole volume to its desktop)
SETTLE=${SETTLE:-$([ "$OS" = 922 ] && echo 90 || echo 20)}
FIMG=${FIMG:-/media/usb0/games/MacG3/fd/fdtest.img}
FIMG2=${FIMG2:-/media/usb0/games/MacG3/fd/fdtwo.img}
FDDIR=${FDDIR:-fd}; RBF=${RBF:-$FDDIR/MacG3_swim3}
OUT=$FDDIR/out_${OS}_${MODE}_$(date +%H%M%S); mkdir -p $OUT
LOG=$OUT/fdtest.log
log() { echo "$(date +%T) $*" | tee -a $LOG; }
# seam reads only with the MacG3 core loaded: an LW-bridge devmem with the Menu (or no) core hangs the board
# (2026-12-01 MiSTer2: run_main refused on the Menu core, the next fl() read 0xFF200084 and the board died)
smr() { [ "$(cat /tmp/CORENAME 2>/dev/null)" = MacG3 ] && devmem $1 32 || echo 0; }
fl() { if [ "$(cat /tmp/CORENAME 2>/dev/null)" = MacG3 ]; then log "FLOPPY $(devmem 0xFF200084 32) CNT $(devmem 0xFF200088 32) $*"
  else log "FLOPPY - (core $(cat /tmp/CORENAME 2>/dev/null), no seam read) $*"; fi; }
shot() {
  echo screenshot > /dev/MiSTer_cmd; sleep 3
  d=/media/fat/screenshots/$(cat /tmp/CORENAME); f=$(ls -t $d | head -1)
  cp "$d/$f" $OUT/$1.png && log "shot $1 ($f)"
}
# fdin: the floppy is in (seam FLOPPY bit 0) and the guest read sectors from it since the last mark (FLOPPY_CNT reads
# grew): only then may Finder keys run, so a type-select can never land on the hard disk (2026-11-30 9.2.2 damage).
rmark() { R0=$(( $(smr 0xFF200088) & 0xFFFF )); }
fdin() { v=$(( $(smr 0xFF200084) )); r=$(( $(smr 0xFF200088) & 0xFFFF ));
  [ $((v & 1)) = 1 ] && [ $r -gt $R0 ] || { log "GUARD: floppy not in/read (FLOPPY $v reads $R0->$r): no keys"; return 1; }; }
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

sed "s#<rbf>.*</rbf>#<rbf>macg3/main/$RBF</rbf>#" macg3_main_$OS.mgl > $FDDIR/macg3_fd_$OS.mgl
FL=
if [ "$MODE" != plain ]; then
  cp $FIMG.pristine $FIMG && sync || exit 1
  log "floppy $FIMG md5 $(md5sum < $FIMG | cut -c1-32)"
  FL=$FIMG
fi
[ "$MODE" = osd ] && [ "$OSD_MGL" != 1 ] && { echo "MODE=osd disabled: its load_core killed MiSTer2 (header); use MODE=watch"; exit 1; }
[ "$MODE" = watch ] && FL=
if [ "$MODE" = osd ] || [ "$MODE" = watch ]; then
  FL=; cp $FIMG2.pristine $FIMG2 && sync || exit 1
  log "floppy 2 $FIMG2 md5 $(md5sum < $FIMG2 | cut -c1-32)"
fi
# the OSD's mount: an MGL with the loaded rbf (Main_MiSTer does not reprogram) and only the slot-3 file
osdmount() {
  printf '<mistergamedescription>\n\t<rbf>macg3/main/%s</rbf>\n\t<file delay="1" type="s" index="3" path="%s"/>\n</mistergamedescription>\n' \
    $RBF "$1" > $FDDIR/osd_mount.mgl
  echo "load_core /media/fat/macg3/main/$FDDIR/osd_mount.mgl" > /dev/MiSTer_cmd; log "OSD mount $1"
}
log "start OS=$OS MODE=$MODE SECS=$SECS"
OS=$OS SECS=$SECS MGL=$FDDIR/macg3_fd_$OS.mgl FLOPPY=$FL sh $FDDIR/run_main.sh > $OUT/run_main.out 2>&1 & RM=$!

# wait for the Finder, FWAIT s (default 1500: includes a RESTORE=1 copy; run_main's progress.txt, newer than this run's log: the old one is moved away by run_main)
fresh() { [ progress.txt -nt $LOG ] && grep -q FINDER progress.txt; }
i=0; while ! fresh 2>/dev/null; do
  sleep 5; i=$((i + 5)); kill -0 $RM 2>/dev/null || { log "run_main ended before the Finder"; break; }
  [ $i -ge ${FWAIT:-1500} ] && { log "no Finder after ${FWAIT:-1500} s"; break; }
done
FOK=0; fresh 2>/dev/null && FOK=1   # once: this script's own log lines make $LOG newer than progress.txt
log "$(grep FINDER progress.txt)"
fl "at Finder"
if [ "$MODE" = floppy ] && [ $FOK = 1 ]; then
  # The ROM ejects a floppy without boot blocks at startup (as a real Mac): insert it again now, as re-selecting
  # it in the OSD would (seam FLOPPY bit 1), and give the Finder time to mount it.
  sleep $SETTLE; shot 0_settled
  sh $FDDIR/fdtrc.sh start; fl "before insert"; rmark; devmem 0xFF200084 32 2; sleep 25; fl "inserted + 25 s"; shot 1_desktop
  if fdin; then
    typeit fdtest; sleep 1; cmdkey 0x1F; sleep 8; fl "opened"; shot 2_window
    typeit random; sleep 1; cmdkey 0x02; sleep 30; fl "duplicated"; shot 3_duplicate
    cmdkey 0x0D; sleep 3; typeit fdtest; sleep 1; cmdkey 0x0E; sleep 10; fl "ejected"; shot 4_eject
  fi
  log "$(sh $FDDIR/fdtrc.sh dump $OUT/swim3.trc)"
fi
if [ "$MODE" = osd ] && [ $FOK = 1 ]; then
  sleep $SETTLE; shot 0_settled
  sh $FDDIR/fdtrc.sh start; fl "before OSD mount"; rmark; osdmount $FIMG; sleep 30; fl "OSD mounted + 30 s"; shot 1_osd_mounted
  if fdin; then
    typeit fdtest; sleep 1; cmdkey 0x1F; sleep 8; fl "opened"; shot 2_window
    typeit random; sleep 1; cmdkey 0x02; sleep 30; fl "duplicated"; shot 3_duplicate
    cmdkey 0x0D; sleep 3; typeit fdtest; sleep 1; cmdkey 0x0E; sleep 10; fl "Finder ejected"; shot 4_eject
  fi
  rmark; osdmount $FIMG2; sleep 25; fl "OSD mounted 2 + 25 s"; shot 5_osd_fdtwo
  fdin && OK2=1 || OK2=0
  rmark; osdmount $FIMG; sleep 30; fl "OSD swapped back + 30 s"; shot 6_osd_swap
  if [ $OK2 = 1 ] && fdin; then
    typeit fdtest; sleep 1; cmdkey 0x0E; sleep 10; fl "Finder ejected again"; shot 7_eject
  fi
  log "$(sh $FDDIR/fdtrc.sh dump $OUT/swim3.trc)"
fi
if [ "$MODE" = watch ] && [ $FOK = 1 ]; then
  sh $FDDIR/fdtrc.sh start; log "WATCH: use the OSD Floppy entry now (${WATCH:-900} s)"; shot w_000
  t=0; last=; while [ $t -lt ${WATCH:-900} ]; do
    cur="$(smr 0xFF200084) $(smr 0xFF200088)"; [ "$cur" != "$last" ] && { fl "t=$t"; last=$cur; }
    sleep 2; t=$((t + 2)); [ $((t % ${SHOTEVERY:-30})) = 0 ] && shot w_$(printf %03d $t) > /dev/null
  done
  log "$(sh $FDDIR/fdtrc.sh dump $OUT/swim3.trc)"
fi
if [ "$MODE" = mount ] && [ $FOK = 1 ]; then
  sleep $SETTLE; sh $FDDIR/fdtrc.sh start; fl "before insert"; devmem 0xFF200084 32 2; sleep 30; fl "inserted + 30 s"; shot 1_mounted
  devmem 0xFF200084 32 1; sleep 10; fl "seam eject + 10 s"; shot 2_ejected
  log "$(sh $FDDIR/fdtrc.sh dump $OUT/swim3.trc)"
fi
wait $RM; log "run_main exit $?"; cat progress.txt >> $LOG
fl "end"
[ "$MODE" != plain ] && log "floppy after: md5 $(md5sum < $FIMG | cut -c1-32)"
{ [ "$MODE" = osd ] || [ "$MODE" = watch ]; } && log "floppy 2 after: md5 $(md5sum < $FIMG2 | cut -c1-32)"
log "done: $OUT"
