#!/bin/sh
# OS X Shut Down panic fix kit install (docs/osx_shutdown.md). User OK 2026-12-09 "Merge and install".
# Run on each board under board.lock:  flock /media/fat/macg3/board.lock sh /media/fat/macg3/sdkit/sdkit_install.sh
# Installs core d0867093 (main 9eb4119, RTL be35ffd, fitter seed 6: Cuda silent after POWER_DOWN / RESTART_SYSTEM)
# replacing 0704cd22 as _Computer/MacG3.rbf and main/MacG3_be35ffd.rbf; kit MGLs (main/macg3_main_*.mgl) ->
# macg3/main/MacG3_be35ffd. main/MacG3_e2a6101.rbf stays (other MGLs still name it). run_main.sh, g3core, firmware,
# g3disk, xpram_beige.bin untouched. Staged in sdkit/: MacG3_sd.rbf.
# Restore: backup/sdkit_20261209/MacG3_0704cd22.rbf -> _Computer/MacG3.rbf, backup/sdkit_20261209/mgl/* -> main/.
set -e
M=/media/fat/macg3; cd $M; S=sdkit; B=backup/sdkit_20261209
NEW=d0867093cc5270755a0412136987b4ce; OLD=0704cd225119abbc1c3cca9e7f4d8ef0
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(md $S/MacG3_sd.rbf)" = $NEW ] || { echo "staged rbf bad"; exit 1; }
main/g3core stop > /dev/null 2>&1 || true
main/g3core status | head -1 | grep -q STOPPED || { echo "core #1 not STOPPED"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLD ] || { echo "_Computer rbf not 0704cd22"; exit 1; }
grep -q 'macg3/main/MacG3_e2a6101' main/macg3_main_*.mgl || { echo "kit MGLs not on MacG3_e2a6101"; exit 1; }
mkdir -p $B/mgl
[ -f $B/MacG3_0704cd22.rbf ] || cp /media/fat/_Computer/MacG3.rbf $B/MacG3_0704cd22.rbf
[ "$(md $B/MacG3_0704cd22.rbf)" = $OLD ] || { echo "rbf backup bad"; exit 1; }
cp main/macg3_main_*.mgl $B/mgl/
inst() { cp "$1" "$2.new"; [ "$(md "$2.new")" = "$3" ] || { echo "copy bad $2"; exit 1; }; mv "$2.new" "$2"; }
inst $S/MacG3_sd.rbf main/MacG3_be35ffd.rbf $NEW
inst $S/MacG3_sd.rbf /media/fat/_Computer/MacG3.rbf $NEW
for f in main/macg3_main_*.mgl; do sed -i 's#macg3/main/MacG3_e2a6101#macg3/main/MacG3_be35ffd#' $f; done
echo "$(date +%F): OS X Shut Down fix (main 9eb4119): _Computer/MacG3.rbf 0704cd22 -> d0867093 (RTL be35ffd, seed 6, also main/MacG3_be35ffd.rbf), kit MGLs -> MacG3_be35ffd. Old ones in $B/." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_be35ffd.rbf main/run_main.sh main/g3core main/jitrom.bin
grep -h rbf main/macg3_main_*.mgl | sort -u
echo "$(date +%T) install done"
