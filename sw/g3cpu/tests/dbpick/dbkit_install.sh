#!/bin/sh
# DBDMA registered-pick kit install (docs/phase2.md §14). User OK 2026-12-24 "Do 1, 2 & 3".
# Core 26b23114 -> 142fa5c3 (rtl/dbdma.v E_PICK -> E_GO, fitter seed 9, clk_sys +0.787 ns). MiSTer_MacG3 (eb585b04),
# firmware, launcher, run_main.sh untouched.
# Run on each board under board.lock, with any core but MacG3 loaded:
#   flock -n /media/fat/macg3/board.lock sh /media/fat/macg3/dbpick/dbkit_install.sh
# Staged: dbpick/MacG3_dbp.rbf (= 142fa5c3, the board-tested build).
# Restore (another core loaded): backup/dbpick_20261224/MacG3_26b23114.rbf -> _Computer/MacG3.rbf, mgl/* -> main/.
set -e
M=/media/fat/macg3; cd $M; S=dbpick/MacG3_dbp.rbf; B=backup/dbpick_20261224
NEWC=142fa5c39b2775322abb10c1ee6a2a96; OLDC=26b2311477646a2ff6e4b12ad2f58cee
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || { echo "MacG3 core loaded: load another core first"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md $S)" = $NEWC ] || { echo "staged rbf bad"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLDC ] || { echo "_Computer rbf not 26b23114"; exit 1; }
MGLS=$(grep -l 'macg3/main/MacG3_26b23114' main/*.mgl) || { echo "no kit MGL on MacG3_26b23114"; exit 1; }
mkdir -p $B/mgl
[ -f $B/MacG3_26b23114.rbf ] || cp /media/fat/_Computer/MacG3.rbf $B/MacG3_26b23114.rbf
[ "$(md $B/MacG3_26b23114.rbf)" = $OLDC ] || { echo "rbf backup bad"; exit 1; }
cp $MGLS $B/mgl/
inst() { cp "$1" "$2.new"; [ "$(md "$2.new")" = "$3" ] || { echo "copy bad $2"; exit 1; }; mv "$2.new" "$2"; }
inst $S main/MacG3_142fa5c3.rbf $NEWC
inst $S /media/fat/_Computer/MacG3.rbf $NEWC
for f in $MGLS; do sed -i 's#macg3/main/MacG3_26b23114#macg3/main/MacG3_142fa5c3#' $f; done
echo "$(date +%F): DBDMA pick kit: _Computer/MacG3.rbf 26b23114 -> 142fa5c3 (registered channel pick, seed 9, also main/MacG3_142fa5c3.rbf), kit MGLs $(echo $MGLS | tr '\n' ' ')-> MacG3_142fa5c3. Old ones in $B/." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_142fa5c3.rbf main/MiSTer_MacG3
grep -H rbf $MGLS
echo "$(date +%T) install done"
