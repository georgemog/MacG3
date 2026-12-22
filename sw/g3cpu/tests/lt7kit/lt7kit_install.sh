#!/bin/sh
# Launcher text install (docs/osd_menu.md §7.9): macg3_launch.sh f33d19cd -> ea1de161 (the three refusal texts name
# the OSD page "CD & HDD", not "Disks"; nothing else changed). User OK 2026-12-22 "Install on kit".
# Run on each board under board.lock, with any core but MacG3 loaded (no launcher run in flight):
#   flock -n /media/fat/macg3/board.lock sh /media/fat/macg3/lt7kit/lt7kit_install.sh
# Staged in lt7kit/: macg3_launch.sh. Core, firmware, MiSTer_MacG3 untouched. Restore: backup/lt7_20261222/.
set -e
M=/media/fat/macg3; cd $M; S=lt7kit; B=backup/lt7_20261222
NEW=ea1de161; OLD=f33d19cdd84215c20f7aaed12e504d94
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || { echo "MacG3 core loaded: load another core first"; exit 1; }
ps w | grep -v grep | grep -q "macg3_launch.sh" && { echo "a launcher run is in flight"; exit 1; }
[ "$(md $S/macg3_launch.sh | cut -c1-8)" = $NEW ] || { echo "staged macg3_launch.sh bad"; exit 1; }
[ "$(md main/macg3_launch.sh)" = $OLD ] || { echo "main/macg3_launch.sh not f33d19cd"; exit 1; }
mkdir -p $B; [ -f $B/macg3_launch.sh ] || cp -p main/macg3_launch.sh $B/macg3_launch.sh
[ "$(md $B/macg3_launch.sh)" = $OLD ] || { echo "backup bad"; exit 1; }
cp $S/macg3_launch.sh main/macg3_launch.sh.new
[ "$(md main/macg3_launch.sh.new | cut -c1-8)" = $NEW ] || { echo "copy bad"; exit 1; }
chmod +x main/macg3_launch.sh.new; mv main/macg3_launch.sh.new main/macg3_launch.sh
echo "$(date +%F): launcher refusal texts (OSD CD & HDD): main/macg3_launch.sh f33d19cd -> $NEW. Old one in $B/." >> backup/README.txt
sync
md5sum main/macg3_launch.sh
echo "$(date +%T) install done"
