#!/bin/sh
# ab.sh -- mmidle.so A/B on the seed-1 kit core (docs/osd_menu.md §7.3). One scripted kit boot per call, run under
# board.lock by the chain:  flock /media/fat/macg3/board.lock sh ab.sh ARM TAG
#   ARM K  stock Main_MiSTer + run_main.sh MMIDLE=20 (run_main restarts Main_MiSTer under mmidle.so, the kit default)
#       x  stock Main_MiSTer, no preload (a shimmed one is restarted stock first, core #1 stopped), MMIDLE=0
#       M  MiSTer_MacG3 is the Main (MiSTer.ini [MacG3] section present): scripted run, run_main skips MMIDLE itself
#       L  menu path: MGL pick (load_core ab_$OS.mgl), MiSTer_MacG3's launcher boots slot 0 (kit folder main/, MMIDLE=0);
#          ended with `macg3_launch.sh shutdown`. NOT under board.lock (the launcher session takes it)
# The folder holds a copy of the kit tools + run_main.sh 84391bb9 (KIT=this folder) and MGLs that load the kit core
# macg3/main/MacG3_ae1f670 (4a08388b) with a test image (IMGOVR), so the kit folder and kit disks are not touched.
# env: OS (922|86), IMG (test image), SECS (300), FINDEREND (15)
# -> res/TAG/: info.txt (FINDER2 = s after OF ok, 0.5 s lowmem poll; Main CPU % OF ok -> FINDER2), progress.txt, run_main.out
ARM=$1; TAG=$2; D=$(cd "$(dirname "$0")" && pwd); R=$D/res/$TAG; mkdir -p $R; cd $D || exit 1
OS=${OS:-922}; IMG=${IMG:-/media/usb0/games/MacG3/macos922_osd.img}
info() { echo "$(date +%T) $*" >> $R/info.txt; }
mainpid() { for p in $(pidof MiSTer MiSTer_MacG3); do echo $p; return; done; }
stopped() { [ "$(cat /tmp/CORENAME)" != MacG3 ] || ! ./g3core status | head -1 | grep -q RUNNING; }
inimacg3() { grep -qi '^\[MacG3\]' /media/fat/MiSTer.ini; }
info "$TAG arm $ARM OS $OS img $IMG ini_section $(inimacg3 && echo yes || echo no) main $(mainpid) $(tr '\0' ' ' < /proc/$(mainpid)/cmdline | cut -c1-90)"
case $ARM in
  K) inimacg3 && { info "INVALID: [MacG3] in MiSTer.ini"; exit 1; }; MM=20 ;;
  x) inimacg3 && { info "INVALID: [MacG3] in MiSTer.ini"; exit 1; }; MM=0
     P=$(mainpid); if tr '\0' '\n' < /proc/$P/environ | grep -q LD_PRELOAD; then
       stopped || { info "INVALID: core #1 running, cannot restart Main stock"; exit 1; }
       A=$(tr '\0' ' ' < /proc/$P/cmdline | cut -d' ' -f2-); kill $P; i=0
       while kill -0 $P 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done; kill -0 $P 2>/dev/null && kill -9 $P; sleep 0.5
       ( cd / && exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- && setsid /media/fat/MiSTer $A < /dev/null > /dev/console 2>&1 & ); sleep 3
       info "stock Main_MiSTer restarted (was shimmed): pid $(mainpid)"; fi ;;
  M|L) inimacg3 || { info "INVALID: no [MacG3] in MiSTer.ini"; exit 1; }; MM=0 ;;
  *) echo "usage: ab.sh K|x|M|L TAG"; exit 1 ;;
esac
PD=$D; KL=/media/fat/macg3/main
if [ $ARM = L ]; then   # the launcher session's run_main.sh runs in the kit folder; RM = a watcher of its session
  PD=$KL; rm -f $KL/progress.txt; echo "load_core /media/fat/macg3/osdfu/ab_$OS.mgl" > /dev/MiSTer_cmd
  i=0; until sh $KL/macg3_launch.sh status | grep -q "^session" || [ $i -ge 90 ]; do sleep 1; i=$((i+1)); done
  info "launcher: $(sh $KL/macg3_launch.sh status | cut -c1-40) after ${i}s; $(tail -1 $KL/logs/launch.log | cut -c21-160)"
  ( while sh $KL/macg3_launch.sh status | grep -q "^session"; do sleep 1; done ) & RM=$!
else
  rm -f progress.txt
  ( KIT=$D OS=$OS IMGOVR=$IMG MGL=ab_$OS.mgl MMIDLE=$MM SECS=${SECS:-300} FINDEREND=${FINDEREND:-15} sh run_main.sh ) > $R/run_main.out 2>&1 & RM=$!
fi
i=0; while ! grep -q "OF ok" $PD/progress.txt 2>/dev/null; do sleep 0.5; i=$((i+1)); [ $i -gt 1200 ] && break; kill -0 $RM 2>/dev/null || break; done
up() { cut -d' ' -f1 /proc/uptime; }
U0=$(up); MP=$(mainpid); read -r l < /proc/$MP/stat; set -- $l; C0=$((${14} + ${15})); read -r c < /proc/stat; S0=$c
info "OF ok, Main pid $MP $(tr '\0' ' ' < /proc/$MP/cmdline | cut -d' ' -f1) preload $(tr '\0' '\n' < /proc/$MP/environ | grep -c LD_PRELOAD)"
seen=; F2=
while kill -0 $RM 2>/dev/null; do
  sleep 0.5; L=$(./lowmem 2>/dev/null)
  echo "$L" | grep -q 'mbar=20' || seen=1
  if [ -n "$seen" ] && echo "$L" | grep -q 'app=Finder mbar=20'; then F2=$(echo "$(up) $U0" | awk '{printf "%.1f", $1 - $2}'); break; fi
  [ $(echo "$(up) $U0" | awk '{print int($1 - $2)}') -gt 400 ] && break
done
U1=$(up); { read -r l < /proc/$MP/stat; } 2>/dev/null; set -- $l; C1=$((${14} + ${15})); read -r c < /proc/stat
# CPU % of Main_MiSTer (utime+stime, 100 Hz ticks) and of the idle task over OF ok -> FINDER2
set -- $S0; I0=$5; T0=$(($2+$3+$4+$5+$6+$7+$8)); set -- $c; I1=$5; T1=$(($2+$3+$4+$5+$6+$7+$8))
CPU=$(echo "$C0 $C1 $U0 $U1" | awk '{printf "%.1f", ($2 - $1) / ($4 - $3)}'); IDLE=$(( (I1 - I0) * 100 / (T1 - T0 + 1) ))
info "FINDER2 ${F2:-none}s after OF ok; Main_MiSTer CPU ${CPU} %, Linux idle ${IDLE} %"
[ $ARM = L ] && { sleep ${FINDEREND:-15}; info "launcher shutdown: $(sh $KL/macg3_launch.sh shutdown)"; }
wait $RM
cp $PD/progress.txt $PD/disk.log $R/ 2>/dev/null
info "$(grep -o 'FINDER at [0-9]*s' $R/progress.txt | head -1); $(grep -E 'guest Shut Down|shutdown failed' $R/progress.txt | tail -1 | cut -c1-70)"
info "RESULT $TAG $ARM F2=${F2:-none} CPU=$CPU IDLE=$IDLE"
sync
