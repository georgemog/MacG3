#!/bin/sh
# Main_MiSTer busy-loop A/B (docs/main_mister.md): one kit boot (run_main.sh) with Main_MiSTer treated per MODE
# from "OF ok" until the Finder (or WIN s), Main_MiSTer always left running (SIGCONT) at the end / on exit.
# run on the board:  cd /media/fat/macg3/mm && flock /media/fat/macg3/board.lock sh mmab.sh TAG MODE
# Finder: run_main's "FINDER at" (s after boot start, 5 s ticks) and FINDER2 (s after OF ok as seen here, 0.5 s).
#   MODE  a          stock (control)
#         stop       SIGSTOP Main_MiSTer (core #0 idle apart from g3disk/macg3_net/run_main.sh)
#         thr<R>_<S> mmprobe throttle: R ms running, S ms stopped
#         nice       renice Main_MiSTer to 19 (nothing else runnable: expected no change)
#         ld<load>   SIGSTOP Main_MiSTer + `mmprobe load <load>` on core #0 (alu, gpi, sys, mem<KB>)
#         l2<m0>_<m1> PL310 lockdown by master: CPU0 (Linux) D+I lockdown = m0, CPU1 (guest) = m1 (a set bit = the
#                    master does not allocate in that way; hits still work); all 0 again at the end / on exit
#         idle<ms> Main_MiSTer restarted (core #1 stopped) with LD_PRELOAD=mmidle.so MMIDLE_MS=<ms> before the run,
#                    restarted stock (same args, no preload) after it (core #1 stopped again); the core-load re-exec
#                    inside run_main.sh keeps the preload
#         Modes combine with '+', e.g. l2fe_00+thr10_40.
# SHOT=<s>: a Main_MiSTer screenshot every <s> s after "OF ok" (multiple of 5), listed in res/TAG/shots.txt
#         ("t file"; OS X menu bar/Dock with tools/osx_mbdock.py after copying them as tNNNN.png).
# SHIM=<file in mm/> for idle modes (default mmidle.so).
# env: OS (922), SECS (run_main watch time, default 260), WIN (max window, 400 s), KIT (run_main.sh kit, main)
# -> res/TAG/: progress.txt run_main.out cpu.txt (t, MiSTer utime stime, /proc/stat cpu line) info.txt
TAG=$1; MODE=${2:-a}; OS=${OS:-922}; SECS=${SECS:-260}; WIN=${WIN:-400}; KIT=${KIT:-/media/fat/macg3/main}
MM=/media/fat/macg3/mm; R=$MM/res/$TAG; mkdir -p $R; cd $MM || exit 1
[ "$(cat /tmp/CORENAME)" = MENU ] && { echo load_core $KIT/macg3_main_$OS.mgl > /dev/MiSTer_cmd; sleep 15; }
MP=$(pidof MiSTer); [ -n "$MP" ] || { echo "no MiSTer process"; exit 1; }
STOCKCMD=$(tr '\0' ' ' < /proc/$MP/cmdline)
LD=; TH=; L2=
restore() {
  [ -n "$TH" ] && kill $TH 2>/dev/null; [ -n "$LD" ] && kill $LD 2>/dev/null
  MP2=$(pidof MiSTer); [ -n "$MP2" ] && kill -CONT $MP2 2>/dev/null
  [ -n "$MP2" ] && renice -n 0 -p $MP2 > /dev/null 2>&1
  [ -n "$L2" ] && { for o in 900 904 908 90C; do devmem 0xFFFEF$o 32 0; done; L2=; }
}
trap 'restore' EXIT; trap 'exit 130' INT; trap 'exit 143' TERM
echo "$(date +%T) $TAG mode $MODE OS $OS stock MiSTer pid $MP: $STOCKCMD" > $R/info.txt
stopped() { [ "$(cat /tmp/CORENAME)" != MacG3 ] || ! /media/fat/macg3/main/g3core status | head -1 | grep -q RUNNING; }
mmstart() {   # $1: LD_PRELOAD env or empty; Main_MiSTer restarted with its current args, as inittab starts it
  stopped || { echo "core #1 RUNNING: Main_MiSTer not restarted" >> $R/info.txt; return 1; }
  P=$(pidof MiSTer); A=$(tr '\0' ' ' < /proc/$P/cmdline | cut -d' ' -f2-)
  kill $P; i=0; while kill -0 $P 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
  kill -0 $P 2>/dev/null && kill -9 $P; sleep 0.5
  ( cd / && exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- && env $1 setsid /media/fat/MiSTer $A < /dev/null > /dev/console 2>&1 & ); sleep 3   # no board.lock fd (flock's) in Main_MiSTer
  if [ -z "$(pidof MiSTer)" ] && [ -n "$1" ]; then   # never leave the board without Main_MiSTer
    echo "$(date +%T) shimmed Main_MiSTer did not start: stock again" >> $R/info.txt
    ( cd / && exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- && setsid /media/fat/MiSTer $A < /dev/null > /dev/console 2>&1 & ); sleep 3; return 1
  fi
  echo "$(date +%T) Main_MiSTer restarted ($1) pid $(pidof MiSTer): $A" >> $R/info.txt
  ls -l /proc/$(pidof MiSTer)/fd 2>/dev/null | grep -q board.lock && echo "WARNING: Main_MiSTer holds board.lock" >> $R/info.txt
  return 0
}
if tr '\0' '\n' < /proc/$MP/environ | grep -q LD_PRELOAD; then   # a test left a shimmed Main_MiSTer: stock first
  case $MODE in idle*) ;; *) mmstart "" || exit 1 ;; esac
