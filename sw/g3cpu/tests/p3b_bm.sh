#!/bin/sh
# Bare-metal core #1 firmware (mister backend) against the loaded MacG3 core; printenv over ttyS1.
# flock /tmp/macg3-board.lock ./p3b_bm.sh   (MacG3 core must be loaded; cpu1 is taken offline and given back)
cd /media/fat/macg3/p3b
[ "$(cat /tmp/CORENAME)" = "MacG3" ] || { echo "MacG3 core not loaded"; exit 1; }
lsmod | grep -q g3mem && rmmod g3mem
echo 0 > /sys/devices/system/cpu/cpu1/online
insmod ./g3mem.ko || exit 1
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > bm_ttyS1.log &
CAT=$!
( i=0; while [ $i -lt 40 ] && ! grep -q " ok" bm_ttyS1.log; do sleep 1; i=$((i+1)); done
  echo "ok after ${i}s" > bm_ok.txt; sleep 1; for c in p r i n t e n v; do printf $c > /dev/ttyS1; sleep 0.1; done; printf '\r' > /dev/ttyS1 ) &
../p3/g3core run ../p3/g3cpu_fw_rom_be8.bin --flavour rom --rom ../p1/beige.rom --bus mister --ram-size 0x8000000 \
    --nvram ../p3/nvram_ab_false.bin --timebase host --wait --timeout ${SECS:-45} > bm_run.log 2>&1
echo "run rc=$?"
../p3/g3core seam
../p3/g3core status | head -8
kill $CAT
devmem 0xFF200008 32 1
rmmod g3mem
echo 1 > /sys/devices/system/cpu/cpu1/online
echo "== cpus online: $(cat /sys/devices/system/cpu/online)"; cat bm_ok.txt
echo "== ttyS1:"; tr -d '\033' < bm_ttyS1.log | head -45
echo "== run.log tail:"; tail -8 bm_run.log
