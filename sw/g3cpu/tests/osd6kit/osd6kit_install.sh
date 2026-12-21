#!/bin/sh
# OSD patch 0006 install (docs/osd_menu.md §7.9): MiSTer_MacG3 1e1a00de -> a53dd9fd (IDE 0 label, Mac OS line runs
# the launcher's disk check, refused boot shown). User OK 2026-12-21 "merge and install ut4 and osd 6" (main 44bb341).
# Run on each board under board.lock, with any core but MacG3 loaded (MiSTer_MacG3 must not be the running Main):
#   flock -n /media/fat/macg3/board.lock sh /media/fat/macg3/osd6kit/osd6kit_install.sh
# Staged in osd6kit/: MiSTer_MacG3. Core, firmware, launcher untouched. Restore: backup/osd6_20261221/MiSTer_MacG3.
set -e
M=/media/fat/macg3; cd $M; S=osd6kit; B=backup/osd6_20261221
NEW=a53dd9fd; OLD=1e1a00de623422137b44b62a6283ae9a
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || { echo "MacG3 core loaded: load another core first"; exit 1; }
ps w | grep -v grep | grep -q "MiSTer_MacG3" && { echo "MiSTer_MacG3 is running: load another core first"; exit 1; }
[ "$(md $S/MiSTer_MacG3 | cut -c1-8)" = $NEW ] || { echo "staged MiSTer_MacG3 bad"; exit 1; }
[ "$(md main/MiSTer_MacG3)" = $OLD ] || { echo "main/MiSTer_MacG3 not 1e1a00de"; exit 1; }
mkdir -p $B; [ -f $B/MiSTer_MacG3 ] || cp -p main/MiSTer_MacG3 $B/MiSTer_MacG3
[ "$(md $B/MiSTer_MacG3)" = $OLD ] || { echo "backup bad"; exit 1; }
cp $S/MiSTer_MacG3 main/MiSTer_MacG3.new
[ "$(md main/MiSTer_MacG3.new | cut -c1-8)" = $NEW ] || { echo "copy bad"; exit 1; }
chmod +x main/MiSTer_MacG3.new; mv main/MiSTer_MacG3.new main/MiSTer_MacG3
echo "$(date +%F): OSD patch 0006 (main 44bb341): main/MiSTer_MacG3 1e1a00de -> $NEW. Old one in $B/." >> backup/README.txt
sync
md5sum main/MiSTer_MacG3
echo "$(date +%T) install done"
