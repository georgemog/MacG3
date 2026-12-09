#!/bin/sh
# disk-ddr phase 1 (2026-11-30): one kit boot with dsamp + Main_MiSTer CPU log + screenshots.
# run as: cd /media/fat/macg3/main && flock /media/fat/macg3/board.lock sh dd/m.sh TAG SECS   (env OS, RESTORE, SHOT)
# KIT=<dir> runs from another folder (its run_main.sh, MGL and dd/dsamp); DISK=ddr etc. pass through to run_main.sh.
# -> dd/TAG/: d.req d.sec (dsamp), cpu.txt (t, MiSTer utime stime, cpu line, usbrd = USB disk sectors read, g3disk utime stime when running), shots.txt, progress.txt, run_main.out
shot() {   # Main_MiSTer screenshot into dir $1; prints the new PNG's name once it is complete, or "none" after ~20 s.
  # Waits for a file newer than the one before the request and for its size to settle: a 1152x870 OS X desktop PNG
  # takes > 4 s to write, and `ls -t | head -1` after a fixed sleep picked the previous (stale) shot (2026-12-09).
  so=$(ls -t "$1" 2>/dev/null | head -1); echo screenshot > /dev/MiSTer_cmd; si=0
  while [ $si -lt 100 ]; do sf=$(ls -t "$1" 2>/dev/null | head -1)
    if [ -n "$sf" ] && [ "$sf" != "$so" ]; then sa=; sj=0
      while [ $sj -lt 20 ]; do sz=$(wc -c < "$1/$sf"); [ "$sz" = "$sa" ] && [ "$sz" -gt 0 ] && { echo "$sf"; return 0; }
        sa=$sz; sleep 1; sj=$((sj+1)); done; echo "$sf?"; return 1; fi   # done = same size 1 s apart
    sleep 0.2; si=$((si+1)); done; echo none; return 1; }
KIT=${KIT:-/media/fat/macg3/main}; export KIT; cd $KIT || exit 1
T=dd/$1; S=${2:-600}; SHOT=${SHOT:-15}; mkdir -p $T
[ "$(cat /tmp/CORENAME)" = MENU ] && { echo load_core $KIT/macg3_main_${OS:-922}.mgl > /dev/MiSTer_cmd; sleep 15; }
OS=${OS:-922} SECS=$S sh run_main.sh > $T/run_main.out 2>&1 & RM=$!
i=0; while ! grep -q "seam" $T/run_main.out; do sleep 1; i=$((i+1)); [ $i -gt 1500 ] && break; kill -0 $RM 2>/dev/null || break; done
sleep 3; while ! grep -q "OF ok" progress.txt 2>/dev/null; do sleep 1; i=$((i+1)); [ $i -gt 1700 ] && break; kill -0 $RM 2>/dev/null || break; done
T0=$(date +%s); echo "start $T0 after ${i}s; $(head -2 progress.txt | tr '\n' ' ')" > $T/info.txt
./dd/dsamp $T/d $S 200 & DS=$!
D=/media/fat/screenshots/MacG3; : > $T/shots.txt; : > $T/cpu.txt; n=0
MP=$(pidof MiSTer); DV=$(df /media/usb0 | tail -1 | sed 's#/dev/\([a-z]*\).*#\1#')
while kill -0 $RM 2>/dev/null && [ $n -lt 2000 ]; do
  { read -r l < /proc/$MP/stat; } 2>/dev/null; set -- $l; mu="${14} ${15}"
  read -r c < /proc/stat
  gu=; GP=$(pidof g3disk | cut -d' ' -f1); [ -n "$GP" ] && { { read -r l < /proc/$GP/stat; } 2>/dev/null; set -- $l; gu=" g3disk ${14} ${15}"; }
  echo "$(( $(date +%s) - T0 )) $mu $c usbrd $(grep " $DV " /proc/diskstats | awk '{print $6}')$gu" >> $T/cpu.txt
  if [ $((n % (SHOT / 5))) = 0 ]; then ts=$(( $(date +%s) - T0 )); echo "$ts $(shot $D)" >> $T/shots.txt   # t = when asked
    w=$(( 5 - ($(date +%s) - T0 - ts) )); [ $w -gt 0 ] && sleep $w; else sleep 5; fi
  n=$((n+1))
done
wait $RM
cp progress.txt tty.1.log run.1.log disk.log disk.req $T/ 2>/dev/null
wait $DS
echo done >> $T/info.txt; sync
