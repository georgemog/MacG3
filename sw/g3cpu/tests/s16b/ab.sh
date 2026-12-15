#!/bin/sh
# jit-speed12 (copy of s11) A/B: boots in order SEQ (K = fw/jitrom_K.bin = copy of the kit fw, t = fw/jitrom_t.bin, pt = fw/jitromprof_t.bin
# with PROF=1), one board.lock per boot.   sh ab.sh OS TAG "K t t K ..."    (run with nohup; log: chain.log)
cd /media/fat/macg3/s16b || exit 1
OS=$1; TAG=$2; SEQ=$3; i=0
echo "$(date +%T) ab $TAG OS $OS seq $SEQ" >> chain.log
for f0 in $SEQ; do
  f=${f0%@*}; H=; [ "$f" != "$f0" ] && H=${f0#*@}   # K@32: heat 32
  # s16b: arms of fw x1 by mailbox cfg 0xC0 (bits = changes off): x1 = both on, xi = icbi only (0274), xr = runs only (0275)
  OPT=; case $f in xi) f=x1; OPT=2 ;; xr) f=x1; OPT=1 ;; pxi) f=px1; OPT=2 ;; pxr) f=px1; OPT=1 ;; esac
  case $f in p*) FW=fw/jitromprof_${f#p}.bin; P=1 ;; *) FW=fw/jitrom_$f.bin; P=0 ;; esac
  [ -e $FW ] || { echo "$(date +%T) ab $TAG: no $FW" >> chain.log; exit 1; }
  [ -e stop ] && { echo "$(date +%T) ab $TAG stopped (s16b/stop)" >> chain.log; exit 1; }
  OPT=$OPT HEAT=$H PROF=$P flock /media/fat/macg3/board.lock sh step.sh ${OS}_${TAG}_${i}${f0%@*}${H:+h$H} $FW $OS
  # s16b: a boot with no FINDER2 / Dock result (e.g. image missing, core not loaded) stops the chain
  tail -1 chain.log | grep -q "FINDER2 at\|^.*end .*osx" || { echo "$(date +%T) ab $TAG stopped: boot $i gave no result ($(tail -1 chain.log | cut -c1-80))" >> chain.log; exit 1; }
  i=$((i+1))
done
echo "$(date +%T) ab $TAG done" >> chain.log
