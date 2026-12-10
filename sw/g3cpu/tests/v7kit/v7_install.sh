#!/bin/sh
# v7 kit JIT firmware install + smoke (docs/jit_j5.md section 32). User OK 2026-12-10 "Merge and install".
# Usage on each board: sh /media/fat/macg3/v7kit/v7_install.sh "922"   (MiSTer1)   /   "86 osx"   (MiSTer2)
# Installs main/jitrom.bin = v7 b020ecd6 (main e6971fb, jit/0242-0252) replacing m3 103f71ab,
# main/jitromls_v7.bin b265bfd1 and main/jr/boot_lockstep.sh (default fw jitromls_v7.bin).
# Backups: main/jitrom_103f71ab.bin, main/jr/boot_lockstep_m3.sh. Undo: copy them back.
K=/media/fat/macg3; J=$K/v7kit; cd $J || exit 1
echo "start $(date)"
flock $K/board.lock sh -c '
set -e
K=/media/fat/macg3; M=$K/main; J=$K/v7kit
md() { md5sum < "$1" | cut -c1-8; }
echo "install (lock held) $(date)"
[ -e /tmp/macg3_guest ] && { echo "guest state present (a run is active)"; exit 1; }
[ "$(md $J/jitrom_v7.bin)" = b020ecd6 ] && [ "$(md $J/jitromls_v7.bin)" = b265bfd1 ] || { echo "staged fw bad"; exit 1; }
[ -f $M/jitrom_103f71ab.bin ] || cp $M/jitrom.bin $M/jitrom_103f71ab.bin
[ "$(md $M/jitrom_103f71ab.bin)" = 103f71ab ] || { echo "backup bad"; exit 1; }
cp $J/jitrom_v7.bin $M/jitrom.bin.new && mv $M/jitrom.bin.new $M/jitrom.bin
cp $J/jitromls_v7.bin $M/jitromls_v7.bin
[ -f $M/jr/boot_lockstep_m3.sh ] || cp $M/jr/boot_lockstep.sh $M/jr/boot_lockstep_m3.sh
cp $J/boot_lockstep.sh $M/jr/boot_lockstep.sh.new && mv $M/jr/boot_lockstep.sh.new $M/jr/boot_lockstep.sh
[ "$(md $M/jitrom.bin)" = b020ecd6 ] && [ "$(md $M/jitromls_v7.bin)" = b265bfd1 ] || { echo "install copy bad"; exit 1; }
echo "$(date +%F): JIT v7 (main e6971fb, jit/0242-0252): jitrom.bin 103f71ab -> b020ecd6, jitromls_v7.bin, boot_lockstep default v7. Old: main/jitrom_103f71ab.bin, main/jr/boot_lockstep_m3.sh." >> $K/backup/README.txt
sync
md5sum $M/jitrom.bin $M/jitromls_v7.bin $M/jr/boot_lockstep.sh $M/jitrom_103f71ab.bin /media/fat/_Computer/MacG3.rbf $M/run_main.sh
'
for os in $1; do
  echo "smoke $os $(date)"
  (cd $K/main && OS=$os SECS=240 flock $K/board.lock sh run_main.sh) > $J/smoke_$os.out 2>&1
  grep -E "FINDER|POWER_DOWN|AXI|STOPPED|Dock|ERROR|FAIL" $J/smoke_$os.out | tail -6
done
echo "done $(date)"
