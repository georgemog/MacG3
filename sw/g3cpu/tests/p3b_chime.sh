#!/bin/sh
# MacG3 chime check on a board without g3mem.ko (Linux-process backend, region via /dev/mem, IRQ polled).
# Usage: ./chime.sh [seconds=40]   Loads the MacG3 core, runs the Beige ROM (POST chime in the first seconds,
# then Open Firmware `ok` on ttyS1), stops and leaves the MacG3 core loaded (pick your core again in the OSD).
# RESTORE=1 reloads the newest _Computer/<previous core name>_*.rbf instead (may not be the exact variant you had).
cd /media/fat/macg3/p3b
SECS=${1:-40}
OLD=$(cat /tmp/CORENAME)
OLDRBF=""
[ -n "$OLD" ] && OLDRBF=$(ls /media/fat/_Computer/${OLD}_*.rbf /media/fat/_Computer/${OLD}.rbf 2>/dev/null | tail -1)
[ "$OLD" = "Menu" ] && echo "note: leaving the Menu core (it zero-fills DDR; fine once MacG3 is loaded)"
if [ "$OLD" != "MacG3" ]; then
  echo -n > /tmp/CORENAME
  echo "load_core /media/fat/_Computer/MacG3.rbf" > /dev/MiSTer_cmd
  i=0; while [ "$(cat /tmp/CORENAME)" != "MacG3" ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
  sleep 3
fi
[ "$(cat /tmp/CORENAME)" = "MacG3" ] || { echo "MacG3 core did not load"; exit 1; }
echo "== MacG3 core loaded, seam $(devmem 0xFF200004 32); starting the ROM for ${SECS}s: listen for the chime"
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > ttyS1.log &
CAT=$!
timeout -s TERM $SECS taskset -c 0 ./ppc --headless --bus-backend=mister --rom-file=beige.rom \
  --mister-ram=devmem --mister-irq=seam --mister-nvram-file=nvram_ab_false.bin --mister-console=0 \
  < /dev/null > /dev/null 2> run.log
kill $CAT
grep -a "seam:" run.log
echo "== ttyS1:"; tr -d '\033\r' < ttyS1.log | grep -a -E "Open Firmware|ok" | head -3
if [ -n "$OLDRBF" ] && [ "$OLD" != "MacG3" ] && [ "$RESTORE" = 1 ]; then
  echo "load_core $OLDRBF" > /dev/MiSTer_cmd; sleep 8; echo "== restored: $(cat /tmp/CORENAME)"
fi
sync
