#!/bin/sh
# MacG3 Phase 5 board bring-up: Rage Pro on the MiSTer video output.
# ROM -> POST programs the card -> OF `ok` -> `bye` -> Toolbox grey desktop and
# flashing "?" disk on HDMI; VRAM (DDR PA 0x3C000000, 6 MB) dumped at the OF
# prompt and after bye for comparison with the sim (sim/ragepro: *.vram dumps).
#
# Files in /media/fat/macg3/p5 (never /tmp): MacG3.rbf, g3core, firmware, memdump,
# nvram_ab_false.bin; ROM in ../p1/beige.rom.
# Before judging the HDMI picture: power-cycle the board (stale ascal/HDMI state after many
# core reloads gave a black screen with no OSD for every core; docs/phase5.md "Bring-up").
# Run under: flock /media/fat/macg3/board.lock sh p5_screen.sh
#   SECS=<s after bye before the VRAM dump> (default 90), KEEP=1 leaves the
#   core and g3cpu running for a look at the screen (stop: ./g3core stop).
#   FW=<firmware> (default g3cpu_fw_rom_be8.bin, the interpreter).
cd /media/fat/macg3/p5 || exit 1
FW=${FW:-g3cpu_fw_rom_be8.bin}
OLD=$(cat /tmp/CORENAME)
OLDRBF=$(ls /media/fat/_Computer/${OLD}*.rbf 2>/dev/null | tail -1)
[ "$OLD" = "MENU" ] && { echo "Menu core loaded (it zeroes DDR): load another core first"; exit 1; }
echo "load_core /media/fat/macg3/p5/MacG3.rbf" > /dev/MiSTer_cmd
i=0; while [ "$(cat /tmp/CORENAME)" != "MacG3" ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
sleep 3
[ "$(cat /tmp/CORENAME)" = "MacG3" ] || { echo "core did not load"; exit 1; }
# after a board reboot: core #1 offline for the firmware, g3mem (/dev/g3core) loaded
[ "$(cat /sys/devices/system/cpu/cpu1/online)" = 0 ] || echo 0 > /sys/devices/system/cpu/cpu1/online
lsmod | grep -q g3mem || insmod ../p3b/g3mem.ko || exit 1
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > tty.log &
CAT=$!
./g3core run $FW --flavour rom --rom ../p1/beige.rom --bus mister --ram-size 0x8000000 \
    --nvram nvram_ab_false.bin --timebase host > run.log 2>&1
i=0; while ! grep -q " ok" tty.log && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done
echo "== ok after ${i}s"
sleep 2
./memdump 3C000000 600000 vram_ok.bin
printf 'bye\r' > /dev/ttyS1
echo "== bye sent, waiting ${SECS:-90}s"
sleep ${SECS:-90}
./memdump 3C000000 600000 vram_bye.bin
md5sum vram_ok.bin vram_bye.bin
./g3core status | head -8
tr -d '\033' < tty.log | tail -5
if [ -z "$KEEP" ]; then
  ./g3core stop
  kill $CAT
  devmem 0xFF200008 32 0
  if [ -n "$OLDRBF" ]; then echo "load_core $OLDRBF" > /dev/MiSTer_cmd; sleep 8; echo "== restored: $(cat /tmp/CORENAME)"; fi
else
  kill $CAT
  echo "== KEEP: core and g3cpu left running"
fi
sync
