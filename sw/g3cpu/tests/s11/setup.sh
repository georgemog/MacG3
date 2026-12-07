#!/bin/sh
# jit-speed11 (copy of s6): make /media/fat/macg3/s11 from copies of the kit files (never written back to the kit).
set -e
K=/media/fat/macg3/main; J=/media/fat/macg3/s11
mkdir -p $J/fw $J/r $J/nv $J/logs
cd $K
for f in g3core g3disk g3mem.ko lowmem macg3_net dfa_alert.py wake_shot.sh nvram_ab_false.bin nvram_osx.bin pram.bin macg3_main_*.mgl; do
  [ -e $f ] && cp $f $J/; done
[ -e nvram_922.bin ] && cp nvram_922.bin $J/
[ -e nv/vB1_10.bin ] && cp nv/vB1_10.bin $J/nv/
cp /media/fat/macg3/p922/bs/profdrain $J/
[ -e /media/fat/macg3/s7/memdump ] && cp /media/fat/macg3/s7/memdump $J/
cp $K/jitrom.bin $J/fw/jitrom_K.bin
# run_main.sh: s9 copy (the kit's plus FINDEREND, NVF), paths changed
sed -e "s#/media/fat/macg3/s10#/media/fat/macg3/s11#g" /media/fat/macg3/s10/run_main.sh > $J/run_main.sh
grep -n "macg3/s11\|NVF=" $J/run_main.sh | head; md5sum $J/fw/*.bin
