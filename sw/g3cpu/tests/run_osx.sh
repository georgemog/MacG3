#!/bin/sh
# Mac OS X 10.1 (MacOSPuma2.img on IDE0) boot run on MiSTer2, timed, with optional profiler and device ring.
# Kit: /media/fat/macg3/puma (run_puma.sh's directory). Run under the board lock:
#   cd /media/fat/macg3/puma && flock /media/fat/macg3/board.lock sh run_osx.sh TAG
# env: MGL (default macg3_puma2_ata3.mgl), FW (default jitrom_0157.bin), NVRAM (default nvram_osx.bin),
#      SECS (default 900), SHOT (screenshot every SHOT s, default 60; wakes the display first),
#      G3X (more g3core args, e.g. "--cfg 0xa0=1" ring, "--cfg 0x9c=2000" sampler with a jitromprof FW),
#      PROF=1 (run ../p922/bs/profdrain into TAG.smp/TAG.cnt), KEEPIMG=1 (don't restore from .pristine).
# Output in run_TAG/: tty.log, run.log, progress.txt (s, MMIO, DMA, DMA_ERR, ATA_CNT, g3core state).
TAG=${1:-osx}; cd /media/fat/macg3/puma || exit 1
MGL=${MGL:-macg3_puma2_ata3.mgl}; FW=${FW:-jitrom_0157.bin}; NVRAM=${NVRAM:-nvram_osx.bin}
SECS=${SECS:-900}; SHOT=${SHOT:-60}
IMG=/media/usb0/games/MacG3/MacOSPuma2.img
[ "$(cat /tmp/CORENAME)" = MENU ] && { echo "Menu core loaded: load another core first"; exit 1; }
D=run_$TAG; mkdir -p $D
if [ -z "$KEEPIMG" ]; then cp $IMG.pristine $IMG || exit 1; sync; fi
G=../p922/g3core
$G stop >/dev/null 2>&1
echo "load_core /media/fat/macg3/puma/$MGL" > /dev/MiSTer_cmd
sleep 3; i=0; while [ "$(cat /tmp/CORENAME)" != MacG3 ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
sleep 5
echo "core $(cat /tmp/CORENAME) seam $(devmem 0xFF200004 32) mgl $MGL fw $FW g3x '$G3X'" | tee $D/info.txt
[ "$(cat /sys/devices/system/cpu/cpu1/online)" = 0 ] || echo 0 > /sys/devices/system/cpu/cpu1/online
lsmod | grep -q g3mem || insmod ../core1/g3mem.ko || exit 1
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > $D/tty.log & CAT=$!
trap 'kill $CAT $PD 2>/dev/null' EXIT INT TERM   # background children inherit the flock fd: never leave them
[ -f tty.log ] && [ ! -L tty.log ] && mv tty.log tty.log.$(date +%s)   # keep an old run_puma.sh log
ln -sf $D/tty.log tty.log                                              # ofq.sh reads tty.log
T0=$(date +%s)
$G run $FW --flavour rom --rom ../p1/beige.rom --bus mister --ram-size 0x8000000 \
    --nvram $NVRAM --timebase host $G3X > $D/run.log 2>&1
[ -n "$PROF" ] && { ../p922/bs/profdrain $D/$TAG $SECS > $D/profdrain.log 2>&1 & PD=$!; }
i=0; while ! grep -q " ok" $D/tty.log && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done
echo "ok after ${i}s" | tee -a $D/info.txt; sleep 1
./of.sh "0 bootr -v"
echo "bootr typed at $(( $(date +%s) - T0 ))s" | tee -a $D/info.txt
: > $D/progress.txt; NS=$SHOT
while [ $(( $(date +%s) - T0 )) -lt $SECS ]; do sleep 15
  T=$(( $(date +%s) - T0 ))
  echo "${T}s mmio $(devmem 0xFF200024 32) dma $(devmem 0xFF20002C 32) derr $(devmem 0xFF200030 32) ata $(devmem 0xFF200074 32) $($G status | head -1 | sed s/.*state//)" >> $D/progress.txt
  if [ $T -ge $NS ]; then
    for v in 0x0014 0x00EC; do devmem 0xFF200070 32 $v >/dev/null 2>&1; sleep 0.2; done   # wake_shot.sh wiggle
    sleep 2; echo screenshot > /dev/MiSTer_cmd; NS=$((NS + SHOT))
  fi
done
kill $CAT; [ -n "$PD" ] && kill $PD
$G status | head -4 | tee -a $D/info.txt; tail -2 $D/progress.txt; sync
