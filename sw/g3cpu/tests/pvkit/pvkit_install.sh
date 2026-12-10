#!/bin/sh
# OS X PVR default kit install (docs/osx_boot_timing.md). User OK 2026-12-09 "Merge and install".
# Run on each board under board.lock:  flock /media/fat/macg3/board.lock sh /media/fat/macg3/pvkit/pvkit_install.sh
# Installs run_main.sh 38a0e53f (main b4ff955: OS=osx runs g3core --pvr 0x00080202, a 750; PVR= keeps the 7400)
# replacing 6b16019b. Core, firmware, g3core, MGLs untouched.
# Restore: backup/pvkit_20261209/run_main.sh -> main/run_main.sh.
set -e
M=/media/fat/macg3; cd $M; S=pvkit; B=backup/pvkit_20261209
NEW=38a0e53fc9f2785d3d62488b349b345c; OLD=6b16019b0a6ff512e5385a8c7e6f4a99
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(md $S/run_main.sh)" = $NEW ] || { echo "staged run_main bad"; exit 1; }
[ -e /tmp/macg3_guest ] && { echo "guest state present (a run is active)"; exit 1; }
[ "$(md main/run_main.sh)" = $OLD ] || { echo "main/run_main.sh not 6b16019b"; exit 1; }
mkdir -p $B
[ -f $B/run_main.sh ] || cp main/run_main.sh $B/run_main.sh
[ "$(md $B/run_main.sh)" = $OLD ] || { echo "backup bad"; exit 1; }
cp $S/run_main.sh main/run_main.sh.new
[ "$(md main/run_main.sh.new)" = $NEW ] || { echo "copy bad"; exit 1; }
mv main/run_main.sh.new main/run_main.sh; chmod +x main/run_main.sh
echo "$(date +%F): OS X PVR default (main b4ff955): run_main.sh 6b16019b -> 38a0e53f. Old one in $B/." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/run_main.sh main/g3core main/jitrom.bin
echo "$(date +%T) install done"
