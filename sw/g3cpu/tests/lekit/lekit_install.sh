#!/bin/sh
# Loose-ends kit install (docs/net_wget_stress.md "Loose ends", docs/osd_menu.md §7.8). User OK 2026-12-22
# "merge and install the loose ends" (main 80b0127). Run on each board under board.lock, any core but MacG3 loaded:
#   flock -n /media/fat/macg3/board.lock sh /media/fat/macg3/lekit/lekit_install.sh
# Replaces main/run_main.sh (LOWMEM, logs a missing lowmem instead of a silent missed FINDER mark) and main/macg3_net
# (sock drop count in the stats lines, --rcvbuf test option; box build, Linaro 6.5, static). Core, firmware,
# MiSTer_MacG3, launcher untouched. Restore: backup/lekit_20261222/* back into main/.
set -e
M=/media/fat/macg3; cd $M; S=lekit; B=backup/lekit_20261222
NR=8e9d7fd4883b110833cef3bd51217ba8; OR=929d223ea05d30b3c6c785d7fcf4e0ab
NN=b0a7191fb0d0784b31a7c36af51e2753; ON=b301dd39acd77276690ea441d7ba3941
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || { echo "MacG3 core loaded: load another core first"; exit 1; }
ps w | grep -v grep | grep -q "macg3_net\|run_main.sh" && { echo "macg3_net or run_main.sh running"; exit 1; }
[ "$(md $S/run_main.sh)" = $NR ] && [ "$(md $S/macg3_net)" = $NN ] || { echo "staged files bad"; exit 1; }
[ "$(md main/run_main.sh)" = $OR ] && [ "$(md main/macg3_net)" = $ON ] || { echo "main/ not at the expected old versions"; exit 1; }
mkdir -p $B; for f in run_main.sh macg3_net; do [ -f $B/$f ] || cp -p main/$f $B/$f; done
inst() { cp "$S/$1" "main/$1.new"; [ "$(md "main/$1.new")" = "$2" ] || { echo "copy bad $1"; exit 1; }; chmod +x "main/$1.new"; mv "main/$1.new" "main/$1"; }
inst run_main.sh $NR; inst macg3_net $NN
echo "$(date +%F): loose ends (main 80b0127): run_main.sh 929d223e -> 8e9d7fd4 (LOWMEM), macg3_net b301dd39 -> b0a7191f (sock drop). Old ones in $B/." >> backup/README.txt
sync
md5sum main/run_main.sh main/macg3_net
echo "$(date +%T) install done"
