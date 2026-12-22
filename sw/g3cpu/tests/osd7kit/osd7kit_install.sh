#!/bin/sh
# OSD patch 0007 install (docs/osd_menu.md §7.9): MiSTer_MacG3 a53dd9fd -> 8919314f (refused-boot watch compares a
# snapshot of state/last_error, not time(): a backward clock step no longer hides the No boot message).
# User OK 2026-12-22 "Install on kit".
# Run on each board under board.lock, with any core but MacG3 loaded (MiSTer_MacG3 must not be the running Main):
#   flock -n /media/fat/macg3/board.lock sh /media/fat/macg3/osd7kit/osd7kit_install.sh
# Staged in osd7kit/: MiSTer_MacG3. Core, firmware, launcher untouched. Restore: backup/osd7_20261222/MiSTer_MacG3.
set -e
M=/media/fat/macg3; cd $M; S=osd7kit; B=backup/osd7_20261222
NEW=8919314f; OLD=a53dd9fd2a7f1a2d1ed6da1cedd1e539
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || { echo "MacG3 core loaded: load another core first"; exit 1; }
ps w | grep -v grep | grep -q "MiSTer_MacG3" && { echo "MiSTer_MacG3 is running: load another core first"; exit 1; }
[ "$(md $S/MiSTer_MacG3 | cut -c1-8)" = $NEW ] || { echo "staged MiSTer_MacG3 bad"; exit 1; }
[ "$(md main/MiSTer_MacG3)" = $OLD ] || { echo "main/MiSTer_MacG3 not a53dd9fd"; exit 1; }
mkdir -p $B; [ -f $B/MiSTer_MacG3 ] || cp -p main/MiSTer_MacG3 $B/MiSTer_MacG3
[ "$(md $B/MiSTer_MacG3)" = $OLD ] || { echo "backup bad"; exit 1; }
cp $S/MiSTer_MacG3 main/MiSTer_MacG3.new
[ "$(md main/MiSTer_MacG3.new | cut -c1-8)" = $NEW ] || { echo "copy bad"; exit 1; }
chmod +x main/MiSTer_MacG3.new; mv main/MiSTer_MacG3.new main/MiSTer_MacG3
echo "$(date +%F): OSD patch 0007: main/MiSTer_MacG3 a53dd9fd -> $NEW. Old one in $B/." >> backup/README.txt
sync
md5sum main/MiSTer_MacG3
echo "$(date +%T) install done"
