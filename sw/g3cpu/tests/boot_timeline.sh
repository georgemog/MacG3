#!/bin/sh
# Boot timeline on a board kit (docs/boards.md, disk922-speed 2026-11-29): run_main.sh plus the disk/CPU sampler
# (tools/dsamp.c: one line per second and one per block request) and Main_MiSTer screenshots every SHOT s.
# Files in the kit's dsk/ dir: dsamp (static ARM build of tools/dsamp.c), this script.
#   cd /media/fat/macg3/main && flock /media/fat/macg3/board.lock sh dsk/boot_timeline.sh TAG [SECS] [POLL_US]
# -> dsk/TAG/: d.sec, d.req (dsamp), progress.txt, tty/run logs, shots.txt (t from OF ok, screenshot name).
# env: OS (default 922), FW / G3X / DFA ... passed to run_main.sh, RMS (run_main script, default run_main.sh),
#      NOSAMP=1 (no dsamp: it costs ~5-7 % of the boot time, it shares core #0 with Main_MiSTer's disk service),
#      SHOT (default 30; 0 = none). dsamp starts at OF ok (the LW bridge must not be read during a core load).
cd /media/fat/macg3/main || exit 1
TAG=dsk/$1; S=${2:-620}; P=${3:-200}; SHOT=${SHOT:-30}; mkdir -p $TAG
OS=${OS:-922} SECS=$S sh ${RMS:-run_main.sh} > $TAG/run_main.out 2>&1 & RM=$!
i=0; while ! grep -q "OF ok" progress.txt 2>/dev/null || ! grep -q "seam" $TAG/run_main.out; do sleep 1; i=$((i+1)); [ $i -gt 200 ] && break; done
T0=$(date +%s); echo "dsamp start $T0 after ${i}s; $(head -1 progress.txt)" > $TAG/info.txt
[ -n "$NOSAMP" ] || { ./dsk/dsamp $TAG/d $S $P & DS=$!; }
D=/media/fat/screenshots/MacG3; : > $TAG/shots.txt
while kill -0 $RM 2>/dev/null; do
  if [ "$SHOT" != 0 ]; then sleep $SHOT; echo screenshot > /dev/MiSTer_cmd; sleep 2
    echo "$(( $(date +%s) - T0 )) $(ls -t $D | head -1)" >> $TAG/shots.txt
  else sleep 5; fi
done
cp progress.txt tty.1.log run.1.log $TAG/ 2>/dev/null
[ -n "$DS" ] && wait $DS
echo done >> $TAG/info.txt; sync
