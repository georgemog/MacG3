#!/bin/sh
# jit-speed14 (copy of s12/s11) A/B (docs/jit_j5.md §19): one boot from /media/fat/macg3/s16b; the caller holds board.lock.
#   sh step.sh TAG FW OS        OS 922 | 86 (nv/vB1_10.bin) | 86t (8.6, kit NVRAM template) | osx (-v, shots every ~15 s from 150 s after OF ok)
#   env PROF=1: 2 kHz sampler (FW must be a jitromprof), profdrain from OF ok, doorbell-5 reports,
#   TCDUMP=1: at the Finder also a dump of the 32 MB translation cache (PA 0x38000000) to /tmp/tc_TAG.bin (s15; was $d/tc_finder.bin, always);
#   OPCNT=1 (jit/0253 o-builds): the operand-traffic tables to /tmp/opc_TAG.rec/.ent instead (opdump.sh)
#   OS 8/9 end FE s after the Finder (run_main FINDEREND, default 20; FE=0: off, run to S) then the clean Shut Down;
#   S (env override) is the cap: 9.2.2 420 s, 8.6 260 s, OS X 240 s (Dock ~170 s; was 620). PROF=1: profdrain is stopped with the run.
# -> r/TAG/: run_main.out progress.txt tty.1.log run.1.log [p.smp p.cnt fwlog_*.txt shots/]
cd /media/fat/macg3/s16b || exit 1
TAG=$1; FW=$2; OS=$3; d=r/$TAG; NV86=1; [ "$OS" = 86t ] && { OS=86; NV86=; }; mkdir -p $d; touch $d/mark
PROF=${PROF:-0}; G=""; [ "$PROF" = 1 ] && G="--cfg 0x9c=2000"
# HEAT=n: interpret new code on SMC-hit pages n times (mailbox cfg 0xA8 = n + 1; jit/0174 default 8)
[ -n "$HEAT" ] && G="$G --cfg 0xa8=$((HEAT + 1))"
# IFALL=1 (jit/0256 check runs): every RAM page interprets first (cfg 0xA8 bit 31), heat HEAT (default 8)
[ -n "$IFALL" ] && G="$G --cfg 0xa8=$((0x80000000 + ${HEAT:-8} + 1))"
# PVR=0x00080202: run the guest CPU as a 750 (G3) instead of g3core's default 7400 (G4, 0x000c0201)
[ -n "$PVR" ] && G="$G --pvr $PVR"
# s16b: OPT=n: mailbox cfg 0xC0 = n (jit/0274.. changes off: 1 icbi inline, 2 call-out runs)
[ -n "$OPT" ] && G="$G --cfg 0xc0=$OPT"
[ "$(cat /tmp/CORENAME)" = MENU ] && { echo load_core /media/fat/macg3/s16b/macg3_main_$OS.mgl > /dev/MiSTer_cmd; sleep 15; }
case $OS in 922) S=${S:-420} ;; 86) S=${S:-260}; [ -n "$NV86" ] && cp nv/vB1_10.bin nv_run.bin ;; osx) S=${S:-240} ;; esac
FE=${FE:-20}; { [ $OS = osx ] || [ "$FE" = 0 ]; } && FE=
echo "$(date +%T) start $TAG $OS fw $FW $(md5sum $FW | cut -c1-8) PROF=$PROF HEAT=$HEAT IFALL=$IFALL PVR=$PVR OPT=$OPT NV86=$NV86 FE=$FE" >> chain.log
if [ $OS = 86 ]; then export DFAPY=./dfa_alert.py; [ -n "$NV86" ] && export NVF=nv_run.bin; fi
[ $OS = osx ] && export BARGS=-v
KIT=/media/fat/macg3/s16b OS=$OS SECS=$S FINDEREND=$FE FW=$FW NET=0 G3X="$G" sh run_main.sh > $d/run_main.out 2>&1 & P=$!
i=0; until [ progress.txt -nt $d/mark ] && grep -q 'OF ok' progress.txt; do sleep 1; i=$((i+1)); kill -0 $P 2>/dev/null || break; done
T0=$(date +%s); echo "OF ok seen at $T0 (waited ${i}s): $(grep 'OF ok' progress.txt)" > $d/info.txt
# FINDER2 (s3): run_main's lowwatch polls every 5 s; this one every 0.5 s, s after OF ok seen here (as main-mister's mmab.sh)
if [ $OS != osx ]; then
  ( up() { cut -d' ' -f1 /proc/uptime; }; U0=$(up); seen=; while :; do sleep 0.5; L=$(./lowmem 2>/dev/null)
      echo "$L" | grep -q 'mbar=20' || seen=1
      if [ -n "$seen" ] && echo "$L" | grep -q 'app=Finder mbar=20'; then
        echo "FINDER2 at $(echo "$(up) $U0" | awk '{printf "%.1f", $1 - $2}')s after OF ok" >> $d/info.txt; break; fi
      kill -0 $P 2>/dev/null || break
    done ) &
fi
PD=; [ $PROF = 1 ] && { ./profdrain $d/p $S > $d/profdrain.log 2>&1 & PD=$!; }
[ $OS = osx ] && mkdir -p $d/shots
DB=" ${DB:-60 150 300 450 560} "; fin=
while kill -0 $P 2>/dev/null; do t=$(( $(date +%s) - T0 ))
  if [ $PROF = 1 ]; then
    if [ $OS = osx ]; then for x in $DB; do if [ $t -ge $x ] && [ ! -e $d/fwlog_$x.txt ]; then
        ./g3core doorbell 5 > /dev/null 2>&1; sleep 3; ./g3core log -a > $d/fwlog_$x.txt 2>&1; fi; done
    elif [ -z "$fin" ] && grep -q FINDER progress.txt; then fin=1
        ./g3core doorbell 5 > /dev/null 2>&1; sleep 3; ./g3core log -a > $d/fwlog_finder.txt 2>&1
        if [ "$OPCNT" = 1 ]; then sh opdump.sh $d/fwlog_finder.txt /tmp/opc_$TAG > $d/opdump.log 2>&1   # jit/0253
        elif [ -n "$TCDUMP" ] && [ -x ./memdump ]; then ./memdump 38000000 2000000 /tmp/tc_$TAG.bin; fi; fi   # s15: TCDUMP=1 only, /tmp (32 MB), never /media/fat
  fi
  if [ $OS = osx ] && [ $t -ge 150 ] && [ $t -le $S ]; then f=$(sh wake_shot.sh 1 2>/dev/null)
    [ -f "$f" ] && mv "$f" $d/shots/t$(printf %04d $(( $(date +%s) - T0 - 3 ))).png; sleep 9
  else sleep 3; fi
done
[ -n "$PD" ] && kill $PD 2>/dev/null   # it inherits board.lock: never outlive the run (flushes every 1 s)
for f in progress.txt tty.1.log run.1.log; do [ $f -nt $d/mark ] && cp $f $d/; done; sync
echo "$(date +%T) end $TAG: $(grep -h -E "FINDER|DFA alert|shutdown|POWER_DOWN" $d/info.txt $d/progress.txt | tr "\n" ";")" >> chain.log