fi
case $MODE in idle*) mmstart "LD_PRELOAD=$MM/${SHIM:-mmidle.so} MMIDLE_MS=${MODE#idle}" || exit 1; IDLE=1 ;; esac
( cd $KIT && OS=$OS SECS=$SECS sh run_main.sh ) > $R/run_main.out 2>&1 & RM=$!
i=0; while ! grep -q "seam" $R/run_main.out; do sleep 1; i=$((i+1)); [ $i -gt 900 ] && break; kill -0 $RM 2>/dev/null || break; done
sleep 3   # run_main.sh moves the old progress.txt away right after the "seam" line
while ! grep -q "OF ok" $KIT/progress.txt 2>/dev/null; do sleep 1; i=$((i+1)); [ $i -gt 900 ] && break; kill -0 $RM 2>/dev/null || break; done
MP=$(pidof MiSTer); T0=$(date +%s)
up() { cut -d' ' -f1 /proc/uptime; }
if [ "$OS" != osx ]; then   # FINDER2: run_main's lowwatch polls every 5 s (5 s ticks); this one every 0.5 s, s after OF ok
  ( U0=$(up); seen=; while :; do sleep 0.5; L=$(cd $KIT && ./lowmem 2>/dev/null)
      echo "$L" | grep -q 'mbar=20' || seen=1
      if [ -n "$seen" ] && echo "$L" | grep -q 'app=Finder mbar=20'; then
        echo "FINDER2 at $(echo "$(up) $U0" | awk '{printf "%.1f", $1 - $2}')s after OF ok" >> $R/info.txt; break; fi
      kill -0 $RM 2>/dev/null || break
    done ) & FW=$!
fi
for M in $(echo $MODE | tr + ' '); do case $M in
  a) ;;
  stop) kill -STOP $MP ;;
  thr*) r=${M#thr}; ./mmprobe throttle $MP ${r%_*} ${r#*_} $WIN >> $R/info.txt & TH=$! ;;
  nice) renice -n 19 -p $MP > /dev/null ;;
  idle*) ;;
  ld*) kill -STOP $MP; ./mmprobe load ${M#ld} $WIN >> $R/info.txt & LD=$! ;;
  l2*) r=${M#l2}; L2=1; devmem 0xFFFEF900 32 0x${r%_*}; devmem 0xFFFEF904 32 0x${r%_*}
       devmem 0xFFFEF908 32 0x${r#*_}; devmem 0xFFFEF90C 32 0x${r#*_}
       echo "PL310 lockdown 900-90C: $(for o in 900 904 908 90C; do devmem 0xFFFEF$o 32; done | tr '\n' ' ')" >> $R/info.txt ;;
esac; done
echo "$(date +%T) mode applied after ${i}s: $(head -3 $KIT/progress.txt | tr '\n' ' ')" >> $R/info.txt
: > $R/cpu.txt; : > $R/shots.txt; n=0; SD=/media/fat/screenshots/MacG3
while kill -0 $RM 2>/dev/null; do
  if [ -n "$SHOT" ] && [ -n "$T0" ] && [ $((n % (SHOT / 5))) = 0 ]; then
    echo screenshot > /dev/MiSTer_cmd; sleep 1; echo "$(( $(date +%s) - T0 )) $(ls -t $SD | head -1)" >> $R/shots.txt; fi
  n=$((n + 1))
  { read -r l < /proc/$MP/stat; } 2>/dev/null; set -- $l; read -r c < /proc/stat
  echo "$(( $(date +%s) - T0 )) ${14} ${15} $c" >> $R/cpu.txt
  if [ -n "$T0" ] && { grep -q "FINDER at" $KIT/progress.txt || [ $(( $(date +%s) - T0 )) -ge $WIN ]; }; then
    restore; TH=; LD=; echo "$(date +%T) restored at $(( $(date +%s) - T0 ))s" >> $R/info.txt; T0x=$T0; T0=
    while kill -0 $RM 2>/dev/null; do sleep 5; done; break
  fi
  sleep 5
done
wait $RM
echo "Main_MiSTer during the run: pid $MP, $(tr '\0' '\n' < /proc/$MP/environ 2>/dev/null | grep -c LD_PRELOAD) LD_PRELOAD" >> $R/info.txt
[ -n "$IDLE" ] && { mmstart "" || echo "WARNING: shimmed Main_MiSTer still running" >> $R/info.txt; }
cp $KIT/progress.txt $KIT/disk.log $R/ 2>/dev/null
if grep -q "seam" $R/run_main.out; then grep -o "FINDER at [0-9]*s" $R/progress.txt | head -1 >> $R/info.txt   # FINDER2 (0.5 s) is in info.txt too
else echo "INVALID: run_main.sh never loaded the core (progress.txt is an older run's)" >> $R/info.txt; fi
echo done >> $R/info.txt; sync
