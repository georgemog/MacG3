#!/bin/sh
# Mac OS 8/9 from IDE 0 launcher install (docs/osd_menu.md §1, §7.8). User OK 2026-12-21 "Merge and install"
# (main 219bbc2). Run on each board under board.lock, with any core but MacG3 loaded:
#   flock -n /media/fat/macg3/board.lock sh /media/fat/macg3/ide86kit/ide86kit_install.sh
# Replaces main/macg3_launch.sh, main/run_main.sh, main/g3ossniff.py; core, firmware, MiSTer_MacG3 untouched.
# Staged in ide86kit/: the three new files. Restore: backup/ide86launch_20261221/* back into main/.
set -e
M=/media/fat/macg3; cd $M; S=ide86kit; B=backup/ide86launch_20261221
NL=f33d19cdd84215c20f7aaed12e504d94; OL=6c8cd433c33a3c4eb9921a0e72f25884
NR=929d223ea05d30b3c6c785d7fcf4e0ab; OR=2adc675a6b47e939efa2041b4215f55f
NS=4deb77f00fd10c36fdb30b0a9174bc80; OS=9ab689079d882d2d7c2f221840452ae9
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || { echo "MacG3 core loaded: load another core first"; exit 1; }
[ "$(md $S/macg3_launch.sh)" = $NL ] && [ "$(md $S/run_main.sh)" = $NR ] && [ "$(md $S/g3ossniff.py)" = $NS ] || { echo "staged files bad"; exit 1; }
[ "$(md main/macg3_launch.sh)" = $OL ] && [ "$(md main/run_main.sh)" = $OR ] && [ "$(md main/g3ossniff.py)" = $OS ] || { echo "main/ not at the expected old versions"; exit 1; }
mkdir -p $B; for f in macg3_launch.sh run_main.sh g3ossniff.py; do [ -f $B/$f ] || cp -p main/$f $B/$f; done
inst() { cp "$S/$1" "main/$1.new"; [ "$(md "main/$1.new")" = "$2" ] || { echo "copy bad $1"; exit 1; }; chmod +x "main/$1.new"; mv "main/$1.new" "main/$1"; }
inst macg3_launch.sh $NL; inst run_main.sh $NR; inst g3ossniff.py $NS
echo "$(date +%F): 8/9 from IDE 0 launcher (main 219bbc2): macg3_launch.sh 6c8cd433 -> f33d19cd, run_main.sh 2adc675a -> 929d223e, g3ossniff.py 9ab68907 -> 4deb77f0. Old ones in $B/." >> backup/README.txt
sync
md5sum main/macg3_launch.sh main/run_main.sh main/g3ossniff.py
echo "$(date +%T) install done"
