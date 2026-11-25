#!/bin/sh
# Mac OS X 10.1 (Puma) on MiSTer2: same core/firmware/ROM/NVRAM as MiSTer1's p922/run922f.sh (9.2.2 kit),
# image MacOSPuma.img (raw, APM, HFS wrapper + HFS+) on USB as SCSI ID 0, restored from .pristine unless KEEPIMG=1
# (the 10 GiB copy takes ~25 min on the sync-mounted exFAT USB drive).
# Old World boot: the HFS partition's APM entry carries BootX boot code (lgBootStart/bootSize/bootAddr/bootEntry),
# so at the OF prompt we type `boot $BOOTDEV $BARGS` instead of `bye`.
# Status 2026-11-24: OF 2.0f1 cannot open the disk here (MESH: open-dev hangs; IDE0: open-dev returns 0 with no ATA
# register access), so BootX never loads; see docs/boards.md "Mac OS X 10.1 on MiSTer2".
# Run: cd /media/fat/macg3/puma && flock /media/fat/macg3/board.lock sh run_puma.sh
# env: FW (default ../p922/bs/jitrom_kit.bin), SECS (progress log length, default 1200), BOOTDEV (default
#      scsi-int/sd@0:2), BARGS (default "-v"), RAM (default 0x8000000), NOBOOT=1 (stop at ok, type nothing),
#      KEEPIMG=1 (don't restore from .pristine). Leaves g3cpu running.
#      MGL (default macg3_puma.mgl = SCSI ID 0; macg3_puma_ata.mgl = IDE0), EXTRA (more g3core run args), IMG,
#      NVRAM (default ../p922/nvram_ab_false.bin; OF 2.0f1 only probes IDE drives when boot-device starts with "ide").
cd /media/fat/macg3/puma || exit 1
FW=${FW:-../p922/bs/jitrom_kit.bin}; SECS=${SECS:-1200}; BOOTDEV=${BOOTDEV:-scsi-int/sd@0:2}
BARGS=${BARGS:--v}; RAM=${RAM:-0x8000000}
IMG=${IMG:-/media/usb0/games/MacG3/MacOSPuma.img}   # must match the MGL's path (MacOSPuma2.img: macg3_puma2*.mgl)
[ "$(cat /tmp/CORENAME)" = MENU ] && { echo "Menu core loaded: load another core first"; exit 1; }
[ -e $IMG ] || { echo "image missing"; exit 1; }
if [ -z "$KEEPIMG" ] && [ -e $IMG.pristine ]; then cp $IMG.pristine $IMG || exit 1; sync; fi
G=../p922/g3core
$G stop >/dev/null 2>&1
echo "load_core /media/fat/macg3/puma/${MGL:-macg3_puma.mgl}" > /dev/MiSTer_cmd
sleep 3; i=0; while [ "$(cat /tmp/CORENAME)" != MacG3 ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
sleep 5
V=$(devmem 0xFF200004 32); echo "core $(cat /tmp/CORENAME) seam $V"
[ $((V)) -ge $((0x00030004)) ] || { echo "need seam v3.4 core"; exit 1; }
[ "$(cat /sys/devices/system/cpu/cpu1/online)" = 0 ] || echo 0 > /sys/devices/system/cpu/cpu1/online
lsmod | grep -q g3mem || insmod ../core1/g3mem.ko || exit 1   # 6.18 module (MiSTer1's p3b one is 5.15)
stty -F /dev/ttyS1 115200 raw -echo -crtscts
cat /dev/ttyS1 > tty.log & CAT=$!
echo $CAT > cat.pid
T0=$(date +%s)
$G run $FW --flavour rom --rom ../p1/beige.rom --bus mister --ram-size $RAM \
    --nvram ${NVRAM:-../p922/nvram_ab_false.bin} --timebase host $EXTRA > run.log 2>&1
i=0; while ! grep -q " ok" tty.log && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done
echo "ok after ${i}s"; sleep 1
[ -n "$NOBOOT" ] && { echo "NOBOOT: at ok, type with ./of.sh"; exit 0; }
./of.sh "boot $BOOTDEV $BARGS"   # OF 2.0f1 has no boot-args variable: args go on the boot line
echo "boot typed at $(( $(date +%s) - T0 ))s"
: > progress.txt
while [ $(( $(date +%s) - T0 )) -lt $SECS ]; do sleep 30
  echo "$(( $(date +%s) - T0 ))s mmio $(devmem 0xFF200024 32) dma $(devmem 0xFF20002C 32) derr $(devmem 0xFF200030 32) ata $(devmem 0xFF200074 32) $($G status | head -1 | sed s/.*state//)" >> progress.txt
done
kill $CAT; $G status | head -4; tail -3 progress.txt; sync
