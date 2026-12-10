#!/bin/sh
# Undo osdkit_install.sh (docs/osd_menu.md): core d0867093, run_main.sh 38a0e53f, macg3_net 309c5587 and the kit MGLs
# back from backup/osdkit_20261210/, the [MacG3] section out of MiSTer.ini, MiSTer_MacG3 / macg3_launch.sh / osdkey.py
# removed. Run under board.lock with another core loaded under the stock Main_MiSTer, no Mac OS running:
#   flock /media/fat/macg3/board.lock sh /media/fat/macg3/osdkit/osdkit_undo.sh
set -e
M=/media/fat/macg3; cd $M; B=backup/osdkit_20261210; INI=/media/fat/MiSTer.ini; OLD=d0867093
md() { md5sum < "$1" | cut -c1-32; }
ps w | grep -v grep | grep -q "MiSTer_MacG3" && { echo "MiSTer_MacG3 is running: load another core first"; exit 1; }
ps w | grep -v grep | grep -q "run_main.sh" && { echo "run_main.sh running"; exit 1; }
[ "$(md $B/MacG3_$OLD.rbf | cut -c1-8)" = $OLD ] || { echo "no rbf backup"; exit 1; }
for f in run_main.sh macg3_net MiSTer.ini; do [ -f $B/$f ] || { echo "no backup $f"; exit 1; }; done
# MiSTer.ini: drop only the [MacG3] section this kit added (the lines may have been edited since: keep the rest)
awk 'BEGIN{s=0} /^\[/{s=(tolower($0)=="[macg3]")} !s' $INI | sed -e '$!b' -e '/^$/d' > $INI.new
[ -s $INI.new ] || { echo "MiSTer.ini would be empty"; exit 1; }
cmp -s $INI.new $B/MiSTer.ini || [ "$(cat $INI.new)" != "$(cat $B/MiSTer.ini)" ] || cp $B/MiSTer.ini $INI.new   # unchanged since: byte-exact backup
mv $INI.new $INI
cp $B/MacG3_$OLD.rbf /media/fat/_Computer/MacG3.rbf.new && mv /media/fat/_Computer/MacG3.rbf.new /media/fat/_Computer/MacG3.rbf
cp $B/mgl/macg3_*.mgl main/
cp $B/run_main.sh main/run_main.sh; cp $B/macg3_net main/macg3_net; chmod +x main/run_main.sh main/macg3_net
rm -f main/MiSTer_MacG3 main/macg3_launch.sh main/osdkey.py main/MacG3_ae1f670.rbf
echo "$(date +%F): OSD/menu boot kit undone: _Computer/MacG3.rbf -> $OLD, run_main.sh / macg3_net / MGLs from $B, [MacG3] section removed from MiSTer.ini." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/run_main.sh main/macg3_net; grep -h rbf main/macg3_*.mgl | sort -u
grep -ci '^\[MacG3\]' $INI || true
echo "$(date +%T) undo done"
