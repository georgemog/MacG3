#!/bin/sh
# x1 kit JIT firmware install + smoke (docs/jit_j5.md section 35). User OK 2026-12-12 "Merge and install".
# Usage on each board: sh /media/fat/macg3/x1kit/x1_install.sh "922"   (MiSTer1)   /   "86 osx"   (MiSTer2)
# Stops an idle launcher guest first (its run_main holds board.lock; its EXIT trap shuts the guest down).
# Installs main/jitrom.bin = x1 6586c653 (main d5c089b, i7 + jit/0258-0259) replacing i7 fc867422,
# main/jitromls_x1.bin be1d710b, main/jr/boot_lockstep.sh (default fw jitromls_x1.bin) and, where main/jr/smc
# exists, its test/test_smc.elf (gen_smc_elf.py with the trace cases 7-9).
# Backups: main/jitrom_fc867422.bin, main/jr/boot_lockstep_i7.sh, main/jr/smc/test/test_smc_pre14.elf. Undo: copy them back.
K=/media/fat/macg3; J=$K/x1kit; cd $J || exit 1
echo "start $(date)"
for p in $(ps w | grep -v grep | grep "sh /media/fat/macg3/main/run_main.sh" | awk '{print $1}'); do
  echo "stopping idle run_main $p"; kill $p
  i=0; while kill -0 $p 2>/dev/null && [ $i -lt 180 ]; do sleep 1; i=$((i+1)); done
  echo "run_main $p gone after ${i}s: $(grep -a 'Shut Down' $K/main/progress.txt | tail -1)"
done
flock $K/board.lock sh -c '
set -e
K=/media/fat/macg3; M=$K/main; J=$K/x1kit
md() { md5sum < "$1" | cut -c1-8; }
echo "install (lock held) $(date)"
[ -e /tmp/macg3_guest ] && { echo "guest state present (a run is active)"; exit 1; }
[ "$(md $J/jitrom_x1.bin)" = 6586c653 ] && [ "$(md $J/jitromls_x1.bin)" = be1d710b ] || { echo "staged fw bad"; exit 1; }
[ "$(md $J/boot_lockstep.sh)" = a620ce18 ] && [ "$(md $J/test_smc.elf)" = 2b22cf4a ] || { echo "staged boot_lockstep bad"; exit 1; }
[ -f $M/jitrom_fc867422.bin ] || cp $M/jitrom.bin $M/jitrom_fc867422.bin
[ "$(md $M/jitrom_fc867422.bin)" = fc867422 ] || { echo "backup bad"; exit 1; }
cp $J/jitrom_x1.bin $M/jitrom.bin.new && mv $M/jitrom.bin.new $M/jitrom.bin
cp $J/jitromls_x1.bin $M/jitromls_x1.bin
[ -f $M/jr/boot_lockstep_i7.sh ] || cp $M/jr/boot_lockstep.sh $M/jr/boot_lockstep_i7.sh
cp $J/boot_lockstep.sh $M/jr/boot_lockstep.sh.new && mv $M/jr/boot_lockstep.sh.new $M/jr/boot_lockstep.sh
[ "$(md $M/jitrom.bin)" = 6586c653 ] && [ "$(md $M/jitromls_x1.bin)" = be1d710b ] || { echo "install copy bad"; exit 1; }
if [ -d $M/jr/smc/test ]; then [ -f $M/jr/smc/test/test_smc_pre14.elf ] || cp $M/jr/smc/test/test_smc.elf $M/jr/smc/test/test_smc_pre14.elf; cp $J/test_smc.elf $M/jr/smc/test/test_smc.elf; fi
echo "$(date +%F): JIT x1 (main d5c089b, jit/0258-0259 traces): jitrom.bin fc867422 -> 6586c653, jitromls_x1.bin, boot_lockstep default x1, jr/smc test_smc.elf with trace cases. Old: main/jitrom_fc867422.bin, main/jr/boot_lockstep_i7.sh, jr/smc/test/test_smc_pre14.elf." >> $K/backup/README.txt
sync
md5sum $M/jitrom.bin $M/jitromls_x1.bin $M/jr/boot_lockstep.sh $M/jitrom_fc867422.bin /media/fat/_Computer/MacG3.rbf $M/run_main.sh
'
for os in $1; do
  echo "smoke $os $(date)"
  (cd $K/main && OS=$os SECS=240 flock $K/board.lock sh run_main.sh) > $J/smoke_$os.out 2>&1
  grep -E "FINDER|POWER_DOWN|AXI|STOPPED|Dock|ERROR|FAIL" $J/smoke_$os.out | tail -6
done
echo "load kit core (launcher boots the kit guest, idle at the Finder) $(date)"
echo load_core /media/fat/_Computer/MacG3.rbf > /dev/MiSTer_cmd
echo "done $(date)"
