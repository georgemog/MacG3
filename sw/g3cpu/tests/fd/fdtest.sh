#!/bin/sh
# fdtest.sh -- SWIM3 floppy board test (docs/swim3.md "Board tests"). Run under the board lock from
# /media/fat/macg3/main:  OS=86 flock /media/fat/macg3/board.lock sh fd/fdtest.sh
# Boots OS (86 / 922) with fd/run_main.sh (FLOPPY opt-in) from the kit core (RBF, below) with a fresh copy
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
# MODE=osdkey: boot with no floppy, then drive the real MiSTer OSD with injected keys (fd/osdkey.py, a temporary
#   uinput keyboard; Main_MiSTer resets the menu cursor to the first selectable item, SC0, on every open):
#   F12, DOWN x3 = "Floppy (1.44 MB)" (SC0, SC1, SC2, SC3), ENTER = file browser (opens at the last slot-3 path,
#   games/MacG3/fd/), type the file name (Main_MiSTer substring filter), ENTER mounts, ESC closes the OSD; OSD eject =
#   BACKSPACE in that browser (unmount). Steps: OSD insert $FIMG, Finder open + Cmd-E, OSD insert $FIMG2, OSD swap to
#   $FIMG (2 s gap), OSD eject, OSD insert $FIMG + Cmd-E, OSD insert $FIMG2 + Cmd-E (clears any ghost volume).
# FDDIR (default fd): job dir with run_main.sh + fdtrc.sh; RBF: the core, relative to macg3/main (default: the one
#   the kit MGL macg3_main_$OS.mgl names; until 2026-12-04 it was fd/MacG3_swim3 = 5587a268, the 2026-11-30 test
#   core without the 5a86eff swap fix, so MODE=osdkey/osdswap STEP4 failed on it by design: docs/swim3.md §6).
# The image is left in $FIMG for checking on Linux / the Mac (md5 + "random.bin copy").
cd /media/fat/macg3/main || exit 1
OS=${OS:-86}; SECS=${SECS:-420}; MODE=${MODE:-floppy}
# seconds after run_main's FINDER mark before any key: 9.2.2's Finder is still loading start-up items at the mark
# (2026-11-30: a Cmd-D then hit the selected hard disk and copied the whole volume to its desktop)
SETTLE=${SETTLE:-$([ "$OS" = 922 ] && echo 90 || echo 20)}
FIMG=${FIMG:-/media/usb0/games/MacG3/fd/fdtest.img}
FIMG2=${FIMG2:-/media/usb0/games/MacG3/fd/fdtwo.img}
FIMG_P=${FIMG_P:-$FIMG.pristine}; FIMG2_P=${FIMG2_P:-$FIMG2.pristine}   # fresh copies come from these
FDDIR=${FDDIR:-fd}; RBF=${RBF:-$(sed -n 's#.*<rbf>macg3/main/\(.*\)</rbf>.*#\1#p' macg3_main_$OS.mgl)}
[ -n "$RBF" ] && [ -f "$RBF.rbf" ] || { echo "fdtest: no core '$RBF.rbf' (set RBF)"; exit 1; }
OUT=$FDDIR/out_${OS}_${MODE}_$(date +%H%M%S); mkdir -p $OUT
LOG=$OUT/fdtest.log
log() { echo "$(date +%T) $*" | tee -a $LOG; }
log "core $RBF.rbf md5 $(md5sum < $RBF.rbf | cut -c1-8)"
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
  cp $FIMG_P $FIMG && sync || exit 1
  log "floppy $FIMG md5 $(md5sum < $FIMG | cut -c1-32)"
  FL=$FIMG
fi
[ "$MODE" = osd ] && [ "$OSD_MGL" != 1 ] && { echo "MODE=osd disabled: its load_core killed MiSTer2 (header); use MODE=watch"; exit 1; }
{ [ "$MODE" = watch ] || [ "$MODE" = osdkey ] || [ "$MODE" = osdswap ]; } && FL=
if [ "$MODE" = osd ] || [ "$MODE" = watch ] || [ "$MODE" = osdkey ] || [ "$MODE" = osdswap ]; then
  FL=; cp $FIMG2_P $FIMG2 && sync || exit 1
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
    [ "$NODUP" = 1 ] || { typeit random; sleep 1; cmdkey 0x02; sleep 30; fl "duplicated"; shot 3_duplicate; }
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
# OSD via injected keys (MODE=osdkey); letters of the base name, space separated, for the browser filter
osdk() { python3 $FDDIR/osdkey.py "$@" >> $LOG 2>&1; }
letters() { basename "$1" | sed 's/\..*//; s/./& /g'; }
# This Main_MiSTer build (custom, 2026-12-01 keyprobe): a letter jumps to the first entry starting with it (no
# substring filter); the browser opened at games/MacG3/ the first time (the osdkey run's "fdtest"+ENTER only entered
# fd/). So: first insert "f ENTER f ENTER" (enter fd/, pick fdtest.img: if it already opened in fd/, the 1st ENTER
# mounts and the 2nd re-opens the browser, closed by ESC); later inserts start in fd/: fdtest = "f ENTER",
# fdtwo = "f DOWN ENTER" (fd/ lists .., fdtest.img, fdtwo.img). Each result is checked on the seam + screenshot.
osd_insert() { log "OSD insert $1 ($2)"
  case $2 in
    first) osdk F12 wait:1.5 DOWN DOWN DOWN ENTER wait:1.5 f wait:0.5 ENTER wait:1.5 f wait:0.5 ENTER wait:1.5 ESC wait:0.8 ESC ;;
    test)  osdk F12 wait:1.5 DOWN DOWN DOWN ENTER wait:1.5 f wait:0.5 ENTER wait:1.5 ESC wait:0.8 ESC ;;
    two)   osdk F12 wait:1.5 DOWN DOWN DOWN ENTER wait:1.5 f wait:0.5 DOWN wait:0.5 ENTER wait:1.5 ESC wait:0.8 ESC ;;
  esac; }
