#!/bin/sh
# MacG3 Phase 3 smoke test + first light. Run under: flock /tmp/macg3-board.lock ./smoke.sh
# Leaves: seam DMA/IRQ off, previous core reloaded.
cd /media/fat/macg3/p3
OLD=$(cat /tmp/CORENAME)
OLDRBF=$(ls /media/fat/_Computer/${OLD}*.rbf 2>/dev/null | tail -1)
echo "== previous core: $OLD ($OLDRBF)"
./g3core info | grep -E "cpu1|started"
echo "load_core /media/fat/macg3/p3/MacG3.rbf" > /dev/MiSTer_cmd
i=0; while [ "$(cat /tmp/CORENAME)" != "MacG3" ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
sleep 3
echo "== core: $(cat /tmp/CORENAME)"
if [ "$(cat /tmp/CORENAME)" = "MacG3" ]; then
  echo "== seam ID/version/cycles"
  devmem 0xFF200000 32; devmem 0xFF200004 32; devmem 0xFF200048 32; devmem 0xFF200048 32
  devmem 0xFF20004C 32 0x12345678; devmem 0xFF20004C 32
  ./g3core seam
  echo "== first light (BE8, mister backend)"
  stty -F /dev/ttyS1 115200 raw -echo -crtscts
  cat /dev/ttyS1 > ttyS1.log &
  CAT=$!
  ./g3core run g3cpu_fw_rom_be8.bin --flavour rom --rom ../p1/beige.rom --bus mister --ram-size 0x8000000 \
      --nvram nvram_ab_false.bin --timebase host --bus-trace ${TRACE:-1500} \
      --wait --timeout ${SECS:-90} > run.log 2>&1
  echo "run rc=$?"
  ./g3core seam
  ./g3core status | head -8
  kill $CAT
  devmem 0xFF200008 32 0      # DMA + IRQ mirror off
  echo "== ttyS1:"; tr -d '\033' < ttyS1.log | head -40
  echo "== run.log tail:"; tail -15 run.log
fi
if [ -n "$OLDRBF" ] && [ "$KEEP" != 1 ]; then
  echo "load_core $OLDRBF" > /dev/MiSTer_cmd
  sleep 8; echo "== restored: $(cat /tmp/CORENAME)"
fi
sync
