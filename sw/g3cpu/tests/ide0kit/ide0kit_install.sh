#!/bin/sh
# IDE 0 label kit install (docs/osd_menu.md §7.11). User OK 2026-12-23 "Install on kit".
# Core 47b41a0f -> 26b23114 (CONF_STR IDE 0 text 'IDE 0   (X / 8/9 ATA drv)', fitter seed 9; RTL otherwise the same)
# and MiSTer_MacG3 8919314f -> eb585b04 (patch 0008: the same label; kit cores up to 47b41a0f still rewritten).
# Run on each board under board.lock, with any core but MacG3 loaded (MiSTer_MacG3 must not be the running Main):
#   flock -n /media/fat/macg3/board.lock sh /media/fat/macg3/ide0kit/ide0kit_install.sh
# Staged in ide0kit/: MacG3_26b23114.rbf, MiSTer_MacG3. Firmware, launcher, run_main.sh untouched.
# Restore (another core loaded): backup/ide0_20261223/MacG3_47b41a0f.rbf -> _Computer/MacG3.rbf,
# backup/ide0_20261223/MiSTer_MacG3 -> main/, mgl/* -> main/.
set -e
M=/media/fat/macg3; cd $M; S=ide0kit; B=backup/ide0_20261223
NEWC=26b2311477646a2ff6e4b12ad2f58cee; OLDC=47b41a0f28001a63c7becd3f9b6c3ada
NEWM=eb585b049dfeeaae7cd0ca2f2bb502b6; OLDM=8919314f2543c42494f7b714c8a25b51
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || { echo "MacG3 core loaded: load another core first"; exit 1; }
ps w | grep -v grep | grep -q "MiSTer_Mac[G]3" && { echo "MacG3 Main is running: load another core first"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md $S/MacG3_26b23114.rbf)" = $NEWC ] || { echo "staged rbf bad"; exit 1; }
[ "$(md $S/MiSTer_MacG3)" = $NEWM ] || { echo "staged MiSTer_MacG3 bad"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLDC ] || { echo "_Computer rbf not 47b41a0f"; exit 1; }
[ "$(md main/MiSTer_MacG3)" = $OLDM ] || { echo "main/MiSTer_MacG3 not 8919314f"; exit 1; }
MGLS=$(grep -l 'macg3/main/MacG3_47b41a0f' main/*.mgl) || { echo "no kit MGL on MacG3_47b41a0f"; exit 1; }
mkdir -p $B/mgl
[ -f $B/MacG3_47b41a0f.rbf ] || cp /media/fat/_Computer/MacG3.rbf $B/MacG3_47b41a0f.rbf
[ -f $B/MiSTer_MacG3 ] || cp -p main/MiSTer_MacG3 $B/MiSTer_MacG3
[ "$(md $B/MacG3_47b41a0f.rbf)" = $OLDC ] || { echo "rbf backup bad"; exit 1; }
[ "$(md $B/MiSTer_MacG3)" = $OLDM ] || { echo "MiSTer_MacG3 backup bad"; exit 1; }
cp $MGLS $B/mgl/
inst() { cp "$1" "$2.new"; [ "$(md "$2.new")" = "$3" ] || { echo "copy bad $2"; exit 1; }; mv "$2.new" "$2"; }
inst $S/MacG3_26b23114.rbf main/MacG3_26b23114.rbf $NEWC
inst $S/MacG3_26b23114.rbf /media/fat/_Computer/MacG3.rbf $NEWC
cp $S/MiSTer_MacG3 main/MiSTer_MacG3.new; chmod +x main/MiSTer_MacG3.new
[ "$(md main/MiSTer_MacG3.new)" = $NEWM ] || { echo "copy bad MiSTer_MacG3"; exit 1; }
mv main/MiSTer_MacG3.new main/MiSTer_MacG3
for f in $MGLS; do sed -i 's#macg3/main/MacG3_47b41a0f#macg3/main/MacG3_26b23114#' $f; done
echo "$(date +%F): IDE 0 label kit: _Computer/MacG3.rbf 47b41a0f -> 26b23114 (CONF_STR IDE 0 text, seed 9, also main/MacG3_26b23114.rbf), main/MiSTer_MacG3 8919314f -> eb585b04 (patch 0008), kit MGLs $(echo $MGLS | tr '\n' ' ')-> MacG3_26b23114. Old ones in $B/." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_26b23114.rbf main/MiSTer_MacG3
grep -H rbf $MGLS
echo "$(date +%T) install done"
