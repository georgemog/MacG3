#!/bin/sh
# Bare-metal core #1 firmware (mister backend) against the loaded MacG3 core; printenv over ttyS1.
# flock /tmp/macg3-board.lock ./p3b_bm.sh   (MacG3 core must be loaded; cpu1 is taken offline and given back)
# env: FW (firmware image, default ./g3cpu_fw_rom_be8.bin), G3CORE (CLI, default ./g3core), SECS, IRQPOLL=1 (--irq-poll),
#      TYPE (text typed over ttyS1 after `ok`, default printenv), PACE (seconds between characters, default 0.1; 0 = burst)
cd /media/fat/macg3/p3b
FW=${FW:-./g3cpu_fw_rom_be8.bin}; G3CORE=${G3CORE:-./g3core}
[ "$(cat /tmp/CORENAME)" = "MacG3" ] || { echo "MacG3 core not loaded"; exit 1; }
lsmod | grep -q g3mem && rmmod g3mem
echo 0 > /sys/devices/system/cpu/cpu1/online
insmod ./g3mem.ko || exit 1
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > bm_ttyS1.log &
CAT=$!
( i=0; while [ $i -lt 40 ] && ! grep -q " ok" bm_ttyS1.log; do sleep 1; i=$((i+1)); done
  echo "ok after ${i}s" > bm_ok.txt; sleep 1; T=${TYPE:-printenv}
  if [ "${PACE:-0.1}" = 0 ]; then printf "$T\r" > /dev/ttyS1
  else echo "$T" | fold -w1 | while IFS= read -r c; do printf "%s" "$c" > /dev/ttyS1; sleep ${PACE:-0.1}; done; printf '\r' > /dev/ttyS1; fi ) &
$G3CORE run $FW --flavour rom --rom ../p1/beige.rom --bus mister --ram-size 0x8000000 \
    --nvram ../p3/nvram_ab_false.bin --timebase host $([ "$IRQPOLL" = 1 ] && echo --irq-poll) --wait --timeout ${SECS:-45} > bm_run.log 2>&1
echo "run rc=$?"
$G3CORE seam
$G3CORE status | head -8
kill $CAT
devmem 0xFF200008 32 1
rmmod g3mem
echo 1 > /sys/devices/system/cpu/cpu1/online
echo "== cpus online: $(cat /sys/devices/system/cpu/online)"; cat bm_ok.txt
echo "== ttyS1:"; tr -d '\033' < bm_ttyS1.log | head -45
echo "== run.log tail:"; tail -8 bm_run.log
