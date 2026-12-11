#!/bin/sh
# drive.sh NAME : from the Mac, after ati_job.sh NAME has booted the guest to the Finder on MiSTer2 (640x480):
# close the CD window, Speedometer 4.02 x3 (Run All Tests), Quit (don't save), Apple System Profiler > Extensions
# (sorted by name, two scroll positions), Quit, Special > Shut Down. RUNS=n (default 3); NOASP=1 skips ASP. Screenshots in $OUT (default ~/Development/ati86/shots).
H=root@192.168.1.98; N=$1; S=$(dirname $0)/../speedo; O=${OUT:-$HOME/Development/ati86/shots}; M="python3 $S/mm.py --host $H --os 86"
until ssh -o BatchMode=yes $H 'grep -q "FINDER at" /media/fat/macg3/main/progress.txt && grep -q "boot 1: bye" /media/fat/macg3/main/progress.txt'; do sleep 5; done
sleep 15; $S/shot.sh $H $O/${N}_finder.png
$S/gk.sh $H c:w s:1 t:speedometer c:o s:10; $M click 320 200; sleep 3; $M click 375 290; sleep 3
for r in $(seq ${RUNS:-3}); do $S/run1.sh $H $O ${N}_r$r; done
$S/gk.sh $H c:q s:2; $M click 263 215; sleep 3
[ "$NOASP" = 1 ] && { $M special shutdown; exit 0; }   # kit disk: no Apple System Profiler
$M menu 20 50; sleep 15; $M click 380 62; sleep 8; $M click 100 80; sleep 4; $S/shot.sh $H $O/${N}_ext1.png
# scroll the list with its down arrow (window not zoomed: scroll bar at x 566; 28 items, 10 rows visible)
for i in 1 2 3 4 5 6 7 8 9; do $M click 566 263 >/dev/null; done; $S/shot.sh $H $O/${N}_ext2.png
for i in 1 2 3 4 5 6 7 8 9; do $M click 566 263 >/dev/null; done; $S/shot.sh $H $O/${N}_ext3.png
$S/gk.sh $H c:q s:3; $M special shutdown
