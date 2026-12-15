#!/bin/sh
# f6 kit JIT firmware install + smoke (docs/jit_j5.md section 38). User OK 2026-12-15 "Merge and install".
# Usage on each board: sh /media/fat/macg3/f6kit/f6_install.sh "922"   (MiSTer1)   /   "86 osx"   (MiSTer2)
# Refuses if a guest is running (does not stop guests). Installs main/jitrom.bin = f6 895b2ae2 (main bd05831,
# x1 + jit/0280-0284) replacing x1 6586c653, main/jitromls_f6.bin 311a857f, main/jr/boot_lockstep.sh with default
# fw jitromls_f6.bin. Backups: main/jitrom_6586c653.bin, main/jr/boot_lockstep_x1.sh. Undo: copy them back.
K=/media/fat/macg3; J=$K/f6kit; cd $J || exit 1
echo "start $(date)"
$K/main/g3core status 2>/dev/null | head -1 | grep -q RUNNING && { echo "a guest is running: not installing"; exit 1; }
flock $K/board.lock sh -c '
set -e
K=/media/fat/macg3; M=$K/main; J=$K/f6kit
md() { md5sum < "$1" | cut -c1-8; }
echo "install (lock held) $(date)"
$M/g3core status 2>/dev/null | head -1 | grep -q RUNNING && { echo "guest running"; exit 1; }
[ "$(md $J/jitrom_f6.bin)" = 895b2ae2 ] && [ "$(md $J/jitromls_f6.bin)" = 311a857f ] || { echo "staged fw bad"; exit 1; }
[ -f $M/jitrom_6586c653.bin ] || cp $M/jitrom.bin $M/jitrom_6586c653.bin
[ "$(md $M/jitrom_6586c653.bin)" = 6586c653 ] || { echo "backup bad"; exit 1; }
cp $J/jitrom_f6.bin $M/jitrom.bin.new && mv $M/jitrom.bin.new $M/jitrom.bin
cp $J/jitromls_f6.bin $M/jitromls_f6.bin
[ -f $M/jr/boot_lockstep_x1.sh ] || cp $M/jr/boot_lockstep.sh $M/jr/boot_lockstep_x1.sh
sed "s#main/jitromls_x1.bin#main/jitromls_f6.bin#" $M/jr/boot_lockstep_x1.sh > $M/jr/boot_lockstep.sh.new && mv $M/jr/boot_lockstep.sh.new $M/jr/boot_lockstep.sh
[ "$(md $M/jitrom.bin)" = 895b2ae2 ] && [ "$(md $M/jitromls_f6.bin)" = 311a857f ] || { echo "install copy bad"; exit 1; }
grep -q "main/jitromls_f6.bin" $M/jr/boot_lockstep.sh || { echo "boot_lockstep default not changed"; exit 1; }
echo "$(date +%F): JIT f6 (main bd05831, jit/0280-0284 FP: lfs/stfs in-line, +-0 results, lsw words): jitrom.bin 6586c653 -> 895b2ae2, jitromls_f6.bin 311a857f, boot_lockstep default f6. Old: main/jitrom_6586c653.bin, main/jr/boot_lockstep_x1.sh." >> $K/backup/README.txt
sync
md5sum $M/jitrom.bin $M/jitromls_f6.bin $M/jr/boot_lockstep.sh $M/jitrom_6586c653.bin /media/fat/_Computer/MacG3.rbf $M/run_main.sh
'
[ $? = 0 ] || { echo "install failed"; exit 1; }
for os in $1; do
  echo "smoke $os $(date)"
  (cd $K/main && OS=$os SECS=240 flock $K/board.lock sh run_main.sh) > $J/smoke_$os.out 2>&1
  grep -E "FINDER|POWER_DOWN|AXI|STOPPED|Dock|ERROR|FAIL" $J/smoke_$os.out | tail -6
done
echo "load kit core under board.lock, then 20 s for MiSTer_MacG3 to settle (launcher boots the kit guest) $(date)"
flock $K/board.lock sh -c 'echo load_core /media/fat/_Computer/MacG3.rbf > /dev/MiSTer_cmd; sleep 20'
echo "done $(date)"
