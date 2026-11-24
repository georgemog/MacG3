#!/bin/sh
# Mac OS 9.2.2 boot on MiSTer1 with time-to-Finder detection (boot-speed session).
# Run (MiSTer1, kit /media/fat/macg3/p922/bs, docs/jit_j5.md): flock /media/fat/macg3/board.lock sh prof922.sh TAG FW [HZ] [SECS]
#   FW  firmware in this dir (g3cpu_fw_jitromprof.bin needs HZ > 0 for samples)
# Logs in TAG/: run.log, tty.log, low.txt (every 5 s: t, CurApName, MBarHeight, DSErrCode, DMA, MMIO, instr),
#   prof.smp/prof.cnt (profdrain, when HZ > 0). Stops core #1 at the end.
TAG=$1; FW=$2; HZ=${3:-0}; SECS=${4:-1200}
# env: AFTER (s after the Finder, default 30), MID (s: doorbell 5 + log snapshot then), G3X (extra g3core args)
cd /media/fat/macg3/p922/bs || exit 1
P=/media/fat/macg3/p922
[ "$(cat /tmp/CORENAME)" = MENU ] && { echo "Menu core loaded: load another core first"; exit 1; }
MGL=${MGL:-$P/macg3_922fix.mgl}   # bs/macg3_86.mgl: Mac OS 8.6 image (copy of MiSTer2's) as SCSI 0
[ -n "$IMG" ] && { cp "$IMG.pristine" "$IMG" || exit 1; }   # IMG: restore the image from IMG.pristine first
[ -e /media/usb0/games/MacG3/macos922.img ] || { echo "image missing"; exit 1; }
mkdir -p $TAG
$P/g3core stop >/dev/null 2>&1
echo "load_core $MGL" > /dev/MiSTer_cmd
sleep 3; i=0; while [ "$(cat /tmp/CORENAME)" != MacG3 ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
sleep 5
V=$(devmem 0xFF200004 32); echo "core $(cat /tmp/CORENAME) seam $V"
[ $((V)) -ge $((0x00030004)) ] || { echo "need seam v3.4 core"; exit 1; }
[ "$(cat /sys/devices/system/cpu/cpu1/online)" = 0 ] || echo 0 > /sys/devices/system/cpu/cpu1/online
lsmod | grep -q g3mem || insmod ../../p3b/g3mem.ko || exit 1
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > $TAG/tty.log & CAT=$!
T0=$(date +%s)
$P/g3core run $FW --flavour rom --rom ../../p1/beige.rom --bus mister --ram-size 0x8000000 \
    --nvram $P/nvram_ab_false.bin --timebase host --cfg 0x9c=$HZ $G3X > $TAG/run.log 2>&1
if [ "$HZ" != 0 ]; then nice -n 5 ./profdrain $TAG/prof $SECS & PD=$!; fi
i=0; while ! grep -q " ok" $TAG/tty.log && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done
echo "ok after ${i}s"; sleep 1
for c in b y e; do printf "%s" "$c" > /dev/ttyS1; sleep 0.2; done; printf "\r" > /dev/ttyS1
sleep 8; D=$(devmem 0xFF20002C 32); [ $((D)) -gt $((0x30000)) ] || { echo retry-cr; printf "\r" > /dev/ttyS1; }
echo "bye at $(( $(date +%s) - T0 ))s" | tee $TAG/bye.txt
: > $TAG/low.txt
FT=""
while [ $(( $(date +%s) - T0 )) -lt $SECS ]; do sleep 5
  ./lowmem > /tmp/bs_low.txt 2>/dev/null
  L=$(cat /tmp/bs_low.txt)
  echo "$(( $(date +%s) - T0 )) $L dma $(devmem 0xFF20002C 32) mmio $(devmem 0xFF200024 32) ins $($P/g3core status | sed -n 3p | awk '{print $4}')" >> $TAG/low.txt
  echo "$L" | grep -q 'mbar=20' || SEEN=1
  if [ -z "$FT" ] && [ -n "$SEEN" ] && echo "$L" | grep -q 'app=Finder mbar=20'; then FT=$(( $(date +%s) - T0 )); echo "FINDER at ${FT}s" | tee $TAG/finder.txt; fi
  if [ -n "$MID" ] && [ -z "$MIDDONE" ] && [ $(( $(date +%s) - T0 )) -ge $MID ]; then
    MIDDONE=1; $P/g3core doorbell 5 >/dev/null; sleep 1; $P/g3core log > $TAG/fwlog_mid.txt 2>&1; fi
  [ -n "$FT" ] && [ $(( $(date +%s) - T0 - FT )) -ge ${AFTER:-30} ] && break
done
$P/g3core doorbell 5 >/dev/null; sleep 2
$P/g3core log > $TAG/fwlog.txt 2>&1
[ -n "$PD" ] && kill $PD
kill $CAT
$P/g3core status | head -4 > $TAG/status.txt
$P/g3core stop >/dev/null 2>&1
cat $TAG/status.txt; tail -2 $TAG/low.txt; sync
