#!/bin/sh
# Mac OS boot from disk images on bare-metal core #1 (g3mem, cached guest RAM), seam v3.3 core with the hps_io disk
# path (docs/phase3.md section 6). The images are the Main_MiSTer mounts: load the core with an MGL first, e.g.
#   echo "load_core /media/fat/macg3/p3d/macg3_86.mgl" > /dev/MiSTer_cmd
# then  cd /media/fat/macg3/p3d && flock /media/fat/macg3/board.lock ./p3d_bm.sh
# ROM -> OF ok -> `bye` typed over ttyS1 -> Toolbox boot. cpu1 is taken by hotplug and given back at the end.
# env: FW (default ../core1/be8/g3cpu_fw_rom.bin), G3CORE (default ../core1/g3core), SECS (default 900),
#      OUT (log dir, default bm), RAM (guest RAM bytes, default 0x8000000), KEYS ("SEC:CODE ..." ADB taps),
#      TB (timebase, default host), SCSI / ATA / CD: serve those images with g3disk (LW host, per-request log in
#      OUT/disk.log) instead of the Main_MiSTer mounts
cd /media/fat/macg3/p3d || exit 1
FW=${FW:-../core1/be8/g3cpu_fw_rom.bin}; G=${G3CORE:-../core1/g3core}; SECS=${SECS:-900}; OUT=${OUT:-bm}
[ "$(cat /tmp/CORENAME)" = MacG3 ] || { echo "MacG3 core not loaded: $(cat /tmp/CORENAME)"; exit 1; }
V=$(devmem 0xFF200004 32)
[ $((V)) -ge $((0x00030003)) ] || { echo "seam version $V: no disk server (load the v3.3 core)"; exit 1; }
mkdir -p $OUT; rm -f $OUT/*
D=""; [ -n "$SCSI" ] && D="$D -s $SCSI"; [ -n "$ATA" ] && D="$D -a $ATA"; [ -n "$CD" ] && D="$D -c $CD"
GD=""
if [ -n "$D" ]; then ./g3disk $D --log $OUT/disk.log --stats 60 2> $OUT/g3disk.log & GD=$!; sleep 1; fi
./g3disk --status > $OUT/drives_start.txt; cat $OUT/drives_start.txt
HOT=0
if [ "$(cat /sys/devices/system/cpu/cpu1/online)" = 1 ]; then echo 0 > /sys/devices/system/cpu/cpu1/online; HOT=1; fi
lsmod | grep -q '^g3mem' || insmod ../core1/g3mem.ko || exit 1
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
$G run $FW --flavour rom --rom ../p3b/beige.rom --bus mister --ram-size ${RAM:-0x8000000} \
    --nvram ../p3b/nvram_ab_false.bin --timebase ${TB:-host} --wait --timeout $SECS > $OUT/run.log 2>&1
echo "run rc=$?"
kill $MON $KY $TY $CAT 2>/dev/null
$G seam > $OUT/seam.txt 2>&1
$G status > $OUT/status.txt 2>&1
./g3disk --status > $OUT/drives_end.txt; cat $OUT/drives_end.txt
[ -n "$GD" ] && { kill $GD; wait $GD 2>/dev/null; tail -3 $OUT/g3disk.log; }
$G stop > /dev/null 2>&1
devmem 0xFF200008 32 1                       # chipset reset
rmmod g3mem
[ $HOT = 1 ] && echo 1 > /sys/devices/system/cpu/cpu1/online
echo "== cpus online $(cat /sys/devices/system/cpu/online)"
cat $OUT/ok.txt; tail -3 $OUT/progress.txt
echo "== ttyS1:"; tr -d '\033\r' < $OUT/ttyS1.log | tail -5
echo "== run.log:"; tail -8 $OUT/run.log
sync
