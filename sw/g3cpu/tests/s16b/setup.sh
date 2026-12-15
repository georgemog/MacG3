#!/bin/sh
# jit-speed12 (copy of s11): make /media/fat/macg3/s16b from copies of the kit files (never written back to the kit).
set -e
K=/media/fat/macg3/main; J=/media/fat/macg3/s16b
mkdir -p $J/fw $J/r $J/nv $J/logs
cd $K
for f in g3core g3disk g3mem.ko lowmem macg3_net dfa_alert.py wake_shot.sh nvram_ab_false.bin nvram_osx.bin pram.bin xpram_beige.bin boot_lockstep.sh macg3_main_*.mgl; do
  [ -e $f ] && cp $f $J/; done
[ -e nvram_922.bin ] && cp nvram_922.bin $J/
[ -e nv/vB1_10.bin ] && cp nv/vB1_10.bin $J/nv/
cp /media/fat/macg3/p922/bs/profdrain $J/
[ -e /media/fat/macg3/s7/memdump ] && cp /media/fat/macg3/s7/memdump $J/
cp $K/jitrom.bin $J/fw/jitrom_K.bin
# run_main.sh: the kit's (6b16019b has KIT=, NVF=, FINDEREND=); step.sh passes KIT=/media/fat/macg3/s16b
cp $K/run_main.sh $J/run_main.sh
[ -e $K/jr/boot_lockstep.sh ] && cp $K/jr/boot_lockstep.sh $J/
[ -d /media/fat/macg3/s11/linux ] && [ ! -e $J/linux ] && ln -s /media/fat/macg3/s11/linux $J/linux
md5sum $J/run_main.sh $J/g3core $J/fw/*.bin
