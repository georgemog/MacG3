#!/bin/sh
# rpline t1: kit boot (run_main.sh, OS=$OS, FW=$FW) + probe.sh at the Finder. Run under board.lock:
#   cd /media/fat/macg3/rpline && nohup flock /media/fat/macg3/board.lock sh t1.sh TAG [OS] [FW] > TAG.out 2>&1 &
T=$1; OS=${2:-86}; FW=${3:-jitrom.bin}; D=/media/fat/macg3/rpline; O=$D/$T; mkdir -p $O
cd /media/fat/macg3/main || exit 1
echo "$(date +%T) $T start OS=$OS FW=$FW" >> $D/chain.log
OS=$OS FW=$FW SECS=${SECS:-420} sh run_main.sh > $O/run_main.out 2>&1 &
RP=$!
# run_main.sh moves the previous progress.txt away first: wait for that, then for the new FINDER line
n=0; while [ $n -lt 60 ] && grep -q "FINDER at" progress.txt 2>/dev/null; do sleep 1; n=$((n+1)); done
n=0; while [ $n -lt 600 ]; do grep -q "FINDER at" progress.txt 2>/dev/null && break; sleep 2; n=$((n+2)); done
echo "$(date +%T) $T $(grep 'FINDER at' progress.txt)" >> $D/chain.log
sleep 20
sh $D/probe.sh $O
echo "$(date +%T) $T probe done" >> $D/chain.log
wait $RP
cp progress.txt $O/
echo "$(date +%T) $T end" >> $D/chain.log
