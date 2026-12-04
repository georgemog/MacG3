#!/bin/sh
# jit-speed2: lock-step of fw/jitromls_$1.bin on OS $2 (86|922) from /media/fat/macg3/js, until 100 M instructions
# (STOPAT=1) or a mismatch, at most 900 s (takes board.lock)
cd /media/fat/macg3/js || exit 1
F=$1; OS=$2; T=r/ls${OS}_$F
echo "$(date +%T) $T start" >> chain.log
flock /media/fat/macg3/board.lock env STOPAT=1 KIT=/media/fat/macg3/js MGL=macg3_main_$OS.mgl NVRAM=nvram_ab_false.bin \
  sh ./boot_lockstep.sh fw/jitromls_$F.bin $T 900 > $T.out 2>&1
echo "$(date +%T) $T rc $?: $(grep -a 'LOCKSTEP\|MISMATCH' $T/fwlog.txt | tail -1)" >> chain.log
