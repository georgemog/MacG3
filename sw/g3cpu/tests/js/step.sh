#!/bin/sh
# jit-speed2 A/B (docs/jit_j5.md §19): one boot from /media/fat/macg3/js; the caller holds board.lock.
#   sh step.sh TAG FW OS        OS 922 | 86 (nv/vB1_10.bin) | osx (-v, shots every ~15 s from 150 s after OF ok)
#   env PROF=1: 2 kHz sampler (FW must be a jitromprof), profdrain from OF ok, doorbell-5 reports
#   OS 8/9 end 20 s after the Finder (run_main FINDEREND; S = cap); OS X ends at S = 330 s (Dock ~250-270 s;
#   PROF=1: 620 s for the 450/560 s doorbells). env S overrides the cap.
# -> r/TAG/: run_main.out progress.txt tty.1.log run.1.log [p.smp p.cnt fwlog_*.txt shots/]
cd /media/fat/macg3/js || exit 1
TAG=$1; FW=$2; OS=$3; d=r/$TAG; mkdir -p $d; touch $d/mark
PROF=${PROF:-0}; G=""; [ "$PROF" = 1 ] && G="--cfg 0x9c=2000"
# HEAT=n: interpret new code on SMC-hit pages n times (mailbox cfg 0xA8 = n + 1; jit/0174 default 8)
[ -n "$HEAT" ] && G="$G --cfg 0xa8=$((HEAT + 1))"
[ "$(cat /tmp/CORENAME)" = MENU ] && { echo load_core /media/fat/macg3/js/macg3_main_$OS.mgl > /dev/MiSTer_cmd; sleep 15; }
case $OS in 922) S=${S:-420} ;; 86) S=${S:-260}; cp nv/vB1_10.bin nv_run.bin ;; osx) [ $PROF = 1 ] && S=${S:-620}; S=${S:-330} ;; esac
FE=; [ $OS != osx ] && FE=20
echo "$(date +%T) start $TAG $OS fw $FW $(md5sum $FW | cut -c1-8) PROF=$PROF HEAT=$HEAT" >> chain.log
if [ $OS = 86 ]; then export NVF=nv_run.bin DFAPY=./dfa_alert.py; fi
[ $OS = osx ] && export BARGS=-v
KIT=/media/fat/macg3/js OS=$OS SECS=$S FINDEREND=$FE FW=$FW NET=0 G3X="$G" sh run_main.sh > $d/run_main.out 2>&1 & P=$!
i=0; until [ progress.txt -nt $d/mark ] && grep -q 'OF ok' progress.txt; do sleep 1; i=$((i+1)); kill -0 $P 2>/dev/null || break; done
T0=$(date +%s); echo "OF ok seen at $T0 (waited ${i}s): $(grep 'OF ok' progress.txt)" > $d/info.txt
[ $PROF = 1 ] && { ./profdrain $d/p $S > $d/profdrain.log 2>&1 & }
[ $OS = osx ] && mkdir -p $d/shots
DB=" 60 150 300 450 560 "; fin=
while kill -0 $P 2>/dev/null; do t=$(( $(date +%s) - T0 ))
  if [ $PROF = 1 ]; then
    if [ $OS = osx ]; then for x in $DB; do if [ $t -ge $x ] && [ ! -e $d/fwlog_$x.txt ]; then
        ./g3core doorbell 5 > /dev/null 2>&1; sleep 3; ./g3core log -a > $d/fwlog_$x.txt 2>&1; fi; done
    elif [ -z "$fin" ] && grep -q FINDER progress.txt; then fin=1
        ./g3core doorbell 5 > /dev/null 2>&1; sleep 3; ./g3core log -a > $d/fwlog_finder.txt 2>&1; fi
  fi
  if [ $OS = osx ] && [ $t -ge 150 ] && [ $t -le $S ]; then f=$(sh wake_shot.sh 1 2>/dev/null)
    [ -f "$f" ] && mv "$f" $d/shots/t$(printf %04d $(( $(date +%s) - T0 - 3 ))).png; sleep 9
  else sleep 3; fi
done
for f in progress.txt tty.1.log run.1.log; do [ $f -nt $d/mark ] && cp $f $d/; done; sync
echo "$(date +%T) end $TAG: $(grep -E "FINDER|DFA alert|shutdown|POWER_DOWN" $d/progress.txt | tr "\n" ";")" >> chain.log