osd_eject() { log "OSD eject (BACKSPACE in the Floppy browser)"; osdk F12 wait:1.5 DOWN DOWN DOWN ENTER wait:1.5 BACKSPACE wait:1.5 ESC; }
din() { [ $(( $(smr 0xFF200084) & 1 )) = 1 ]; }
finder_eject() { typeit $1; sleep 1; cmdkey 0x0E; sleep 10; }
# MODE=keyprobe: does an injected (uinput) key reach the guest / the OSD? Screens after each: Cmd-O (Mac OS 8.6
# window opens), Cmd-W, DOWN (desktop selection moves), UP, then F12 + DOWN DOWN + ESC (selection must NOT move
# when the OSD took the keys).
if [ "$MODE" = keyprobe ] && [ $FOK = 1 ]; then
  sleep $SETTLE; shot k0
  osdk meta+o; sleep 5; shot k1_cmdO
  osdk meta+w; sleep 3; shot k2_cmdW
  osdk DOWN; sleep 2; shot k3_down
  osdk UP; sleep 2; shot k4_up
  osdk F12 wait:2 DOWN DOWN wait:1 ESC; sleep 3; shot k5_osd_down
  osdk ESC; sleep 2
fi
if [ "$MODE" = osdkey ] && [ $FOK = 1 ]; then
  sleep $SETTLE; shot 0_settled; sh $FDDIR/fdtrc.sh start
  stat -c "%y %n" /media/fat/config/MacG3.s* >> $LOG
  rmark; osd_insert $FIMG first; sleep 25; fl "1 OSD insert fdtest + 25 s"; shot 1_osd_insert
  if fdin; then
    log "STEP1 PASS: disk in, read"
    typeit fdtest; sleep 1; cmdkey 0x1F; sleep 8; fl "2 opened"; shot 2_window
    cmdkey 0x0D; sleep 3; finder_eject fdtest; fl "2 Finder Cmd-E"; shot 2_eject
    din && log "STEP2 FAIL: still in after Cmd-E" || log "STEP2 PASS: Finder eject"
    rmark; osd_insert $FIMG2 two; sleep 25; fl "3 OSD insert fdtwo + 25 s"; shot 3_osd_fdtwo
    fdin && log "STEP3 PASS: fdtwo in, read" || log "STEP3 FAIL"
    rmark; osd_insert $FIMG test; sleep 30; fl "4 OSD swap to fdtest + 30 s"; shot 4_osd_swap
    fdin && log "STEP4 PASS: swapped disk in, read" || log "STEP4 FAIL"
    osd_eject; sleep 15; fl "5 OSD eject + 15 s"; shot 5_osd_eject
    din && log "STEP5 FAIL: still in after OSD eject" || log "STEP5 PASS: OSD eject"
    rmark; osd_insert $FIMG test; sleep 25; fl "6 OSD insert fdtest again"; shot 6_reinsert
    fdin && { finder_eject fdtest; fl "6 Finder Cmd-E"; shot 6_eject; }
    rmark; osd_insert $FIMG2 two; sleep 25; fl "7 OSD insert fdtwo again"; shot 7_fdtwo
    fdin && { finder_eject fdtwo; fl "7 Finder Cmd-E"; shot 7_eject; }
  else
    log "STEP1 FAIL: no disk after the OSD insert (no Finder keys); closing the OSD"; osdk ESC
  fi
  stat -c "%y %n" /media/fat/config/MacG3.s* >> $LOG
  log "$(sh $FDDIR/fdtrc.sh dump $OUT/swim3.trc)"
