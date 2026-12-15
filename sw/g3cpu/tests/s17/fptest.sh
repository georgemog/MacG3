#!/bin/sh
# jit-speed17 (MiSTer2, caller holds board.lock): FP ELFs test/test_<name>.elf (gen_fpu_elf.py: fls = --ls, fpv = vectors,
# fpb = --bench) with the testelf binary $1 (generic / JIT / JIT lock-step) at heat 0 and 0x80000009; REGS lines to
# r/fp_<TAG>_<name>_<heat>.regs, compared with the generic core's r/fp_gen_<name>.regs when that exists.
#   sh fptest.sh BIN TAG [names]
BIN=$1; TAG=$2; N=${3:-fls fpv fpb}; cd /media/fat/macg3/s17/fp || exit 2; mkdir -p ../r
for n in $N; do for h in 0 0x80000009; do
  o=../r/fp_${TAG}_${n}_$h; MACG3_JIT_HEAT=$h timeout 600 $BIN --headless test/test_$n.cfg > $o.log 2>&1; rc=$?
  grep -a '^REGS ' $o.log > $o.regs; ls=$(grep -a "LOCKSTEP\]" $o.log | tail -1)
  g=../r/fp_gen_$n.regs; v=new; [ -e $g ] && { cmp -s $g $o.regs && v=SAME || v=DIFF; }
  echo "$(date +%T) fp $TAG $n heat $h: rc=$rc $(grep -a 'REGS 00\|REGS 01' $o.regs | tr '\n' ' ') vs gen $v $ls" | tee -a ../chain.log
  [ "$TAG" = gen ] && { cp $o.regs $g; break; }
done; done
