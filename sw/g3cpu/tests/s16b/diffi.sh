#!/bin/sh
# jit-speed12 (copy of s11) (under board.lock, MiSTer2): Linux armhf JIT testelf linux/ppc-$B on the jitrc diff set (REGS + instruction
# count vs the generic core's .gen.regs/.gen.log) and the SMC ELF, MACG3_JIT_HEAT=$1 (as main/jr/diffi.sh)
cd /media/fat/macg3 || exit 1
D=jitrc/diff; B=${B:?B}; J=${J:-/media/fat/macg3/s16b/linux/ppc-$B}; O=/media/fat/macg3/s16b/r/diffi_${B}_$1; rm -rf $O; mkdir -p $O; p=0; f=0
for cfg in $D/jd_*.cfg $D/jm_*.cfg $D/jl_*.cfg; do n=$(basename $cfg .cfg)
  MACG3_JIT_HEAT=$1 timeout 300 taskset -c 0 $J --headless $cfg > $O/$n.log 2>&1; r=$?
  grep -a '^REGS ' $O/$n.log > $O/$n.regs
  ig=$(grep -a 'guest instructions' $D/$n.gen.log | awk '{print $2}'); ij=$(grep -a 'guest instructions' $O/$n.log | awk '{print $2}')
  if [ $r = 0 ] && cmp -s $D/$n.gen.regs $O/$n.regs && [ "$ig" = "$ij" ]; then p=$((p+1)); else f=$((f+1)); echo "$n FAIL rc=$r count $ig/$ij" >> $O/fails.txt; fi
done
# jit-speed14: SMCD (default s15/smc: test_smc.elf with the trace cases 7 and 8, tests/gen_smc_elf.py; was main/jr/smc)
cd ${SMCD:-/media/fat/macg3/s16b/smc}; MACG3_JIT_HEAT=$1 timeout 120 $J --headless test/test_smc.cfg > $O/smc.log 2>&1; s="$? $(grep -a "REGS 00" $O/smc.log)"
echo "$(date +%T) diffi $B $1: $p passed, $f failed; smc rc=$s" | tee -a /media/fat/macg3/s16b/chain.log