fi
# MODE=osdswap: OSD insert / swap / eject with the images in their own folder (FIMG, FIMG2 in games/MacG3/fdosd/,
# nothing else there; FIMG_P / FIMG2_P = pristine sources). Main_MiSTer rewrites /media/fat/config/MacG3.s3 with
# the path on every slot-3 mount: each OSD insert is checked against it (must end in fdosd/<name>), and on a
# mismatch the run stops sending OSD / Finder keys. Browser start: games/MacG3/ the first time ("f" = fd/,
# DOWN = fdosd/), then fdosd/ (.., fdtest.img, fdtwo.img).
s3() { tr -d '\000' < /media/fat/config/MacG3.s3; }
s3ok() { s3 | grep -q "fdosd/$1\$" && log "s3 ok: $(s3)" || { log "s3 MISMATCH: $(s3) (want fdosd/$1)"; return 1; }; }
osq() { case $1 in
  first) osdk F12 wait:1.5 DOWN DOWN DOWN ENTER wait:1.5 f wait:0.5 DOWN wait:0.5 ENTER wait:1.5 f wait:0.5 ENTER wait:1.5 ESC wait:0.8 ESC ;;
  test)  osdk F12 wait:1.5 DOWN DOWN DOWN ENTER wait:1.5 f wait:0.5 ENTER wait:1.5 ESC wait:0.8 ESC ;;
  two)   osdk F12 wait:1.5 DOWN DOWN DOWN ENTER wait:1.5 f wait:0.5 DOWN wait:0.5 ENTER wait:1.5 ESC wait:0.8 ESC ;;
  eject) osdk F12 wait:1.5 DOWN DOWN DOWN ENTER wait:1.5 BACKSPACE wait:1.5 ESC wait:0.8 ESC ;;
  esac; }
if [ "$MODE" = osdswap ] && [ $FOK = 1 ]; then
  sleep $SETTLE; shot 0_settled; log "s3 before: $(s3)"
  OK=1
  step() { [ $OK = 1 ] || return 1; }
  # 1 OSD insert fdtest (empty drive)
  rmark; log "1 OSD insert fdtest"; if s3 | grep -q "fdosd/"; then osq test; else osq first; fi; sleep 25; fl "1"; shot 1_insert
  s3ok fdtest.img && fdin && log "STEP1 PASS" || { log "STEP1 FAIL"; OK=0; }
  # 2 Finder: open, close, Cmd-E
  if step; then typeit fdtest; sleep 1; cmdkey 0x1F; sleep 8; shot 2_window; cmdkey 0x0D; sleep 3
    finder_eject fdtest; fl "2"; shot 2_eject; din && { log "STEP2 FAIL: still in"; OK=0; } || log "STEP2 PASS"; fi
  # 3 OSD insert fdtwo (empty drive)
  if step; then rmark; log "3 OSD insert fdtwo"; osq two; sleep 25; fl "3"; shot 3_fdtwo
    s3ok fdtwo.img && fdin && log "STEP3 PASS" || { log "STEP3 FAIL"; OK=0; }; fi
  # 4 OSD swap to fdtest while FDTWO is in: FDTWO must go offline (grey), FDTEST mount; no write into fdtest.img
  # (swim3 keeps the drive empty until the guest has seen it empty or ejects: 45 s for Mac OS to notice by
  #  itself, else Cmd-E the old FDTWO in the Finder, which sends the eject that releases it)
  if step; then rmark; log "4 OSD swap fdtwo -> fdtest"; osq test; sleep 45; fl "4"; shot 4_swap
    if s3ok fdtest.img && fdin 2>/dev/null; then log "STEP4 PASS: swapped disk in + read (guest noticed by itself)"
    else log "4: not in after 45 s: Finder Cmd-E FDTWO"; finder_eject fdtwo; sleep 25; fl "4b"; shot 4b_swap
      s3ok fdtest.img && fdin && log "STEP4 PASS: swapped disk in + read (after Cmd-E FDTWO)" || { log "STEP4 FAIL"; OK=0; }; fi; fi
  # 5 Finder: Cmd-E the FDTWO ghost (offline volume), then FDTEST
  if step; then finder_eject fdtwo; shot 5a_ghost_eject; finder_eject fdtest; fl "5"; shot 5b_eject
    din && { log "STEP5 FAIL: still in"; OK=0; } || log "STEP5 PASS"; fi
  # 6 OSD insert fdtwo, then 7 OSD eject with it in, then Cmd-E its ghost
  if step; then rmark; log "6 OSD insert fdtwo"; osq two; sleep 25; fl "6"; shot 6_fdtwo
    s3ok fdtwo.img && fdin && log "STEP6 PASS" || { log "STEP6 FAIL"; OK=0; }; fi
  if step; then log "7 OSD eject"; osq eject; sleep 15; fl "7"; shot 7_osd_eject
    din && { log "STEP7 FAIL: still in"; OK=0; } || log "STEP7 PASS: OSD eject"
    finder_eject fdtwo; shot 7b_ghost_eject; fi
  [ $OK = 1 ] || { log "stopped: no more OSD/Finder keys"; osdk ESC; }
  log "s3 after: $(s3)"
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
{ [ "$MODE" = osd ] || [ "$MODE" = watch ] || [ "$MODE" = osdkey ] || [ "$MODE" = osdswap ]; } && log "floppy 2 after: md5 $(md5sum < $FIMG2 | cut -c1-32)"
log "done: $OUT"
