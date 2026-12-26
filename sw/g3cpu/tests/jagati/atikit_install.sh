#!/bin/sh
# Jaguar ATIRagePro kit install (docs/jaguar.md "Kit integration"). User OK 2026-12-26 "Do the ship it tasks".
# Core 142fa5c3 -> 04089f83 (rtl/ragepro.v CONFIG_CNTL[13:4] = BAR0 address, seed 9, setup +0.221 ns) and
# main/nvram_osx.bin dba56f03 -> 250627b1 (atibar2.py: bootr sets BAR2 0x83000000 + assigned-addresses BAR0/BAR2).
# MiSTer_MacG3 (eb585b04), firmware, launcher, run_main.sh untouched.
# Run on each board under board.lock, with any core but MacG3 loaded:
#   flock -n /media/fat/macg3/board.lock sh /media/fat/macg3/jagati/atikit_install.sh
# Staged: jagati/MacG3_04089f83.rbf, jagati/nvram_osx_ati.bin.
# Restore (another core loaded): backup/jagati_20261226/MacG3_142fa5c3.rbf -> _Computer/MacG3.rbf,
#   nvram_osx.bin -> main/, mgl/* -> main/.
set -e
M=/media/fat/macg3; cd $M; S=jagati/MacG3_04089f83.rbf; NV=jagati/nvram_osx_ati.bin; B=backup/jagati_20261226
NEWC=04089f83c5a8b06e1d85f9796a29df6d; OLDC=142fa5c39b2775322abb10c1ee6a2a96
NEWN=250627b17033e9ac955382c74c9b7d60; OLDN=dba56f03a4eee5c42f22303fc7e3d1fa
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || { echo "MacG3 core loaded: load another core first"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md $S)" = $NEWC ] || { echo "staged rbf bad"; exit 1; }
[ "$(md $NV)" = $NEWN ] || { echo "staged nvram bad"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf)" = $OLDC ] || { echo "_Computer rbf not 142fa5c3"; exit 1; }
[ "$(md main/nvram_osx.bin)" = $OLDN ] || { echo "main/nvram_osx.bin not dba56f03"; exit 1; }
MGLS=$(grep -l 'macg3/main/MacG3_142fa5c3' main/*.mgl) || { echo "no kit MGL on MacG3_142fa5c3"; exit 1; }
mkdir -p $B/mgl
[ -f $B/MacG3_142fa5c3.rbf ] || cp /media/fat/_Computer/MacG3.rbf $B/MacG3_142fa5c3.rbf
[ "$(md $B/MacG3_142fa5c3.rbf)" = $OLDC ] || { echo "rbf backup bad"; exit 1; }
[ -f $B/nvram_osx.bin ] || cp main/nvram_osx.bin $B/nvram_osx.bin
[ "$(md $B/nvram_osx.bin)" = $OLDN ] || { echo "nvram backup bad"; exit 1; }
cp $MGLS $B/mgl/
inst() { cp "$1" "$2.new"; [ "$(md "$2.new")" = "$3" ] || { echo "copy bad $2"; exit 1; }; mv "$2.new" "$2"; }
inst $S main/MacG3_04089f83.rbf $NEWC
inst $S /media/fat/_Computer/MacG3.rbf $NEWC
inst $NV main/nvram_osx.bin $NEWN
for f in $MGLS; do sed -i 's#macg3/main/MacG3_142fa5c3#macg3/main/MacG3_04089f83#' $f; done
echo "$(date +%F): Jaguar ATI kit: _Computer/MacG3.rbf 142fa5c3 -> 04089f83 (CONFIG_CNTL = BAR0, also main/MacG3_04089f83.rbf), main/nvram_osx.bin dba56f03 -> 250627b1 (atibar2 BAR2 patch), kit MGLs $(echo $MGLS | tr '\n' ' ')-> MacG3_04089f83. Old ones in $B/." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_04089f83.rbf main/nvram_osx.bin main/MiSTer_MacG3
grep -H rbf $MGLS
echo "$(date +%T) install done"
