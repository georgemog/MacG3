#!/bin/sh
# Mac OS boot from disk images (seam v3.3 core), CPU as a Linux process on CPU0 with guest RAM through /dev/mem
# (boards without g3mem.ko, e.g. MiSTer2; docs/phase3.md section 6). ROM -> OF ok -> `bye` (typed over ttyS1) ->
# Toolbox boot from the images.
#   flock /media/fat/macg3/board.lock ./p3d_disk.sh
# The MacG3 v3.3 core must already be loaded (seam VERSION >= 0x00030003).
# HPS=1: the images are the Main_MiSTer (hps_io) mounts (OSD or MGL), no g3disk; otherwise g3disk serves SCSI/ATA/CD.
# env: PPC (CPU binary, default ./ppc-jit), SCSI / ATA / CD (images for g3disk; default SCSI=../disks/macos922.img),
#      SECS (run time, default 600), OUT (log dir, default run), KEYS ("SEC:CODE ..." ADB key taps at SEC seconds),
#      G3DISK_OPTS (extra g3disk options), PPC_OPTS (extra CPU options)
cd /media/fat/macg3/p3d
PPC=${PPC:-./ppc-jit}; SECS=${SECS:-600}; OUT=${OUT:-run}
[ -z "$SCSI$ATA$CD" ] && [ "$HPS" != 1 ] && SCSI=../disks/macos922.img
[ "$(cat /tmp/CORENAME)" = "MacG3" ] || { echo "MacG3 core not loaded"; exit 1; }
V=$(devmem 0xFF200004 32)
[ $((V)) -ge $((0x00030003)) ] || { echo "seam version $V: no block server (load the v3.3 core)"; exit 1; }
mkdir -p $OUT; rm -f $OUT/*
D=""; [ -n "$SCSI" ] && D="$D -s $SCSI"; [ -n "$ATA" ] && D="$D -a $ATA"; [ -n "$CD" ] && D="$D -c $CD"
# one CPU on these boards: no busy-polling, the CPU process needs the core
GD=""
if [ "$HPS" = 1 ]; then ./g3disk --status > $OUT/drives_start.txt; cat $OUT/drives_start.txt
else ./g3disk $D --log $OUT/disk.log --stats 30 --spin-us 0 --poll-us 200 $G3DISK_OPTS 2> $OUT/g3disk.log & GD=$!; fi
sleep 1
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > $OUT/ttyS1.log &
CAT=$!
T0=$(date +%s)
( i=0; while [ $i -lt 120 ] && ! grep -q " ok" $OUT/ttyS1.log; do sleep 1; i=$((i+1)); done
  echo "ok after ${i}s" > $OUT/ok.txt; sleep 1
  for c in b y e; do printf "%s" "$c" > /dev/ttyS1; sleep 0.2; done; printf '\r' > /dev/ttyS1
  echo "bye sent at $(( $(date +%s) - T0 ))s" >> $OUT/ok.txt ) &
TY=$!
( for k in $KEYS; do s=${k%%:*}; c=${k##*:}
    while [ $(( $(date +%s) - T0 )) -lt $s ]; do sleep 1; done
    ./g3core adb tap $c; echo "key $c at $(( $(date +%s) - T0 ))s" >> $OUT/keys.txt; done ) &
KY=$!
( while :; do sleep 30; echo "$(( $(date +%s) - T0 ))s nreq $(./g3disk --status | sed 's/^\([a-z]*\).*requests \([0-9]*\).*/\1:\2/' | tr '\n' ' ') mmio $(devmem 0xFF200024 32) dma $(devmem 0xFF20002C 32) derr $(devmem 0xFF200030 32) lastpa $(devmem 0xFF20003C 32)"; done > $OUT/progress.txt ) &
MON=$!
timeout -s TERM $SECS taskset -c 0 $PPC --headless --bus-backend=mister --rom-file=../p3b/beige.rom \
  --mister-ram=devmem --mister-irq=seam --mister-nvram-file=../p3b/nvram_ab_false.bin --mister-console=0 \
  $PPC_OPTS < /dev/null > $OUT/ppc.out 2> $OUT/ppc.log
echo "ppc rc=$?"
kill $MON $KY $TY $CAT 2>/dev/null
./g3core seam > $OUT/seam.txt 2>&1
./g3disk --status > $OUT/drives_end.txt; cat $OUT/drives_end.txt
[ -n "$GD" ] && { kill $GD; wait $GD 2>/dev/null; }
devmem 0xFF200008 32 1                       # chipset reset
cat $OUT/ok.txt; [ -n "$GD" ] && tail -4 $OUT/g3disk.log; tail -3 $OUT/progress.txt
echo "== ttyS1:"; tr -d '\033\r' < $OUT/ttyS1.log | tail -5
echo "== ppc.log:"; tail -5 $OUT/ppc.log
sync
