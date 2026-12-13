#!/bin/sh
# OSD tidy-up + core runnable from the MiSTer menu: kit install (docs/osd_menu.md). NOT RUN until the user's OK.
# Run on each board under board.lock, with any core loaded under the STOCK Main_MiSTer (/media/fat/MiSTer), no Mac OS
# running:   flock /media/fat/macg3/board.lock sh /media/fat/macg3/osdkit/osdkit_install.sh
# Installs core 4a08388b (RTL ae1f670, seed 1: OSD v3.12, seam 0x0003000C) replacing d0867093 (also as
# main/MacG3_ae1f670.rbf, kit MGLs repointed), MiSTer_MacG3 (Main_MiSTer Release 20261203 + sw/main_mister/000[1-3]),
# macg3_launch.sh, run_main.sh (MGL=- launcher mode, NETIF, SECS on uptime, RTCSET), macg3_net (NETIF / tap, Apple-OUI
# guest MAC), osdkey.py, and adds to /media/fat/MiSTer.ini (this core only):
#   [MacG3]
#   main=macg3/main/MiSTer_MacG3
# Untouched: jitrom.bin, g3core, g3disk, g3mem.ko, lowmem, mmidle.so, NVRAM templates, MacG3.txt, config/MacG3.*.
# Staged in osdkit/: MacG3_osd.rbf, MiSTer_MacG3, macg3_launch.sh, run_main.sh, macg3_net, osdkey.py (+ this, undo).
# Undo: flock /media/fat/macg3/board.lock sh /media/fat/macg3/osdkit/osdkit_undo.sh (same preconditions).
set -e
M=/media/fat/macg3; cd $M; S=osdkit; B=backup/osdkit_20261210; INI=/media/fat/MiSTer.ini
NEW=4a08388bbb95abda1f37d7a18f6849c4; OLD=d0867093
NMM=5a07b76997d989da871f18c554bc16f0; NLA=e135f1979d0d0e4d2746eef356fe1297; NRUN=b25ab91a06ab1bd8dd967d27a3132af8
NNET=b301dd39acd77276690ea441d7ba3941; NKEY=d84d76b77b922f01788a580e0abef490
md() { md5sum < "$1" | cut -c1-32; }
echo "$(date +%T) got lock on $(hostname)"
for f in MacG3_osd.rbf:$NEW MiSTer_MacG3:$NMM macg3_launch.sh:$NLA run_main.sh:$NRUN macg3_net:$NNET osdkey.py:$NKEY; do
  [ "$(md $S/${f%%:*})" = ${f#*:} ] || { echo "staged ${f%%:*} bad"; exit 1; }
done
# MiSTer_MacG3 must not be the running Main (it re-executes its own file at each core load: replacing it under itself
# ends in a cold reboot, docs/osd_menu.md §4); a MacG3 session must not be running
ps w | grep -v grep | grep -q "MiSTer_MacG3" && { echo "MiSTer_MacG3 is running: load another core first"; exit 1; }
ps w | grep -v grep | grep -q "/media/fat/MiSTer " || { echo "stock Main_MiSTer not running"; exit 1; }
ps w | grep -v grep | grep -q "run_main.sh" && { echo "run_main.sh running"; exit 1; }
if [ "$(cat /tmp/CORENAME)" = MacG3 ]; then
  main/g3core status | head -1 | grep -q STOPPED || { echo "core #1 not STOPPED"; exit 1; }
fi
[ -e /tmp/macg3_guest ] && { echo "guest state present"; exit 1; }
[ "$(md /media/fat/_Computer/MacG3.rbf | cut -c1-8)" = $OLD ] || { echo "_Computer rbf not $OLD"; exit 1; }
grep -q 'macg3/main/MacG3_be35ffd' main/macg3_main_*.mgl || { echo "kit MGLs not on MacG3_be35ffd"; exit 1; }
grep -qi '^\[MacG3\]' $INI && { echo "$INI already has a [MacG3] section: remove it first"; exit 1; }
mkdir -p $B/mgl
[ -f $B/MacG3_$OLD.rbf ] || cp /media/fat/_Computer/MacG3.rbf $B/MacG3_$OLD.rbf
[ "$(md $B/MacG3_$OLD.rbf | cut -c1-8)" = $OLD ] || { echo "rbf backup bad"; exit 1; }
for f in run_main.sh macg3_net; do [ -f $B/$f ] || cp main/$f $B/$f; cmp -s $B/$f main/$f || { echo "backup $f differs"; exit 1; }; done
[ -f $B/MiSTer.ini ] || cp $INI $B/MiSTer.ini
cp main/macg3_*.mgl $B/mgl/
inst() { cp "$1" "$2.new"; [ "$(md "$2.new")" = "$3" ] || { echo "copy bad $2"; exit 1; }; mv "$2.new" "$2"; }
inst $S/MacG3_osd.rbf main/MacG3_ae1f670.rbf $NEW
inst $S/MacG3_osd.rbf /media/fat/_Computer/MacG3.rbf $NEW
for f in main/macg3_*.mgl; do sed -i 's#macg3/main/MacG3_be35ffd#macg3/main/MacG3_ae1f670#' $f; done
inst $S/MiSTer_MacG3 main/MiSTer_MacG3 $NMM
inst $S/macg3_launch.sh main/macg3_launch.sh $NLA
inst $S/run_main.sh main/run_main.sh $NRUN
inst $S/macg3_net main/macg3_net $NNET
inst $S/osdkey.py main/osdkey.py $NKEY
chmod +x main/MiSTer_MacG3 main/macg3_launch.sh main/run_main.sh main/macg3_net
# MiSTer.ini: the section last (a file that does not end in a newline gets one first)
cp $INI $INI.new; [ -z "$(tail -c1 $INI.new)" ] || echo >> $INI.new
# images on a USB drive: Main_MiSTer must wait for its mount after the MacG3.txt reboot (UT-1, osd_menu.md s4);
# only when one is mounted now: with no drive plugged in, waitmount would wait for ever
WM=; grep -q ' /media/usb0 ' /proc/mounts && WM='waitmount=/media/usb0\n'
printf "\n[MacG3]\nmain=macg3/main/MiSTer_MacG3\n$WM" >> $INI.new; mv $INI.new $INI
echo "$(date +%F): OSD/menu boot kit (branch osd-menu-finish): _Computer/MacG3.rbf $OLD -> 4a08388b (RTL ae1f670, seed 1, also main/MacG3_ae1f670.rbf), kit MGLs -> MacG3_ae1f670, run_main.sh 38a0e53f -> $(echo $NRUN | cut -c1-8), macg3_net 309c5587 -> b301dd39, new main/MiSTer_MacG3 + macg3_launch.sh + osdkey.py, MiSTer.ini [MacG3] main=macg3/main/MiSTer_MacG3. Old ones in $B/." >> backup/README.txt
sync
md5sum /media/fat/_Computer/MacG3.rbf main/MacG3_ae1f670.rbf main/MiSTer_MacG3 main/macg3_launch.sh main/run_main.sh main/macg3_net main/jitrom.bin
grep -h rbf main/macg3_*.mgl | sort -u; tail -3 $INI
echo "$(date +%T) install done: pick Computer -> MacG3 (or a kit MGL) to boot Mac OS from the OSD"
