#!/bin/sh
# Mac OS 9.2.2 on a MiSTer board with Cuda power control (seam >= v3.5):
# like run922m.sh, but Shut Down / Restart in the guest work without manual steps.
#   Shut Down -> Cuda POWER_DOWN: core #1 stopped, chipset held in reset (HDMI blank), script ends.
#   Restart   -> Cuda RESTART_SYSTEM: core #1 stopped, the guest re-run from the ROM with the same
#                command line (the firmware pulses the chipset reset), "bye" typed again at the OF prompt.
# Run (kit dir /media/fat/macg3/p922, needs g3core with "powerwatch"):
#   cd /media/fat/macg3/p922 && flock /media/fat/macg3/board.lock sh run922_power.sh
# env: MGL (core to load, default macg3_power.mgl; NOLOAD=1 keeps the loaded core), FW (firmware,
#      default bs/jitrom_romwr.bin), G3CORE (default ./g3core), SECS (total run time, default 3600), MAXBOOTS (default 5).
# Battery-backed Cuda state (seam >= v3.6): PRAM + RTC loaded from PRAM (default pram.bin) before the first boot if it
# exists, clock set from Linux local time, saved every 30 s and on Shut Down / Restart (PRAM= empty: off).
# Mac OS settings (xPRAM) live in the 8 KB Heathrow NVRAM on the Beige G3: booted from NVRAM (default nvram.bin) when
# it exists, else nvram_ab_false.bin; saved with "g3core nvram save" on Shut Down / Restart (core #1 stopped then).
# Settings changed after the last Shut Down / Restart are lost if the board is reset or the core reloaded instead.
# progress.txt: one line per 30 s and one per power event. After SECS the guest keeps running
# (as run922m.sh) but nothing watches for Shut Down any more: run "g3core powerwatch" again.
cd /media/fat/macg3/p922 || exit 1
FW=${FW:-bs/jitrom_romwr.bin}; G3CORE=${G3CORE:-./g3core}; PRAM=${PRAM-pram.bin}; NVRAM=${NVRAM-nvram.bin}; SECS=${SECS:-3600}; MAXBOOTS=${MAXBOOTS:-5}
[ "$(cat /tmp/CORENAME)" = MENU ] && { echo "Menu core loaded: load another core first"; exit 1; }
[ -e /media/usb0/games/MacG3/macos922.img ] || { echo "image missing"; exit 1; }
$G3CORE stop >/dev/null 2>&1
if [ -z "$NOLOAD" ]; then
  echo "load_core /media/fat/macg3/p922/${MGL:-macg3_power.mgl}" > /dev/MiSTer_cmd
  sleep 3; i=0; while [ "$(cat /tmp/CORENAME)" != MacG3 ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
  sleep 5
fi
[ "$(cat /tmp/CORENAME)" = MacG3 ] || { echo "MacG3 core not loaded"; exit 1; }
V=$(devmem 0xFF200004 32); echo "core $(cat /tmp/CORENAME) seam $V"
[ $((V)) -ge $((0x00030005)) ] || { echo "need seam v3.5 core (POWER register)"; exit 1; }
[ "$(cat /sys/devices/system/cpu/cpu1/online)" = 0 ] || echo 0 > /sys/devices/system/cpu/cpu1/online
lsmod | grep -q g3mem || insmod ../p3b/g3mem.ko || exit 1
PW=
if [ -n "$PRAM" ] && [ $((V)) -ge $((0x00030006)) ]; then
  $G3CORE stop >/dev/null 2>&1
  [ -e "$PRAM" ] && $G3CORE pram load "$PRAM"
  $G3CORE rtc set
  PW="--pram $PRAM"
fi
stty -F /dev/ttyS1 115200 raw -echo -crtscts
./vblwatch 2400 1000 > vbl.log 2>&1 & VW=$!
T0=$(date +%s); CAT=; boots=0
: > progress.txt
log() { echo "$(( $(date +%s) - T0 ))s $*" | tee -a progress.txt; }

nvsave() {
  [ -n "$NVRAM" ] && $G3CORE nvram save "$NVRAM" > /dev/null && log "NVRAM saved to $NVRAM"
}

boot() {
  boots=$((boots + 1))
  NV=nvram_ab_false.bin; [ -n "$NVRAM" ] && [ -e "$NVRAM" ] && NV=$NVRAM
  [ -n "$CAT" ] && kill $CAT 2>/dev/null
  cat /dev/ttyS1 > tty.$boots.log & CAT=$!
  $G3CORE run $FW --flavour rom --rom ../p1/beige.rom --bus mister --ram-size 0x8000000 ${G3X} \
      --nvram $NV --timebase host > run.$boots.log 2>&1
  i=0; while ! grep -q " ok" tty.$boots.log && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done
  log "boot $boots: OF ok after ${i}s (NVRAM $NV)"; sleep 1
  for c in b y e; do printf "%s" "$c" > /dev/ttyS1; sleep 0.2; done; printf "\r" > /dev/ttyS1
  sleep 8; D=$(devmem 0xFF20002C 32); [ $((D)) -gt $((0x30000)) ] || { log "retry-cr"; printf "\r" > /dev/ttyS1; }
  log "boot $boots: bye sent"
}

boot
rc=0
while [ $(( $(date +%s) - T0 )) -lt $SECS ]; do
  $G3CORE powerwatch 30 $PW; rc=$?
  case $rc in
    0)  [ -n "$PW" ] && $G3CORE pram save "$PRAM" > /dev/null
        log "mmio $(devmem 0xFF200024 32) dma $(devmem 0xFF20002C 32) derr $(devmem 0xFF200030 32) ata $(devmem 0xFF200074 32) $($G3CORE status | head -1 | sed s/.*state//)" ;;
    10) log "guest Shut Down: Cuda POWER_DOWN, board idle"; nvsave
        devmem 0xFF200008 32 1; break ;;   # nvram save took the chipset out of reset
    11) log "guest Restart: Cuda RESTART_SYSTEM"; nvsave
        [ $boots -ge $MAXBOOTS ] && { log "MAXBOOTS $MAXBOOTS reached, stopping"; break; }
        boot ;;
    *)  log "powerwatch exit $rc"; break ;;
  esac
done
kill $CAT $VW 2>/dev/null; $G3CORE status | head -4; tail -3 progress.txt; sync
exit 0
