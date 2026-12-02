#!/bin/sh
# jit-chain A/B: boots in order SEQ (K = fw/jitrom_K.bin = copy of the kit fw, t = fw/jitrom_t.bin, pt = fw/jitromprof_t.bin
# with PROF=1), one board.lock per boot.   sh ab.sh OS TAG "K jc jc K ..."    (run with nohup; log: chain.log)
cd /media/fat/macg3/jc || exit 1
OS=$1; TAG=$2; SEQ=$3; i=0
echo "$(date +%T) ab $TAG OS $OS seq $SEQ" >> chain.log
for f in $SEQ; do
  case $f in p*) FW=fw/jitromprof_${f#p}.bin; P=1 ;; *) FW=fw/jitrom_$f.bin; P=0 ;; esac
  [ -e $FW ] || { echo "$(date +%T) ab $TAG: no $FW" >> chain.log; exit 1; }
  [ -e stop ] && { echo "$(date +%T) ab $TAG stopped (jc/stop)" >> chain.log; exit 1; }
  PROF=$P flock /media/fat/macg3/board.lock sh step.sh ${OS}_${TAG}_${i}$f $FW $OS
  i=$((i+1))
done
echo "$(date +%T) ab $TAG done" >> chain.log
