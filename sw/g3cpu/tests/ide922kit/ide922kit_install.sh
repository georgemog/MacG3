#!/bin/sh
# 9.2.2 IDE1 CD hang fix kit install (docs/cdrom_boot.md). User OK 2026-12-21 "Merge and install" (main 453f3da).
# Run on each board under board.lock, with any core but MacG3 loaded:
#   flock -n /media/fat/macg3/board.lock sh /media/fat/macg3/ide922kit/ide922kit_install.sh
# Installs core 47b41a0f (atapi_cd.v answers IDENTIFY DEVICE 0xEC with the IDENTIFY PACKET data, fitter seed 5)
# replacing 8646d031. Firmware, launcher, run_main.sh, g3core, g3disk untouched.
# Staged in ide922kit/: MacG3_47b41a0f.rbf.
# Restore: backup/kitcore_20261221/MacG3_8646d031.rbf -> _Computer/MacG3.rbf, mgl/* -> main/ (another core loaded).
set -e
M=/media/fat/macg3; cd $M; S=ide922kit; B=backup/kitcore_20261221
NEW=47b41a0f28001a63c7becd3f9b6c3ada; OLD=8646d0311db53bbfac6caa87cce40626
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(md $S/MacG3_47b41a0f.rbf)" = $NEW ] || { echo "staged rbf bad"; exit 1; }
[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || { echo "MacG3 core loaded: load another core first"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLD ] || { echo "_Computer rbf not 8646d031"; exit 1; }
MGLS=$(grep -l 'macg3/main/MacG3_8646d031' main/*.mgl) || { echo "no kit MGL on MacG3_8646d031"; exit 1; }
mkdir -p $B/mgl
[ -f $B/MacG3_8646d031.rbf ] || cp /media/fat/_Computer/MacG3.rbf $B/MacG3_8646d031.rbf
[ "$(md $B/MacG3_8646d031.rbf)" = $OLD ] || { echo "rbf backup bad"; exit 1; }
cp $MGLS $B/mgl/
inst() { cp "$1" "$2.new"; [ "$(md "$2.new")" = "$3" ] || { echo "copy bad $2"; exit 1; }; mv "$2.new" "$2"; }
inst $S/MacG3_47b41a0f.rbf main/MacG3_47b41a0f.rbf $NEW
inst $S/MacG3_47b41a0f.rbf /media/fat/_Computer/MacG3.rbf $NEW
for f in $MGLS; do sed -i 's#macg3/main/MacG3_8646d031#macg3/main/MacG3_47b41a0f#' $f; done
echo "$(date +%F): IDE1 CD fix kit (main 453f3da): _Computer/MacG3.rbf 8646d031 -> 47b41a0f (atapi_cd.v EC = A1 data, seed 5, also main/MacG3_47b41a0f.rbf), kit MGLs $(echo $MGLS | tr '\n' ' ')-> MacG3_47b41a0f. Old ones in $B/." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_47b41a0f.rbf
grep -H rbf $MGLS
echo "$(date +%T) install done"
