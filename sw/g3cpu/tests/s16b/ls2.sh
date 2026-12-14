#!/bin/sh
# jit-speed12 (copy of s11): lock-step of fw/jitromls_$1.bin on OS $2 (86|922) from /media/fat/macg3/s16b, 900 s (takes board.lock)
cd /media/fat/macg3/s16b || exit 1
F=$1; OS=$2; T=r/ls${OS}_$F
echo "$(date +%T) $T start" >> chain.log
flock /media/fat/macg3/board.lock env KIT=/media/fat/macg3/s16b MGL=macg3_main_$OS.mgl NVRAM=nvram_ab_false.bin \
  STOPAT=${STOPAT:-1} sh ./boot_lockstep.sh fw/jitromls_$F.bin $T ${LST:-900} > $T.out 2>&1
echo "$(date +%T) $T rc $?: $(grep -a 'LOCKSTEP\|MISMATCH' $T/fwlog.txt | tail -1)" >> chain.log
