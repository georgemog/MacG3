#!/bin/sh
# i7 kit JIT firmware install + smoke (docs/jit_j5.md section 34). User OK 2026-12-11 "Merge and install".
# Usage on each board: sh /media/fat/macg3/i7kit/i7_install.sh "922"   (MiSTer1)   /   "86 osx"   (MiSTer2)
# Stops an idle launcher guest first (its run_main holds board.lock; its EXIT trap shuts the guest down).
# Installs main/jitrom.bin = i7 fc867422 (main f43ea54, v7 + jit/0256) replacing v7 b020ecd6,
# main/jitromls_i7.bin 6686803d and main/jr/boot_lockstep.sh (default fw jitromls_i7.bin).
# Backups: main/jitrom_b020ecd6.bin, main/jr/boot_lockstep_v7.sh. Undo: copy them back.
K=/media/fat/macg3; J=$K/i7kit; cd $J || exit 1
echo "start $(date)"
for p in $(ps w | grep -v grep | grep "sh /media/fat/macg3/main/run_main.sh" | awk '{print $1}'); do
  echo "stopping idle run_main $p"; kill $p
  i=0; while kill -0 $p 2>/dev/null && [ $i -lt 180 ]; do sleep 1; i=$((i+1)); done
  echo "run_main $p gone after ${i}s: $(grep -a 'Shut Down' $K/main/progress.txt | tail -1)"
done
flock $K/board.lock sh -c '
set -e
K=/media/fat/macg3; M=$K/main; J=$K/i7kit
md() { md5sum < "$1" | cut -c1-8; }
echo "install (lock held) $(date)"
[ -e /tmp/macg3_guest ] && { echo "guest state present (a run is active)"; exit 1; }
[ "$(md $J/jitrom_i7.bin)" = fc867422 ] && [ "$(md $J/jitromls_i7.bin)" = 6686803d ] || { echo "staged fw bad"; exit 1; }
[ "$(md $J/boot_lockstep.sh)" = 752e68c7 ] || { echo "staged boot_lockstep bad"; exit 1; }
[ -f $M/jitrom_b020ecd6.bin ] || cp $M/jitrom.bin $M/jitrom_b020ecd6.bin
[ "$(md $M/jitrom_b020ecd6.bin)" = b020ecd6 ] || { echo "backup bad"; exit 1; }
cp $J/jitrom_i7.bin $M/jitrom.bin.new && mv $M/jitrom.bin.new $M/jitrom.bin
cp $J/jitromls_i7.bin $M/jitromls_i7.bin
[ -f $M/jr/boot_lockstep_v7.sh ] || cp $M/jr/boot_lockstep.sh $M/jr/boot_lockstep_v7.sh
cp $J/boot_lockstep.sh $M/jr/boot_lockstep.sh.new && mv $M/jr/boot_lockstep.sh.new $M/jr/boot_lockstep.sh
[ "$(md $M/jitrom.bin)" = fc867422 ] && [ "$(md $M/jitromls_i7.bin)" = 6686803d ] || { echo "install copy bad"; exit 1; }
echo "$(date +%F): JIT i7 (main f43ea54, jit/0256): jitrom.bin b020ecd6 -> fc867422, jitromls_i7.bin, boot_lockstep default i7. Old: main/jitrom_b020ecd6.bin, main/jr/boot_lockstep_v7.sh." >> $K/backup/README.txt
sync
md5sum $M/jitrom.bin $M/jitromls_i7.bin $M/jr/boot_lockstep.sh $M/jitrom_b020ecd6.bin /media/fat/_Computer/MacG3.rbf $M/run_main.sh
'
for os in $1; do
  echo "smoke $os $(date)"
  (cd $K/main && OS=$os SECS=240 flock $K/board.lock sh run_main.sh) > $J/smoke_$os.out 2>&1
  grep -E "FINDER|POWER_DOWN|AXI|STOPPED|Dock|ERROR|FAIL" $J/smoke_$os.out | tail -6
done
echo "load kit core (launcher boots the kit guest, idle at the Finder) $(date)"
echo load_core /media/fat/_Computer/MacG3.rbf > /dev/MiSTer_cmd
echo "done $(date)"
