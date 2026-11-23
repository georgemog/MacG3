#!/bin/sh
# MacG3 Phase 3 M3-5: OF ok -> bye -> Toolbox boot-device search on hardware.
# Run under: flock /tmp/macg3-board.lock ./bye.sh   (restores the previous core)
cd /media/fat/macg3/p3
OLD=$(cat /tmp/CORENAME)
OLDRBF=$(ls /media/fat/_Computer/${OLD}*.rbf 2>/dev/null | tail -1)
echo "load_core /media/fat/macg3/p3/MacG3.rbf" > /dev/MiSTer_cmd
i=0; while [ "$(cat /tmp/CORENAME)" != "MacG3" ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
sleep 3
[ "$(cat /tmp/CORENAME)" = "MacG3" ] || { echo "core did not load"; exit 1; }
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > bye_tty.log &
CAT=$!
./g3core run g3cpu_fw_rom_be8.bin --flavour rom --rom ../p1/beige.rom --bus mister --ram-size 0x8000000 \
    --nvram nvram_ab_false.bin --timebase host > bye_run.log 2>&1
i=0; while ! grep -q " ok" bye_tty.log && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done
echo "== ok after ${i}s"
sleep 2
printf 'bye\r' > /dev/ttyS1
echo "== bye sent; sampling LAST_PA (s, pa, mmio count, ATA_CNT)"
t=0; while [ $t -lt ${SECS:-180} ]; do
  echo "$t $(devmem 0xFF20003C 32) $(devmem 0xFF200024 32) $(devmem 0xFF200074 32)"
  sleep 3; t=$((t+3))
done > bye_pa.log
./g3core status | head -6
./g3core stop
kill $CAT
devmem 0xFF200008 32 0
awk '{print substr($2,1,7)}' bye_pa.log | sort | uniq -c | sort -rn | head -12
echo "== ATA_CNT (IDE0 accesses, seam v3.4+) last: $(tail -1 bye_pa.log | awk '{print $4}')"
tr -d '\033' < bye_tty.log | tail -5
if [ -n "$OLDRBF" ]; then echo "load_core $OLDRBF" > /dev/MiSTer_cmd; sleep 8; echo "== restored: $(cat /tmp/CORENAME)"; fi
sync
